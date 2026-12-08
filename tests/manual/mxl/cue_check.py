#!/usr/bin/env python3
"""Which camera's SCTE-35 cues came out of the mixed programme, and where they fell against the picture.

    cue_check.py <camera A source.ts> <camera B source.ts> <programme.ts> <programme engine.log> <cuts|effects>

The two cameras' pictures have colours of their own, so a programme picture says what the mixer was doing: one camera, black
(faded to black), both at once with one as the background (picture-in-picture), or a blend (a fade). From that comes the camera
whose cues should be going out: the one shown; the background of a picture-in-picture; the incoming one for the whole of a fade;
none when faded to black. Both cameras flash white for 2 pictures every 4 seconds and carry splice_insert events on PID 500
(A 100 to 111, B 200 to 211). A camera repeats a cue in its data flow from the moment it has it until the splice, so a cue must
come out if its camera's cues were going out at any time in that window, and must not if they were not at any time. The window's
length is the longest countdown the programme channel logged. The channel logs every cue it takes (splice_null heartbeats too,
which are left out here): an event must be taken once. A cue whose camera was due for only a few pictures at the window's edge,
or whose window touches the first 1.5 s of a fade (still looking like the outgoing camera), is reported and not judged.

A cue that came out is placed two ways: against the other cues of its camera (output time minus source time is one constant per
camera, which shows a slip of any length), and against the latest flash before it, where that camera alone was shown from that
flash to the splice. Both limits are 45 ms: one picture at 25 fps and 5 ms for the conversion of times.

Needs ffmpeg, tstables (TSDuck) and scte_events.py beside this file. Prints RESULT and FAIL lines; exits 1 on a failure.
"""
import base64
import os
import re
import statistics
import subprocess
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
SECOND = 90000
TOLERANCE_MS = 45.0
FLASH_PERIOD_MS = 4000.0
SHORT_PICTURES = 8          # fewer pictures than this at a window's edge decide nothing
FADE_LEAD_PICTURES = 38     # a fade's first 1.5 s still look like the outgoing camera
CELLS = 8                   # a picture is looked at as CELLS x CELLS colours
NEAR = 6                    # how far a cell's chroma may be from a camera's, or from black's
FIRST_ID = {"A": 100, "B": 200}


def events(ts):
    out = subprocess.run([sys.executable, "-I", os.path.join(HERE, "scte_events.py"), ts], capture_output=True, text=True).stdout
    return {int(l.split()[0]): int(l.split()[3]) for l in out.splitlines() if l.strip()}


def section_counts(ts):
    xml = subprocess.run(["tstables", "--pid", "500", "--tid", "0xFC", "--max-tables", "2000", "--xml-output", "-", ts],
                         capture_output=True, text=True).stdout
    counts = {}
    for insert in ET.fromstring(xml).iter("splice_insert") if xml.strip() else []:   # no section: tstables writes nothing
        event = int(insert.get("splice_event_id").replace(",", ""), 0)
        counts[event] = counts.get(event, 0) + 1
    return counts


def taken(log):
    """(event id, countdown in ms) of every splice_insert the programme channel logged as taken from its data flow."""
    result = []
    with open(log, errors="replace") as f:
        for countdown, text in re.findall(r"MXL data flow: SCTE-35 cue of \d+ bytes, splice (\d+) ms after the grain it came in, ([A-Za-z0-9+/=]+)", f.read()):
            section = base64.b64decode(text)
            if len(section) > 18 and section[0] == 0xFC and section[13] == 0x05:
                result.append((int.from_bytes(section[14:18], "big"), int(countdown)))
    return result


def cells(ts):
    """(PTS in 90 kHz ticks, [(Y, U, V)] of CELLS x CELLS areas) of every picture."""
    run = subprocess.run(["ffmpeg", "-nostats", "-v", "info", "-copyts", "-i", ts, "-an", "-vf",
                          "scale=%d:%d:flags=area,format=yuv444p,showinfo" % (CELLS, CELLS), "-fps_mode", "passthrough", "-f", "rawvideo", "-"],
                         capture_output=True)
    times = [int(m) for m in re.findall(rb"\] n: *\d+ pts: *(\d+)", run.stderr)]
    n, size = CELLS * CELLS, 3 * CELLS * CELLS
    result = []
    for i, pts in enumerate(times):
        raw = run.stdout[i * size:(i + 1) * size]
        if len(raw) < size:
            break
        result.append((pts, list(zip(raw[:n], raw[n:2 * n], raw[2 * n:]))))
    return result


def colour_of(frames):
    """A source's chroma."""
    return (statistics.median(c[1] for _, cs in frames for c in cs), statistics.median(c[2] for _, cs in frames for c in cs))


