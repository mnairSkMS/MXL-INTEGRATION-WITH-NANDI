#!/usr/bin/env python3
"""How each writer fills the slots (grains) of its video flow, asked of libmxl itself. No picture is read.

mxl_writes.py <seconds> <domain> <name>=<flow id> ...

For every write: the slot written, and how long after the slot's own time it was written. Reported per flow:
rewritten (a second write into the newest slot, so the first picture is lost), skipped (slots with nothing in them)
and the spread of the lateness.
"""
import ctypes as c
import sys
import time


class Rational(c.Structure):
    _fields_ = [("num", c.c_int64), ("den", c.c_int64)]


class RuntimeInfo(c.Structure):
    _fields_ = [("head", c.c_uint64), ("last_write", c.c_uint64), ("last_read", c.c_uint64), ("reserved", c.c_uint8 * 40)]


class GrainInfo(c.Structure):
    _fields_ = [("version", c.c_uint32), ("size", c.c_uint32), ("index", c.c_uint64), ("flags", c.c_uint32),
                ("grain_size", c.c_uint32), ("total", c.c_uint16), ("valid", c.c_uint16), ("reserved", c.c_uint8 * 4068)]


mxl = c.CDLL("libmxl.so.1")
mxl.mxlCreateInstance.restype = c.c_void_p
mxl.mxlCreateInstance.argtypes = [c.c_char_p, c.c_char_p]
mxl.mxlCreateFlowReader.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p, c.POINTER(c.c_void_p)]
mxl.mxlFlowReaderGetRuntimeInfo.argtypes = [c.c_void_p, c.POINTER(RuntimeInfo)]
mxl.mxlFlowReaderGetGrainNonBlocking.argtypes = [c.c_void_p, c.c_uint64, c.POINTER(GrainInfo), c.POINTER(c.POINTER(c.c_uint8))]
mxl.mxlIndexToTimestamp.restype = c.c_uint64
mxl.mxlIndexToTimestamp.argtypes = [c.POINTER(Rational), c.c_uint64]


def main():
    seconds, domain, flows = float(sys.argv[1]), sys.argv[2], [a.split("=", 1) for a in sys.argv[3:]]
    instance = mxl.mxlCreateInstance(domain.encode(), b"")
    if not instance:
        sys.exit("no MXL instance")
    rate = Rational(25, 1)
    watched = []
    for name, flow in flows:
        reader = c.c_void_p()
        status = mxl.mxlCreateFlowReader(instance, flow.encode(), b"", c.byref(reader))
        if status:
            print(f"{name}: no reader (status {status})")
            continue
        watched.append({"name": name, "reader": reader, "head": 0, "written": 0, "writes": 0, "rewritten": 0,
                        "skipped": 0, "late": [], "at": []})
    start = time.monotonic()
    info, grain, payload = RuntimeInfo(), GrainInfo(), c.POINTER(c.c_uint8)()
    while time.monotonic() - start < seconds:
        for w in watched:
            if mxl.mxlFlowReaderGetRuntimeInfo(w["reader"], c.byref(info)) or info.last_write == w["written"]:
                continue
            head, written = info.head, info.last_write
            if w["head"]:
                step = head - w["head"]
                w["writes"] += 1
                w["late"].append((written - mxl.mxlIndexToTimestamp(c.byref(rate), head)) / 1e6)
                fault = None
                if step == 0:
                    w["rewritten"] += 1
                    fault = "rewrite"
                elif step > 1:
                    # a slot passed over between two looks holds something only if it was written in between
                    empty = sum(1 for i in range(w["head"] + 1, head)
                                if mxl.mxlFlowReaderGetGrainNonBlocking(w["reader"], i, c.byref(grain), c.byref(payload))
                                or grain.index != i)
                    if empty:
                        w["skipped"] += empty
                        fault = "skip"
                if fault and len(w["at"]) < 8:
                    w["at"].append(f"{fault}@{time.monotonic() - start:.1f}s")
            w["head"], w["written"] = head, written
        time.sleep(0.002)
    bad = False
    for w in watched:
        late = sorted(w["late"])
        if not late:
            print(f"{w['name']}: nothing written")
            bad = True
            continue
        q = lambda p: late[min(len(late) - 1, int(p * len(late)))]
        bad = bad or w["rewritten"] or w["skipped"]
        print(f"{w['name']}: {w['writes']} writes, {w['rewritten']} rewritten, {w['skipped']} skipped; written "
              f"{late[0]:+.1f} / {q(0.5):+.1f} / {late[-1]:+.1f} ms after the slot's time (min/median/max)"
              + (f"; first: {', '.join(w['at'])}" if w["at"] else ""))
    sys.exit(1 if bad else 0)


main()
