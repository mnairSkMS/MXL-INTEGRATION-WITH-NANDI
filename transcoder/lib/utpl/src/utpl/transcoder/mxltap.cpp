#include <dlfcn.h>

#include <algorithm>
#include <cstdio>
#include <map>
#include <set>

#include <gst/app/gstappsink.h>
#include <gst/app/gstappsrc.h>

#include "utpl/common/debug.h"
#include "utpl/common/utils.h"

#include "utpl/transcoder/mxlregistry.h"
#include "utpl/transcoder/mxltap.h"

using namespace utpl;

// After a failure the side pipeline is not restarted for this long, so a persistent fault (for
// example a full tmpfs) costs one attempt every few seconds and not one per frame.
#define MXL_TAP_RETRY_SECONDS 5

// A stream that has delivered nothing for this long has left the air (or its source is gone). Its flow
// is closed. It is longer than a change of playlist item or a short hiccup of the source.
#define MXL_TAP_IDLE_SECONDS 3

// How often a working tap writes a line of statistics to the log.
#define MXL_TAP_STATS_SECONDS 30

// Frames the side pipeline holds while the writer waits for their time: about a second at 25 to 30 fps,
// and it is only filled when the input runs that far ahead of the clock. The memory is capped as well,
// but never below three frames, so a large picture holds fewer than the count.
// How long the sound of a programme waits for its pictures to work out the grid they are put on, before it goes on without.
#define MXL_TAP_ALIGN_WAIT_SECONDS 2

// Where a picture is put against its grain boundary: just after, so that it takes that boundary's grain whichever way MXL rounds.
#define MXL_TAP_GRID_MARGIN_NS 1000000ULL

#define MXL_TAP_VIDEO_QUEUE     30
#define MXL_TAP_VIDEO_MAX_BYTES (128ULL * 1024 * 1024)

namespace {
    // MXL's own clock, which is what the flows' times are in and what mxlsink sets against the channel's clock. It is read through
    // libmxl (loaded as the registry loads it) so that the answer is the one mxlsink's is, whatever the platform's TAI settings.
    uint64_t mxlNow() {
        static uint64_t (*getTime)() = [] {
            void *handle = dlopen("libmxl.so.1", RTLD_NOW | RTLD_GLOBAL);

            if (! handle) {
                handle = dlopen("libmxl.so", RTLD_NOW | RTLD_GLOBAL);
            }

            return handle ? reinterpret_cast<uint64_t (*)()>(dlsym(handle, "mxlGetTime")) : nullptr;
        }();

        return getTime ? getTime() : 0;
    }

    // One writer per flow: a second tap on the same flow would fight the first over its memory.
    std::mutex       g_ownersGuard;
    std::set<std::string> g_owners;

    // The video taps that write a data flow, by "<domain>|<flow id>": how an input's own cues find theirs.
    std::mutex g_cueTapsGuard;
    std::map<std::string, transcoder::MxlTap *> g_cueTaps;

    // Domains whose abandoned flows have been cleaned up by this process. The clean-up runs the first time a tap
    // is made for a domain, before this process writes anything there, so it cannot meet a writer of its own that
    // is half made (see MxlRegistry). The GStreamer plugin does the same whenever an mxlsink or mxlsrc starts, so
    // this adds a fixed moment (the channel's start) and a log line, not a new kind of clean-up.
    std::set<std::string> g_cleanedDomains;
}

// The move that puts a programme's pictures on the grain grid of its video flow, shared by the taps of that programme.
struct transcoder::MxlTap::Alignment {
    std::mutex guard;
    bool       known = false;
    int64_t    delta = 0;      // nanoseconds
};

namespace {
    std::mutex                                                         g_alignmentsGuard;
    std::map<std::string, std::weak_ptr<transcoder::MxlTap::Alignment>> g_alignments;
}

