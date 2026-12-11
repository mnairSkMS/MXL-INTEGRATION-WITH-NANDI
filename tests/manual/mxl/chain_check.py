#!/usr/bin/env python3
"""What openlive-chain.sh reads out of a captured piece of the programme (run in the Nandi test image).

chain_check.py picture <file>          size, rate, mean colour, and camera A's moving box frame by frame
chain_check.py sound <file>            level of camera A's tone (left) and camera B's (right), and breaks
chain_check.py lipsync <file>          white flash against beep, picture minus sound
chain_check.py flowsync <log>          the same read straight from a pair of MXL flows (gst-launch -m output)
chain_check.py flow <file|->           the box in pictures read straight from an MXL flow (raw 320x180 RGB)
chain_check.py switch <file> [cuts fades]  cuts and fades between camera A (red) and camera B (blue) in the programme's pictures
chain_check.py followlag <file>        how long after each switch of picture the sound switches (audio-follows-video on)
chain_check.py watch <url|file> <seconds> [start-up]  the programme's pictures for as long as asked: black, frozen, repeated (sources `watch`)
chain_check.py tones <file> [follow]   camera A's tone (left) and camera B's (right), level per second, from a capture; with `follow`, the sound must be the camera on air in every second away from a switch
Prints one line; exit status 1 when it is not what the cameras send.
"""
import array
import json
import math
import os
import re
import select
import subprocess
import sys
import time

W, H = 320, 180  # pictures are scaled to this before they are read
BOX_STEPS, BOX_STEP_PX, BOX_PX = 76, 16, 64  # the box on camera A: 1280 wide, moves 16 px a picture, 76 positions
LIMIT = ["-t", "60"]  # no capture is longer; a runaway file must not be decoded into memory whole


def probe(path, stream):
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", stream, "-show_entries",
                          "stream=codec_name,width,height,r_frame_rate,start_time,channels", "-of", "json", path],
                         capture_output=True, text=True).stdout
    streams = json.loads(out or "{}").get("streams", [])
    if not streams:
        sys.exit(f"no {stream} stream")
    return streams[0]


