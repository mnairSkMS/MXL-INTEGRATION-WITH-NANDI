#!/usr/bin/env python3
"""What openlive-chain.sh reads out of a captured piece of the programme (run in the Nandi test image).

chain_check.py picture <file>          size, rate, mean colour, and camera A's moving box frame by frame
chain_check.py sound <file>            level of camera A's tone (left) and camera B's (right), and breaks
chain_check.py lipsync <file>          white flash against beep, picture minus sound
chain_check.py flowsync <log>          the same read straight from a pair of MXL flows (gst-launch -m output)
chain_check.py flow <file|->           the box in pictures read straight from an MXL flow (raw 320x180 RGB)
Prints one line; exit status 1 when it is not what the cameras send.
"""
import array
import json
import math
import re
import subprocess
import sys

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
    sys.exit(0 if abs(median) <= 80 else 1)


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


def box_position(frame):
    row = frame[(H - 22) * W * 3:(H - 21) * W * 3]  # the middle of the box (y = height - 120 + 32 at 720)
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


{"picture": picture, "sound": sound, "lipsync": lipsync, "flowsync": flowsync, "flow": flow}[sys.argv[1]](sys.argv[2])
