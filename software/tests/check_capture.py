#!/usr/bin/env python3
"""
check_capture.py - verify sigrok-cli output captured from olb-server-sim

  check_capture.py counter <file.bin> <unitsize> <step> <expected_samples>
      Binary output (-O binary) of the 'counter' sim pattern, where the
      probe value is (t >> 2) and t advances by <step> clocks per sample.
      Every sample is checked.

  check_capture.py edge <file.bin> <unitsize> <channel> <r|f> <log>
      <log> is the sigrok-cli -l 5 output of the same capture. The
      trigger position is the number of samples delivered in SR_DF_LOGIC
      packets before SR_DF_TRIGGER; the sample there must be the first
      one after a rising (r) or falling (f) edge of <channel>.

SPDX-License-Identifier: Apache-2.0
"""
import re
import struct
import sys


def load(path, unitsize):
    data = open(path, "rb").read()
    fmt = {1: "B", 2: "H", 4: "I"}[unitsize]
    return list(struct.unpack("<%d%s" % (len(data) // unitsize, fmt), data))


def counter(path, unitsize, step, expected):
    s = load(path, unitsize)
    mask = (1 << (8 * unitsize)) - 1
    if len(s) != expected:
        return "got %d samples, expected %d" % (len(s), expected)
    i0 = next((i for i in range(1, len(s)) if s[i] != s[i - 1]), None)
    if i0 is None:
        return "signal never changes"
    for c in range(step):
        t0 = (s[i0] << 2) + c - i0 * step
        if all(((t0 + i * step) >> 2) & mask == v for i, v in enumerate(s)):
            return None
    bad = next(i for i in range(1, len(s))
               if (s[i] - s[i - 1]) & mask > (step + 3) // 4 + 1)
    return "counter broken at sample %d: %#x -> %#x" % (bad, s[bad - 1], s[bad])


def trigger_index(log):
    """Samples sent before the SR_DF_TRIGGER packet, from a -l 5 log."""
    pos = 0
    pat = re.compile(r"cli: Received SR_DF_LOGIC \((\d+) bytes, unitsize = (\d+)\)")
    for line in open(log, errors="replace"):
        m = pat.search(line)
        if m:
            pos += int(m.group(1)) // int(m.group(2))
        elif "cli: Received SR_DF_TRIGGER" in line:
            return pos
    return None


def edge(path, unitsize, ch, pol, log):
    s = load(path, unitsize)
    idx = trigger_index(log)
    if idx is None:
        return "no SR_DF_TRIGGER packet"
    print("trigger at sample %d:" % idx, end="")
    if not 0 < idx < len(s):
        return "trigger index %d outside the capture (%d samples)" % (idx, len(s))
    want = (0, 1) if pol == "r" else (1, 0)
    got = ((s[idx - 1] >> ch) & 1, (s[idx] >> ch) & 1)
    if got != want:
        return "sample %d is not a %s edge of D%d (%#x -> %#x)" % (
            idx, "rising" if pol == "r" else "falling", ch, s[idx - 1], s[idx])
    return None


def level(path, unitsize, ch, log):
    s = load(path, unitsize)
    idx = trigger_index(log)
    print("    trigger at sample %s, first sample %#x:" % (idx, s[0] if s else 0), end="")
    if idx != 0:
        return "level trigger must be at sample 0"
    if not (s[0] >> ch) & 1:
        return "first sample does not satisfy D%d = 1" % ch
    return None


def main():
    mode = sys.argv[1]
    if mode == "counter":
        err = counter(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]))
    elif mode == "edge":
        err = edge(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], sys.argv[6])
    elif mode == "level":
        err = level(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5])
    else:
        err = "unknown mode " + mode
    print("  " + (err and "FAIL: " + err or "OK"))
    return 1 if err else 0


if __name__ == "__main__":
    sys.exit(main())
