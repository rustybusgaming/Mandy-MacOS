#!/usr/bin/env python3
"""Write the version manifest shaders_vk/translator/make_game.py needs, from your own copy of the game.

  version_manifest.py PACKAGE EXE OUT_DIR

make_game.py recognises the game by a manifest in shaders_vk/translator/game/ (title, version, the executable's
name, and each file of the package with its size; its check stage compares names and sizes). Those manifests describe
the game's files, so they are not in this repository (DEVELOPING.md, "Game data"). This writes one for the package you
point setup at, into OUT_DIR (gitignored), unless a manifest there already matches it.

The version is read from MicrosoftGame.Config (<Identity Version="...">). The runtime is built for 1.0.2.1: another
version stops here with exit 3 (SETUP_ANY_VERSION=1 writes the manifest anyway). Only names, sizes and that one file's
text are read; nothing is copied.
"""
import json
import os
import re
import sys

SUPPORTED = "1.0.2.1"
PROBES = ("MicrosoftGame.Config", "Catalog000.bin", "appdata0.rpf")  # make_game.py's PROBES


def package_files(package):
    """Every regular file under package (links followed), as {relative/path: {"size": n}}."""
    out = {}
    for root, dirs, files in os.walk(package, followlinks=True):
        dirs.sort()
        for name in sorted(files):
            if name.startswith("._") or name == ".DS_Store":  # macOS metadata on non-APFS drives
                continue
            path = os.path.join(root, name)
            try:
                st = os.stat(path)
            except OSError:
                continue
            if not os.path.isfile(path):
                continue
            rel = os.path.relpath(path, package).replace(os.sep, "/")
            out[rel] = {"size": st.st_size}
    return out


def config_version(package):
    """The Identity Version of MicrosoftGame.Config, or None."""
    path = os.path.join(package, "MicrosoftGame.Config")
    try:
        raw = open(path, "rb").read()
    except OSError:
        return None
    for enc in ("utf-8-sig", "utf-16"):
        try:
            text = raw.decode(enc)
        except UnicodeDecodeError:
            continue
        m = re.search(r"<Identity\b[^>]*?\bVersion\s*=\s*\"([^\"]+)\"", text)
        if m:
            return m.group(1).strip()
    return None


def matches(manifest, files):
    """make_game.py's probe rule: every probe the manifest lists has the same size here."""
    listed = manifest.get("files", {})
    probes = [p for p in PROBES if p in listed]
    return bool(probes) and all(p in files and files[p]["size"] == listed[p]["size"] for p in probes)


def main(argv):
    if len(argv) != 4:
        sys.exit(__doc__)
    package, exe, out_dir = argv[1], argv[2], argv[3]
    if not os.path.isdir(package):
        sys.exit(f"version_manifest: no package folder at {package}")
    files = package_files(package)
    if not any(p in files for p in PROBES):
        sys.exit(f"version_manifest: {package} has none of {', '.join(PROBES)}: it does not look like the game's "
                 "Xbox Series package folder (the folder with MicrosoftGame.Config and the .rpf archives)")
    os.makedirs(out_dir, exist_ok=True)
    for name in sorted(os.listdir(out_dir)):
        if not name.endswith(".json"):
            continue
        try:
            existing = json.load(open(os.path.join(out_dir, name), encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if matches(existing, files):
            print(f"version_manifest: {name} already matches this package ({existing.get('version', '?')})")
            return 0
    version = config_version(package)
    if version is None:
        print("version_manifest: warning: no <Identity Version=...> in MicrosoftGame.Config; assuming "
              f"{SUPPORTED}", file=sys.stderr)
        version = SUPPORTED
    elif version != SUPPORTED and os.environ.get("SETUP_ANY_VERSION") != "1":
        print(f"version_manifest: this package is version {version}; the runtime is built for {SUPPORTED} only "
              "(its code addresses and console calls were measured on that build), so the game would not run. Use a "
              f"{SUPPORTED} package, or SETUP_ANY_VERSION=1 to go on anyway.", file=sys.stderr)
        return 3
    exe_name = "game_scarlett_master.exe"  # setup links the executable into its game folder under this name
    manifest = {
        "title": "the game (manifest written from your package by tools/setup/version_manifest.py)",
        "version": version,
        "expected_exe": exe_name,
        "files": files,
    }
    name = f"xbox-{version}.json"
    if os.path.exists(os.path.join(out_dir, name)):
        name = f"xbox-{version}-local.json"
    path = os.path.join(out_dir, name)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=1, sort_keys=True)
    os.replace(tmp, path)
    total = sum(v["size"] for v in files.values())
    print(f"version_manifest: wrote {path}: version {version}, {len(files)} files, {total / 2**30:.1f} GiB")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
