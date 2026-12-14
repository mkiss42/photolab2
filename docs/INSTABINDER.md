# InstaBinder - plan

Agreed with the user on 2026-12-04 (PLAN.md P29, Decision Log 2026-12-04). A binder is made by arranging
pages in a grid and exporting them once: an InDesign file, an IDML, a PDF and a View PDF. It works next to
BinderDrop and is independent of it (no shared state, settings or code at run time; BinderDrop's geometry,
names and InDesign script are the starting point, copied and then owned by InstaBinder).

## 1. What it is

- A **plugin** (`InstaBinder.photolabplugin`, Swift + AppKit, built with PluginKit), not part of the core
  app: department tools are plugins (Decision Log 2026-11-30); a hung InDesign or a broken picture stops
  only the plugin; it is released and tested on its own next to BinderDrop; it does not touch the files
  of the layout rework (LAYOUT.md).
- **Native AppKit**, not a web view (BinderDrop uses one only to reuse its old page): drop zones on
  thumbnails, drag indicators and the crop tool are native work.
- **It changes no file itself** (PLAN.md 9). InDesign writes the binder files when told exactly what to
  make (BinderDrop's precedent); everything else (autosave, layouts, presets, exported layouts) goes
  through PhotoLab's host requests.
- **One geometry, in Swift.** Every page's frames (picture boxes, image placement inside them, caption
  boxes, rotation) are worked out once in Swift. The grid, the preview, the crop tool and the export all
  use it; InDesign gets absolute bounds and only places. So the preview is the export.
- Arranging needs no InDesign (the 10.13 Macs can arrange). Only export does. InstaBinder looks for InDesign
  on the Mac it runs on (Launch Services and /Applications) and shows which version it found, or that there
  is none, in its status bar; the export buttons say so instead of failing.

## 2. Window

Left: the **page grid**. Right: the **tools pane**, and under it, behind a splitter, **Outs**. Several
binders can be open at once, as **tabs** of the window.

### Page grid

- Thumbnails of the **pages** (picture(s) + captions, as they will print), default 320 px wide, size
  settable (as the Contact Sheet). Pages are drawn by the plugin from PhotoLab's preview cache
  (`host.picture`), never by InDesign.
- **Drops from anywhere** (Finder, PhotoLab panes): pictures become pages; a folder adds its pictures
  (not its subfolders), by name; everything else is ignored.
- **Reordering**: drag pages; an insertion line between thumbnails shows where they land. A multiple
  selection moves together, in its order, to that place.
- **Drop zones on a page** (one dragged page with one picture, or one picture). The zone under the
  pointer lights; the result:

| Page has | Zones | Result |
|---|---|---|
| 1 picture | left / right / top / bottom half | 2 pictures side by side or stacked, the new one on the dropped side |
| 2 side by side | left / middle / right | 3 columns, the new one in that column |
| 2 side by side | 4 corners | that half splits top/bottom: the new picture in the corner, the half's old picture in the other cell |
| 2 stacked | top / middle / bottom | 3 rows |
| 2 stacked | 4 corners | that half splits left/right as above |
| 3 | quadrants | 4-up; the new picture in its quadrant, the other three keep their order |
| 4 | quadrants | the new picture **replaces** that quadrant's picture; the replaced picture becomes its own page right after the 4-up |

  Holding **Option** while dragging switches to the other set of zones (on a side-by-side page: top /
  middle / bottom; on a stacked page: left / middle / right), for when the first set does not offer what
  is wanted.
  Several pages dragged at once get only the insertion line, not page zones (proposal - section 12).
- **Taking pictures out**: right-click > **Break Up** makes each picture its own page, in place. A drag
  that starts **on a picture** of a multi-picture page takes only that picture (to the insertion line,
  another page's zone or Outs); a drag that starts on the margin, gap or caption takes the whole page.
  A page that lost a picture lays itself out again for the pictures left.
- **Delete** (key or menu) moves pages to Outs. Never a file operation.
- **Space** opens the plugin's page preview (the page as drawn); arrow keys move through pages, Esc
  closes. Same in Outs.
- **Undo / Redo** (Cmd-Z / Cmd-Shift-Z) for every change to pages, captions, settings and crops.
- **Missing pictures** (an opened binder whose links are gone): red border, the name, last known
  folder, size and date if known; right-click > **Relink...** (a file; others missing from the same
  folder are looked for there by name).
- **Changed pictures**: a picture edited while in use is drawn again by itself (PhotoLab tells the plugin,
  section 7); **Cmd-R** checks every link (size + date) and redraws what changed.

### Outs

Its own grid (smaller thumbnails, size settable). Pages dragged there or deleted from the binder go
there; they can be dragged back. Outs are saved with the binder's working file but never exported.

## 3. Pages and layout

- **Page**: as BinderDrop's: US Letter landscape (792 x 612 pt), its base template (a copy of
  `StillsPhotoPage_base.idml` in the plugin), its frame widths and caption depth.
- **Single picture**: horizontals as BinderDrop; **verticals are turned** 90 degrees clockwise with the
  caption along the left edge (as BinderDrop), so they take the most room. **Rotate verticals** box (per
  binder, off = upright). Only single verticals are turned.
- **Multi-picture pages**: the area of a full-width horizontal single; pictures upright; equal cells.
- **Gap** between pictures: default **1/8 in** (9 pt, as BinderDrop), settable.
- **Margins** settable; **Leave space for hole punch**: on by default, **1/2 in along the top long
  edge** (the page content moves down / shrinks to keep it clear).
