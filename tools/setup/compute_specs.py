#!/usr/bin/env python3
"""Write a prepare_shaders spec list of every compute kernel in the translator's pipeline library.

  compute_specs.py SPIRV_DIR OUT

A compute pipeline on the Metal path is its kernel and its threadgroup size and nothing else (port/metal's
MetalComputePipeline::build: computeFunction and maxTotalThreadsPerThreadgroup), so unlike a draw it can be built
before the game has used it: no recorded state is needed. The library kernels (SPIRV_DIR/library/index.json, the
programs of shaders.rpf's pipeline library, `library/lib_cs_*`) are the pipelines the world waits for: 0.02-2.1 MB
metallibs whose Metal compile takes up to 41 s each on an M4 Pro (d3d12_metal/STATUS-cache.md, round 7), and on a
MacBook Air 130 of them held the world for minutes on its first visit to a new area.

Each line is "world<TAB>C cs=library/<name>@- th=X.Y.Z" (cache/src/codec.cpp's encode; prepare_shaders finds the
library by name, so the content key is "-"). Left out, as the layer refuses them (d3d12_metal_device.cpp's
create_compute_impl / the backend): threadgroup memory over 32 KiB and threadgroups over 1,024 threads.
"""
import json
import os
import sys

MAX_THREADGROUP_MEMORY = 32768  # Apple GPUs; the layer refuses a kernel over it
MAX_THREADS = 1024


def escape(s):
    """codec.cpp's escape(): bytes <= ' ', '~', '=', '@', ',' and >= 0x7f as ~hh."""
    out = []
    for c in s.encode("utf-8"):
        if c <= 0x20 or c in b"~=@," or c >= 0x7F:
            out.append("~%02x" % c)
        else:
            out.append(chr(c))
    return "".join(out)


def specs(index):
    """(lines, left out) for one library/index.json object."""
    lines, skipped = [], 0
    for name in sorted(index):
        meta = index[name]
        if not isinstance(meta, dict) or meta.get("stage") != "cs":
            continue
        size = meta.get("local_size") or [1, 1, 1]
        size = [int(x) for x in (list(size) + [1, 1, 1])[:3]]
        if int(meta.get("lds_bytes") or 0) > MAX_THREADGROUP_MEMORY or size[0] * size[1] * size[2] > MAX_THREADS:
            skipped += 1
            continue
        lines.append("world\tC cs=%s@- th=%d.%d.%d" % (escape("library/" + name), size[0], size[1], size[2]))
    return lines, skipped


def main(argv):
    if len(argv) != 3:
        sys.exit(__doc__)
    spirv, out = argv[1], argv[2]
    path = os.path.join(spirv, "library", "index.json")
    try:
        with open(path, encoding="utf-8") as f:
            index = json.load(f)
    except (OSError, ValueError) as e:
        print(f"compute_specs: cannot read {path}: {e}", file=sys.stderr)
        return 1
    lines, skipped = specs(index)
    tmp = out + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("# every compute kernel of the pipeline library (tools/setup/compute_specs.py)\n")
        f.writelines(line + "\n" for line in lines)
    os.replace(tmp, out)
    print(f"compute_specs: {len(lines)} library compute kernels -> {out}"
          + (f" ({skipped} left out: over the threadgroup limits)" if skipped else ""))
    return 0 if lines else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