std::unique_ptr<transcoder::MxlTap> transcoder::MxlTap::create(const MxlTapParameters &parameters, Kind kind) {
    const auto &flowId = (kind == Kind::VIDEO) ? parameters.getVideoFlowId() : parameters.getAudioFlowId();

    if (! parameters.isEnabled() || flowId.empty()) {
        return nullptr;
    }

    if (GstElementFactory *factory = gst_element_factory_find("mxlsink")) {
        gst_object_unref(factory);

    } else {
        WARN(("MXL tap disabled: the GStreamer element 'mxlsink' is not installed"));

        return nullptr;
    }

    const std::string owner = parameters.getDomain() + "|" + flowId;

    {
        std::lock_guard lock(g_ownersGuard);

        if (! g_owners.insert(owner).second) {
            WARN(("MXL tap disabled for flow {}: another stream already writes it", flowId));

            return nullptr;
        }

        if (g_cleanedDomains.insert(parameters.getDomain()).second && MxlRegistry::isAvailable()) {
            if (MxlRegistry::collectGarbage(parameters.getDomain())) {
                LOG(("MXL domain {}: the clean-up of flows that no writer holds ran", parameters.getDomain()));

            } else {
                WARN(("MXL domain {}: the clean-up of abandoned flows could not run", parameters.getDomain()));
            }
        }
    }

    // A writer in another process holds the flow: this tap would fight it over the flow's memory. The channel goes on
    // without the tap, as it does for every other reason the tap cannot run.
    if (MxlRegistry::getWriter(parameters.getDomain(), flowId) == MxlRegistry::Writer::ACTIVE) {
        WARN(("MXL tap disabled for flow {}: a writer in another process already holds it", flowId));

        std::lock_guard lock(g_ownersGuard);
        g_owners.erase(owner);

        return nullptr;
    }

    // The SCTE-35 data flow of a video tap: one more flow with one writer. If it cannot be had, the picture is still
    // written and the cues are lost, which is logged: the channel does not stop for it.
    std::string dataOwner;

    if (kind == Kind::VIDEO && ! parameters.getDataFlowId().empty()) {
        const std::string candidate = parameters.getDomain() + "|" + parameters.getDataFlowId();

        std::lock_guard lock(g_ownersGuard);

        if (! g_owners.insert(candidate).second) {
            WARN(("MXL data flow {} disabled, SCTE-35 will not be written: another stream already writes it", parameters.getDataFlowId()));

        } else if (MxlRegistry::getWriter(parameters.getDomain(), parameters.getDataFlowId()) == MxlRegistry::Writer::ACTIVE) {
            g_owners.erase(candidate);

            WARN(("MXL data flow {} disabled, SCTE-35 will not be written: a writer in another process already holds it", parameters.getDataFlowId()));

        } else {
            dataOwner = candidate;
        }
    }

    return std::unique_ptr<MxlTap>(new MxlTap(parameters, kind, owner, dataOwner));
}

struct transcoder::MxlTap::Watch {
    std::mutex guard;
    MxlTap    *tap = nullptr;
};