def programme_colours(frames):
    """The two cameras' chroma as the programme shows them, which a conversion of colours on the way makes other than the sources'.
    A is on air at the start; B is the colour other than A's and black that most one-coloured pictures have."""
    one_colour = []
    for _, cs in frames:
        u, v = statistics.median(c[1] for c in cs), statistics.median(c[2] for c in cs)
        one_colour.append((u, v) if all(abs(c[1] - u) <= NEAR and abs(c[2] - v) <= NEAR for c in cs) else None)
    first = [c for c in one_colour[:50] if c]
    a = (statistics.median(c[0] for c in first), statistics.median(c[1] for c in first))
    buckets = {}
    for c in one_colour:
        if c and max(abs(c[0] - a[0]), abs(c[1] - a[1])) > 40 and max(abs(c[0] - 128), abs(c[1] - 128)) > 20:
            buckets.setdefault((int(c[0]) // 4, int(c[1]) // 4), []).append(c)
    b = max(buckets.values(), key=len)
    return {"A": a, "B": (statistics.median(c[0] for c in b), statistics.median(c[1] for c in b))}


def shown(picture, colours):
    """What the mixer was doing in one picture: ("A" | "B" | "black" | "pip" | "fade", camera shown most)."""
    near = lambda cell, u, v: abs(cell[1] - u) <= NEAR and abs(cell[2] - v) <= NEAR
    count = {camera: sum(1 for cell in picture if near(cell, *colour)) for camera, colour in colours.items()}
    most = "A" if count["A"] >= count["B"] else "B"
    almost = CELLS * CELLS - CELLS
    if sum(1 for cell in picture if near(cell, 128, 128)) >= almost:
        return "black", None
    if count[most] >= almost:
        return most, most
    if count["A"] and count["B"] and count["A"] + count["B"] >= CELLS * CELLS * 5 // 8:
        return "pip", most
    return "fade", None


def pictures(frames, colours):
    """(PTS, what is shown, camera whose cues are due, cameras whose cues could be due, bright) of every picture."""
    states = [shown(cs, colours) for _, cs in frames]
    for i in range(1, len(states)):
        if max(c[0] for c in frames[i][1]) > 120:   # a flash washes colour out, in an inset too: still what was shown before it
            states[i] = states[i - 1]
    result = []
    for i, (pts, cs) in enumerate(frames):
        kind, camera = states[i]
        due, could = camera, {camera} - {None}
        if kind == "fade":
            after = next((s for s in states[i:] if s[0] != "fade"), (None, None))
            due, could = after[1], {after[1]} - {None}
        else:
            ahead = states[i:i + FADE_LEAD_PICTURES]
            fade = next((j for j, s in enumerate(ahead) if s[0] == "fade"), None)
            if fade is not None:
                after = next((s for s in states[i + fade:] if s[0] != "fade"), (None, None))
                could = could | ({after[1]} - {None})
                if after[1] != camera:
                    due = None
        bright = statistics.mean(c[0] for c in cs) > 120
        result.append((pts, kind, due, could, bright))
    return result


def flashes(frames):
    starts, bright_before = [], False
    for pts, kind, _, _, bright in frames:
        if bright and not bright_before:
            starts.append((pts, kind))
        bright_before = bright
    return starts


def latest_flash(starts, time):
    before = [f for f in starts if f[0] <= time]
    return before[-1] if before else None


def longest_run_without(window, camera):
    longest = run = 0
    for f in window:
        run = run + 1 if f[2] != camera else 0
        longest = max(longest, run)
    return longest


def main():
    sources = {"A": sys.argv[1], "B": sys.argv[2]}
    programme, log, scenario = sys.argv[3], sys.argv[4], sys.argv[5]
    fails = []
    source_frames = {camera: cells(source) for camera, source in sources.items()}
    source_colours = {camera: colour_of(f) for camera, f in source_frames.items()}

    out_events = events(programme)
    counts = section_counts(programme)
    programme_frames = cells(programme)
    colours = programme_colours(programme_frames)
    print("RESULT chroma (U, V) on the programme: camera A %s, camera B %s" % (colours["A"], colours["B"]))
    frames = pictures(programme_frames, colours)
    starts = flashes(frames)
    takes = taken(log)
    if not frames or not out_events or not takes:
        print("FAIL: nothing to judge: %d pictures, %d events on PID 500, %d splice_inserts in the programme channel's log" % (len(frames), len(out_events), len(takes)))
        sys.exit(1)
    length = max(countdown for _, countdown in takes) * SECOND // 1000
    print("RESULT %d pictures; %d events on PID 500; the programme channel took %d cues; a cue is in its camera's flow %.2f s before the splice"
          % (len(frames), len(out_events), len(takes), length / SECOND))

    unknown = [e for e in out_events if not any(FIRST_ID[c] <= e < FIRST_ID[c] + 12 for c in FIRST_ID)]
    if unknown:
        fails.append("events no camera sent: %s" % unknown)
    ids = [event for event, _ in takes]
    twice = sorted({event for event in ids if ids.count(event) > 1})
    if twice:
        fails.append("the programme channel took these events more than once: %s" % twice)

    categories, compared, worst_picture, worst_spread = {}, 0, 0.0, 0.0
    for camera, source in sources.items():
        src_events = events(source)
        src_starts = flashes(pictures(source_frames[camera], source_colours))
        mine = {e: t for e, t in out_events.items() if e in src_events}
        if not mine:
            fails.append("no cue of camera %s came out" % camera)
            continue
        shift = statistics.median(mine[e] - src_events[e] for e in mine)
        for event in sorted(src_events):
            present = event in out_events
            splice = out_events[event] if present else src_events[event] + shift
            if splice - length - SECOND // 2 < frames[0][0] or splice + SECOND // 2 > frames[-1][0]:
                continue                       # its window is not wholly in the capture
            window = [f for f in frames if splice - length <= f[0] <= splice]
            wide = [f for f in frames if splice - length - SECOND * 3 // 10 <= f[0] <= splice + SECOND * 4 // 10]
            on = sum(1 for f in window if f[2] == camera)
            only = {f[1] for f in window}
            mostly_fade = sum(1 for f in window if f[1] == "fade") * 2 > len(window)   # a slow fade's two ends look like one camera
            if on >= SHORT_PICTURES:
                first, last = window[0][2] == camera, window[-1][2] == camera
                if only == {"pip"} and on == len(window):
                    category = "background of a picture-in-picture"
                elif mostly_fade:
                    category = "incoming camera of a fade"
                elif on == len(window):
                    category = "on air throughout"
                elif first and last and longest_run_without(window, camera) >= 38:
                    category = "away for over 1.5 s and back"
                elif first and not last:
                    category = "cut away before the splice"
                elif last and not first:
                    category = "cut to after the cue was sent"
                else:
                    category = "on air for part of the window"
                expected = True
            elif not any(camera in f[3] for f in wide):
                if only == {"black"}:
                    category = "while faded to black"
                elif only == {"pip"}:
                    category = "inset of a picture-in-picture"
                elif mostly_fade:
                    category = "outgoing camera of a fade"
                else:
                    category = "off air throughout"
                expected = False
            else:
                category, expected = "at the edge, not judged", None
            categories[category] = categories.get(category, 0) + 1
            line = "RESULT event %d (camera %s), %s: %s" % (event, camera, category, "came out" if present else "did not come out")
            if expected is True and not present:
                fails.append("event %d did not come out (%s)" % (event, category))
            if expected is False and present:
                fails.append("event %d of an off-air camera came out" % event)
            if present:
                spread = (out_events[event] - src_events[event] - shift) / 90.0
                worst_spread = max(worst_spread, abs(spread))
                line += "; %+.1f ms against its camera's other cues" % spread
                if abs(spread) > TOLERANCE_MS:
                    fails.append("event %d is %+.1f ms from where its camera's other cues put it" % (event, spread))
                flash = latest_flash(starts, splice)
                src_flash = latest_flash(src_starts, src_events[event])
                if flash and src_flash and flash[1] == camera and all(f[1] == camera for f in frames if flash[0] <= f[0] <= splice):   # that camera alone
                    d = ((splice - flash[0]) - (src_events[event] - src_flash[0])) / 90.0
                    d = (d + FLASH_PERIOD_MS / 2) % FLASH_PERIOD_MS - FLASH_PERIOD_MS / 2
                    compared += 1
                    worst_picture = max(worst_picture, abs(d))
                    line += "; %+.1f ms against the picture" % d
                    if abs(d) > TOLERANCE_MS:
                        fails.append("event %d is %+.1f ms from its place against the picture" % (event, d))
                line += "; %d section(s)" % counts.get(event, 0)
            print(line)

    print("RESULT cases: %s" % ", ".join("%s %d" % (k, v) for k, v in sorted(categories.items())))
    print("RESULT %d cues compared with the picture, the largest distance %.1f ms; largest spread between a camera's cues %.1f ms (limit %.0f ms)"
          % (compared, worst_picture, worst_spread, TOLERANCE_MS))
    required = {"cuts": (("on air throughout", 2), ("off air throughout", 2), ("cut away before the splice", 2),
                         ("cut to after the cue was sent", 2), ("away for over 1.5 s and back", 1)),
                "effects": (("incoming camera of a fade", 1), ("outgoing camera of a fade", 1), ("while faded to black", 2),
                            ("background of a picture-in-picture", 1), ("inset of a picture-in-picture", 1))}
    for category, at_least in required[scenario]:
        if categories.get(category, 0) < at_least:
            fails.append("the run did not show '%s' at least %d time(s)" % (category, at_least))
    if compared < (4 if scenario == "cuts" else 1):
        fails.append("only %d cues could be compared with the picture" % compared)
    for f in fails:
        print("FAIL: %s" % f)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
