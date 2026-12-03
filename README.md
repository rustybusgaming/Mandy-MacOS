# VIa

A native macOS host for the Xbox Series build of a certain open-world game: no Wine, no CrossOver, no virtual machine.
The game's own x86-64 executable runs unchanged under Rosetta 2; VIa supplies everything it expects from the console
around it and draws through Metal.

**This repository contains no game files, code or assets, and none are provided anywhere.** You need your own copy of
the game's Xbox Series package and executable. VIa is not affiliated with or endorsed by the game's developer or
publisher.

## Status

Experimental. On the one Mac it has been run on, the native Metal path reaches gameplay, but it is far from playable.

| | State |
|---|---|
| Boot, menus, intro movie with sound, first-run pages | Working |
| Story load into the open world | Working |
| Lit world on screen, HUD, the game hands over control | Working, with visual faults |
| Keyboard and controller input in the world | Working |
| Audio | Working |
| Frame rate in the world | About 2-3.5 frames/s (2.2-2.8 before the game hands over control, 3.2-3.6 after) |
| Run length | Runs end 1-3 minutes into the world, stopped by the memory guards (below) |
| Visual faults | A band at one screen row and fewer buildings in some runs, black minimap, dark and pale blocks, missing parts of the frame for the first seconds |
| Vulkan path (MoltenVK) | Boots and loads; does not draw the world |
| Apple silicon without Rosetta (embedded FEXCore) | Reaches the game's `WinMain` only |

Memory: 12-13.5 GiB footprint in the world, about 6.7 GiB of it wired (GPU memory that cannot be paged out).

Tested hardware: **one** M4 Pro MacBook Pro with 24 GB, macOS 27.0.1. Nothing else has run it. Machines with less
memory are not expected to work yet.

## How it works

```
  game executable (x86-64 Windows PE, unchanged)
            |
  VIa host (Mach-O, x86_64 under Rosetta 2)
    loader        maps the PE and the packaged DLLs, relocations, imports, TLS
    isa           x86-64 execution: Rosetta 2 today, embedded FEXCore for native arm64
    os, seh       Win32 primitives and structured exception handling over .pdata
    shims         the console runtime: storage, input, audio, saves, users (offline)
    d3d12_metal   the game's Direct3D 12 calls on Metal (the path that reaches gameplay)
    d3d12_vulkan  the same calls on Vulkan through MoltenVK (development only)
            |
  Metal -> Apple GPU
```

The game's GPU shaders are console machine code. They are translated once on your Mac: carved from your package,
translated to SPIR-V, then compiled to Metal libraries (about 29,000 shaders), with several sets of rebuilt variants
("overlays") on top and a cache of the world's pipelines. `tools/setup.sh` does all of it.

Networking is offline by design: sockets are loopback-only and nothing leaves the machine.

## Requirements

- An Apple silicon Mac with 24 GB of memory or more. macOS 26.4 or later is what the binary declares; only 27.0.1 has
  been tested.
- Rosetta 2 (`softwareupdate --install-rosetta`).
- Xcode with the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` if `xcrun metal` is missing).
- Homebrew: `brew install cmake ninja python llvm spirv-cross spirv-tools`.
- Rust with the x86_64 target: `rustup target add x86_64-apple-darwin`.
- About 35 GiB of free disk for setup, plus room to spare.
- Your own copy of the game's Xbox Series package (version 1.0.2.1) and its executable.

## Build

Two binaries, both x86_64:

```sh
# the Metal binary that tools/play.sh runs: build/metal-play-x86_64/bin/gta6rt
d3d12_metal/tools/build_play.sh

