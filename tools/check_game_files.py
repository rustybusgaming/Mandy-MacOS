#!/usr/bin/env python3
"""Find game files that are shorter (or longer) than they should be: a copy that was cut short.

  tools/check_game_files.py [PACKAGE] [--against OTHER_COPY]

PACKAGE is the game's package folder (default: SETUP_PACKAGE from build/setup/config.sh). Two checks:

- Every .ttpf pool (the RDS5 containers under data/ttdb: terrain, props, vehicles, ...) records its own length in the
  last entry of its chunk table; a pool whose length differs from that was not copied whole. Two small reads a file,
  so the check takes seconds even on an external drive.
- With --against, every file in both folders is compared by size (the original download, say, against the copy on an
  external drive). The .rpf archives have an encrypted table of contents, so this is the only check for them.

Why: a MacBook Air's runs had 104-160 DirectStorage reads a session of ttdb_terrain_4_7.ttpf fail with
E_DSTORAGE_END_OF_FILE (0x89240007, reads from 0.93 to 2.74 GB into the file), and setup's bcpack stage stopped on a
pool with "RDS5 sentinel does not match its lengths": that terrain is never streamed in. Nothing is written; exit 1
when a file is wrong, 2 on a usage error.
"""
import argparse
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = os.path.dirname(HERE)


def configured_package():
    """SETUP_PACKAGE from build/setup/config.sh (written by tools/setup.sh), or None."""
    path = os.path.join(PORT, "build", "setup", "config.sh")
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                if line.startswith("SETUP_PACKAGE="):
                    value = line.split("=", 1)[1].strip()
                    if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                        value = value[1:-1]
                    return value.replace("\\ ", " ") or None
    except OSError:
        return None
    return None


def ttpf_expected_size(path):
    """(expected bytes, None) from an RDS5 pool's chunk table, or (None, why) when the header is not one this reads.

    The layout is shaders_vk/translator/tools/ttpf_mips.py's (Pool._open): b"RDS5", u32 entry count at 4, u64 size
    word at 8 (top byte 22), a table of count - 1 u64 entries from 24; the last entry's low 26 bits are the file's
    length in 256-byte units."""
    with open(path, "rb") as f:
        head = f.read(24)
        if len(head) < 24 or head[:4] != b"RDS5":
            return None, "not an RDS5 pool"
        count = struct.unpack_from("<I", head, 4)[0]
        size_word = struct.unpack_from("<Q", head, 8)[0]
        if count < 3 or count > 1_000_002 or (size_word >> 56) != 22:
            return None, "an RDS5 layout this does not read"
        f.seek(24 + (count - 2) * 8)
        last = f.read(8)
        if len(last) < 8:
            return 24 + (count - 1) * 8, None  # the table itself is cut off: at least that long
        return (struct.unpack("<Q", last)[0] & 0x3FFFFFF) * 256, None


def files_under(root):
    """{relative path: size} of every regular file under root (macOS ._ and .DS_Store files left out)."""
    out = {}
    for base, dirs, files in os.walk(root, followlinks=True):
        dirs.sort()
        for name in sorted(files):
            if name.startswith("._") or name == ".DS_Store":
                continue
            path = os.path.join(base, name)
            try:
                if os.path.isfile(path):
                    out[os.path.relpath(path, root)] = os.path.getsize(path)
            except OSError:
                continue
    return out


def gib(n):
    if n >= 2**30:
        return f"{n / 2**30:.2f} GiB"
    if n >= 2**20:
        return f"{n / 2**20:.1f} MiB"
    return f"{n / 2**10:.1f} KiB" if n >= 2**10 else f"{n} bytes"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("package", nargs="?", help="the game's package folder (default: setup's)")
    ap.add_argument("--against", help="another copy of the package to compare every file's size with")
    args = ap.parse_args(argv)
    package = args.package or configured_package()
    if not package:
        print("check_game_files: no package folder given and none in build/setup/config.sh", file=sys.stderr)
        return 2
    if not os.path.isdir(package):
        print(f"check_game_files: {package} is not a folder (is the drive connected?)", file=sys.stderr)
        return 2
    files = files_under(package)
    bad = []
    pools = unread = 0
    for rel, size in files.items():
        if not rel.lower().endswith(".ttpf"):
            continue
        pools += 1
        try:
            want, why = ttpf_expected_size(os.path.join(package, rel))
        except OSError as e:
            bad.append((rel, f"cannot be read: {e.strerror or e}"))
            continue
        if want is None:
            unread += 1
            continue
        if size < want:
            bad.append((rel, f"cut short: {gib(size)} of {gib(want)} ({gib(want - size)} missing)"))
        elif size > want:
            bad.append((rel, f"{gib(size - want)} longer than its table says ({gib(size)}, expected {gib(want)})"))
    compared = 0
    if args.against:
        if not os.path.isdir(args.against):
            print(f"check_game_files: {args.against} is not a folder", file=sys.stderr)
            return 2
        other = files_under(args.against)
        for rel, size in sorted(other.items()):
            if rel not in files:
                bad.append((rel, "missing here (present in the other copy)"))
                continue
            compared += 1
            if files[rel] != size and not any(rel == b for b, _ in bad):
                bad.append((rel, f"{gib(files[rel])} here, {gib(size)} in the other copy"))
    print(f"check_game_files: {package}: {len(files)} files, {pools} .ttpf pools checked"
          + (f" ({unread} with a header this does not read)" if unread else "")
          + (f", {compared} sizes compared with {args.against}" if args.against else ""))
    if not bad:
        print("  no file is cut short" + ("" if args.against else
              " (the .rpf archives are only checked with --against)"))
        return 0
    for rel, why in sorted(bad):
        print(f"  {rel}: {why}")
    print(f"{len(bad)} file(s) wrong. Copy them again from the original (the whole file; Finder or "
          "cp, with the drive staying connected until it finishes), then run this again.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