transcoder::MxlTap::MxlTap(const MxlTapParameters &parameters, Kind kind, const std::string &owner, const std::string &dataOwner)
    : _parameters(parameters), _kind(kind), _owner(owner), _dataOwner(dataOwner) {
    this->_flowId     = (kind == Kind::VIDEO) ? parameters.getVideoFlowId() : parameters.getAudioFlowId();
    this->_dataFlowId = dataOwner.empty() ? std::string() : parameters.getDataFlowId();
    this->_retryAt    = std::chrono::steady_clock::now();

    if (! parameters.getVideoFlowId().empty()) {
        const std::string key = parameters.getDomain() + "|" + parameters.getVideoFlowId();

        std::lock_guard lock(g_alignmentsGuard);

        this->_alignment = g_alignments[key].lock();

        if (! this->_alignment) {
            this->_alignment = std::make_shared<Alignment>();
            g_alignments[key] = this->_alignment;
        }
    }
    this->_lastSample = this->_retryAt;
    this->_statsAt    = this->_retryAt;

    const bool video = (kind == Kind::VIDEO);

    // The queue is the only element here that can hold a buffer; when it is full it drops. It is
    // short for video because a few raw 1080 frames are already tens of megabytes.
    this->_bin = pipeline::Bin::parse(
        std::string("mxltap-") + (video ? "video-" : "audio-") + std::to_string(utils::AutoGeneratedId().getInt()),
        "queue leaky=downstream max-size-buffers=" + std::string(video ? "3" : "50") +
        " max-size-bytes=0 max-size-time=0 silent=true"
        " ! appsink name=feed sync=false async=false max-buffers=" + std::string(video ? "1" : "50") +
        " drop=true emit-signals=true"
    );

    this->_feed = gst_bin_get_by_name(GST_BIN((*this->_bin)->get()), "feed");

    g_signal_connect(this->_feed, "new-sample", G_CALLBACK(onFeed), this);

    // The timer may run while the tap is being destroyed, so it reaches the tap only through a cell that
    // the destructor empties first.
    this->_watch      = std::make_shared<Watch>();
    this->_watch->tap = this;

    this->_watchId = g_timeout_add_seconds_full(G_PRIORITY_DEFAULT, 1, +[](gpointer data) -> gboolean {
        auto &watch = *static_cast<std::shared_ptr<Watch> *>(data);

        std::lock_guard lock(watch->guard);

        if (! watch->tap) {
            return G_SOURCE_REMOVE;
        }

        watch->tap->_checkIdle();

        return G_SOURCE_CONTINUE;
    }, new std::shared_ptr<Watch>(this->_watch), +[](gpointer data) {
        delete static_cast<std::shared_ptr<Watch> *>(data);
    });

    if (! this->_dataOwner.empty()) {
        std::lock_guard lock(g_cueTapsGuard);

        g_cueTaps[this->_dataOwner] = this;
    }
}

transcoder::MxlTap::~MxlTap() {
    if (! this->_dataOwner.empty()) {
        // First of all: once this is done no cue can be on its way into the tap.
        std::lock_guard lock(g_cueTapsGuard);

        g_cueTaps.erase(this->_dataOwner);
    }

    {
        std::lock_guard lock(this->_watch->guard);
        this->_watch->tap = nullptr;
    }

    if (this->_watchId) {
        g_source_remove(this->_watchId);
    }

    if (this->_feed) {
        // No callback may reach this object once the destructor returns.
        g_signal_handlers_disconnect_by_data(this->_feed, this);
    }

    {
        std::lock_guard lock(this->_guard);
        this->_stop();
    }

    if (this->_feed) {
        gst_object_unref(this->_feed);
    }

    std::lock_guard lock(g_ownersGuard);
    g_owners.erase(this->_owner);

    if (! this->_dataOwner.empty()) {
        g_owners.erase(this->_dataOwner);
    }
}

void transcoder::MxlTap::putSourceCue(const MxlTapParameters &parameters, const Scte35Data &data) {
    if (parameters.getDataFlowId().empty()) {
        return;
    }

    std::lock_guard lock(g_cueTapsGuard);

    const auto found = g_cueTaps.find(parameters.getDomain() + "|" + parameters.getDataFlowId());

    if (found != g_cueTaps.end()) {
        found->second->putCue(data);
    }
}

