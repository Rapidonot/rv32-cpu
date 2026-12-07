#!/usr/bin/env python3
"""The filesystem's tests (roadmap S2): reboot, stress, power loss.

Usage: scripts/os_fs_test.py [--on ref|verilator] [--cuts N] [--quick-cuts N] [--fail-fast] [-v]

1. Reboot. The system is started with a new disk and os/user/fstest.c as
   its first process, which tests the file system calls and leaves files
   behind; the machine shuts down; the disk the simulator wrote out is
   checked (scripts/osfs.py fsck: no problems and no repairs); the system
   is started again with that disk and must find the files.
2. Stress. os/user/fsstress.c runs to its end on a new disk; the disk must
   be consistent without repairs.
3. Power loss. The same workload is cut off at N moments (the simulator
   stops and writes the disk as it is then): half of them after some
   number of instructions, which mostly falls between changes to the disk,
   and half right after some number of words written to the disk, which
   always falls inside one: in the middle of writing the log, its header,
   the blocks' own places, or clearing the header; and a third of those
   are aimed at the block of the log's header itself, the one block whose
   half-written state decides whether a change counts. Each such disk must be consistent, where finishing the log's
   interrupted change and freeing files that had no name count as
   repairs; every file on it must consist of whole valid records (a write
   happened entirely or not at all); and the system must start from it,
   find the same, and run the workload to its end, leaving a disk that is
   consistent without repairs. Then --quick-cuts more cuts at disk writes
   get the first half of that only: the disk is checked, nothing is
   started from it.
4. Crafted logs. Onto the disk the stress run left, a log entry is written
   by hand that puts known contents into two unused blocks. Complete, the
   kernel must carry it out at the next start, each block to its place;
   with the entry's second block not all there (as a disk that writes out
   of order could leave it), the checksum must make the kernel ignore it.
"""
import argparse
import random
import re
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import osfs  # noqa: E402
import run_os  # noqa: E402

REC = 64


def boot(init, on, disk, disk_out, max_cycles=400_000_000, disk_cut=0, cut_block=None):
    hexf, _ = run_os.build(init)
    if disk == "new":
        disk = run_os.build_disk(hexf)
    result, output = run_os.run(hexf, on, None, max_cycles, run_os.DEFAULT_RAM, disk, disk_out, disk_cut,
                                cut_block)
    return result, output


