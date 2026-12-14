# LibRaw 0.22.3, vendored

Unmodified source of [LibRaw](https://www.libraw.org) 0.22.3 (`src/`, `libraw/`,
`internal/`), used under the **CDDL-1.0** option of its dual licence (see LICENSE.CDDL;
LibRaw is also available under LGPL-2.1, LICENSE.LGPL). COPYRIGHT lists its authors.

Left out: `src/Makefile` and the three `*_ph.cpp` files LibRaw's own build doesn't compile, and the optional
RawSpeed, DNG SDK, JPEG and GoPro integrations (off by default). zlib support is on
(`USE_ZLIB`), for deflate-compressed DNGs.

To update: only to a release, never a snapshot of LibRaw's master branch. Replace these
directories with the release's, rebuild, and run `tools/cameras/check.py`: it renders
every camera on Lightmill's list (`tools/cameras/cameras.json`) and reports what the new
LibRaw changed (crops, white balance, colour). Look at each change, update the cameras'
status, then record the new baseline with `--update`. Then run
`tools/cameras/survey.py --redo`, which checks every camera on raw.pixls.us against its
own JPEG (it takes hours) and rewrites `docs/cameras.md`. Don't edit the files here: changes
to CDDL-covered files must be published as source.
