# Scenic

A raw photo editor for the Mac, iPhone and iPad, built from scratch. It takes the best
ideas from darktable (scene-referred processing, real colour science, a visible module
pipeline) and pairs them with a fast, keyboard-friendly desktop editor and a touch-first
phone app.

> **Alpha.** Scenic is early and changing quickly. Edits and libraries may not survive
> between alpha versions. Please don't use it as the only home of your photos. "Scenic"
> is a working name.

![Scenic's Develop view on a Mac, with the same photo open in the iPhone editor](docs/screenshots/hero.webp)

| The library | Culling |
|---|---|
| ![An album of raw photos, with ratings and a reject from culling](docs/screenshots/mac-library.webp) | ![One photo at a time, with a filmstrip of the queue and its marks](docs/screenshots/mac-culling.webp) |
| **Develop, with Saturation nudged from the keyboard** | **The command palette (⌘K)** |
| ![The photo, the colour grading tools, and the active control's readout](docs/screenshots/mac-develop.webp) | ![The command palette finding every saturation control](docs/screenshots/mac-palette.webp) |

On iPhone: the library, the editor's dial, and culling with a thumb.

![The iPhone app: an album, the Saturation dial in the editor, and culling](docs/screenshots/iphone.webp)

<sub>Sample photos: CC0 raws from [raw.pixls.us](https://raw.pixls.us). The screenshots are retaken with `tools/screenshots/take.sh`.</sub>

## What it does

**Develop**
- Raw decoding with LibRaw, then a scene-referred pipeline of modules, each one job:
  - exposure and tone mapping;
  - the tone equalizer;
  - local contrast;
  - white balance;
  - a colour mixer;
  - colour grading;
  - denoise;
  - sharpening;
  - lens correction (from lensfun's profiles);
  - crop, straighten and perspective.
- GPU rendering on Metal, checked against a CPU reference implementation. HDR preview on
  screens that show it.
- On the Mac, a keyboard-driven editor:
  - a command palette (⌘K) for tools and actions;
  - an "active control" you nudge with the arrow keys;
  - an Edited view of everything you've changed;
  - copy and paste of edits between photos.

**Organise**
- Shoots, albums, smart albums, folders, keywords, colour labels, ratings and stacks.
- Culling one photo at a time with the keyboard, and a side-by-side compare view.
- Search with filters that combine.
- Everything stays on your device: the open-source apps have no account and no cloud.

**darktable interop**
- Import a darktable library: photos, organisation and edits. Most darktable modules
  render, and the rest are converted or noted.
- Write XMP sidecars that darktable reads.

## Install the alpha (Mac)

Download the latest build from [Releases](../../releases). It needs macOS 14 or later.

Alpha builds aren't notarized yet, so macOS blocks the first launch:
1. Open Scenic once; macOS says it can't be checked.
2. Open **System Settings → Privacy & Security**, scroll to Security, and click **Open
   Anyway** next to Scenic.

The iPhone and iPad app isn't distributed yet. Build it from source (below).

## Build from source

You need a Mac with Xcode 26 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen
open Scenic.xcodeproj
```

Choose your team under Signing & Capabilities, or put
`DEVELOPMENT_TEAM = <your team id>` in `Config/Signing.local.xcconfig` (not committed).
The schemes are **ScenicMac** and **Scenic** (iPhone and iPad).

The engine is a Swift package that also builds and tests on Linux:

```sh
cd ScenicCore
swift test
```

On Linux the engine needs `libsqlite3-dev`, `zlib1g-dev` and `libbz2-dev` (and
`libvulkan-dev` and `mesa-vulkan-drivers` for the GPU tests). From a Mac,
`tools/linux/test.sh` runs the tests in Docker.

The GPU kernels are written once, in Slang (`ScenicCore/Shaders/Kernels.slang`). Their
compiled outputs are committed; `ScenicCore/Shaders/build.sh` rebuilds them with
[`slangc`](https://github.com/shader-slang/slang/releases).

## Layout

- `ScenicCore/`: the engine, a Swift package that builds and tests on Linux and Apple
  platforms:
  - image processing, the modules and the pipeline;
  - darktable interop;
  - the library store and its sync model;
  - GPU rendering on Metal and Vulkan;
  - raw decoding with LibRaw;
  - `scenic-cli`, a command-line renderer and library inspector.
- `App/`: the apps, in SwiftUI (`Shared/`, `iOS/`, `macOS/`).
- `tools/`: test, release and comparison scripts.

## How it's made

Scenic is developed with heavy use of AI coding agents (Claude), directed and reviewed
by its maintainer. [CLAUDE.md](CLAUDE.md) holds the working rules they follow.

## Sync

Scenic is designed to sync libraries and edits between devices, and the engine includes
the sync model (a hybrid-logical-clock merge, tested against a reference server). The
hosted sync service is a separate project and isn't part of this repository; builds
from here are local-only.

## License

Apache License 2.0; see [LICENSE](LICENSE). Scenic includes LibRaw under the CDDL 1.0
and downloads lensfun's lens database (CC BY-SA 3.0) at run time; see [NOTICE](NOTICE).

Scenic is not affiliated with darktable or Adobe. It reads darktable's file formats but
contains none of darktable's code.