- **Fit or fill**: single-picture pages **fit** (whole picture, no crop); multi-picture pages **fill**
  their cells (cropped to the cell). Changeable per page (right-click and the tools pane) and per picture
  in the crop tool.

## 4. Captions

- **Global caption** (top of the tools pane): text with variables and new lines; default `{filename}`.
  Centred. Font default **Minion Pro Regular 12 pt**; the font chooser sets font, size and Regular / Bold /
  Italic / Bold Italic.
- **Variables**: PhotoLab's own (MetaTemplate: Photo Mechanic's names, `{filename}`, `{filenamebase}`,
  IPTC fields, dates...) plus `{shot}` (section 6), `{jobname}` (the name without its shot) and
  `{page}` / `{pages}`.
- **Override global caption** (per page, a box): that page's global caption is edited on its own
  without changing the rest.
- **Multi-picture pages** have no shot in the caption: where the global caption has `{filename}` (or
  `{filenamebase}`), it becomes the common part of the pictures' names without their shots
  (`20261204_Category_Sub_DSC1234.psd` + `..._DSC1240.psd` -> `20261204_Category_Sub`). A multi-picture
  page has one global and one custom caption (no caption per picture); its global caption can be
  overridden like any page's.
- **Custom caption** (per page; for a picture, its page): its own text, **On new line** (checked: a new
  paragraph under the global caption; unchecked: appended to the global caption's line), **alignment**
  (Center / Left / Right - only when on its own line, a line has one alignment) and
  Regular / Bold / Italic / Bold Italic.
- Captions are drawn with the same font in the grid as in InDesign. Adobe's own fonts (Minion Pro comes
  with Adobe's apps) are registered for the plugin process from Adobe's font folders so the grid can draw
  them; the font list is the fonts InDesign sees (asked once, remembered with its version).

## 5. Settings and presets

- The tools pane's settings (captions, fonts, gap, margins, hole punch, rotate verticals, fit/fill
  defaults, export choices, file name and location) belong to the **binder** and are saved with it.
- **Presets**: any set of them saved under a name and recalled; a default preset for new binders.
  Presets (and the custom layouts) are carried by Export PhotoLab Data.

## 6. Export

- **PDF preset** dropdown: InDesign's PDF export presets (these include the shared Adobe ones that
  Acrobat and the other Adobe apps use, and the user's own .joboptions), plus **Import .joboptions...**
  (InDesign imports it into the shared Adobe settings, so the other Adobe apps see it too). The list is
  remembered so the dropdown works without InDesign running.
- **View PDF** = a second PDF export from InDesign with a **View PDF preset** chosen in its own dropdown
  (for example a preset with lower image resolution and medium JPEG quality). Acrobat's PDF Optimizer is
  not scriptable reliably; a View preset does the same job and the user controls it with a .joboptions.
- **View PDF Settings**: a read-only summary of the chosen preset (compatibility, image resolution and
  compression).
- Boxes: **Indd, IDML, PDF, View PDF**. Buttons: **Export Selected Pages (Combined)** (one file set with
  the selected pages, in binder order), **Export Selected Pages (Individual)** (one file set per page),
  **Export Full Binder**.
- **InDesign**: the newest installed version, or the one picked in the settings. The .indd is in that
  version; the **IDML** opens in every InDesign since CS4 (the lab runs 2018, 2020 and 2024: IDML is how a
  binder reaches the older ones).
- The exported .indd carries InstaBinder's whole binder (pages, captions, crops, settings - not Outs) as
  a document label, so opening it again in InstaBinder gives back exactly what was exported.
- One InDesign conversation per export, with progress and Stop between pages; a failure says what
  happened and that nothing was lost.

### File names