def frames(path):
    p = subprocess.run(["ffmpeg", "-v", "error", *LIMIT, "-i", path, "-an", "-fps_mode", "passthrough", "-vf", f"scale={W}:{H}",
                        "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True)
    n = W * H * 3
    errors = len(p.stderr.decode(errors="replace").splitlines())
    return [p.stdout[i:i + n] for i in range(0, len(p.stdout) - n + 1, n)], errors


def samples(path):
    p = subprocess.run(["ffmpeg", "-v", "error", *LIMIT, "-i", path, "-vn", "-ac", "2", "-ar", "48000", "-f", "f32le", "-"],
                       capture_output=True)
    a = array.array("f", p.stdout[:len(p.stdout) // 8 * 8])
    return a[0::2], a[1::2]


def max_gap_ms(path, stream):
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", stream, "-show_entries", "packet=pts_time",
                          "-of", "csv=p=0", path], capture_output=True, text=True).stdout
    t = sorted(float(x.strip(",")) for x in out.split() if x.strip(",") not in ("", "N/A"))
    return max((b - a for a, b in zip(t, t[1:])), default=0) * 1000


def flowsync(path):
    """The log of `gst-launch-1.0 -m` reading a video and an audio flow in one pipeline, with videoanalyse and a 1 ms
    level meter: both flows' times are on one clock there, so flash against beep is what the flows themselves say."""
    flashes, beeps, lit, loud = [], [], True, True
    for line in open(path, errors="replace"):
        m = re.search(r"GstVideoAnalyse.*?running-time=\(guint64\)(\d+).*?luma-average=\(double\)([0-9.e+-]+)", line)
        if m:
            now = float(m[2]) > 0.45
            if now and not lit:
                flashes.append(int(m[1]) / 1e9)
            lit = now
            continue
        m = re.search(r"level, endtime=.*?running-time=\(guint64\)(\d+).*?rms=\(GValueArray\)< ?([-0-9.e+inf]+)", line)
        if m:
            now = float(m[2]) > -30
            if now and not loud:
                beeps.append(int(m[1]) / 1e9)
            loud = now
    report(flashes, beeps)


def report(flashes, beeps):
    d = sorted((f - min(beeps, key=lambda b: abs(b - f))) * 1000 for f in flashes) if beeps else []
    d = [x for x in d if abs(x) < 2000]
    if len(d) < 3:
        sys.exit(f"only {len(d)} flash and beep pairs ({len(flashes)} flashes, {len(beeps)} beeps)")
    median = d[len(d) // 2]
    print(f"picture minus sound: median {median:+.0f} ms, {d[0]:+.0f}..{d[-1]:+.0f} ms over {len(d)} pairs")
    # The whole chain's limit (agreed 2026-12-10, EBU R37): sound at most 40 ms early and 60 ms late.
    sys.exit(0 if -40 <= median <= 60 else 1)


def box_steps(positions):
    """How camera A's box moved from picture to picture: repeated, skipped, not found, and where."""
    steps = [(i + 1, (b - a) % BOX_STEPS) for i, (a, b) in enumerate(zip(positions, positions[1:]))
             if a is not None and b is not None]
    repeated = sum(1 for _, s in steps if s == 0)
    skipped = sum(s - 1 for _, s in steps if s > 1)
    lost = sum(1 for p in positions if p is None)
    at = [i for i, s in steps if s != 1]
    text = f"box: {repeated} repeated, {skipped} skipped, {lost} not found" + (f" (first at pictures {at[:30]})" if at else "")
    return not (repeated or skipped or lost), text


def flow(path):
    n = W * H * 3
    positions = []
    with (sys.stdin.buffer if path == "-" else open(path, "rb")) as f:
        while len(picture_bytes := f.read(n)) == n:
            positions.append(box_position(picture_bytes))
    if not positions:
        sys.exit("no pictures read")
    clean, text = box_steps(positions)
    print(f"{len(positions)} pictures, {text}")
    sys.exit(0 if clean else 1)


def mean_rgb(frame):
    return [sum(frame[c::3]) // (len(frame) // 3) for c in range(3)]


def box_position(frame, line=H - 22):
    row = frame[line * W * 3:(line + 1) * W * 3]  # the middle of the box (camera A: y = height - 120 + 32 at 720)
    xs = [x for x in range(W) if row[3 * x] > 150 and row[3 * x + 1] > 150 and row[3 * x + 2] > 150]
    if not xs:
        return None
    left = (sum(xs) / len(xs) + 0.5) * (1280 / W) - BOX_PX / 2
    return round(left / BOX_STEP_PX) % BOX_STEPS


def picture(path):
    v = probe(path, "v:0")
    pics, errors = frames(path)
    if not pics:
        sys.exit("no pictures decoded")
    rgb = mean_rgb(pics[-1])
    clean, text = box_steps([box_position(f) for f in pics])
    gap = max_gap_ms(path, "v:0")
    red = rgb[0] > 150 and rgb[2] < 80
    print(f"{v['codec_name']} {v['width']}x{v['height']} {v['r_frame_rate']}, {len(pics)} pictures, mean RGB {rgb}, "
          f"{text}; largest gap {gap:.0f} ms, {errors} decode errors")
    sys.exit(0 if red and clean and not errors and gap < 60 else 1)


def sound(path):
    a = probe(path, "a:0")
    left, right = samples(path)
    # the first and last 100 ms of a capture are where the encoder starts and the file is cut
    left, right = left[4800:-4800], right[4800:-4800]
    seconds = len(left) / 48000
    parts, bad = [f"{a['codec_name']} {a['channels']} ch, {seconds:.1f} s"], seconds < 3
    for name, x, hz, want in (("left", left, 440, -12.04), ("right", right, 1000, -6.02)):
        rms = [10 * math.log10(max(sum(s * s for s in x[i:i + 480]) / 480, 1e-18)) + 3.01 for i in range(0, len(x) - 479, 480)]
        k = 2 * math.cos(2 * math.pi * hz / 48000)
        breaks, last = 0, -4800
        for n in range(2, len(x)):
            if abs(x[n] - k * x[n - 1] + x[n - 2]) > 0.01:
                breaks += n - last > 480  # count a fault once, not every sample of it
                last = n
        parts.append(f"{name}: {hz} Hz at {min(rms):.2f}..{max(rms):.2f} dB, {breaks} breaks")
        bad = bad or breaks or abs(min(rms) - want) > 1 or abs(max(rms) - want) > 1
    gap = max_gap_ms(path, "a:0")
    print("; ".join(parts) + f"; largest gap {gap:.0f} ms")
    sys.exit(1 if bad else 0)


def label(frame):
    """A picture of the programme as which camera it shows: A (red), B (blue), M (a mix of them), K (black)."""
    r, _, b = mean_rgb(frame)
    if r + b < 60:
        return "K"
    p = b / (r + b)
    return "A" if p < 0.01 else "B" if p > 0.99 else "M"


def switch(path, want_cuts=0, want_fades=0):
    """The programme's pictures (raw 320x180 RGB, as `flow` reads them, or a captured file) while the controller sends CUT and AUTO.
    A cut shows at most one mixed picture; a fade of one second runs along an eased curve and shows 14 to 30 mixed pictures (a coded output loses the ends) (the first and last few are too close to either camera to tell apart); no picture is black; and while camera A
    is on air its box moves one step a picture, so a repeated or skipped picture is seen."""
    n = W * H * 3
    labels, positions = [], []
    if path.endswith(".rgb"):
        with open(path, "rb") as f:
            pics = []
            while len(pic := f.read(n)) == n:
                pics.append(pic)
    else:
        pics, _ = frames(path)
    for pic in pics:
        labels.append(label(pic))
        positions.append(box_position(pic))
    if not labels:
        sys.exit("no pictures read")
    runs = []  # (label, first picture, length)
    for i, l in enumerate(labels):
        if runs and runs[-1][0] == l:
            runs[-1][2] += 1
        else:
            runs.append([l, i, 1])
    steady = [r for r in runs if r[0] in "AB"]
    cuts, fades, bad = [], [], []
    for a, b in zip(steady, steady[1:]):
        if a[0] == b[0]:
            continue
        between = b[1] - (a[1] + a[2])
        mixed = sum(r[2] for r in runs if r[0] == "M" and a[1] + a[2] <= r[1] < b[1])
        (cuts if between <= 1 else fades).append(between)
        if between > 1 and not 14 <= mixed <= 30:
            bad.append(f"fade of {mixed} mixed pictures at picture {a[1] + a[2]}")
        if between <= 1 and mixed > 1:
            bad.append(f"cut with {mixed} mixed pictures at picture {a[1] + a[2]}")
    black = labels.count("K")
    repeated = skipped = 0
    for r in runs:
        if r[0] == "A" and r[2] > 1:
            _, text = box_steps(positions[r[1]:r[1] + r[2]])
            m = re.search(r"(\d+) repeated, (\d+) skipped", text)
            repeated, skipped = repeated + int(m[1]), skipped + int(m[2])
    shown = " ".join(f"{r[0]}{r[2]}" for r in runs)
    print(f"{len(labels)} pictures; {len(cuts)} cuts, {len(fades)} fades (mixed pictures each: {fades}); {black} black; "
          f"camera A's box {repeated} repeated, {skipped} skipped" + (f"; {'; '.join(bad)}" if bad else "") + f"; runs: {shown}")
    want_cuts, want_fades = int(want_cuts), int(want_fades)
    counted = (len(cuts) == want_cuts and len(fades) == want_fades) if want_cuts or want_fades else bool(cuts and fades)
    sys.exit(0 if counted and not bad and not black and not repeated and not skipped else 1)


FREEZE = 12  # pictures the same in a row (half a second): frozen, below that repeated
FADE = range(14, 31)  # the mixed pictures of a one-second fade, as `switch` has them
BOX_LINE = {"A": H - 22, "B": H - 47}  # where each camera of the `watch` sources has its box


def clock():
    return time.strftime("%H:%M:%S", time.gmtime()) + " UTC"


class Watch:
    """The programme's pictures one at a time, keeping only what the next one is compared with, so a day of them takes no
    more memory than a minute. Within one camera's stretch its box must move one step a picture."""

    def __init__(self):
        self.pictures = 0
        self.said = {}  # lines printed, by kind
        self.black = self.black_at_switch = self.freezes = self.longest = self.repeated = self.skipped = self.odd = 0
        self.cuts = self.fades = 0
        self.fresh()

    def fresh(self):
        """Nothing is compared across a break in the reading."""
        self.camera = self.position = self.on_air = None  # of the last picture; on_air: the last camera seen
        self.mixed = self.dark = self.same = 0
        self.darkness = []  # stretches of black waiting to see which camera comes after: (pictures, camera before, time, picture)

    def event(self, kind, text, at=None):
        self.said[kind] = self.said.get(kind, 0) + 1
        # a run that has gone wrong must not fill the disk; the counts go on, and one kind of fault does not silence another
        if self.said[kind] <= 500:
            print(f"{at or f'{clock()} picture {self.pictures}'}: {text}", flush=True)

    def started(self):
        """The programme is past its start-up: say what the start showed, and count from here."""
        print(f"note: picture: at start-up, not counted below: {self.black} black, {self.repeated} repeated, "
              f"{self.freezes} freezes, {self.odd} unexplained", flush=True)
        self.black = self.black_at_switch = self.repeated = self.skipped = self.odd = self.cuts = self.fades = 0
        self.said, self.darkness = {}, []
        self.freezes = int(self.same >= FREEZE)  # a picture still frozen counts
        self.longest = 0

    def end_repeat(self):
        if self.same >= FREEZE:
            self.longest = max(self.longest, self.same)
            self.event("freeze ended", f"frozen picture on camera {self.camera} lasted {(self.same + 1) / 25:.2f} s")
        elif self.same:
            self.repeated += self.same
            self.event("repeated", f"{self.same} repeated, camera {self.camera}")
        self.same = 0

    def end_dark(self):
        if self.dark:
            self.darkness.append((self.dark, self.on_air, f"{clock()} picture {self.pictures - self.dark}"))
        self.dark = 0

    def place_dark(self, after):
        """Says where each stretch of black was, now that the camera after it is known (None: it never came)."""
        for length, before, at in self.darkness:
            if before and after and before != after:
                self.black_at_switch += length
                self.event("black at a switch", f"black for {length} picture(s) at the switch from camera {before} to {after}", at)
            else:
                self.event("black", f"black for {length} picture(s), camera before: {before}, after: {after}", at)
        self.darkness = []

    def add(self, picture):
        self.pictures += 1
        seen = label(picture)
        if seen == "K":
            self.end_repeat()
            self.camera = None
            self.black += 1
            self.dark += 1
            if self.dark == 25:
                self.event("long black", "black for a second so far")
            return
        self.end_dark()
        if seen == "M":
            self.end_repeat()
            self.camera = None
            self.mixed += 1
            if self.mixed == FADE.stop:
                self.odd += 1
                self.event("neither camera", "neither camera for more than a fade lasts")
            return
        position = box_position(picture, BOX_LINE[seen])
        if seen == self.camera and position is not None and self.position is not None:
            step = (position - self.position) % BOX_STEPS
            if step == 0:
                self.same += 1
                if self.same == FREEZE:
                    self.freezes += 1
                    self.event("freeze", f"frozen picture on camera {seen}")
            else:
                self.end_repeat()
                if step > 1:
                    self.skipped += step - 1
                    self.event("skipped", f"{step - 1} skipped, camera {seen}")
        else:
            self.end_repeat()
        if position is None:
            self.odd += 1
            self.event("no box", f"no moving box on camera {seen}")
        if self.on_air and seen != self.on_air and self.mixed < FADE.stop:
            if self.mixed <= 1:
                self.cuts += 1
            elif self.mixed in FADE:
                self.fades += 1
            else:
                self.odd += 1
                self.event("odd switch", f"switch to camera {seen} through {self.mixed} mixed pictures")
        elif seen == self.on_air and 1 < self.mixed < FADE.stop:
            self.odd += 1
            self.event("odd mix", f"{self.mixed} mixed pictures within camera {seen}")
        self.place_dark(seen)
        self.camera = self.on_air = seen
        self.position = position
        self.mixed = 0


def watch(source, seconds, startup=None):
    """Reads `source` (the programme's HLS playlist, or a file) for `seconds`, printing each fault when it is seen, a line a
    minute, and at the end what passed. A reader that stops is started again; what it missed counts against the share
    watched, which must be 99 % for a pass. Exit status 1 on a black, frozen, repeated or unexplained picture after the
    first `startup` seconds (15 for a live source, 0 for a file), which are reported but not counted."""
    seconds, live = float(seconds), source.startswith("http")
    startup = round(25 * float(startup if startup is not None else 15 if live else 0))  # in pictures
    n = W * H * 3
    w = Watch()
    asked, first, due, restarts, lost_since = time.monotonic(), None, None, 0, None
    while True:
        reader = subprocess.Popen(["ffmpeg", "-nostdin", "-v", "error", *(["-live_start_index", "-1"] if live else []), "-i", source,
                                   "-map", "0:v:0", "-fps_mode", "passthrough", "-vf", f"scale={W}:{H}", "-pix_fmt", "rgb24",
                                   "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
        pending, why = bytearray(), None
        while why is None:
            if live and time.monotonic() - (first or asked) >= seconds:
                why = "done"
            elif not select.select([reader.stdout], [], [], 20)[0]:
                why = "no picture for 20 s"
            else:
                chunk = os.read(reader.stdout.fileno(), 1 << 20)
                if not chunk:
                    why = "the reader stopped"
                pending += chunk
                while len(pending) >= n:
                    if first is None:
                        first = time.monotonic()
                        due = first + 60
                    if lost_since is not None:
                        print(f"{clock()} pictures again after {time.monotonic() - lost_since:.0f} s", flush=True)
                        lost_since = None
                    w.add(bytes(pending[:n]))
                    del pending[:n]
                    if w.pictures == startup:
                        w.started()
            if live and due and time.monotonic() >= due:
                print(f"{clock()} so far: {w.pictures} pictures in {time.monotonic() - first:.0f} s; black {w.black}, "
                      f"freezes {w.freezes}, repeated {w.repeated}, skipped {w.skipped}", flush=True)
                due += 60
        reader.kill()
        reader.wait()
        w.end_repeat()
        w.end_dark()
        w.place_dark(None)
        if why == "done" or not live or time.monotonic() - (first or asked) >= seconds:
            break
        restarts += 1
        lost_since = lost_since or time.monotonic()
        print(f"{clock()} {why}: reading again (not watched until pictures come back)", flush=True)
        w.fresh()
        time.sleep(2)

    bad = 0

    def verdict(good, text):
        nonlocal bad
        bad += not good
        print(("ok:   " if good else "FAIL: ") + "picture: " + text)

    if live:
        share = min(100.0, 100 * w.pictures / (25 * (time.monotonic() - first))) if first else 0.0
        verdict(share >= 99, f"{share:.1f} % watched ({w.pictures} pictures, reader restarted {restarts} times)")
    else:
        verdict(w.pictures > 0, f"{w.pictures} pictures read")
    verdict(not w.black_at_switch, f"{w.black_at_switch} black at a switch between the cameras")
    verdict(w.black == w.black_at_switch, f"{w.black - w.black_at_switch} black elsewhere")
    verdict(not w.freezes, f"{w.freezes} freezes" + (f", longest {(w.longest + 1) / 25:.2f} s" if w.freezes else ""))
    verdict(not w.repeated, f"{w.repeated} repeated")
    verdict(not w.odd, f"{w.odd} unexplained (neither camera, or no moving box)")
    print(f"note: picture: {w.skipped} skipped; switches seen: {w.cuts} cuts, {w.fades} fades")
    sys.exit(1 if bad else 0)


def tones(path, follow=None):
    """Level of camera A's tone (left, 440 Hz) and camera B's (right, 1 kHz) in each second, as the capture holds them.
    With `follow`, the sound is also compared with the picture of the same capture: in a second whose pictures all show one
    camera, and whose neighbours two seconds either way do too, the sound must be that camera's alone (the other's tone more
    than 30 dB down)."""
    left, right = samples(path)
    levels = []
    for sec in range(len(left) // 48000):
        part = []
        for x in (left, right):
            seg = x[sec * 48000:(sec + 1) * 48000]
            part.append(10 * math.log10(max(sum(s * s for s in seg) / len(seg), 1e-12)) + 3.01)
        levels.append(part)
    text = "left/right dB per second: " + " ".join(f"{a:.0f}/{b:.0f}" for a, b in levels)
    if follow is None:
        print(text)
        return
    pics, _ = frames(path)
    labs = [label(f) for f in pics]
    shown = []
    for sec in range(len(levels)):
        one = set(labs[sec * 25:(sec + 1) * 25])
        shown.append(next(iter(one)) if len(one) == 1 and next(iter(one)) in "AB" else "?")
    heard = ["A" if a > -30 and b < -30 else "B" if b > -30 and a < -30 else "?" for a, b in levels]
    checked = wrong = 0
    bad = []
    for sec in range(2, len(levels) - 2):
        if all(shown[k] == shown[sec] and shown[k] in "AB" for k in range(sec - 2, sec + 3)):
            checked += 1
            if heard[sec] != shown[sec]:
                wrong += 1
                bad.append(f"second {sec}: picture {shown[sec]}, sound {heard[sec]} ({levels[sec][0]:.0f}/{levels[sec][1]:.0f} dB)")
    print(f"{text}; sound follows picture in {checked - wrong} of {checked} steady seconds" + (f" ({'; '.join(bad[:6])})" if bad else ""))
    sys.exit(0 if checked and not wrong else 1)

def followlag(path):
    """When the sound goes from one camera to the other against when the picture does, switch by switch (milliseconds,
    positive: the sound is late). Sound is read in 40 ms steps: camera A's tone is on the left, camera B's on the right."""
    left, right = samples(path)
    step = 1920
    audio = []
    for i in range(0, len(left) - step, step):
        db = [10 * math.log10(max(sum(s * s for s in x[i:i + step]) / step, 1e-12)) for x in (left, right)]
        audio.append("A" if db[0] > db[1] + 10 else "B" if db[1] > db[0] + 10 else "x")
    pics, _ = frames(path)
    labs = [label(f) for f in pics]

    def changes(seq, unit_ms, skip):
        out, last, mid_start = [], None, None
        for i, c in enumerate(seq):
            if c in "AB":
                if last is not None and c != last:
                    start = mid_start if mid_start is not None else i
                    out.append(((start + i) / 2 * unit_ms, last + c))
                last, mid_start = c, None
            elif last is not None and mid_start is None:
                mid_start = i
        return out
    # the decoded streams do not start together: an SRT capture joins mid-GOP, so the first picture can come well after the first
    # sound; put both on the file's own time axis
    first = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_entries",
                            "frame=pts_time", "-of", "csv=p=0", path], capture_output=True, text=True).stdout.split()
    v0 = float(first[0].strip(",")) * 1000 if first else 0.0
    a0 = float(probe(path, "a:0")["start_time"]) * 1000
    p = [(t + v0, k) for t, k in changes(labs, 40, "?")]
    a = [(t + a0, k) for t, k in changes(audio, 40, "x")]
    if not p or not a:
        sys.exit(f"{len(p)} picture changes, {len(a)} sound changes")
    pairs, used = [], set()
    for t, kind in p:
        near = [(abs(u - t), k, u) for k, (u, k2) in enumerate(a) if k not in used and k2 == kind]
        if near:
            _, k, u = min(near)
            used.add(k)
            pairs.append((kind, int(u - t)))
    lags = [x for _, x in pairs]
    print(f"picture changes {len(p)}, sound changes {len(a)}; sound minus picture, ms: " + ", ".join(f"{k} {x:+d}" for k, x in pairs))
    sys.exit(0 if lags and max(abs(x) for x in lags) <= 500 else 1)


def lipsync(path):
    v, a = probe(path, "v:0"), probe(path, "a:0")
    num, den = map(int, v["r_frame_rate"].split("/"))
    pics, _ = frames(path)
    flashes, lit = [], True
    for i, f in enumerate(pics):
        now = mean_rgb(f)[1] > 120
        if now and not lit:
            flashes.append(float(v["start_time"]) + i * den / num)
        lit = now
    left, _ = samples(path)
    beeps, quiet = [], 0
    for n, s in enumerate(left):
        if abs(s) > 0.05:
            if quiet > 9600:
                beeps.append(float(a["start_time"]) + n / 48000)
            quiet = 0
        else:
            quiet += 1
    report(flashes, beeps)


{"picture": picture, "sound": sound, "lipsync": lipsync, "flowsync": flowsync, "flow": flow, "switch": switch, "watch": watch, "tones": tones, "followlag": followlag}[sys.argv[1]](sys.argv[2], *sys.argv[3:])