def records_ok(image):
    """(files, records, problems) for the stress workload's files on a disk."""
    img = osfs.Image(image)
    files = records = 0
    problems = []
    for path, inum, ino in img.walk():
        if not path.startswith("/s/") or ino["type"] != osfs.T_FILE:
            continue
        data = img.read(ino)
        counted = re.fullmatch(r"/s/f\dx?", path) is not None    # what fsstress.c itself counts
        files += counted
        if len(data) % REC:
            problems.append(f"{path}: {len(data)} bytes is not a whole number of records")
        for i in range(0, len(data) - REC + 1, REC):
            r = data[i:i + REC]
            records += counted
            if r[0:1] != b"R" or sum(r[:REC - 1]) & 0xff != r[REC - 1]:
                problems.append(f"{path}: record {i // REC} is damaged")
                break
    return files, records, problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="ref")
    ap.add_argument("--cuts", type=int, default=24)
    ap.add_argument("--quick-cuts", type=int, default=40,
                    help="further cuts at disk writes, checked on the host without a restart")
    ap.add_argument("--fail-fast", action="store_true",
                    help="stop at the first part that fails (scripts/os_mutants.py)")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    what = {"ref": "reference model", "verilator": "RTL, Verilator"}[a.on]
    out = run_os.OUTDIR / "fs_test"
    out.mkdir(parents=True, exist_ok=True)
    fail = []

    def stop_if_failed():
        if fail and a.fail_fast:
            for f in fail[:10]:
                print("  " + f)
            sys.exit(1)

    def expect(output, name):
        p = run_os.compare(output, (run_os.OS / "tests" / name).read_text())
        return [f"{name}: {x}" for x in p]

    def check_disk(path, label, repairs_allowed):
        problems, repairs, fixed = osfs.fsck(path.read_bytes())
        if problems:
            fail.append(f"{label}: the disk is not consistent: {problems[0]}")
        elif repairs and not repairs_allowed:
            fail.append(f"{label}: the disk needed repairs after a clean shutdown: {repairs[0]}")
        return repairs, fixed

    # 1. Reboot.
    d1, d2 = out / "reboot1.img", out / "reboot2.img"
    result, output = boot("fstest", a.on, "new", d1)
    if not result.startswith("RESULT EXIT"):
        fail.append(f"first start: {result}")
    fail += expect(output, "fstest.expected")
    if d1.exists():
        check_disk(d1, "after the first start", False)
        result, output = boot("fstest", a.on, d1, d2)
        if not result.startswith("RESULT EXIT"):
            fail.append(f"second start: {result}")
        fail += expect(output, "fstest2.expected")
        check_disk(d2, "after the second start", False)
    else:
        fail.append("the simulator wrote no disk")
    print(f"Filesystem, reboot ({what}): " + ("FAILED" if fail else
          "7 tests on a new disk, restart, the files are there; both disks consistent"), flush=True)

    stop_if_failed()

    # 2. Stress to the end.
    n1 = len(fail)
    ds = out / "stress.img"
    result, output = boot("fsstress", a.on, "new", ds)
    total = int(result.split("cycles=")[-1]) if result.startswith("RESULT EXIT") else 0
    writes = int(result.split("disk_writes=")[-1].split()[0]) if "disk_writes=" in result else 0
    if not total or "400 operations done" not in output or ", 0 bad" not in output.splitlines()[-2]:
        fail.append(f"stress: {result}: {output.splitlines()[-2:]}")
    else:
        check_disk(ds, "after the stress run", False)
        files, records, problems = records_ok(ds.read_bytes())
        fail += problems[:1]
    print(f"Filesystem, stress ({what}): " + ("FAILED" if len(fail) > n1 else
          f"400 operations in {total} {'instructions' if a.on == 'ref' else 'clock cycles'}, "
          f"disk consistent, {files} files with {records} whole records"), flush=True)

    stop_if_failed()

    # 3. Power loss at fixed pseudo-random moments of that run.
    n2 = len(fail)
    rnd = random.Random(2026)
    replayed = forgotten = orphans = cut_records = 0
    # How many words the run writes to the log's header (block 1): each
    # change writes the block once to commit and once to clear it.
    result, _ = boot("fsstress", a.on, "new", None, cut_block=1) if total else ("", "")
    header_writes = int(result.split("disk_writes=")[-1].split()[0]) if "disk_writes=" in result else 0
    n_time, n_header = a.cuts // 4, a.cuts // 6
    cuts = [(rnd.randrange(total // 20, total), 0, None) for _ in range(n_time)] if total else []
    cuts += [(0, rnd.randrange(1, writes), None) for _ in range(a.cuts - n_time - n_header)] if writes else []
    # Within the first four of a commit's 512 header words: the count is
    # there, the checksum and the list of blocks are not, or not all. (A
    # header is whole once its count, checksum and block numbers are
    # written; the rest of the block is zeros before and after.)
    cuts += [(0, rnd.randrange(header_writes // 512) * 512 + 1 + i % 4, 1)
             for i in range(n_header)] if header_writes >= 512 else []
    for i, (at, at_write, block) in enumerate(cuts):
        dc, dr = out / f"cut{i}.img", out / f"cut{i}_after.img"
        cut = f"instruction {at}" if at else f"disk write {at_write}" + (" to the log's header" if block else "")
        result, output = boot("fsstress", a.on, "new", dc, max_cycles=at or 400_000_000, disk_cut=at_write,
                              cut_block=block)
        if not result.startswith("RESULT TIMEOUT"):
            fail.append(f"cut at {cut}: expected the run to be cut off, got {result}")
            continue
        repairs, fixed = check_disk(dc, f"cut at {cut}", True)
        replayed += sum("finished" in r for r in repairs)
        forgotten += sum("forgot" in r for r in repairs)
        orphans += sum("no name" in r for r in repairs)
        files, records, problems = records_ok(fixed)
        cut_records += records
        fail += [f"cut at {cut}: {p}" for p in problems[:1]]
        # The system itself must cope with the disk as the power loss left it.
        result, output = boot("fsstress", a.on, dc, dr)
        lines = output.splitlines()
        found = next((l for l in lines if l.startswith("stress: found")), "")
        if not result.startswith("RESULT EXIT") or "400 operations done" not in output or ", 0 bad" not in found:
            fail.append(f"cut at {cut}: the restart did not go well: {result}: {lines[-3:]}")
        elif f"found {files} files with {records} records" not in found:
            fail.append(f"cut at {cut}: the system found '{found}', the checker {files} files with {records} records")
        else:
            check_disk(dr, f"cut at {cut}, after the restart", False)
        if len(fail) > n2 and a.fail_fast:
            break
        if a.v:
            print(f"  cut at {cut}: {len(repairs)} repairs, {files} files, {records} records", flush=True)
    # More cuts at disk writes, judged on the host only (no restart), which
    # makes them cheap enough to have many: a change that is not atomic
    # shows only if the cut falls between particular blocks of it.
    quick = 0
    for i in range(a.quick_cuts if writes and not (a.fail_fast and len(fail) > n2) else 0):
        at_write = rnd.randrange(1, writes)
        dc = out / "quick_cut.img"
        result, output = boot("fsstress", a.on, "new", dc, disk_cut=at_write)
        if not result.startswith("RESULT TIMEOUT"):
            fail.append(f"cut at disk write {at_write}: expected the run to be cut off, got {result}")
            continue
        repairs, fixed = check_disk(dc, f"cut at disk write {at_write}", True)
        replayed += sum("finished" in r for r in repairs)
        forgotten += sum("forgot" in r for r in repairs)
        orphans += sum("no name" in r for r in repairs)
        files, records, problems = records_ok(fixed)
        cut_records += records
        fail += [f"cut at disk write {at_write}: {p}" for p in problems[:1]]
        quick += 1
        if len(fail) > n2 and a.fail_fast:
            break
    power_failed = len(fail) > n2 or not cuts
    power_line = (
          f"{len(cuts) + quick} cuts: every disk consistent ({replayed} with a change to finish from the log, "
          f"{forgotten} with a half-written one to forget, {orphans} nameless files freed), "
          f"{cut_records} records all whole, every restart ran the workload to its end"
          + (f"; that count includes {quick} more cuts at disk writes whose disks were checked without a restart"
             if quick else ""))
    print(f"Filesystem, power loss ({what}): " + ("FAILED" if power_failed else power_line), flush=True)
    stop_if_failed()

    # 4. Logs written by hand, onto the disk the stress run left.
    n3 = len(fail)
    if ds.exists() and not fail:
        base = osfs.Image(ds.read_bytes())
        targets = [base.nblocks - 2, base.nblocks - 1]          # two blocks nothing uses
        new = [bytes([0xa5, i]) * (osfs.BSIZE // 2) for i in range(2)]
        if any(base.bit(t) for t in targets):
            fail.append("crafted log: the last blocks of the stress disk are in use")
            targets = []
        for damaged in ([False, True] if targets else []):
            img = osfs.Image(ds.read_bytes())
            for i, b in enumerate(new):
                img.put(img.log_start + 1 + i, b)
            head = struct.pack("<4I", 2, osfs.log_sum(2, targets, new), *targets)
            img.put(img.log_start, head.ljust(osfs.BSIZE, b"\0"))
            if damaged:                                         # as if the header had reached the disk first
                img.put(img.log_start + 2, new[1][:-4] + b"\0\0\0\0")
            label = "crafted log, " + ("second block incomplete" if damaged else "complete")
            din, dout = out / f"crafted{int(damaged)}.img", out / f"crafted{int(damaged)}_after.img"
            din.write_bytes(bytes(img.d))
            result, output = boot("fsstress", a.on, din, dout)
            said = "finished an interrupted change of 2 blocks" in output
            if not result.startswith("RESULT EXIT") or "400 operations done" not in output:
                fail.append(f"{label}: the start did not go well: {result}: {output.splitlines()[-3:]}")
                continue
            after = osfs.Image(dout.read_bytes())
            got = [after.block(t) for t in targets]
            want = [base.block(t) for t in targets] if damaged else new
            if said == damaged:
                fail.append(f"{label}: the kernel " + ("finished it" if said else "did not finish it"))
            elif got != want:
                fail.append(f"{label}: blocks {targets} are not what they should be after the start")
            else:
                check_disk(dout, label, False)
    print(f"Filesystem, crafted logs ({what}): " + ("FAILED" if len(fail) > n3 else
          "a complete entry is carried out, block for block; one whose second block is not all there is ignored"),
          flush=True)
    for f in fail[:10]:
        print("  " + f)
    sys.exit(1 if fail else 0)


if __name__ == "__main__":
    try:
        main()
    except run_os.BuildError as e:
        print(f"error: {e}")
        sys.exit(2)
