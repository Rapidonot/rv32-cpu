#!/usr/bin/env python3
"""The operating system's filesystem, from the outside: make a disk image,
check one, look into one. The format is os/include/fs.h.

Usage:
  scripts/osfs.py mkfs IMAGE [--blocks N] [--inodes N] [PATH=HOSTFILE | PATH/ ...]
        a new filesystem with the given files and (PATH/) directories;
        /dev/console is always made
  scripts/osfs.py fsck IMAGE [--repair]
        check every invariant; exit 1 if any is broken. An interrupted
        change in the log is finished first and files without a name
        (open when the power went) are freed, as the kernel would: these
        are repairs, reported, and with --repair written back
  scripts/osfs.py ls IMAGE            every path with type and size
  scripts/osfs.py cat IMAGE PATH      a file's contents to standard output
"""
import struct
import sys
from pathlib import Path

BSIZE = 1024
MAGIC = 0x53465652
NDIRECT, NIND = 12, BSIZE // 4
LOG_MAX = 40
IPB = BSIZE // 64
DIRSIZ = 28
T_DIR, T_FILE, T_DEV = 1, 2, 3
M32 = 0xffffffff


def log_sum(n, blocks, data_blocks):
    s = (0x52564653 ^ n) & M32
    for b in blocks:
        s = (((s << 5) | (s >> 27)) + b) & M32
    for d in data_blocks:
        for (w,) in struct.iter_unpack("<I", d):
            s = (((s << 5) | (s >> 27)) + w) & M32
    return s


