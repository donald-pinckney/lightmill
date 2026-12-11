# LibRaw 0.22.3, vendored

Unmodified source of [LibRaw](https://www.libraw.org) 0.22.3 (`src/`, `libraw/`,
`internal/`), used under the **CDDL-1.0** option of its dual licence (see LICENSE.CDDL;
LibRaw is also available under LGPL-2.1, LICENSE.LGPL). COPYRIGHT lists its authors.

Left out: `src/Makefile` and the three `*_ph.cpp` files LibRaw's own build doesn't compile, and the optional
RawSpeed, DNG SDK, JPEG and GoPro integrations (off by default). zlib support is on
(`USE_ZLIB`), for deflate-compressed DNGs.

To update: replace these directories with a newer release's and rebuild. Don't edit the
files here: changes to CDDL-covered files must be published as source.
