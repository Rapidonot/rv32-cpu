"""The host's end of a network over the console's line (ROADMAP L2).

Linux on the SoC has one line to the world, the UART, which it reaches only
through SBI as its console (hvc0). linux/rootfs-net/usr/bin/slip-answer
puts that line under SLIP in its six-bit form (slattach -p slip6; the
kernel's CONFIG_SLIP_MODE_SLIP6), in which a frame is 'p', then every 6
bits of the packet as a character from '0' to 'o', then 'p'. Six-bit SLIP
is used, not the usual eight-bit one, because the line is a console as
well: the testbench and the model end the run at the byte 0x04, OpenSBI
puts a carriage return before every newline it sends, and the typed
notation cannot give every byte; six-bit frames are printable both ways.

The host's side is no live program: the simulation's input is fixed
before it starts. So the host sends a UDP datagram that needs no answer
from Linux to be built (fill() puts its frame where the session file has
the line <SLIP>), and what Linux sends back is decoded afterwards from the
console's output (summarize()), its IPv4 and UDP checksums checked. A
reply frame's text is not comparable between runs (the IPv4 identifier
comes from the kernel's random numbers), so each frame is replaced by a
line saying what it carried; session.expected holds those lines.
"""
import re
import struct

HOST, LINUX = (10, 0, 0, 1), (10, 0, 0, 2)
HOST_PORT, LINUX_PORT = 40000, 7
REQUEST = b"hello from the host\n"
MARK = "<SLIP>"


def checksum(data):
    if len(data) % 2:
        data += b"\0"
    s = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return ~s & 0xFFFF


def udp_packet(src, dst, sport, dport, payload, ident=1):
    udp_len = 8 + len(payload)
    pseudo = bytes(src) + bytes(dst) + struct.pack("!BBH", 0, 17, udp_len)
    udp = struct.pack("!HHHH", sport, dport, udp_len, 0) + payload
    c = checksum(pseudo + udp) or 0xFFFF
    udp = udp[:6] + struct.pack("!H", c) + udp[8:]
    ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + udp_len, ident, 0x4000, 64, 17, 0, bytes(src), bytes(dst))
    ip = ip[:10] + struct.pack("!H", checksum(ip)) + ip[12:]
    return ip + udp


def esc6(packet):
    """The kernel's slip_esc6 (drivers/net/slip/slip.c)."""
    out, v, bits = ["p"], 0, 0
    for b in packet:
        v = ((v << 8) | b) & 0xFFFF
        bits += 8
        while bits >= 6:
            bits -= 6
            out.append(chr(0x30 + ((v >> bits) & 0x3F)))
    if bits:
        out.append(chr(0x30 + ((v << (6 - bits)) & 0x3F)))
    out.append("p")
    return "".join(out)


def unesc6(text):
    """The kernel's slip_unesc6 for one frame's characters (no 'p')."""
    out, x, bits = bytearray(), 0, 0
    for ch in text:
        x = (x << 6) | (ord(ch) - 0x30)
        bits += 6
        if bits >= 8:
            bits -= 8
            out.append((x >> bits) & 0xFF)
    return bytes(out)


def fill(typed):
    """The typed text (os_session.typed_text) with its line <SLIP> made
    the host's frame: typed after silence (^~: nothing prompts for it),
    without a newline (^.), '^' written as the notation's '^^'."""
    frame = esc6(udp_packet(HOST, LINUX, HOST_PORT, LINUX_PORT, REQUEST))
    return typed.replace(MARK, "^~" + frame.replace("^", "^^") + "^.")


FRAME = re.compile(r"p([0-o]{38,})p")      # 28 bytes of IPv4 and UDP headers at least


def describe(body):
    pkt = unesc6(body)
    if len(pkt) < 28 or pkt[0] != 0x45:
        return f"<SLIP frame: not IPv4 ({len(pkt)} bytes)>"
    total, proto = struct.unpack("!H", pkt[2:4])[0], pkt[9]
    src, dst = ".".join(map(str, pkt[12:16])), ".".join(map(str, pkt[16:20]))
    problems = []
    if checksum(pkt[:20]) != 0:
        problems.append("bad IPv4 checksum")
    if total > len(pkt) or len(pkt) - total > 1:
        problems.append(f"length {total}, frame {len(pkt)} bytes")
    pkt = pkt[:total]
    if proto != 17:
        return f"<SLIP frame: IPv4 {src} -> {dst}, protocol {proto}>"
    sport, dport, ulen, ucsum = struct.unpack("!HHHH", pkt[20:28])
    pseudo = pkt[12:20] + struct.pack("!BBH", 0, 17, ulen)
    if ucsum and checksum(pseudo + pkt[20:20 + ulen]) != 0:
        problems.append("bad UDP checksum")
    payload = pkt[28:20 + ulen]
    state = "checksums good" if not problems else ", ".join(problems)
    return f"<SLIP frame: UDP {src}:{sport} -> {dst}:{dport}, {state}, {len(payload)} bytes: {payload!r}>"


def summarize(text):
    """The console's text with every six-bit SLIP frame in it replaced by
    a line describing it."""
    return FRAME.sub(lambda m: describe(m.group(1)) + "\n", text)
