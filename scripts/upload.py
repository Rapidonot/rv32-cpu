#!/usr/bin/env python3
"""Load a program into the Tang Nano 9K over its USB serial port and show
what the program prints. The other end is the bootloader in the board's
boot ROM (sw/boot/boot.S, which describes the frame).

Usage: scripts/upload.py PORT NAME [--march rv32imac] [--no-terminal]
       scripts/upload.py PORT --bin FILE [--no-terminal]

PORT is the serial device of the board's USB bridge, for example
/dev/ttyUSB1 on Linux or /dev/cu.usbserial-XXXX1 on macOS (docs/FPGA.md).
NAME is a program under sw/ (hello, echo, dhrystone, ...), which is built
for the board's 32 KiB of RAM first; --bin sends a raw binary linked for
0x80000000 instead.

The bootloader must be running: press the reset button first if a program
is. After "K" from the bootloader, everything the program sends is printed
and lines typed here are sent to it, until the program ends (the byte 0x04
that exit() sends), or Ctrl-C.

Needs nothing but Python's standard library (termios: Linux and macOS).
"""
import argparse
import os
import select
import sys
import termios
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

RAM_BYTES = 8192 * 4        # RAM_WORDS in fpga/tangnano9k/tn9k_top.v
ANSWERS = {
    b"K": None,
    b"S": "the bootloader refused the length (the program is larger than the board's RAM?)",
    b"C": "the bootloader received the program damaged (the sum did not match); try again",
    b"T": "the bootloader stopped receiving in the middle of the program (timeout); try again",
}


def open_port(path, baud=termios.B115200):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    a = termios.tcgetattr(fd)
    a[0] = 0                                                    # input: raw
    a[1] = 0                                                    # output: raw
    a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL         # 8N1, no modem lines
    a[3] = 0                                                    # no echo, no line editing
    a[4] = a[5] = baud
    a[6][termios.VMIN], a[6][termios.VTIME] = 0, 0
    termios.tcsetattr(fd, termios.TCSANOW, a)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def write_all(fd, data):
    while data:
        select.select([], [fd], [])
        data = data[os.write(fd, data[:256]):]


def read_line(fd, timeout):
    """Bytes up to and including a newline, or what arrived before the timeout."""
    line, end = b"", time.time() + timeout
    while not line.endswith(b"\n") and time.time() < end:
        if select.select([fd], [], [], max(0, end - time.time()))[0]:
            line += os.read(fd, 1)
    return line


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port")
    ap.add_argument("name", nargs="?")
    ap.add_argument("--bin")
    ap.add_argument("--march", default="rv32imac")
    ap.add_argument("--no-terminal", action="store_true", help="stop after the program is loaded")
    a = ap.parse_args()
    if bool(a.name) == bool(a.bin):
        ap.error("give a program name or --bin FILE")

    from run_board import frame     # the same frames the simulated board is tested with
    if a.bin:
        data = Path(a.bin).read_bytes()
    else:
        import run_isa_tests as isa
        import run_soc
        hexf, size = run_soc.build(isa.find_prefix(), a.name, a.march, RAM_BYTES)
        data = hexf.with_suffix(".bin").read_bytes()
    if not 0 < len(data) <= RAM_BYTES:
        sys.exit(f"error: the program is {len(data)} bytes; the board's RAM holds {RAM_BYTES}")

    fd = open_port(a.port)
    print(f"sending {len(data)} bytes to {a.port} (about {len(data) / 11520 + 0.1:.1f} s) ...", flush=True)
    write_all(fd, frame(data))
    # The bootloader answers after the last byte; allow for the bytes still
    # in the cable.
    answer = read_line(fd, 5 + len(data) / 5000)
    while answer in (b"boot\n", b"\n"):                         # a greeting that was still on its way
        answer = read_line(fd, 5)
    if answer.strip() not in ANSWERS:
        sys.exit(f"error: no answer from the bootloader (received {answer!r}). Is this the right "
                 "port, and is the bootloader running? Press the reset button and try again.")
    if ANSWERS[answer.strip()]:
        sys.exit("error: " + ANSWERS[answer.strip()])
    print("loaded; the program is running", flush=True)
    if a.no_terminal:
        return

    try:
        while True:
            ready = select.select([fd, sys.stdin], [], [])[0]
            if fd in ready:
                got = os.read(fd, 256)
                text, _, rest = got.partition(b"\x04")
                sys.stdout.write(text.decode("latin-1"))
                sys.stdout.flush()
                if rest or got.endswith(b"\x04"):
                    return
            if sys.stdin in ready:
                typed = sys.stdin.readline()
                if typed:
                    write_all(fd, typed.encode("latin-1"))
                else:                                           # end of input: only listen
                    while True:
                        if select.select([fd], [], [])[0]:
                            got = os.read(fd, 256)
                            text, _, rest = got.partition(b"\x04")
                            sys.stdout.write(text.decode("latin-1"))
                            sys.stdout.flush()
                            if rest or got.endswith(b"\x04"):
                                return
    except KeyboardInterrupt:
        print()


if __name__ == "__main__":
    main()
