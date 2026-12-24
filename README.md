<img src="docs/icon.png" width="120" alt="Lightmill's icon: a light mill, four vanes on a needle in a glass bulb">

# Lightmill

A raw photo editor for the Mac, iPhone and iPad, built from scratch. It takes the best
ideas from darktable (scene-referred processing, real colour science, a visible module
pipeline) and pairs them with a fast, keyboard-friendly desktop editor and a touch-first
phone app.

> **Alpha.** Lightmill is early and changing quickly. Edits and libraries may not survive
> between alpha versions. Please don't use it as the only home of your photos.

![Lightmill's Develop view on a Mac, with the same photo open in the iPhone editor](docs/screenshots/hero.webp)

| The library | Culling |
|---|---|
| ![An album of raw photos, with one rejected in culling dimmed](docs/screenshots/mac-library.webp) | ![One photo at a time, with a filmstrip of the queue and its marks](docs/screenshots/mac-culling.webp) |
| **Develop, with Saturation nudged from the keyboard** | **Finding any setting by name (⌘K)** |
| ![The photo beside the color grading tools, with Saturation selected and the keys that change it below](docs/screenshots/mac-develop.webp) | ![The search at the bottom of the panel with sat typed, listing every saturation control as a slider](docs/screenshots/mac-palette.webp) |

On iPhone: the library, the editor's dial, and culling with a thumb.

![The iPhone app: an album, the Saturation dial in the editor, and culling](docs/screenshots/iphone.webp)

<sub>Sample photos: CC0 raws from [raw.pixls.us](https://raw.pixls.us).</sub>

## What it does

**Develop**
- Raw decoding with LibRaw, then a scene-referred pipeline of modules, each one job:
  - exposure and tone mapping;
  - highlights, shadows, whites and blacks;
  - the tone equalizer;
  - local contrast;
  - white balance;
  - a colour mixer;
  - colour grading;
  - denoise;
  - sharpening;
  - lens correction (from lensfun's profiles);
  - crop, straighten and perspective.
- GPU rendering on Metal, checked against a CPU reference implementation.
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
1. Open Lightmill once; macOS says it can't be checked.
2. Open **System Settings → Privacy & Security**, scroll to Security, and click **Open
   Anyway** next to Lightmill.

The iPhone and iPad app isn't distributed yet. Build it from source (below).

## Build from source

You need a Mac with Xcode 26 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen
open Lightmill.xcodeproj
```

Choose your team under Signing & Capabilities, or put
`DEVELOPMENT_TEAM = <your team id>` in `Config/Signing.local.xcconfig` (not committed).
The schemes are **LightmillMac** and **Lightmill** (iPhone and iPad).

To look at one screen of the Mac app without clicking through to it, `tools/show.sh <photo>
[page or tool]` builds the app and opens it in Develop on that photo, with a throwaway
library; with `--save` it saves a picture of the window instead. `tools/show.sh --help` lists
the rest.

The engine is a Swift package that also builds and tests on Linux:

```sh
cd LightmillCore
swift test
```

`tools/app-tests.sh` tests the apps' own code for the library and for editing a photo, on a
Mac. It doesn't open the app, and never uses your library.

On Linux the engine needs `libsqlite3-dev`, `zlib1g-dev` and `libbz2-dev` (and
`libvulkan-dev` and `mesa-vulkan-drivers` for the GPU tests). From a Mac,
`tools/linux/test.sh` runs the tests in Docker.

The GPU kernels are written once, in Slang (`LightmillCore/Shaders/Kernels.slang`). Their
compiled outputs are committed; `LightmillCore/Shaders/build.sh` rebuilds them with
[`slangc`](https://github.com/shader-slang/slang/releases), the pinned version, which
`tools/slangc.sh` downloads on a Mac. `tools/check.sh` fails if they're stale.

## Layout

- `LightmillCore/`: the engine, a Swift package that builds and tests on Linux and Apple
  platforms:
  - image processing, the modules and the pipeline;
  - darktable interop;
  - the library store and its sync model;
  - GPU rendering on Metal and Vulkan;
  - raw decoding with LibRaw;
  - `lightmill-cli`, a command-line renderer and library inspector.
- `App/`: the apps, in SwiftUI (`Shared/`, `iOS/`, `macOS/`).
- `tools/`: scripts to test, compare, release and look at the app.

## License

Apache License 2.0; see [LICENSE](LICENSE). Lightmill includes LibRaw under the CDDL 1.0
and downloads lensfun's lens database (CC BY-SA 3.0) at run time; see [NOTICE](NOTICE).
