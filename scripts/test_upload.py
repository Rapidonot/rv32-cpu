#!/usr/bin/env python3
"""Check scripts/upload.py without a board: a pseudo-terminal stands in for
the serial port and this script for the bootloader at the far end. It
receives the frame the way sw/boot/boot.S does, checks it, answers, and
then "runs" the program by printing a line and the end-of-program byte.
A second run answers "C" and upload.py must report the damage and fail.

(That the frames are what the real bootloader accepts is tested elsewhere:
scripts/run_board.py sends frames made by the same function to the
simulated board.)
"""
import os
import pty
import struct
import subprocess
import sys
import threading
import tty
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def loader(master, payload, verdict, log):
    def get(n):
        data = b""
        while len(data) < n:
            data += os.read(master, n - len(data))
        return data
    os.write(master, b"boot\n")
    ok = get(4) == b"RV32"
    (length,) = struct.unpack("<I", get(4))
    data = get(length)
    (total,) = struct.unpack("<I", get(4))
    log.append(ok and data == payload and total == sum(payload) & 0xffffffff)
    os.write(master, verdict + b"\n")
    if verdict == b"K":
        os.write(master, b"hello from the far end\n[exit 0]\n\x04")


def run(verdict):
    master, slave = pty.openpty()
    tty.setraw(slave)       # a new pseudo-terminal echoes; a serial port does not
    payload = bytes(range(256)) * 9 + b"tail"
    binf = ROOT / "build/board/upload_test.bin"
    binf.parent.mkdir(parents=True, exist_ok=True)
    binf.write_bytes(payload)
    log = []
    t = threading.Thread(target=loader, args=(master, payload, verdict, log), daemon=True)
    t.start()
    r = subprocess.run([sys.executable, str(ROOT / "scripts/upload.py"), os.ttyname(slave), "--bin", str(binf)],
                       capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
    t.join(timeout=10)
    return r, log


def main():
    r, log = run(b"K")
    good = (r.returncode == 0 and log == [True] and "hello from the far end\n[exit 0]\n" in r.stdout
            and "\x04" not in r.stdout)
    r2, log2 = run(b"C")
    bad = r2.returncode != 0 and log2 == [True] and "damaged" in r2.stderr
    if good and bad:
        print("upload.py against a stand-in bootloader on a pseudo-terminal: a program is sent, "
              "answered and its output shown; a damaged transfer is reported")
        return
    print("upload.py test: FAILED")
    for name, x in (("accepted transfer", r), ("damaged transfer", r2)):
        print(f"  {name}: exit {x.returncode}\n    stdout {x.stdout!r}\n    stderr {x.stderr!r}")
    sys.exit(1)


if __name__ == "__main__":
    main()