# the plain host (Vulkan path only): build/macos/gta6rt
cmake -S . -B build/macos -G Ninja -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_BUILD_TYPE=RelWithDebInfo
ninja -C build/macos gta6rt
```

Each takes one to two minutes on an M4 Pro. `tools/setup.sh` builds the Metal binary too. Module layout, tests and
conventions are in [DEVELOPING.md](DEVELOPING.md).

## Setup

```sh
tools/setup.sh --dry-run --package /path/to/package --exe /path/to/game.exe   # what it will do, how long, how much disk
tools/setup.sh --package /path/to/package --exe /path/to/game.exe
```

It runs, in order: a check of the tools above, the binaries, shader extraction and translation (about 3 h, 22 GiB),
the Metal shader store (about 5 h, 5.4 GiB), the overlays (about 1 h, 1 GiB), the world pipeline cache (1.5-3 h,
3.1 GiB, specific to your Mac and macOS build), and a small config file for the launcher. Those times are at 3 compile
jobs: 10-12 hours and about 32 GiB on an M4 Pro, partly measured, partly estimated (the dry run says which). It can be
stopped and started again: finished stages are skipped and the long ones resume. `--data DIR` puts the large outputs
on another disk. Your game files are only read, never copied.

Setup keeps its own memory under a budget, a third of your Mac's by default (8 GiB on 24 GB; `--max-ram GIB` sets it),
and runs as many compile jobs as fit in it. Most shaders compile in about 80 MB, a few need 1-6 GB. So during the
shader store (the 5 h stage) one job per core runs, efficiency cores included (14 on a 14-core M4 Pro, 8 on a
MacBook Air). A governor measures what setup's processes use every 2 s, holds new jobs back while they are over the
budget or the Mac is short of memory, and adds them back when they are under 60% of it; its changes go to
`build/setup/setup.log` as `[ram]` lines. The shader translator gets one job per core too, at most 6 on a Mac with
less than 32 GB (the count measured on 24 GB). The other stages, which cannot be steered while they run, get as many
jobs as the budget holds at 1.5 GiB each (5 on 24 GB). The time estimates count efficiency cores at half speed: about
1h 40min for the store on a 14-core M4 Pro, about 3h 15min on an 8-core MacBook Air (scaling was measured to 4 jobs;
beyond that it is an estimate, and a fanless Air slows down as it heats up). `--jobs N` sets the count for every stage yourself, `SETUP_RAM_GOVERNOR=0` turns the governor off, and
`--dry-run` prints the budget and the jobs it would use.

While it runs, each stage prints a line such as `[7/14 store-batch] started; this stage about 3h 15min; setup about
4h 20min left, done around 06:40`, and the shader store's own lines add a percentage and the time left. The
estimates come from an M4 Pro scaled to your job counts, and `--dry-run` prints the whole plan. When setup finishes or
stops, macOS shows a notification (`SETUP_NOTIFY=0` turns it off).

The game and setup's outputs can live on an external drive (APFS for `--data`). Setup and the launcher check that the
drive is connected before they start and say so when it is not; with the drive unplugged, writing to its path would
make an ordinary folder of that name on the Mac's own disk and break every saved path.

A copy that stopped midway (a drive unplugged while the game was copied to it) leaves files shorter than the game
expects; what they hold never loads. `tools/check_game_files.py` checks every `.ttpf` pool against the length its own
table records, and with `--against OTHER_COPY` compares every file's size with another copy. Setup runs the first check
before it starts, and the launcher names any file the game read past the end of.

Some overlays and the pipeline cache are built from lists of shader names and pipelines recorded while the game ran
(`--lists DIR`). Those lists come from the game and are not in this repository. Without them setup builds the base
store and the overlays it can find by itself; the first runs are then slower and the world stays dark for a minute or
more while its pipelines compile. Every play session records the pipelines it used, and the next setup run builds
the cache (the world tier) from that by itself: after your first session, `tools/setup.sh --only tier` (about an
hour; `tools/play.sh` prints it when a session recorded something new). Later sessions then prebuild those pipelines
while they boot instead of compiling them in the world. A stage that skipped itself is not marked done, so it runs
as soon as its inputs exist.

The compute pipelines need no recording: each is one kernel and its threadgroup size. The `compute-tier` stage builds
every kernel of the game's pipeline library ahead (about 2,700; 45 min-1.5 h estimated with 8 jobs, the game closed;
about 1 GiB). These are the pipelines a first visit to a new area otherwise waits for, up to a minute each on a MacBook
Air, with the world frozen meanwhile. They are looked up when first needed, never built ahead at the game's start.
`tools/play.sh` reminds you of it until it has run: `tools/setup.sh --only compute-tier`.

## Run

```sh
tools/play.sh             # native Metal path
tools/play.sh --dry-run   # the checks, guards, environment and command, without starting
```

The window stays black for 15-40 s while it boots. The launcher hands the game setup's translated shaders
(`LEONIDA_SHADERS`, the corpus stage's `shaders/spirv`) and refuses to start without them: without them the game
runs, but every pipeline is refused and nothing is drawn (the log's last lines say `draws 0 (… skipped)`). Keyboard: W/A/S/D move, I/J/K/L camera, Space or Return = A,
Backspace = B, Escape = pause, arrows = D-pad; a controller works too; `GTA6RT_MOUSE=on` for mouse look. The overlay
shows frame time and memory (F1 cycles it, F2 hides it). F3 switches the upscaler while the game runs: MetalFX
temporal (the default), MetalFX spatial (no ghosting in motion), bilinear (a plain stretch, the least GPU time); the
window's title shows the one in use. `--upscaler temporal|spatial|bilinear|fsr4` picks it at start (fsr4 is the
game's own, and F3 does nothing under it). On a MacBook the F keys need Fn. Ray tracing is off on the Metal path:
the layer reports none to the game.

The game paces itself at 30 frames a second. `--fps 60` paces it at 60 instead, and `--fps unlocked` takes the cap
off (frames as fast as the Mac renders them; the intro movie then plays unevenly). That only shows where the Mac
keeps up, in the menus and loading screens: the world runs well below 30 today. Whether the game's own timing stays
right above 30 has not been checked. State, saves and logs go to `run/play` (`--run-dir`).

On a MacBook Air the launcher switches to an Air mode by itself (`PLAY_AIR=1` or `PLAY_AIR=0` forces it on or off):
the Series S console profile, which uses less memory and renders at a lower resolution, and a GPU command-buffer limit
scaled to the GPU's cores, since an Air's GPU takes longer for the same work than the 20-core M4 Pro the 2 s limit was
set on. No Air has run it yet. On every Mac the launcher watches macOS's thermal state every 10 s, logs its changes,
and says so in the terminal when the Mac gets hot enough to slow itself down (`thermal state serious`).

The launcher refuses to start on a Mac without Apple silicon, without Rosetta, on a macOS older than the binary needs,
or with less than 24 GB (`--force` starts anyway, untested). It runs the game with the guards every test run here
uses: a memory footprint cap of 60% of the machine's memory, the end of the run at the first GPU error or a GPU
command buffer over 2 s, and a check of the machine's wired memory 4 times a second that ends the run before the Mac
can stall. These guards are what end runs today. The wired + compressed check counts the whole Mac, and as the game
loads macOS compresses other apps' memory into it: the launcher names the apps holding the most before it starts, and
when the run ends there. Quitting them (a browser above all) gives a longer run. The game's own hang watchdog, which ends the game when its main loop
stalls for 30 s, is kept quiet (`PLAY_TITLE_WATCHDOG=on` arms it): until the world tier is built, the world's
pipelines compile as they are first used, which stalls that loop for longer, and the first runs into the world ended
there.

`tools/play.sh --vulkan` starts the Vulkan path from `build/macos/gta6rt`; it needs `GTA6RT_VK_DRIVER` (an x86_64
MoltenVK dylib) and a shader corpus for Apple Vulkan drivers (`shaders_vk/`), and it does not draw the world.

## Credits and licence

VIa is built on [leonida](https://github.com/ubiquitarianism/leonida) and takes findings from [VIctory](https://github.com/Marvisak/VIctory) and its forks; each ported file's
origin is recorded in the `ORIGIN.md` next to it. Vendored third-party code under `third_party/` and `xma/` keeps its
own licence. Everything else is GPL-3.0-or-later; see [LICENSE](LICENSE).