void transcoder::MxlTap::putCue(const Scte35Data &data) {
    if (this->_dataFlowId.empty() || ! data.getSection()) {
        return;
    }

    gsize       size = 0;
    const auto *raw  = gst_mpegts_section_packetize(const_cast<GstMpegtsSection *>(data.getSection()), &size);

    if (! raw || size == 0) {
        WARN(("MXL data flow {}: an SCTE-35 section could not be serialised; it is not written", this->_dataFlowId));

        return;
    }

    const GstClockTime splice = data.getSpliceTime();

    std::lock_guard lock(this->_cueGuard);

    switch (this->_cues.add(raw, size, GST_CLOCK_TIME_IS_VALID(splice) ? splice : mxl_carrier::NONE, GST_CLOCK_TIME_IS_VALID(data.getRunningTime()) ? data.getRunningTime() : mxl_carrier::NONE)) {
        case mxl_carrier::CueQueue::Add::ACCEPTED:
            this->_cuesAccepted++;

            LOG(("MXL data flow {}: SCTE-35 cue of {} bytes queued, splice {}", this->_dataFlowId, size,
                GST_CLOCK_TIME_IS_VALID(splice) ? std::to_string(GST_TIME_AS_MSECONDS(splice)) + " ms running time" : std::string("immediate")));
            break;

        case mxl_carrier::CueQueue::Add::TOO_LARGE:
            this->_cuesRefused++;

            WARN(("MXL data flow {}: an SCTE-35 section of {} bytes is over the {} bytes a grain can hold; it is not written", this->_dataFlowId, size, mxl_carrier::maxSectionBytes()));
            break;

        case mxl_carrier::CueQueue::Add::QUEUE_FULL:
            this->_cuesRefused++;

            WARN(("MXL data flow {}: {} SCTE-35 cues are waiting already; one is not written", this->_dataFlowId, mxl_carrier::CueQueue::MAX_PENDING));
            break;

        case mxl_carrier::CueQueue::Add::EMPTY:
            break;
    }
}

pipeline::BinPtr transcoder::MxlTap::getBin() {
    return this->_bin;
}

void transcoder::MxlTap::_checkIdle() {
    std::lock_guard lock(this->_guard);

    // A line every half minute while the tap is working, so that a log shows what it did.
    const auto now = std::chrono::steady_clock::now();

    if (this->_pipeline && now - this->_statsAt >= std::chrono::seconds(MXL_TAP_STATS_SECONDS)) {
        if (this->_pushed != this->_statsPushed) {
            // They were this old when they reached the tap; the flow's reader sees them later still.
            const gint64 least = (this->_ageLeast == G_MAXINT64) ? 0 : this->_ageLeast / (gint64) GST_MSECOND;
            const gint64 most  = (this->_ageMost  == G_MININT64) ? 0 : this->_ageMost  / (gint64) GST_MSECOND;

            if (this->_kind == Kind::VIDEO) {
                LOG(("MXL tap {} (video): {} frames written in the last {} s, {} to {} ms old when they reached the tap; since the flow started {} dropped and {} moved by a slot",
                    this->_flowId, this->_pushed - this->_statsPushed, MXL_TAP_STATS_SECONDS, least, most, this->_grid.getDropped(), this->_grid.getMoved()));

                if (! this->_dataFlowId.empty()) {
                    std::lock_guard cueLock(this->_cueGuard);

                    LOG(("MXL data flow {}: {} grains written ({} with cues); {} cues taken, {} refused, {} left out of a grain for space, {} dropped as stale, {} waiting",
                        this->_dataFlowId, this->_grains, this->_grainsWithCues, this->_cuesAccepted, this->_cuesRefused, this->_cues.getSkipped(), this->_cues.getStale(), this->_cues.getPending()));
                }

            } else {
                LOG(("MXL tap {} (audio): {} buffers written in the last {} s, {} to {} ms old when they reached the tap",
                    this->_flowId, this->_pushed - this->_statsPushed, MXL_TAP_STATS_SECONDS, least, most));
            }
        }

        this->_ageLeast = G_MAXINT64;
        this->_ageMost  = G_MININT64;

        this->_statsPushed = this->_pushed;
        this->_statsAt     = now;
    }

    if (this->_pipeline && now - this->_lastSample > std::chrono::seconds(MXL_TAP_IDLE_SECONDS)) {
        LOG(("MXL tap {}: no data for {} s; the flow is closed until the stream delivers again", this->_flowId, MXL_TAP_IDLE_SECONDS));
        this->_stop();
    }
}

