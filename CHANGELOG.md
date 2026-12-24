# Changelog

What changed in each release, for people who use Lightmill. Newest first.

Each pull request that changes something people will notice adds a line under
Unreleased: one plain sentence about what's different, not how it was done. The website
and the GitHub release notes are made from this file (`tools/changelog.py`). Each release
has a theme: one line naming what matters most in it.

## Unreleased

- Zoomed in, a darktable edit that crops the photo before straightening it no longer shows the wrong part.
- The Tone Equalizer can flatten tones but no longer turns them inside out. Edits where it already did look the same as before.
- In an edit from darktable with an order of its own, noise reduction is as strong after Exposure as before it. After a tool that changes the noise in ways it can't follow, it's left out, and a note says so.
- Rotating, flipping or straightening a photo before its picture has appeared turns it the right way.
- Highlights, Shadows, Whites and Blacks sliders, which keep detail and never turn tones inside out.
- Develop shows the Tone Equalizer only in photos whose edit uses it. On the Mac, ⌘K finds it for any photo.
- Writing a darktable sidecar says what darktable won't show exactly as Lightmill does.
- Raws from the Canon EOS R6 Mark III and Fujifilm X-E5, and others that Apple's decoder develops, no longer look slightly green, and keep the right colors under fluorescent and LED light.
- Lens Correction no longer uses the first version's profile for a second or third version of a lens, such as the FE 70-200mm F2.8 GM OSS II, and finds the EF 50mm f/1.8 II's own. Nor does it take a zoom for a prime with the same numbers in its name, as it did with the RF 16-28mm at 28 mm.
- The before view turns with the photo when you rotate or flip it.
- A damaged sidecar with an impossibly large number in it, such as a crop's, no longer makes Lightmill quit.
- One Undo takes back all of a turn or a flip of a cropped photo, a new album made with photos in it, or Keep Only This in Compare.
- Lightmill upgrades your library the first time it opens, and keeps a copy of it from before. Don't go back to 0.1.0-alpha.3 or earlier after that: edits made there would be lost.
- Undo takes back a pasted edit in one step, and Reset All can be undone.
- In an edit from darktable without a tone mapping Lightmill can read, Tone Mapping's sliders show what the photo is shown with, and moving one no longer changes the others.
- Photos with only a gray channel, from monochrome cameras or in grayscale JPEGs and TIFFs, stay gray: White Balance no longer tints them. Develop leaves out the tools that do nothing to them, and Color Grading can still tint them.
- Zoomed in to 100%, sliders respond several times faster in photos with Local Contrast, and Lightmill needs much less memory for it.
- An edit from darktable with two color equalizers shows and exports the right colors: both used the second one's settings.

## 0.1.0-alpha.4 (2026-12-23): Improved and snappier Develop UI

- Opening Geometry while zoomed in no longer leaves an old, zoomed-in piece of the photo over the whole one.
- Straighten, Vertical and Horizontal follow the dial in real time, with Lens Correction on too, and photos that are straightened or lens-corrected export several times faster.
- Sliders respond faster on raws: noise reduction isn't worked out again for every step. It now comes before Lens Correction and straightening, as in darktable, which changes photos that have them very slightly.
- On the Mac, Find a tool and the command palette are one search, at the bottom of Develop's panel: ⌘K, / or a click opens it there, over the tools instead of over the photo. Each tool it finds is a slider you can adjust in the list.
- The active control's name, value and keys show at the bottom of Develop's panel instead of over the photo.
- Tone's faders and Grade's color wheels can be adjusted from the keyboard themselves, and each wheel shows its hue and strength. The copies of them as sliders are gone.
- On the Mac, clicking one of Tone's faders selects it without moving it, and dragging moves it from where it was instead of jumping to the pointer. A drag now moves one fader, not every one it crosses.
- On the Mac, the Delete key resets the active control in Develop, as it says it does.
- The HDR preview is gone for now, on the Mac and the iPhone: it changed the whole photo, not only its highlights, and exports are SDR. The photo on screen now always looks as it will export.
- On the Mac, Develop hides the library's sidebar, search field and buttons to give the photo the room, and the window's title is the photo's name. The sidebar comes back in the Library, and stays in Develop if you open it there.
- On the Mac, ⌘F goes to the Library's search field, and in Develop it finds a tool.
- On the Mac, the photo in Develop has an even margin around it, in one neutral gray on every side. Zoomed in, it still fills the whole area.
- On the Mac, opening Geometry shows the crop's frame on the photo, to drag and move. C goes to Geometry and back, and the toolbar's Crop button is gone.
- Straighten a photo by drawing a line on it with Draw a Line, beside the Straighten dial. It replaces Level, which did nothing on the Mac unless Crop was on.
- The Tone Equalizer's faders no longer cover its on/off button and menu, or the labels below them.
- Color Grading's wheels show the color they add: dragging the puck to green makes the tint green, where the wheels used to be drawn upside down and gave blue. Existing edits look the same.
- White Balance has a Tint slider, from green to magenta, under the light's temperature.
- White Balance shows the light's real temperature: As Shot reads what the camera recorded instead of always 5003 K, and setting the same numbers gives the same picture. Photos you've already edited look the same, but their temperature reads differently.
- On the Mac, typing a temperature with a comma, such as 5,600, sets that temperature instead of 2000 K.
- A library last used by a newer version of Lightmill opens for viewing and exporting only, with a line saying so, so an older version can't damage it.
- If the library can't be opened or upgraded, Lightmill says so in its window instead of quitting.
- Raws that don't name their lens now show its focal lengths and apertures ("18-140mm f/3.5-5.6"), and Lens Correction finds more lenses: Nikon DSLR lenses that can only be one lens, the fixed lenses of compact cameras such as the Sony RX100 series, and some Panasonic Lumix lenses.
- Lens Correction is no longer the wrong strength on Nikon cameras with a DX (APS-C) sensor.
- Turning on Lens Correction zooms the photo just enough to fill the frame, instead of leaving black edges with some lenses.

