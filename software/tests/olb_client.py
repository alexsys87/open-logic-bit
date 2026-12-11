#!/usr/bin/env python3
"""
olb_client.py - reference client for olb-server + protocol self test

Usage:
    olb_client.py [--host H] [--port P] selftest
    olb_client.py [--host H] [--port P] info

'selftest' expects olb-server-sim with the 'counter' pattern: probe value
is (sample >> 2). It runs captures through the network protocol in the
same way the libsigrok driver does, and checks every decoded sample.

SPDX-License-Identifier: Apache-2.0
"""
import argparse
import socket
import struct
import sys
import time

CMD_HELLO, CMD_READ32, CMD_WRITE32, CMD_READ_MEM = 1, 2, 3, 4
MAGIC = 0x5A424C4F

CFG, STS, BASE, END, CURRENT, SAMPLES, TEN, TSN, TLV = (
    0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18, 0x1C, 0x20)
CFG_EN, CFG_CONT, CFG_TEST = 1, 1 << 31, 1 << 8
STS_TRIG, STS_WRAPPED, STS_LOSS, STS_BUFERR, STS_BUSY = 1, 2, 4, 8, 16


class Olb:
    def __init__(self, host, port):
        self.s = socket.create_connection((host, port), timeout=30)
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def _rx(self, n):
        out = bytearray()
        while len(out) < n:
            chunk = self.s.recv(n - len(out))
            if not chunk:
                raise IOError("server closed the connection")
            out += chunk
        return bytes(out)

    def _req(self, cmd, a=0, b=0):
        self.s.sendall(struct.pack("<III", cmd, a, b))
        (status,) = struct.unpack("<I", self._rx(4))
        return status

    def hello(self):
        st = self._req(CMD_HELLO)
        magic, ver, size, hz, flags = struct.unpack("<IIIII", self._rx(20))
        assert st == 0 and magic == MAGIC, "bad HELLO"
        return ver, size, hz

    def rd(self, off):
        st = self._req(CMD_READ32, off)
        (v,) = struct.unpack("<I", self._rx(4))
        if st:
            raise IOError("READ32 0x%02x status %d" % (off, st))
        return v

    def wr(self, off, val):
        st = self._req(CMD_WRITE32, off, val & 0xFFFFFFFF)
        if st:
            raise IOError("WRITE32 0x%02x status %d" % (off, st))

    def try_wr(self, off, val):
        return self._req(CMD_WRITE32, off, val & 0xFFFFFFFF)

    def mem(self, off, length):
        data = bytearray()
        while length:
            n = min(length, 1 << 20)
            st = self._req(CMD_READ_MEM, off, n)
            (got,) = struct.unpack("<I", self._rx(4))
            if st:
                raise IOError("READ_MEM status %d" % st)
            data += self._rx(got)
            off += got
            length -= got
        return bytes(data)

    def try_mem(self, off, length):
        st = self._req(CMD_READ_MEM, off, length)
        (got,) = struct.unpack("<I", self._rx(4))
        self._rx(got)
        return st

    def wait_idle(self, timeout=5.0):
        t0 = time.time()
        while self.rd(STS) & STS_BUSY:
            if time.time() - t0 > timeout:
                raise IOError("STS.BUSY stuck")

    def capture(self, width_sel, div, nsamples, cfg_extra=0, trig=(0, 0, 0),
                window=None):
        """One-shot capture, returns (words, sts, samples_reg)."""
        _, size, _ = self.hello()
        self.wr(CFG, 0)
        self.wait_idle()
        lo, hi = window if window else (0, size - 4)
        self.wr(BASE, lo)
        self.wr(END, hi)
        cfg = (div << 2) | (width_sel << 6) | cfg_extra
        self.wr(CFG, cfg)
        self.wr(TEN, trig[0])
        self.wr(TSN, trig[1])
        self.wr(TLV, trig[2])
        self.wr(CFG, cfg | CFG_EN)
        t0 = time.time()
        while self.rd(SAMPLES) < nsamples and self.rd(CURRENT) != hi + 4:
            if time.time() - t0 > 60:
                raise IOError("capture timeout")
        self.wr(CFG, 0)
        self.wait_idle()
        cur = self.rd(CURRENT)
        sts = self.rd(STS)
        smp = self.rd(SAMPLES)
        raw = self.mem(lo, cur - lo)
        return list(struct.unpack("<%dI" % (len(raw) // 4), raw)), sts, smp


def decode(words, width):
    out = []
    for w in words:
        if width == 16:
            out += [w & 0xFFFF] * (w >> 16)
        elif width == 24:
            out += [w & 0xFFFFFF] * (w >> 24)
        else:
            out.append(w)
    return out


def check_counter(samples, width, step):
    """Counter pattern: value(t) = t >> 2, sampled every 'step' clocks."""
    mask = (1 << width) - 1
    bad = 0
    # Reconstruct t of the first sample from the first value change
    i0 = next((i for i in range(1, len(samples)) if samples[i] != samples[i - 1]), None)
    if i0 is None:
        return "no value change in %d samples" % len(samples)
    # At index i0 the counter just stepped: t(i0) in a window of 'step'
    for cand in range(step):
        t0 = (samples[i0] << 2) + cand - i0 * step
        ok = all(((t0 + i * step) >> 2) & mask == s for i, s in enumerate(samples))
        if ok:
            return None
    for i in range(1, len(samples)):
        d = (samples[i] - samples[i - 1]) & mask
        if d > (step + 3) // 4 + 1:
            bad += 1
    return "samples do not follow the counter (%d jumps)" % bad


def selftest(c):
    errors = 0

    def fail(msg):
        nonlocal errors
        errors += 1
        print("  FAIL:", msg)

    ver, size, hz = c.hello()
    sts = c.rd(STS)
    nch = (sts >> 24) & 0x3F
    print("server: protocol %d, buffer %d KiB, %d Hz, %d channels" %
          (ver, size // 1024, hz, nch))

    # 1. address protection
    print("[1] buffer window protection")
    if c.try_wr(BASE, size) == 0:
        fail("BASE beyond the buffer accepted")
    if c.try_wr(END, 2) == 0:
        fail("unaligned END accepted")
    if c.try_mem(size - 4, 8) == 0:
        fail("READ_MEM past the end accepted")
    if c.try_wr(0x24, 0) == 0:
        fail("write to an unknown register accepted")

    # 2. 16-bit RLE captures at several dividers
    for div in (0, 1, 3, 15):
        words, sts, smp = c.capture(0, div, 20000)
        smpl = decode(words, 16)
        err = check_counter(smpl, 16, div + 1)
        print("[2] 16-bit div=%-2d: %6d words, %7d samples, STS=0x%08x %s" %
              (div, len(words), len(smpl), sts, err or "OK"))
        if err:
            fail(err)
        if sts & (STS_LOSS | STS_BUFERR):
            fail("STS 0x%08x" % sts)
        if smp != len(smpl):
            fail("SAMPLES register %d != decoded %d" % (smp, len(smpl)))

    # 3. 32-bit (no RLE) into a small one-shot window: stops at END
    words, sts, smp = c.capture(2, 0, 10 ** 9, window=(4096, 4096 + 1023 * 4))
    err = check_counter(words, 32, 1)
    print("[3] 32-bit window: %d words (expect 1024) %s" % (len(words), err or "OK"))
    if len(words) != 1024:
        fail("one-shot window holds %d words" % len(words))
    if err:
        fail(err)

    # 4. rising edge trigger on ch10 (toggles every 4096 samples)
    words, sts, smp = c.capture(0, 0, 20000, trig=(1 << 10, 1 << 10, 0))
    smpl = decode(words, 16)
    first_run = words[0] >> 16
    after = smpl[first_run]
    print("[4] edge trigger ch10: first run %d samples, value after it 0x%04x" %
          (first_run, after))
    if not (after >> 10) & 1 or (smpl[first_run - 1] >> 10) & 1:
        fail("trigger point is not a rising edge of ch10")
    if not sts & STS_TRIG:
        fail("STS.TRIG not set")

    print("selftest: %s" % ("PASSED" if errors == 0 else "FAILED (%d)" % errors))
    return errors


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7300)
    ap.add_argument("cmd", choices=["selftest", "info"])
    a = ap.parse_args()

    c = Olb(a.host, a.port)
    if a.cmd == "info":
        ver, size, hz = c.hello()
        print("protocol %d, buffer %d bytes, base clock %d Hz, STS 0x%08x" %
              (ver, size, hz, c.rd(STS)))
        return 0
    return 1 if selftest(c) else 0


if __name__ == "__main__":
    sys.exit(main())