std::string transcoder::MxlTap::_describe(GstCaps *caps, gsize bufferSize) const {
    // The domain is a path and can be long.
    char buffer[4096];

    if (this->_kind == Kind::VIDEO) {
        // The writer waits for each frame's time on the channel's clock, and frames reach the tap ahead of
        // it by as much as the input holds them back: nothing for a live source, but 0.7 s for a playlist
        // item read from a file. appsrc keeps that many waiting. It holds `max-buffers` buffers and also
        // stops at `max-bytes` (200 KB unless set); one raw frame is larger than that, so the default
        // holds a single frame and every other frame is dropped.
        const guint64 maxBytes = std::max<guint64>((guint64) bufferSize * 3, MXL_TAP_VIDEO_MAX_BYTES);

        // A progressive picture needs no deinterlacer. An interlaced one is reduced to one field per frame,
        // so the frame rate is unchanged: an MXL video flow is progressive.
        bool interlaced = false;

        if (caps) {
            if (const GstStructure *structure = gst_caps_get_structure(caps, 0)) {
                if (const gchar *mode = gst_structure_get_string(structure, "interlace-mode")) {
                    interlaced = std::string(mode) != "progressive";
                }
            }
        }

        std::snprintf(buffer, sizeof(buffer),
            "appsrc name=src is-live=true format=time max-buffers=%d max-bytes=%" G_GUINT64_FORMAT " leaky-type=downstream"
            "%s"
            " ! videoconvert"
            " ! video/x-raw,format=v210"
            " ! mxlsink name=mxl flow-id=%s domain=%s",
            MXL_TAP_VIDEO_QUEUE, maxBytes,
            interlaced ? " ! deinterlace mode=auto method=linear fields=top" : "",
            this->_flowId.c_str(), this->_parameters.getDomain().c_str());

        // The SCTE-35 data flow is a second chain of the same pipeline, not a pipeline of its own: both mxlsinks then share one
        // clock offset, so a cue lands on the grain of its picture (trial rule 1, doc/mxl/step5-plan-2026-11-11.md 4.6).
        if (! this->_dataFlowId.empty()) {
            int num = 0, den = 1;

            if (caps) {
                if (const GstStructure *structure = gst_caps_get_structure(caps, 0)) {
                    gst_structure_get_fraction(structure, "framerate", &num, &den);
                }
            }

            char chain[1024];

            std::snprintf(chain, sizeof(chain),
                " appsrc name=dsrc is-live=true format=time max-buffers=50 max-bytes=0 leaky-type=downstream"
                " caps=meta/x-st-2038,alignment=frame,framerate=%d/%d"
                " ! queue ! mxlsink name=mxldata flow-id=%s domain=%s",
                num > 0 ? num : 25, den > 0 ? den : 1, this->_dataFlowId.c_str(), this->_parameters.getDomain().c_str());

            std::string both(buffer);

            both += chain;

            return both;
        }

    } else {
        const int channels = this->_parameters.getAudioChannels();

        std::snprintf(buffer, sizeof(buffer),
            "appsrc name=src is-live=true format=time max-buffers=50 max-bytes=0 leaky-type=downstream"
            " ! audioconvert ! audioresample"
            // mxlsink places every audio buffer at the sample index of its own timestamp, so
            // timestamps must be contiguous. Decoded frames carry timestamps rounded to the
            // 90 kHz clock; audiorate puts them on an exact sample grid.
            " ! audiorate"
            " ! audio/x-raw,format=F32LE,rate=48000,channels=%d,layout=interleaved,channel-mask=(bitmask)0x%x"
            " ! mxlsink name=mxl flow-id=%s domain=%s",
            channels, (1u << channels) - 1u,
            this->_flowId.c_str(), this->_parameters.getDomain().c_str());
    }

    return buffer;
}