class Image:
    def __init__(self, data):
        self.d = bytearray(data)
        (self.magic, self.nblocks, self.ninodes, self.log_start, self.log_blocks, self.inode_start,
         self.bitmap_start, self.data_start) = struct.unpack_from("<8I", self.d, 0)

    def block(self, n):
        return bytes(self.d[n * BSIZE:(n + 1) * BSIZE])

    def put(self, n, data):
        self.d[n * BSIZE:(n + 1) * BSIZE] = data

    def inode(self, inum):
        off = self.inode_start * BSIZE + inum * 64
        f = struct.unpack_from("<HHI14I", self.d, off)
        return {"type": f[0], "nlink": f[1], "size": f[2], "addrs": list(f[3:])}

    def put_inode(self, inum, ino):
        struct.pack_into("<HHI14I", self.d, self.inode_start * BSIZE + inum * 64,
                         ino["type"], ino["nlink"], ino["size"], *ino["addrs"])

    def bit(self, bn):
        return (self.d[self.bitmap_start * BSIZE + bn // 8] >> (bn % 8)) & 1

    def set_bit(self, bn, v):
        i = self.bitmap_start * BSIZE + bn // 8
        self.d[i] = (self.d[i] & ~(1 << (bn % 8))) | (v << (bn % 8))

    def file_blocks(self, ino, problems=None, who=""):
        """(data blocks in order with 0 for holes, blocks of block numbers)."""
        def bad(bn):
            ok = bn == 0 or self.data_start <= bn < self.nblocks
            if not ok and problems is not None:
                problems.append(f"{who}: block number {bn} is outside the data area")
            return not ok
        data, meta = [], []
        for bn in ino["addrs"][:NDIRECT]:
            data.append(0 if bad(bn) else bn)

        def table(bn, levels):
            if bn == 0 or bad(bn):
                return [0] * (NIND ** levels) if bn == 0 else []
            meta.append(bn)
            out = []
            for (e,) in struct.iter_unpack("<I", self.block(bn)):
                if levels == 1:
                    out.append(0 if bad(e) else e)
                else:
                    out += table(e, levels - 1)
            return out
        if ino["addrs"][NDIRECT]:
            data += table(ino["addrs"][NDIRECT], 1)
        else:
            data += [0] * NIND
        if ino["addrs"][NDIRECT + 1]:
            data += table(ino["addrs"][NDIRECT + 1], 2)
        return data, meta

    def read(self, ino):
        data, _ = self.file_blocks(ino)
        out = bytearray()
        for i in range((ino["size"] + BSIZE - 1) // BSIZE):
            bn = data[i] if i < len(data) else 0
            out += self.block(bn) if bn else bytes(BSIZE)
        return bytes(out[:ino["size"]])

    def entries(self, ino):
        raw = self.read(ino)
        out = []
        for off in range(0, len(raw) - 31, 32):
            inum, name = struct.unpack_from("<I28s", raw, off)
            if inum:
                out.append((name.rstrip(b"\0").decode("latin-1"), inum))
        return out

    def walk(self):
        """Yields (path, inum, inode) from the root, each directory once."""
        todo, seen = [("/", 1)], set()
        while todo:
            path, inum = todo.pop()
            ino = self.inode(inum)
            yield path, inum, ino
            if ino["type"] == T_DIR and inum not in seen:
                seen.add(inum)
                for name, child in sorted(self.entries(ino), reverse=True):
                    if name not in (".", "..") and 0 < child < self.ninodes:
                        todo.append((path.rstrip("/") + "/" + name, child))

    def lookup(self, path):
        for p, inum, ino in self.walk():
            if p == path:
                return ino
        return None


def mkfs(files, nblocks=2048, ninodes=256):
    """files: {path: bytes, or None for a directory}. Returns the image."""
    log_blocks = LOG_MAX + 1
    inode_start = 1 + log_blocks
    bitmap_start = inode_start + (ninodes + IPB - 1) // IPB
    data_start = bitmap_start + (nblocks + BSIZE * 8 - 1) // (BSIZE * 8)
    img = Image(struct.pack("<8I", MAGIC, nblocks, ninodes, 1, log_blocks, inode_start, bitmap_start,
                            data_start) + bytes(nblocks * BSIZE - 32))
    state = {"block": data_start, "inode": 1}

    def balloc():
        bn = state["block"]
        if bn >= nblocks:
            sys.exit("error: the files do not fit; use --blocks")
        state["block"] += 1
        img.set_bit(bn, 1)
        return bn

    def store(ino, data):
        ino["size"] = len(data)
        blocks = [data[i:i + BSIZE] for i in range(0, len(data), BSIZE)]
        nums = []
        for b in blocks:
            bn = balloc()
            img.put(bn, b + bytes(BSIZE - len(b)))
            nums.append(bn)
        ino["addrs"][:min(NDIRECT, len(nums))] = nums[:NDIRECT]
        rest = nums[NDIRECT:]
        if rest:
            t = balloc()
            img.put(t, struct.pack(f"<{NIND}I", *(rest[:NIND] + [0] * (NIND - len(rest[:NIND])))))
            ino["addrs"][NDIRECT] = t
            rest = rest[NIND:]
        if rest:
            if len(rest) > NIND * NIND:
                sys.exit("error: file too large")
            top, tops = balloc(), []
            for i in range(0, len(rest), NIND):
                t = balloc()
                part = rest[i:i + NIND]
                img.put(t, struct.pack(f"<{NIND}I", *(part + [0] * (NIND - len(part)))))
                tops.append(t)
            img.put(top, struct.pack(f"<{NIND}I", *(tops + [0] * (NIND - len(tops)))))
            ino["addrs"][NDIRECT + 1] = top

    def new_inode(typ):
        inum = state["inode"]
        if inum >= ninodes:
            sys.exit("error: too many files; use --inodes")
        state["inode"] += 1
        return inum, {"type": typ, "nlink": 1, "size": 0, "addrs": [0] * 14}

    # The tree: directory path -> {name: inum}; inodes filled in as we go.
    tree = {"/": {}}
    inodes = {}
    root, ino = new_inode(T_DIR)
    inodes[root] = ino
    dirnum = {"/": root}
    items = dict(files)
    items.setdefault("/dev", None)
    items["/dev/console"] = "console"
    for path in sorted(items):
        parts = [p for p in path.split("/") if p]
        for depth in range(1, len(parts) + 1):
            sub = "/" + "/".join(parts[:depth])
            parent = "/" + "/".join(parts[:depth - 1])
            name = parts[depth - 1]
            if len(name.encode()) > DIRSIZ:
                sys.exit(f"error: name too long: {name}")
            if name in tree[parent]:
                continue
            is_dir = depth < len(parts) or items[path] is None
            inum, ino = new_inode(T_DIR if is_dir else T_DEV if items[path] == "console" else T_FILE)
            inodes[inum] = ino
            tree[parent][name] = inum
            if is_dir:
                tree[sub] = {}
                dirnum[sub] = inum
                inodes[dirnum[parent]]["nlink"] += 1
            elif ino["type"] == T_DEV:
                ino["addrs"][0] = 1
            else:
                store(ino, items[path])
    for path, names in tree.items():
        me = dirnum[path]
        parent = dirnum["/" + "/".join([p for p in path.split("/") if p][:-1])]
        ents = [(".", me), ("..", parent)] + sorted(names.items())
        store(inodes[me], b"".join(struct.pack("<I28s", i, n.encode()) for n, i in ents))
    for inum, ino in inodes.items():
        img.put_inode(inum, ino)
    for bn in range(data_start):
        img.set_bit(bn, 1)
    return bytes(img.d)


def fsck(data):
    """Returns (problems, repairs, repaired image)."""
    problems, repairs = [], []
    if len(data) < 16 * BSIZE or len(data) % BSIZE:
        return ["the image is not a whole number of blocks, or too small"], [], data
    img = Image(data)
    if (img.magic != MAGIC or img.nblocks * BSIZE > len(data) or img.log_start != 1 or img.log_blocks < 2 or
            img.inode_start != 1 + img.log_blocks or not img.inode_start < img.bitmap_start < img.data_start < img.nblocks or
            img.ninodes > (img.bitmap_start - img.inode_start) * IPB):
        return ["the superblock is not valid"], [], data

    # The log: finish a complete transaction, forget an incomplete one.
    head = img.block(img.log_start)
    n, total = struct.unpack_from("<2I", head, 0)
    if n:
        blocks = list(struct.unpack_from(f"<{LOG_MAX}I", head, 8))[:min(n, LOG_MAX)]
        if n <= LOG_MAX and n < img.log_blocks and all(b < img.nblocks for b in blocks) and \
                log_sum(n, blocks, [img.block(img.log_start + 1 + i) for i in range(n)]) == total:
            for i, b in enumerate(blocks):
                img.put(b, img.block(img.log_start + 1 + i))
            repairs.append(f"finished an interrupted change of {n} blocks from the log")
        else:
            repairs.append("forgot an incomplete entry in the log")
        img.put(img.log_start, bytes(BSIZE))

    # Everything reachable from the root.
    used = {}                   # block -> who
    refs = {}                   # inum -> number of names
    subdirs = {}                # directory inum -> number of subdirectories
    reached = {}

    def claim(bn, who):
        if bn in used:
            problems.append(f"block {bn} is used by {used[bn]} and by {who}")
        used[bn] = who

    def take_blocks(ino, who):
        dblocks, meta = img.file_blocks(ino, problems, who)
        for bn in meta + [b for b in dblocks if b]:
            claim(bn, who)
        nblocks = (ino["size"] + BSIZE - 1) // BSIZE
        if any(b for b in dblocks[nblocks:]):
            problems.append(f"{who}: has blocks beyond its size")

    for path, inum, ino in img.walk():
        refs[inum] = refs.get(inum, 0) + 1
        if inum in reached:
            if ino["type"] == T_DIR:
                problems.append(f"{path}: a second name for directory {reached[inum]}")
            continue
        reached[inum] = path
        if ino["type"] not in (T_DIR, T_FILE, T_DEV):
            problems.append(f"{path}: names inode {inum}, which is free or of unknown type {ino['type']}")
            continue
        if ino["type"] == T_DEV:
            continue
        take_blocks(ino, path)
        if ino["type"] == T_DIR:
            if ino["size"] % 32:
                problems.append(f"{path}: directory size {ino['size']} is not a multiple of 32")
            ents = img.entries(ino)
            raw = img.read(ino)
            first = [struct.unpack_from("<I28s", raw, o) for o in (0, 32)] if len(raw) >= 64 else []
            if len(first) < 2 or first[0][1].rstrip(b"\0") != b"." or first[0][0] != inum or \
                    first[1][1].rstrip(b"\0") != b"..":
                problems.append(f"{path}: does not start with . and ..")
            names = [n for n, _ in ents]
            if len(names) != len(set(names)):
                problems.append(f"{path}: a name occurs twice")
            subdirs[inum] = 0
            for name, child in ents:
                if not 0 < child < img.ninodes:
                    problems.append(f"{path}/{name}: inode number {child} out of range")
                elif name not in (".", "..") and img.inode(child)["type"] == T_DIR:
                    subdirs[inum] += 1
                    dd = img.read(img.inode(child))
                    if len(dd) >= 64 and struct.unpack_from("<I", dd, 32)[0] != inum:
                        problems.append(f"{path}/{name}: its .. is not its parent")

    for inum in range(1, img.ninodes):
        ino = img.inode(inum)
        if ino["type"] == 0:
            continue
        if inum not in reached:
            if ino["nlink"] == 0:
                # A file that was open and had no name when the power went.
                freed = Image(bytes(img.d))
                dblocks, meta = img.file_blocks(ino, problems, f"inode {inum}") if ino["type"] != T_DEV else ([], [])
                for bn in meta + [b for b in dblocks if b]:
                    if bn in used:
                        problems.append(f"block {bn} is used by {used[bn]} and by nameless inode {inum}")
                    else:
                        img.set_bit(bn, 0)
                img.put_inode(inum, {"type": 0, "nlink": 0, "size": 0, "addrs": [0] * 14})
                repairs.append(f"freed inode {inum}, which had no name")
            else:
                problems.append(f"inode {inum} is in use (type {ino['type']}, {ino['nlink']} links) but has no name")
            continue
        want = 1 + subdirs.get(inum, 0) if ino["type"] == T_DIR else refs[inum]
        if ino["nlink"] != want:
            problems.append(f"{reached[inum]}: link count {ino['nlink']}, should be {want}")

    for bn in range(img.nblocks):
        should = 1 if bn < img.data_start or bn in used else 0
        if img.bit(bn) != should:
            problems.append(f"block {bn} is {'in use' if should else 'free'} but the bitmap says the opposite"
                            + (f" ({used[bn]})" if bn in used else ""))
            if len(problems) > 40:
                problems.append("...")
                break
    return problems, repairs, bytes(img.d)


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("mkfs", "fsck", "ls", "cat"):
        sys.exit(__doc__)
    cmd, image, rest = sys.argv[1], Path(sys.argv[2]), sys.argv[3:]
    if cmd == "mkfs":
        opts = {"--blocks": 2048, "--inodes": 256}
        files = {}
        while rest:
            a = rest.pop(0)
            if a in opts:
                opts[a] = int(rest.pop(0))
            elif a.endswith("/"):
                files[a.rstrip("/")] = None
            else:
                path, _, host = a.partition("=")
                files[path] = Path(host).read_bytes()
        image.write_bytes(mkfs(files, opts["--blocks"], opts["--inodes"]))
        return
    data = image.read_bytes()
    if cmd == "fsck":
        problems, repairs, fixed = fsck(data)
        for r in repairs:
            print("repaired: " + r)
        for p in problems:
            print("BROKEN: " + p)
        if "--repair" in rest and not problems:
            image.write_bytes(fixed)
        print(f"{image}: {'NOT consistent' if problems else 'consistent'}"
              + (f" after {len(repairs)} repairs" if repairs and not problems else ""))
        sys.exit(1 if problems else 0)
    img = Image(data)
    if cmd == "ls":
        for path, inum, ino in img.walk():
            print(f"{'?dfc'[ino['type']] if ino['type'] < 4 else '?'} {ino['size']:8} {path}")
    else:
        ino = img.lookup(rest[0])
        if not ino or ino["type"] != T_FILE:
            sys.exit(f"error: no file {rest[0]}")
        sys.stdout.buffer.write(img.read(ino))


if __name__ == "__main__":
    main()
