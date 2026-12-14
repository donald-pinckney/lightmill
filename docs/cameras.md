# Cameras

Cameras Lightmill has been tested with, one sample raw each (CC0, from
[raw.pixls.us](https://raw.pixls.us)). Lightmill decodes raws with
[LibRaw](https://www.libraw.org) 0.22.3, so most cameras LibRaw supports work;
these are the ones checked. Generated from `tools/cameras/cameras.json` by
`tools/cameras/check.py --update`.

| Camera | Works | Known problem |
|---|---|---|
| Canon EOS M200 | Yes | |
| Canon EOS R10 | Yes | |
| Canon EOS R100 | Yes | |
| Canon EOS R6 Mark III | No | Blank white: LibRaw 0.22.3 doesn't know the camera. ([#1](https://github.com/donald-pinckney/lightmill/issues/1)) |
| Fujifilm X-E5 | Yes | |
| Fujifilm X-T30 III | Yes | |
| Nikon D2X | Yes | |
| Nikon D5300 | Yes | |
| Nikon Z fc | No | ISO 204,800: purple shadows. ([#3](https://github.com/donald-pinckney/lightmill/issues/3)) |
| OM System OM-5 Mark II | Yes | |
| Panasonic DC-FZ83 | Yes | |
| Panasonic DC-G100D | Yes | |
| Sony DSC-RX100M7A | Yes | |
| Sony DSC-RX1RM3 | No | Small-size lossless raw: magenta, with a yellow band. ([#2](https://github.com/donald-pinckney/lightmill/issues/2)) |
| Sony ILCE-1M2 | Yes | |
| Sony ILCE-6400A | Yes | |
| Sony ZV-1M2 | Yes | |
| Sony ZV-E10M2 | Yes | |