int transcoder::MxlTap::_start(GstSample *sample) {
    GstClock *clock = gst_element_get_clock(this->_feed);

    if (! clock) {
        // The channel is not running yet. Try again with the next buffer.
        return 0;
    }

    GError     *error    = nullptr;
    GstBuffer  *first    = gst_sample_get_buffer(sample);
    GstElement *pipeline = gst_parse_launch(this->_describe(gst_sample_get_caps(sample), first ? gst_buffer_get_size(first) : 0).c_str(), &error);

    if (! pipeline) {
        WARN(("MXL tap {}: unable to build the side pipeline: {}", this->_flowId, error ? error->message : "?"));
        g_clear_error(&error);
        gst_object_unref(clock);

        return -1;
    }

    g_clear_error(&error);

    // Same clock and base time as the channel: a buffer's running time then names the same moment
    // in both pipelines, which is what mxlsink turns into an MXL timestamp.
    gst_pipeline_use_clock(GST_PIPELINE(pipeline), clock);
    gst_element_set_start_time(pipeline, GST_CLOCK_TIME_NONE);
    gst_element_set_base_time(pipeline, gst_element_get_base_time(this->_feed));
    gst_object_unref(clock);

    // Nothing reads this bus. Errors are logged and noted so the next buffer replaces the
    // pipeline; they are never passed on to the channel.
    {
        GstBus *bus = gst_element_get_bus(pipeline);

        gst_bus_set_sync_handler(bus, +[](GstBus *, GstMessage *message, gpointer data) -> GstBusSyncReply {
            if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_ERROR) {
                auto   *self  = static_cast<MxlTap *>(data);
                GError *error = nullptr;
                gchar  *debug = nullptr;

                gst_message_parse_error(message, &error, &debug);
                WARN(("MXL tap {}: side pipeline error from {}: {} ({})", self->_flowId,
                    GST_MESSAGE_SRC_NAME(message), error ? error->message : "?", debug ? debug : "no detail"));
                g_clear_error(&error);
                g_free(debug);

                self->_errored = true;
            }

            return GST_BUS_DROP;
        }, this, nullptr);

        gst_object_unref(bus);
    }

    this->_source = gst_bin_get_by_name(GST_BIN(pipeline), "src");

    if (! this->_dataFlowId.empty()) {
        this->_dataSource = gst_bin_get_by_name(GST_BIN(pipeline), "dsrc");
    }

    if (GstCaps *caps = gst_sample_get_caps(sample)) {
        gst_app_src_set_caps(GST_APP_SRC(this->_source), caps);
    }

    this->_pipeline = pipeline;

    if (gst_element_set_state(pipeline, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        WARN(("MXL tap {}: the side pipeline would not start", this->_flowId));
        this->_stop();

        return -1;
    }

    LOG(("MXL tap {} ({}) started, domain {}", this->_flowId, this->_kind == Kind::VIDEO ? "video" : "audio", this->_parameters.getDomain()));

    return 1;
}

void transcoder::MxlTap::_stop() {
    if (! this->_pipeline) {
        return;
    }

    GstElement *pipeline   = this->_pipeline;
    GstElement *source     = this->_source;
    GstElement *dataSource = this->_dataSource;

    this->_pipeline   = nullptr;
    this->_source     = nullptr;
    this->_dataSource = nullptr;
    this->_shape.clear();
    this->_grid.reset();

    // Stopping waits for the side pipeline's streaming thread, which is also what delivers its
    // errors to the handler above, so the handler is removed first.
    {
        GstBus *bus = gst_element_get_bus(pipeline);

        gst_bus_set_sync_handler(bus, nullptr, nullptr, nullptr);
        gst_object_unref(bus);
    }

    gst_element_set_state(pipeline, GST_STATE_NULL);

    if (source) {
        gst_object_unref(source);
    }

    if (dataSource) {
        gst_object_unref(dataSource);
    }

    gst_object_unref(pipeline);

    LOG(("MXL tap {} stopped after {} buffers ({} dropped, {} moved by a slot)", this->_flowId, this->_pushed, this->_grid.getDropped(), this->_grid.getMoved()));
}