- **File Name** preset: the name of the exported files. Empty: asked at export (PhotoLab's own chooser).
- Binder / combined export: `<name>.indd`, `<name>.idml`, `<name>.pdf`, `<name>_View.pdf`.
- Individual pages: `<name>_<shot>` + the same endings (`<name>_<shot>_View.pdf`). A multi-picture page:
  its pictures' shots joined with `-` in page order (proposal - section 12).
- A name taken by any file of the set: the next revision for the whole set, `_R`, `_RA`, `_RB` ...
  (BinderDrop's rule); never written over.
- **Export location** preset. Empty: the export buttons ask, starting in the folder the pictures come from
  (if they come from several, the first page's picture's folder).

### Shot names

The shot is found in the name without its extension (and without `copy` / `-Edit` tails). Rules, in
order; within a rule the last match in the name wins (the lab's names end with the shot):

1. DJI date names `DJI_<yyyymmddhhmmss>_<nnnn>[_X]`: the date is dropped, the time and number kept
   (`DJI_20261204143012_0007_D` -> `143012_0007_D`; proposal - section 12).
2. A camera shot: a 1-4 character prefix with a letter (`DSC`, `_DSC`, `DSCF`, `IMG`, `_MG`, `IMGP`,
   `SDIM`, `GOPR`, `GX01`, `DJI`, `P`, `PA`, `L100`, `B`, renamed prefixes like `AB2`), an optional `_`
   or `-`, then 4-7 digits (`DSC_1234`, `_DSC1234`, `DSC01234`, `DSCF1234`, `IMG_1234`, `IMG_E1234`,
   `P1234567`, `B0001234`, `AB21234`, `DJI_0042`, `GX010123`). A run of digits that is a date (8 digits
   that read as yyyymmdd, or 6 as hhmmss after one) is never a shot.
3. The last `_`-separated part that has 3 or more digits and is not a date.
4. The last 8 characters of the name.

The plugin's self-test holds a table of invented names for every camera scheme above (the user's
earlier function is the baseline it must beat), run by CI.

## 7. Saving, opening, live links

- **Working file** `<name>.instabinder` (JSON: pages, captions, crops, settings, Outs) saved by itself a
  moment after every change. Where: the export location if set, else the folder of the first page's
  picture. When the export location is set later, the working file moves there.
- **Open**: an `.instabinder`, `.indd` or `.idml` dropped on the plugin's window or chosen with **Open
  Binder...** opens in a new tab. InstaBinder's own .indd/.idml: exact. Others (BinderDrop's, hand-made):
  read as well as possible (1-4 picture frames per page become pages of those layouts; other pages become
  custom-layout pages). An .indd is read through InDesign; an IDML is read directly (zipped XML).
- **Live links**: the plugin asks PhotoLab to watch its pictures (section 8). FSEvents does not report
  changes made by another Mac on a share; PhotoLab's lab change notices do, so the plugin gets both.

## 8. Plugin protocol additions (protocol 4, docs/PROTOCOL.md)

Built in release 1 (alpha.110):

| Method | Notes |
|---|---|
| `host.files.writeState` | the working file: first save {folder, name} a new file under a free name; later saves {path} replace it whole (temporary name, read back, swapped in; no Trash copy per save). `.instabinder` only |
| `host.template.render` | PhotoLab's own variables ({headline}, {datesort}...) worked out per page's first picture; InstaBinder's own ({filename}, {shot}, {jobname}, {page}, {pages}) are worked out in the plugin first |
| `host.template.menu` | the Variables menu, as PhotoLab's windows have it |

Settings and presets: `host.sharedText.write` (`~/Library/Application Support/PhotoLab InstaBinder/settings.json`,
`presets.json`, registered in AppFiles.sharedTools, so Export PhotoLab Data carries them).

Later releases: `host.watch` (release 4: files.changed notices from FSEvents and the lab's change notices -
FSEvents misses other Macs' changes on shares) and a plugin data folder for custom layouts (release 5).
Everything else uses existing requests: `host.picture`, `host.choose`, `host.files.writeNew` (exported
layouts), `host.files.moveTo` (the working file moving), `host.files.trash` (a deleted custom layout).

## 9. Custom layouts

- A scrolling grid of layouts in the tools pane. A single-page .indd or .idml dropped there is imported
  (an .indd through InDesign, kept as IDML in the plugin's folder); a multi-page file gives one layout per
  page. A layout needs at least one non-text frame (a picture slot), else it is refused with a message.
- **Caption frames**: a text frame whose text (or frame name) is `caption` (any capitals) takes the global
  and custom captions; `custom caption` takes the custom caption only.
- A layout whose page size is not the binder's is refused when dropped into the page grid: "This template
  is not the same size as the binder you are making."
- Dragged into the page grid it becomes an empty layout page. A page dropped on one of its slots puts that
  page's picture into the slot (fill) and the page goes away; more slots, more pictures.
- Delete; right-click > **Export...** writes the selected layouts as IDML files into a chosen folder.
- In the crop tool a layout's pictures are only moved and scaled inside their frames.

## 10. Crop tool

A window with the page large and the selected pages in a filmstrip below.

- **Freehand**: drag the crop box's edges (size) or middle (position); edges snap to the picture's edges
  within 3 px.
- **Parametric bar**: picture size (%, scales the picture behind a fixed crop box), crop width, height,
  x, y. Arrows / arrow keys: fine steps; Shift: coarse. **Center Crop**, **Reset** (crop box on the
  picture's edges; on multi-picture pages, the default layout), **Rotate** 90 degrees left / right, OK
  (keeps) and Cancel (drops every change).
- **Multi-picture pages**: every picture with its own crop box; the one being worked on is clear, the
  others dimmed. Moving an edge that borders another picture moves that picture's edge too, keeping the
  gap. Boxes snap to the default layout within 3 px.
- Fit / fill per picture.
- Crops are stored as fractions of the picture, so they do not depend on the preview's size.

## 11. Releases

1. Plugin, page grid, drops, reordering, drop zones, Break Up, Outs, captions with variables, fonts,
   settings + presets, page drawing, page preview, undo, working file, tabs. No InDesign yet.
2. Export through InDesign: presets list and import, View PDF, the three export buttons, names, shots,
   revisions, the binder inside the .indd.
3. Crop tool and rotation.
4. Opening .indd / .idml binders, missing links and Relink, live links (`host.watch`) and Cmd-R.
5. Custom layouts.

Self-tests (plugin's, run in CI): drop-zone results, page geometry against BinderDrop's for single
pages, caption composition, shot names, revision names, working-file round trip.

## 12. Decided with the user (2026-12-04)

- Several pages dragged at once: insertion line only, no page zones.
- File name of an individual multi-picture page: all its shots joined with `-` (`<name>_DSC1234-DSC1240`).
- DJI date names: shot = time + number (`143012_0007_D`).
- Shot names: a letter after the prefix's separator only in an iPhone's edited `IMG_E1234` (otherwise
  `Job_B0001234` would read as the shot `Job_B0001234`). A prefix of 1-4 characters followed by `_` and
  digits is a shot, so `Sub_0042` is one; job parts longer than 4 characters never are.
- Pictures already in a binder (its pages or Outs) are not added a second time by a drop (the status bar
  says how many were left out).

## 13. Release 1 as built (alpha.110)

Plugin `InstaBinder.photolabplugin` (Sources/Plugins/InstaBinder): IBNames (shots, job names, revisions),
IBLayouts (layouts, drop zones, geometry), IBModel (pages, Outs, settings, operations, working file),
IBRender (drawing a page), IBGrid (grid, drags, zones), IBWindow (window, tools, Undo, saving), IBPreview,
IBPictures (host.picture cache), IBStore (settings, presets, fonts, InDesign), IBSelfTest (T-IB-1..10, CI).
Not yet: crop tool (release 3), export (release 2), opening .indd / .idml, Relink, live links (release 4),
custom layouts (release 5). Missing pictures already show red with "Missing: name".

## 14. Release 2 as built (alpha.111): export through InDesign

- IBExport: names (`cleanName`, a page's shots joined with `-`, `freeBase`: the first of name, _R, _RA ...
  for which no file of the set - .indd, .idml, .pdf, _View.pdf - exists), the job per InDesign document
  (`pageJob`: every frame's bounds from IBGeometry, turned verticals, fit / fill; the caption as paragraphs
  with alignment and runs with family, style, size) and IBExporter (one document per set, Stop between
  documents, failures reported and the rest made). IBInDesignMac runs the engine through osascript
  (BinderDrop's way: the job inside the script, the result as its value; no job files).
- Resources/ib_engine.jsx: actions ping, preset_info, import_preset, export. Export opens the plugin's
  copy of BinderDrop's base page (InstaBinderPage_base.idml, US Letter landscape), adds a page per binder
  page, places pictures at the given bounds (turned clockwise where asked, fitted or filling), captions with
  the "Center Labels" paragraph style and the fonts asked for (a family's Regular / Bold / Italic / Bold
  Italic found by the names fonts use; a font InDesign lacks is reported), labels each page (ib_id) and the
  document (`instabinder`: the binder as JSON, for release 4), then PDF, View PDF, IDML, and the .indd last.
  It refuses any output that exists (nothing is written over).
- Before InDesign is asked: pictures that are missing stop the export (listed); picture shapes not known
  yet are asked of PhotoLab (host.picture, 256 px); PhotoLab's variables are worked out (host.template.render).
- PDF presets: the menus show InDesign's list once asked (Refresh List from InDesign, kept in settings.json);
  before that InDesign's own presets and the .joboptions files in the shared Adobe PDF settings folders.
  Import .joboptions... (InDesign imports it into the shared Adobe settings and it is chosen).
  View PDF Settings... shows both presets' main settings read from InDesign.
- File Name and Export Location belong to the binder (in its working file, not in presets). Choosing an
  Export Location moves the working file there (host.files.moveTo). Empty: asked when exporting (both at
  once with PhotoLab's save chooser; the location starts in the pictures' folder).
- Several InDesign versions on a Mac: a menu in the Export section (remembered per Mac); the newest by default.
- Self-test T-IB-11..14 (names, revisions, the job, a whole export with a stand-in InDesign).

## 15. Release 3 as built (alpha.112): the crop tool

- Model: `IBPage.crops` by picture - `.single(box, scale)` on a one-picture page (the crop box in fractions
  of the picture as turned; the picture's size behind it, scaled about its centre), `.multi(frame, image)` on
  a multi-picture page (the frame and where the whole picture lies, page points). A change of a page's
  pictures or layout (drops, taking out, Break Up) drops its crops; moving pages keeps them.
  `IBState.turns`: quarter turns clockwise by picture (Rotate), kept wherever the picture goes. Both in the
  working file.
- One geometry: `IBGeometry.page(page, settings:, aspect:, turns:)`. A cropped single picture is laid out
  by the shape of the part that shows (a turned or cropped picture can change from horizontal to vertical:
  the page turns it then); each slot has the frame, where the whole picture lies, and its quarter turns.
  The grid, the preview, the crop tool's filmstrip and the export all use it.
- Export: the engine places each picture turned by its quarters, fitted into where the whole picture lies,
  then sets the frame to its own bounds (the frame crops, the picture stays) - so InDesign shows what the
  grid shows, cropped or not.
- The crop tool (IBCropTool): opened with Crop Tool... (tools pane) or right-click > Crop for the selected
  pages; works on copies; OK is one Undo step ("Crop"), Cancel drops everything. Pages changed meanwhile
  (other pictures or layout) keep their own state.
- Not in this release: crops on custom layouts (release 5: position and scale only).
- Self-test T-IB-15 (crop and turn geometry; crops kept on moves, dropped on a new layout); T-IB-9 now
  round-trips crops and turns; T-IB-13 checks the frames' picture bounds and quarter turns.

## 16. Release 4 as built (alpha.113): opening binders, links

- Open Binder... (or a drop) takes `.instabinder`, `.indd` and `.idml`. InstaBinder's own exports carry the
  binder as their "instabinder" label: from an IDML it is read without InDesign (IBImport.idmlLabel: unzip -p
  designmap.xml, nothing written); from an .indd InDesign reads it (engine action "read"; a document the user
  has open is read as it is and left open). Other binders (BinderDrop's, hand-made) are rebuilt: pages with
  1-4 picture frames in the layout they stand in (side by side, stacked, three in a row, big + two, 2 x 2),
  their text kept as the page's own caption; pages with no picture or more than 4 are left out (said so).
  The opened binder's File Name and Export Location are the opened file's; its working file is made there.
- Missing pictures: red, "Missing: name"; the Page line in the tools says which and where they were.
  Right-click > Relink...: choose where the first missing one is now; every other missing picture of the
  binder found in that folder under its name follows (crops and turns follow). One Undo step.
- Changed pictures: PhotoLab watches every picture of the open binders (host.watch, PluginWatch.swift) and
  sends `files.changed`; those are read again and redrawn. Binder > Check Links (Cmd-R) looks at every
  picture's size and date (what PhotoLab cannot see: another Mac's changes outside PhotoLab).
- Self-test T-IB-16 (label from an IDML made in CI, rebuilt layouts, Relink).

## 17. Release 5 as built (alpha.114): custom layouts

- Library: ~/Library/Application Support/PhotoLab InstaBinder/Layouts, per layout `<id>.idml`, `<id>.jpg`,
  `<id>.json`, all written by InDesign (engine action "import_layouts", told the exact files; nothing written
  over). Each page of a dropped .indd / .idml with at least one empty non-text frame becomes a layout: its
  empty frames are the picture slots (labelled `ib_slot` in reading order), a text frame whose text or name
  is "caption" takes the global caption (and the custom one when there is no "custom caption" frame),
  "custom caption" the custom caption (labelled `ib_caption`). Frames holding a picture, lines and other
  text are the layout's decoration: in its preview (drawn under the page in the grid) and in its IDML.
  Pages without an empty frame are left out (said so). Deleting: the three files to the Trash through
  PhotoLab. Export to a Folder...: copied through PhotoLab. Export PhotoLab Data carries the folder
  (AppFiles.sharedToolFolders; brought in on another Mac only where it has no file of that name).
- Pages: a layout dragged from the shelf into the binder is an empty page of it - only a US Letter
  landscape layout ("This template is not the same size as the binder you are making." otherwise; the shelf
  marks such layouts orange). The page keeps a copy of the layout's slots and caption boxes (IBCustomRef),
  so it keeps its shape if the layout leaves the library. Pictures are dragged (as pages or out of other
  pages) onto a slot (lit; a taken slot's picture gets its own page right after). Taking a picture out
  empties its slot; Break Up empties every slot into pages after it. Pictures fill their slots; the crop
  tool only moves and scales them.
- Export: InDesign brings the layout's spread into the binder from the library's IDML, places each picture
  into its labelled slot (turned, then at the bounds drawn) and fills the caption frames.
- Self-test T-IB-17.

## 18. After the user's first test (alpha.115)

- Tools pane: sections that open and close (Captions, Layout, Custom Layouts, Presets, Export), closed at first,
  remembered per Mac. Nothing in it widens the pane: long texts are cut short (full text as a tooltip).
- Grid: the picture's name under the pointer at once; a search bar (file names and captions) with previous /
  next match. Footer: Stay on top (on: above every window; off: PhotoLab's usual plugin behaviour).
- File Name filled with the job's name when the first pictures arrive (editable).
- Export queue: exports wait their turn (shown under the Export section; Stop ends the running one after its
  current document and drops the waiting ones; Clear Finished). Selected pages combined: `name_p1-p8`
  (gaps: `name_p1-p3_p7`); individual pages keep `name_<shot>`.
- Space preview: host.picture `preview: true` - PhotoLab's saved screen-size preview, else a full read only for
  files on local disks or up to 80 MB; never a big Photoshop file pulled over a share for a preview.
- Spelling (Captions > Check Spelling...): macOS's spelling checker, American English; Change (Return),
  Ignore, Ignore All (this round), Learn (InstaBinder's own list, Learned Words... to manage), previous / next;
  at the end "All words were checked. Starting from the beginning.", nothing left: "All Clear".
- Custom layouts: oval and polygon slots drawn in their shape (polygon corners; curves straight).
- Plugin windows in a dark theme use the system's dark appearance (10.14+) - text fields were drawn light.

## 19. The user's second notes (alpha.117)

- **Stay on top** off now means an ordinary window (before, it kept the usual plugin rule: above PhotoLab's
  windows while PhotoLab is in front, so switching it changed nothing over PhotoLab). On: above every window.
- **Dragging pages**: a 32-point picture under the pointer (several pages: stacked a little apart), so drop lines
  and zones stay visible.
- **Numbered custom captions**: text frames named or reading "custom caption 1", "custom caption 2"... in a custom
  layout (up to 20). Import labels them `ib_caption` = `custom<n>` and records their boxes (`numbered` in the
  layout's description, `[0,0,0,0]` for a missing number). The tools show one field per number for the selected
  custom page(s) (same layout), each with its own alignment and style; variables work as in the other captions.
  The export fills each frame by its number. The plain "custom caption" box works as before.
- **Placeholders and Markers** (a tools section): a text, a colour (white, red, green, blue, cyan, magenta,
  yellow, grey, black - one swatch row used everywhere) and, for placeholders, Horizontal / Vertical; two boxes to
  drag into the binder. The values are remembered (settings.json).
- **Placeholder**: a picture still to come. Its "path" is `ibph:` + base64url JSON (id, text, colour, vertical), so
  every page operation (zones, splits, custom slots, Outs, Undo, the working file) treats it as a picture; it is
  never read, watched or reported missing; its aspect is 3:2 or 2:3 (upright ones turn like real verticals). Drawn
  and exported as a frame filled with its colour and its text as large as fits (the caption font, Bold, centred;
  white text on dark colours). `{filename}` etc. on its page give its text. A real picture (from the binder or
  dropped from PhotoLab) dropped on it takes its place (zone `replace`); the placeholder simply goes. A page with a
  placeholder has a thin double edge in the grid (screen only).
- **Marker**: a page with no pictures (`IBPage.marker`): 50 % of its colour, a thick dashed edge, its text. Goes only
  between pages (insertion line), takes no drops, is not counted ({page}, {pages}, `_p1-p8`, the status, the
  spelling places), not searched, not exported (the exporter drops it; the saved binder label keeps it). Delete
  removes it (nothing goes to Outs).
- **Highlight**: right-click a picture > Highlight... (or Change Highlight...): a text and a colour (the last ones are
  offered, also after a restart). `IBState.highlights[path]`, so it follows the picture. Drawn and exported as a 25 %
  wash of the colour, a thick edge and the text as large as fits (thin outline for contrast; turned with the
  picture). Remove Highlight in the same menu. A picture dropped on a highlighted one replaces it: the old picture
  goes to Outs (nothing lost) and the highlight goes. The page gets a thick edge of the colour in the grid (screen only).
- **Spelling: clean pages.** A page stores the caption text the spelling checker last went past
  (`spellChecked`; the global caption: `globalSpellChecked`). It is clean while its text is unchanged; any edit makes
  it dirty. A page without text is clean.
- **Preflight** (every Export button): unhandled highlights and placeholders on the pages to export, missing links
  (looked for off the main thread) and spelling - dirty captions are checked (their words are typos), clean ones
  are not re-judged (their flagged words are the "ignored word spellings"; learned words never count). Three
  messages: "This export has: ..." (Export Anyway / Cancel), "Preflight pass with notes: no highlights / no
  placeholders / N ignored word spellings: ... / no missing links", "Preflight pass, all clean." (Export / Cancel).
  Exporting with missing pictures leaves their frames empty (InDesign notes each); before, missing pictures
  stopped the export.
- Self-tests T-IB-20..25.

## 20. Third notes (alpha.119)

- Double-clicking an .instabinder (PhotoLab or Finder) opens it in InstaBinder: the manifest's `"opens":
  ["instabinder"]`, PhotoLab's document type `com.smp.photolab.instabinder` (Owner), and `open` in `run`'s inputs
  (docs/PROTOCOL.md). An already open binder becomes the front tab.
- Delete (`IBState.delete`): markers and pages of nothing but placeholders are removed; placeholders leave other
  pages, which go to Outs; in Outs only placeholder pages and markers can be deleted. Dragging into Outs is unchanged.
- Placeholders and Markers: wrapping explanations (`IBWrapLabel`), the boxes named underneath with a divider.
- Highlight...: four-line text box; the text may have several lines (grid, preview and export fit them).
- T-IB-26.
- Shared binders: built in alpha.120 (section 21).

## 21. Several people on one binder (alpha.120)

Decided with the user 2026-12-05: one writer per binder, the others send it their changes; no locks, no
database, no server.

- **The room.** A binder on a share, opened with the Lab Network on, joins PhotoLab's room for that file
  (host.room.join; PhotoLab's PluginRooms asks the other PhotoLabs, docs/PROTOCOL.md). A binder on the Mac's own
  disk, or with the Lab Network off, is not shared (the status line says why).
- **The writer** is the member in the room longest (`since`; ties: the smaller Mac id) - every Mac works it out
  the same way, nothing is voted. Only the writer saves. When it leaves (closes, quits: it saves first, its
  "editing" stamp cleared, and tells the others the save's stamp; or its Mac goes silent for 15 s) the next
  member becomes the writer, sends everyone its binder as a new revision and saves.
- **Changes.** A change on another Mac is sent (0.25 s after it) to the writer as that Mac's whole binder (content
  only) plus the revision it was made on. The writer merges (IBMerge): what that Mac changed since that revision
  is applied to the writer's binder - values in dictionaries one by one, pages by id (added, removed, moved;
  the order of the side that reordered). A value both changed differently: the writer's stays (it was first),
  the other Mac gets "X changed the same ... at the same time, so your change was not applied." (who: the Mac
  that changed that place last, remembered by the writer). Then a new revision goes to everyone. A Mac with
  changes the writer hasn't taken yet keeps them on top of what it receives. A change made on a revision the
  writer no longer holds (40 kept): the writer sends its binder and asks for the change again.
- **Undo** on a shared binder is a merge too: this Mac's change taken back from the current binder; what others
  changed since stays.
- **Pictures** travel as "lab:" names ({host, share, rel}) and each Mac maps them to its own mounts
  (host.paths.lab / host.paths.local); a picture on a share a Mac doesn't have keeps its name there (missing).
- **Who is where**: each Mac sends its selected pages (0.3 s after a change); the grid shows a tag per Mac.
- **Safety without the network.** The file carries a stamp per save (`saveID`) and the writer's {id, name, at}
  (`editing`). Opening a binder whose `editing` names a Mac not in the room: "... is open on X" - Open Read Only
  (not in the room) or Edit Anyway (X crashed or slept). Before every save the writer reads the file's stamp:
  one it never heard of (not its own, not the one it opened, not one a writer told it) means a Mac it can't
  reach saved it - it stops saving (read only) and offers Save a Copy (its version as "<name> (<Mac>)").
  Followers never save. Messages ask "Did you enable your Lab Network?".
- Self-tests T-IB-27 (merge), T-IB-28 (writer, names, stamps).
- alpha.121: a binder in a folder a Mac shares itself (its own disk or an attached drive): that Mac names the file
  and its pictures by the share (PluginRooms.labPath / localPath: mounted shares first, then this Mac's shared
  folders, known whenever the lab network is on), so it meets the Macs that open the same file over SMB.

## 22. Notes of 2026-12-07 (alpha.128)

- Drops: `IBNames.alphabetical` (file name, `localizedStandardCompare`, then the path) for every batch of files.
- Per-photo captions: `IBPage.shotCaptions` (per page) and `shots` (picture path -> text). Only pages of 2-4
  pictures (not custom layouts, not markers). The geometry takes each cell's bottom strip (the caption depth, at
  most a quarter of the block) for that picture's caption (`IBPageGeo.shotCaps`); texts use the custom caption's
  alignment and style and each photo's own variables; exported as text frames under the pictures
  ("shotCaptions" in the job). Toggling clears the page's crops (the frames change).
- Shared binders: `IBMerge.changedPaths` reports a new order of pages; the writer applies a merge whenever it
  differs from its binder (before, a reorder alone was dropped).
- Take control: `IBShare.control`, decided by the writer (first come; `control` messages), sent with every
  version; other Macs are read only (`IBDoc.controlLock`; the writer still merges and saves the controlling Mac's
  changes; others' edits are rejected with "X has taken control..."). Cleared when that Mac leaves.
- Grid: 1.7 times the space between pages.
- Crop tool: an UndoManager of its own (snapshots of the pages and turns per change; Cmd-Z / Shift-Cmd-Z), picture
  handles (`.scale`: single pages change scale and box so the opposite point stays put on the picture; multi pages
  scale the picture rectangle about it), `IBDrag` (Shift / Option for resize, 45-degree moves, scale factor),
  grouped W/H and X/Y with padlocks (`applyLinked`).
- Verticals: compared with the lab's AwesomeBinder5 script - the same layout (turned clockwise, caption turned in a
  strip just left of the picture, page height). The user saw it work for some files and not others: a preview that
  came without its rotation made the picture measure as a horizontal (horizontal layout, the sideways preview
  looking "turned"). PhotoLab's host.picture now checks the preview against the file's displayed shape
  (ImageMeta.displayShape: pixel size + orientation, a RAW's sidecar first) and turns it as the file says
  (ImageMeta.matchingOrientation; only for orientations 5-8). T-PHOTO-115.
- Self-tests T-IB-29, T-IB-30.

## 23. Export progress and Live Binder (alpha.133, user)

- **Progress bar.** While an export runs, the status bar (bottom left, always visible) shows a bar, the percentage,
  how many exports wait and which one runs. InDesign makes a document in one go, so within a document the bar is an
  estimate: its pages times this Mac's pace (seconds per page, learned from every document made and kept in
  settings.json), never past 95 % of that document until InDesign has finished it (IBProgress, T-IB-31).
- **Live Binder** (BinderDrop's Live Binder in InstaBinder). The Live Binder button (top right) sets up the binder
  shown: a source folder, a destination folder, the wait (seconds a picture must stay unchanged; default 5) and
  whether the folders inside the source are watched. A bar under the search bar then has Start (Resume), Pause, Stop
  and Settings and says what it is doing.
  - Start takes the pictures already in the source as the starting point; only pictures that arrive afterwards become
    pages. Pause keeps watching but adds nothing until Resume; Stop ends it (the next Start takes a new starting
    point). The set-up and the exported PDFs are kept in the .instabinder file; Live Binder does not start by itself.
  - A picture is used once it is complete (BinderDrop's check): the same size, date and file for the wait, its date at
    least that old, not empty, and a JPEG ending in FFD9, a PNG with its IEND, a TIFF whose directory is inside the
    file (after a minute it is used anyway). Hidden files, "z_" folders and the destination are never read.
  - A new picture becomes a page at the end of the binder (one Undo step) and its PDF is exported at once, PDF only,
    into the destination: "<File Name>_<shots>.pdf", through the export queue (never over another file).
  - A page whose Live PDF exists and that is edited afterwards (caption, crop, layout, pictures, turns, highlights,
    the binder's settings; a page number only where a caption uses {page}), or whose picture changes in the source
    folder, shows the Apply button (top right, with the number of pages). Apply exports their new PDFs with the next
    revision ending (_R, _RA, _RB ...; BinderDrop's names) and, once each is made, moves the PDF it replaces into
    "z_Previous Versions" beside it through PhotoLab (host.files.moveTo; never over a file). A failed export keeps
    the earlier PDF and Apply stays offered.
- alpha.135 (user's first test): the top bar's buttons are New Binder, Live Binder, Open Binder, Close Binder, right-
  aligned and outlined (IBOutlineButton, IBTopBar); each tab has an X asking Close Binder / Cancel Binder (closed
  unsaved, its working file into the Trash through host.files.trash; not for a binder other Macs have open) / Keep
  Open; Live Binder's folders are chosen with the dialog's own buttons (a chooser opened from inside a modal dialog
  never came up); the progress bar is InstaBinder's own view (IBProgressView) in the status bar and in the Export
  section, held at 100 % for 4 seconds after an export. T-IB-32..34 draw them off screen.
- alpha.136 (user): tabs as wide as their names, shrinking equally only when they don't fit (IBTabStrip.fit); Apply
  plans with IBLive.plan (combined pictures: fresh PDF, single PDFs into z_Previous Versions after it is made; spilled
  pictures get their own; pages gone: PDF retired); closing a Live Binder offers the combined PDF / View PDF / InDesign
  / IDML into its destination; the engine makes InDesign's pasteboard large before placing pictures (a fill into a
  wide frame reached past the 1-inch default) and falls back to fill-and-centre; layout names are decoded (File.decode).
- alpha.142 (user): Live Binder rebuilds the combined "<File Name>.indd" + ".pdf" 20 s after the last new picture and
  right after Apply (the replaced pair into z_Previous Versions, the new pair renamed to the stable name); Resume on
  reopening a binder that was watching (lists the pictures that arrived meanwhile; "known" and "running" in its live
  block); Live exports show no dialogs; folders checked off the main thread.

## 24. Caption presets, PDF presets (alpha.165, user)

- **Caption presets**: a dropdown beside Variables above the Global Caption. Picking one fills the global caption with
  the preset's start text and gives the binder a copy of its steps; every page then runs the steps on its caption after
  the variables (PhotoLab works it out: `host.template.render` with `steps`). Steps are Find and Replace pairs as in
  PhotoLab's Find and Replace: variables allowed in both (worked out per page; InstaBinder's own - {filename}, {shot},
  {jobname}, {page}, {pages} - in the plugin, the rest by PhotoLab; in a regex a value is taken literally), Regex, Match
  case. Editing the caption text keeps the steps (the dropdown shows "(edited)"); No Preset drops them. A page with
  Override global caption gets no steps. The binder keeps its copy (a preset changed or deleted later does not change it
  until it is picked again).
- Built in (read-only, Duplicate to change): File Name ({filename}), File Name without extension ({filenamebase}), File
  Name Without Datesort and Elvis ID ({filenamebase}, then: a leading 8-digit date with its separators; a trailing
  22-character Elvis id - letters and digits with a capital, a small letter and a digit - after _ - or a space; the
  separators left at either end).
- **Manage Presets...** (the dropdown's last item): the list (built in, then the lab's), name, start text with a
  Variables menu, steps with Regex / Match case / up / down / remove, Try on Selected Page. Changes are kept 0.8 s after
  typing stops, through PhotoLab (`host.lab.shared.put`, collection `instabinder.captions`): the same presets on every
  Mac of the lab network, carried by Export PhotoLab Data (imported one by one).
- **PDF presets are each Mac's own** (InDesign and Acrobat can't use another Mac's: an engine error). The list
  InstaBinder remembers is marked with the Mac it was made on and not used on another. Exporting a binder whose PDF or
  View PDF preset is not on this Mac asks first: Use This Mac's Defaults / Export Anyway / Cancel (Live Binder uses the
  defaults without asking). Export PhotoLab Data carries this Mac's .joboptions (~/Library/Application Support/Adobe/
  Adobe PDF/Settings); Import offers each one: bring it in, keep this Mac's, or keep both.
- Self-test T-IB-38.

## 25. The full binder without InDesign (alpha.166, user)

The user: "the automatic upkeep of the full binder will at times block the individual exports, and those shouldn't be
delayed ever". Decided with the user (2026-12-13): IDML made by InDesign per page and joined by InstaBinder; the live
combined files replace their previous version (to the Trash); no View PDF in Live Binder.

- **Page exports** (liveExport) also save the page's IDML into "<destination>/z_InstaBinder IDML" (IBOutputs.idmlFolder;
  the name is the PDF's, free in both folders; the folder is made through PhotoLab before the first export - if it
  can't be, pages are exported without IDMLs, W-IB-9). The record keeps it (IBLiveRecord.idml); a revision's old IDML
  goes to the Trash.
- **The combined files** (liveCombined, 20 s after the last page export or a retiring Apply; one at a time on their own
  queue, a request meanwhile makes them again afterwards): `host.pdf.combine` (new: `replace`) puts the pages' current
  PDFs together as "<File Name>.pdf"; IBIDML.merge joins their IDMLs (the first page's package is the base; every
  later page's spread and stories get new ids, its layer / master page / section references point at the base's by
  name, its new colours, paragraph / character / object styles and fonts are added; the designmap lists every spread
  and story, the section and the preferences count the pages, the document's "instabinder" label holds the binder) and
  PhotoLab writes it as "<File Name>.idml" (`host.files.writeNew`, replace). The pages' IDMLs are kept in memory while
  unchanged (IBIDMLPages; identical parts once). Nothing waits for InDesign.
- **Make Combined Binder**: the combined files now, then an InDesign job ("save_idml": open the IDML, save as .indd under
  a free name); the .indd it replaces goes into z_Previous Versions and the new one takes "<File Name>.indd".
- **The export queue** runs a waiting Live page export before anything else.
- IBZip: zip read (stored / deflated) and write (mimetype first, stored) in memory with Apple's Compression framework.
- Self-test T-IB-39 (zip round trip; two one-page IDMLs with the same ids joined).
