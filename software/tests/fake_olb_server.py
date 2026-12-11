#!/usr/bin/env python3
"""
fake_olb_server.py - protocol-level stand-in for olb-server, no RTL

Speaks the olb-server TCP protocol (olb_proto.h) with a behavioural model
of the capture core, for hosts where olb-server-sim (Linux, Verilator) does
not run - the Windows build of the libsigrok driver in CI.

Model, as seen through olb-server (BASE/END/CURRENT are buffer offsets):
  - 16 channels, base clock 100 MHz
  - probe = (t >> 2), t = base clock cycle, like olb-server-sim's 'counter'
    pattern; test mode: probe = sample number, like the core's generator
  - a write of CFG with ENABLED fills the whole window BASE..END at once
    with RLE words of the selected width (16: {count, value16}, 24:
    {count8, value24}, 32: raw), then reports a full one-shot buffer
    (CURRENT = END + 4, BUSY = 0). Triggers are ignored.

  fake_olb_server.py [--port 7300] [--buf-size 0x100000] [--once]

SPDX-License-Identifier: Apache-2.0
"""
import argparse
import socket
import struct
import sys

MAGIC, VERSION = 0x5A424C4F, 1
HELLO, READ32, WRITE32, READ_MEM = 1, 2, 3, 4
ST_OK, ST_BAD_CMD, ST_BAD_ARG = 0, 1, 2
CFG, STS, BASE, END, CURRENT, SAMPLES = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14
LAST = 0x20
MAX_READ = 1 << 20
NUM_CH = 16
SAMPLE_HZ = 100000000


class Core:
    def __init__(self, size):
        self.size = size
        self.mem = bytearray(size)
        self.regs = {o: 0 for o in range(0, LAST + 4, 4)}
        self.regs[END] = size - 4

    def read(self, off):
        if off == STS:
            return (NUM_CH << 24) | (self.regs[STS] & 0x7)
        return self.regs[off]

    def write(self, off, val):
        if off in (BASE, END) and ((val & 3) or val > self.size - 4):
            return ST_BAD_ARG
        old = self.regs[CFG]
        self.regs[off] = val
        if off == CFG and (val & 1) and not (old & 1):
            self.capture(val)
        return ST_OK

    def capture(self, cfg):
        div = (cfg >> 2) & 0xF
        wsel = (cfg >> 6) & 3
        test = bool(cfg & (1 << 8))
        width, cmax = {0: (16, 0xFFFF), 1: (24, 0xFF)}.get(wsel, (32, 1))
        vmask = (1 << width) - 1 if width < 32 else 0xFFFFFFFF
        base, end = self.regs[BASE], self.regs[END]
        nwords = (end - base) // 4 + 1

        def probe(n):
            v = n if test else (n * (div + 1)) >> 2
            return v & vmask & ((1 << NUM_CH) - 1 if width < 32 else vmask)

        words, n = [], 0
        while len(words) < nwords:
            v, run = probe(n), 1
            while run < cmax and probe(n + run) == v:
                run += 1
            n += run
            words.append(v if width == 32 else (run << width) | v)
        self.mem[base:base + 4 * nwords] = struct.pack("<%dI" % nwords, *words)
        self.regs[CURRENT] = end + 4
        self.regs[SAMPLES] = n & 0xFFFFFFFF
        self.regs[STS] = 0


def rx(c, n):
    out = bytearray()
    while len(out) < n:
        chunk = c.recv(n - len(out))
        if not chunk:
            return None
        out += chunk
    return bytes(out)


def serve(c, core):
    while True:
        req = rx(c, 12)
        if req is None:
            return
        cmd, a, b = struct.unpack("<III", req)
        if cmd == HELLO:
            c.sendall(struct.pack("<6I", ST_OK, MAGIC, VERSION, core.size, SAMPLE_HZ, 0))
        elif cmd == READ32:
            ok = (a & 3) == 0 and a <= LAST
            c.sendall(struct.pack("<II", ST_OK if ok else ST_BAD_ARG, core.read(a) if ok else 0))
        elif cmd == WRITE32:
            ok = (a & 3) == 0 and a <= LAST
            c.sendall(struct.pack("<I", core.write(a, b) if ok else ST_BAD_ARG))
        elif cmd == READ_MEM:
            if (a & 3) or (b & 3) or b > MAX_READ or a > core.size or b > core.size - a:
                c.sendall(struct.pack("<II", ST_BAD_ARG, 0))
            else:
                c.sendall(struct.pack("<II", ST_OK, b) + bytes(core.mem[a:a + b]))
        else:
            c.sendall(struct.pack("<I", ST_BAD_CMD))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7300)
    ap.add_argument("--buf-size", type=lambda s: int(s, 0), default=0x100000)
    ap.add_argument("--once", action="store_true")
    args = ap.parse_args()

    core = Core(args.buf_size)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(1)
    print("fake olb-server listening on %s:%d" % (args.host, args.port), flush=True)
    while True:
        c, peer = srv.accept()
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        try:
            serve(c, core)
        except (ConnectionError, OSError):
            pass
        finally:
            c.close()
            core.regs[CFG] = 0
        if args.once:
            break


if __name__ == "__main__":
    sys.exit(main())