## 0.1.0-alpha.3 (2026-12-22): More cameras and truer colors

- Raws from monochrome cameras, such as the Leica M Monochrom and Pentax K-3 Mark III Monochrome, open as black-and-white photos instead of being left out of imports. So do black-and-white DNGs from Plustek film scanners.
- Raws shot at high ISO keep neutral shadows instead of turning purple or magenta in the dark.
- Raws shot with +2/3 EV of exposure compensation develop at the right brightness instead of 1/6 EV too bright.
- Newly imported raws from a few cameras don't show their lens yet: older Nikon lenses, and Sony and Panasonic compacts.
- Raws from the Canon EOS R6 Mark III and Fujifilm X-E5 open on Macs, iPhones and iPads, developed by Apple's raw decoder, instead of being left out of imports.
- Develop says when a raw was developed by Apple's raw decoder, which happens when Lightmill's own can't develop it, because Apple's can develop it slightly differently on other devices and system versions.
- Develop no longer warns that raws from the Apple iPhone XS and Samsung Galaxy S7 (SM-G930F) come out pale: they develop with Lightmill's usual look.
- Raws from the Panasonic GM1S develop without a yellow-green cast, and Develop no longer warns about them.
- DNGs stored darker than they're meant to be, such as the Samsung Galaxy S21 and S22 Ultra's, develop at their intended brightness instead of nearly black.
- Raws whose white balance can't be read, such as the Canon PowerShot G5's, develop as daylight instead of with a beige cast.
- Color noise reduction no longer tints dark, noisy photos toward the color of their bright parts (a dim forest with sunlit leaves turned yellow in the shade).
- Small and medium raws from the Sony A7 IV, A7CR, A7R V, A9 III and FX2, and the Nikon D4S's small raws, have the right colors instead of coming out magenta or pink.

## 0.1.0-alpha.2 (2026-12-15): A new name, clearer imports and shoot management

- When an import leaves raws out or finds a problem, its message is yellow and stays longer, with a button to close it.
- Shoots can be deleted: their photos move to the Trash. A shoot whose photos are all in the Trash is no longer listed.
- In the Mac app's Trash, ⌘⌫ deletes the selected photos for good, after asking, instead of saying it moved them to the Trash.
- Importing a folder includes raws the system has no file type for, such as GoPro's .GPR.
- The Mac Settings' Credits tab no longer adds a stray "Done" tab.
- Raws Lightmill can't develop yet aren't imported, and the import says which camera they're from. Photos from cameras with a known problem say so in Develop.
- The Mac app tells you when a newer version is out, with a link to download it. It can be turned off in Settings.
- Renamed to Lightmill.
- New app icon.
- The Mac status bar no longer repeats the camera's make ("Canon Canon EOS R100").
- The Mac menu bar has one View menu, not two.
- Sliders show change from where the photo's develop started, so a new raw's Keep hue, Skew and Exposure no longer look edited.
- Opening Develop no longer puts the keyboard in Find a tool, and Esc leaves it.
- Typing in a text field no longer rates, rejects or resets the photo (X, U, the digits, Delete).
- Esc ends culling on the Mac wherever the keyboard is, and at 100 % goes back to the fitted view first.
- New shoots are named with the date the camera recorded, not one shifted by the Mac's time zone.
- In the Mac library, a click below the photos clears the selection, and photos no longer keep a selection outline after you make an album from them.
- Capture times show the time the camera recorded, not one shifted by the Mac's time zone.
- The apps' text is in American English (color, organize), numbers are written the way your region writes them, and counts of one read "1 photo" and "1 star".

## 0.1.0-alpha.1 (2026-12-10): The first Mac build

- First Mac build. macOS 14 or later, Apple silicon and Intel.
- Raw editing with a scene-referred module pipeline, rendered on the GPU.
- Keyboard editing on the Mac: command palette, active control, Edited view, copy and paste of edits.
- Library: shoots, albums, smart albums, keywords, labels, ratings, stacks, culling, compare and search.
- darktable library import and XMP sidecar export.
