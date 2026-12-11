# Real photos for the round-trip tests

Any JPEG, HEIC, PNG or TIFF put in this folder is checked by
`RoundTripTests.testRealPhotos`: decoded the way Lightmill decodes it, given its default
edit, encoded for the screen, and compared with the file as Apple's ImageIO shows it.
They must match to within a level or two, with no colour cast.

Photos straight off a phone are the most useful (iPhone HEIC with its Display P3 profile
and HDR gain map, a rotated photo). Keep them small; a few MB each.