GstFlowReturn transcoder::MxlTap::onFeed(GstElement *sink, gpointer data) {
    auto *self   = static_cast<MxlTap *>(data);
    auto *sample = gst_app_sink_pull_sample(GST_APP_SINK(sink));

    if (! sample) {
        return GST_FLOW_OK;
    }

    {
        std::lock_guard lock(self->_guard);

        const auto now = std::chrono::steady_clock::now();

        self->_lastSample = now;

        if (self->_errored.exchange(false)) {
            self->_stop();
            self->_restarts++;
            self->_retryAt = now + std::chrono::seconds(MXL_TAP_RETRY_SECONDS);
        }

        GstCaps   *caps   = gst_sample_get_caps(sample);
        GstBuffer *buffer = gst_sample_get_buffer(sample);

        if (now >= self->_retryAt && caps && buffer && GST_BUFFER_PTS_IS_VALID(buffer)) {
            // A new size or frame rate makes a new video flow; everything else the side pipeline
            // converts. Replace the pipeline rather than renegotiate mxlsink in place.
            std::string shape;

            if (self->_kind == Kind::VIDEO) {
                if (const GstStructure *structure = gst_caps_get_structure(caps, 0)) {
                    int width = 0, height = 0, num = 0, den = 1;

                    gst_structure_get_int(structure, "width", &width);
                    gst_structure_get_int(structure, "height", &height);
                    gst_structure_get_fraction(structure, "framerate", &num, &den);

                    shape = std::to_string(width) + "x" + std::to_string(height) + "@" + std::to_string(num) + "/" + std::to_string(den);

                    if (shape != self->_shape) {
                        self->_grid.setRate(num, den);
                        self->_rateNum = num;
                        self->_rateDen = den;

                        if (! self->_dataFlowId.empty() && num > 0 && den > 0) {
                            std::lock_guard cueLock(self->_cueGuard);

                            self->_cues.setRate(num, den);
                            self->_framePeriod = gst_util_uint64_scale(GST_SECOND, den, num);
                        }
                    }
                }

                if (self->_pipeline && shape != self->_shape) {
                    LOG(("MXL tap {}: the picture changed from {} to {}", self->_flowId, self->_shape, shape));
                    self->_stop();
                }
            }

            if (! self->_pipeline) {
                const int started = self->_start(sample);

                if (started == 1) {
                    self->_shape = shape;

                } else if (started < 0) {
                    self->_retryAt = now + std::chrono::seconds(MXL_TAP_RETRY_SECONDS);
                }
            }

            if (self->_pipeline && self->_source) {
                GstClockTime running = gst_segment_to_running_time(gst_sample_get_segment(sample), GST_FORMAT_TIME, GST_BUFFER_PTS(buffer));

                if (GST_CLOCK_TIME_IS_VALID(running)) {
                    if (const GstClockTime channelNow = gst_element_get_current_running_time(self->_feed); GST_CLOCK_TIME_IS_VALID(channelNow)) {
                        const gint64 age = GST_CLOCK_DIFF(running, channelNow);

                        self->_ageLeast = std::min(self->_ageLeast, age);
                        self->_ageMost  = std::max(self->_ageMost,  age);
                    }

                    // Where the pictures fall on the flow's grain grid is worked out when a grid starts, from the first picture's time
                    // against MXL's own clock; the sound of the same programme moves with it.
                    if (self->_firstBufferAt == std::chrono::steady_clock::time_point()) {
                        self->_firstBufferAt = now;
                    }

                    auto alignGrid = [&]() {
                        if (! (self->_alignment && self->_kind == Kind::VIDEO && ! self->_grid.isStarted() && self->_rateNum > 0)) {
                            return;
                        }

                        if (GstClock *clock = gst_element_get_clock(self->_feed)) {
                            const uint64_t tai      = mxlNow();
                            const uint64_t clockNow = gst_clock_get_time(clock);
                            const uint64_t base     = gst_element_get_base_time(self->_feed);

                            gst_object_unref(clock);

                            if (tai > clockNow) {
                                // D, as mxlsink has it: MXL's time minus the clock's. A frame's MXL time is its running time + base time + D.
                                const int64_t delta = MxlFrameGrid::alignmentDelay(running + base + (tai - clockNow), self->_rateNum, self->_rateDen, MXL_TAP_GRID_MARGIN_NS);

                                std::lock_guard alignLock(self->_alignment->guard);

                                self->_alignment->delta = delta;
                                self->_alignment->known = true;

                                // Put a margin past its boundary, a picture may be stamped to the nanosecond, with no error that grows
                                self->_grid.setExact(true);

                                LOG(("MXL tap {} (video): the programme is moved by {} ms to put the pictures on the grain grid of the flow", self->_flowId, delta / 1e6));
                            }
                        }
                    };

                    // The move now in force. Zero without an alignment; the sound waits a moment for it (the pictures work it out).
                    auto currentMove = [&](bool &wait) {
                        wait = false;

                        if (! self->_alignment) {
                            return (int64_t) 0;
                        }

                        std::lock_guard alignLock(self->_alignment->guard);

                        if (self->_alignment->known) {
                            return self->_alignment->delta;
                        }

                        wait = self->_kind == Kind::AUDIO && std::chrono::steady_clock::now() - self->_firstBufferAt < std::chrono::seconds(MXL_TAP_ALIGN_WAIT_SECONDS);

                        return (int64_t) 0;
                    };

                    alignGrid();

                    bool    waitForGrid = false;
                    int64_t move        = currentMove(waitForGrid);

                    if (waitForGrid) {
                        // so that the sound does not start on a time it will have to leave
                        gst_sample_unref(sample);

                        return GST_FLOW_OK;
                    }

                    uint64_t stamped = running;
                    auto     placed  = (self->_kind == Kind::VIDEO) ? self->_grid.place(running, &stamped) : MxlFrameGrid::Result::WRITE;

                    if (placed == MxlFrameGrid::Result::RESTART) {
                        // The channel's times went back by over a second (a source that was replaced, a
                        // timeline that was reset). The flow cannot be written backwards: start it afresh.
                        LOG(("MXL tap {}: the picture's times stepped back; the flow is restarted", self->_flowId));
                        self->_stop();
                        self->_restarts++;

                        if (self->_start(sample) == 1) {
                            self->_shape = shape;
                            alignGrid();
                            move         = currentMove(waitForGrid);
                            placed       = self->_grid.place(running, &stamped);

                        } else {
                            self->_retryAt = now + std::chrono::seconds(MXL_TAP_RETRY_SECONDS);
                            placed         = MxlFrameGrid::Result::DROP;
                        }
                    }

                    if (placed == MxlFrameGrid::Result::WRITE && self->_pipeline && self->_source) {
                        // A copy of the buffer header, not of the picture: the memory is shared. Only
                        // the time is changed, to the channel's running time on the frame grid.
                        GstBuffer *out = gst_buffer_make_writable(gst_buffer_ref(buffer));

                        // `stamped` stays the picture's own place (the cues count their frames from it); what is written moves.
                        const uint64_t written = (move < 0 && (uint64_t) -move > stamped) ? 0 : (uint64_t) ((int64_t) stamped + move);

                        GST_BUFFER_PTS(out) = written;
                        GST_BUFFER_DTS(out) = GST_CLOCK_TIME_NONE;

                        if (gst_app_src_push_buffer(GST_APP_SRC(self->_source), out) == GST_FLOW_OK) {
                            self->_pushed++;

                            // The grain of this picture: every picture gets one, empty when no cue is on (trial rule 3), written
                            // by the same pipeline with the same time (rule 1), so it takes the picture's slot.
                            if (self->_dataSource) {
                                std::vector<uint8_t> anc;
                                bool                 any = false;

                                {
                                    std::lock_guard cueLock(self->_cueGuard);

                                    const auto cues = self->_cues.forFrame(stamped);

                                    any = ! cues.empty();
                                    anc = mxl_carrier::pack(cues);
                                }

                                GstBuffer *grain = gst_buffer_new_allocate(nullptr, anc.size(), nullptr);

                                if (! anc.empty()) {
                                    gst_buffer_fill(grain, 0, anc.data(), anc.size());
                                }

                                GST_BUFFER_PTS(grain)      = written;
                                GST_BUFFER_DTS(grain)      = GST_CLOCK_TIME_NONE;
                                GST_BUFFER_DURATION(grain) = self->_framePeriod;

                                if (gst_app_src_push_buffer(GST_APP_SRC(self->_dataSource), grain) == GST_FLOW_OK) {
                                    self->_grains++;
                                    self->_grainsWithCues += any ? 1 : 0;
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    gst_sample_unref(sample);

    return GST_FLOW_OK;
}
