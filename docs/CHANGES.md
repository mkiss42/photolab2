# Changes

## 1.0.0-alpha.174 — Ejecting drives; Cmd-E; Finder's Trash; a crash when drives come and go

- **Fixed: PhotoLab could stop unexpectedly while a drive was connected or ejected** (crash report, signal 6 in
  getmntinfo). The list of mounted volumes was read through a macOS call that is not safe from two threads at once;
  each reading now has its own buffer.
- **Ejecting a drive PhotoLab has shown** (user): before a volume goes, PhotoLab leaves it and closes its files there -
  now also when Finder or another app ejects it (Disk Arbitration asks PhotoLab first). Found on the way: a PDF stayed
  open after its preview was closed; picture details of a folder were read to the end after going to a folder without
  pictures; a reader pushed out of the shared ones could stay open. A busy drive is tried again for a few seconds,
  never forced. If it still can't be ejected, the message names the app using it, and the log lists what PhotoLab
  has open there (W-EJECT-1).
- **Cmd-E ejects** (user; File menu and right-click): the selected volumes or, with nothing selected, the one whose
  top folder is shown.
- **Files trashed on an external drive and Finder's Trash** (user): they were in the drive's own Trash folder, but
  Finder's Trash looked empty and could not be emptied. Finder is now told that folder changed. To be confirmed on a
  lab Mac.
- Self-tests T-PHOTO-124, T-PHOTO-125.

**Test (5 minutes):**
1. A USB drive: browse it in List and Contact Sheet, preview a picture and a PDF, close the preview. Eject in Finder.
2. The same, ejected with the sidebar's button, then with Cmd-E on the drive.
3. Eject while a big folder's thumbnails are still loading.
4. Start a copy from the drive and eject: refused, the copy goes on.
5. With two or three drives, plug in and eject a few times in a row: no crash.
6. With Finder's Trash empty, trash a test file on the USB drive in PhotoLab: it shows in Finder's Trash. Cmd-Z puts
   it back.
7. Steps 1, 2 and 6 on the Intel Mac (10.13) and an Apple Silicon Mac.

## 1.0.0-alpha.173 — Goodbye Drill: starred raws count as good, like selects

- **Test on Finished Jobs: every starred raw is a known good shot** (user), whatever the number of stars: it was picked
  on a first pass. On a drive the stars are read from the raws and their sidecars, in Elvis from Elvis's Rating. The
  report has a STARRED column beside SELECTS, and its last line counts both. No setting: always on.
- Training jobs keep the faces of the starred raws as good examples too.
- The selects folder may be left empty: the stars alone say what is good.
- A shot marked bad (colour class or Teach) stays bad when it is starred or selected; the report says how many there
  were, so they can be looked at again. "No star" is never counted as bad.
- Self-tests T-FACE-54, T-FACE-55, T-ELVIS-93.

**Test (3 minutes):**
1. Test Goodbye Drill on Finished Jobs with a small job on a drive that has stars in 01 Raws: the numbers after the
   slash in SELECTS and STARRED add up to its starred and selected shots with a readable picture (a shot that is both
   counts as a select).
2. The same with a job in Elvis.
3. Intel Mac (10.13): step 1.

## 1.0.0-alpha.172 — Goodbye Drill: test it on finished jobs, teach it good and bad

The first step of a new Goodbye Drill (PLAN.md, Decision Log 2026-12-22). It does not find more bad shots yet: it
measures the drill, and collects the good and bad faces the next step learns from.

- **Faces > Test Goodbye Drill on Finished Jobs** (user): runs the drill, as set in its window, over jobs whose selects
  are known. Every select it would mark is a proven mistake. The report counts them rule by rule, the marked bad
  shots found, and what other eye limits would do for heads straight on and turned. Short, no names or paths (to
  retype), Copy Report; the good shots it would mark are listed beside it (double-click shows one). Nothing is marked
  or changed.
  - A job = its raws and its selects, on a drive (Add Folder of Jobs finds every "01 Raws" + "02 Selects") or in Elvis
    (its 1600 px previews; never an original, nothing restored from tape, nothing written).
  - Selects are found again by the camera's number in the name (_DSC1234, DJI_1234 ...), whatever is before or after
    it; where a number comes twice, by the capture time. "Not selected" is never counted as bad.
  - A job is for Training or for the Exam. Training jobs also give their known faces to the examples; exam jobs don't.
  - The pictures read are remembered until PhotoLab quits: a second run with other settings takes seconds.
- **Faces > Teach Goodbye Drill**, and right-click (also in Elvis): the selected pictures are Bad Eyes (shut or looking
  down), Bad Face (mid-word, distorted) or Good. The speaker's face (the biggest) is kept in PhotoLab's own folder; a
  "Drill: ..." badge shows on the thumbnail. Nothing is written to the pictures or to Elvis. In the test, three colour
  classes in the raws can say the same.
- **Unmark is now "Unmark: It's Good"**: the face of a false alarm is also saved as a good example (also when the drill
  only lists).
- **"Unusual for that person" is off** (once, also where it was saved as on; it can be ticked again). It asks whether a
  face is rare, not whether it is bad: smiles, talking and turned heads at a lectern were marked.
- The old trainings are unchanged (right-click: Add Bad Shots to a Training). Export PhotoLab Data takes the taught
  faces along; Import adds those the Mac doesn't have.
- Fixed: a double-click in the Goodbye Drill's list now also selects the picture.
- Self-tests T-FACE-50..54, T-ELVIS-93.

**Test (5 minutes, plus the time to read a job):**
1. Goodbye Drill window: "Unusual for that person" is not ticked.
2. Faces > Teach Goodbye Drill. Select two pictures of a speaker, Bad Face: the badge shows, the count goes up. Remove
   Mark: both go. The same with one picture in an Elvis folder.
3. Faces > Test Goodbye Drill on Finished Jobs: Add Folder of Jobs on a folder with one small finished job (or raws and
   selects by hand), choose the colour classes if you marked raws, Run Test: the report's SELECTS line fits the job.
   Change the eye limit in the Goodbye Drill window, Run Test again: done in seconds.
4. One job from Elvis: raws and selects with "In Elvis...", Run Test.
5. Intel Mac (10.13): steps 2 and 3.

## 1.0.0-alpha.171 — Elvis uploads: keep the upload speed; a yellow outline while a limit is on

- **Settings > Elvis: "Keep the upload speed"** (user, off at first): each new upload starts with the pause between
  files and the speed limit last set with an upload's gear button (e.g. 6000 ms and 500 Mbps, again and again).
  Off: every upload starts with no limit, as before. The gear dialog says which applies.
- **A pulsing yellow outline around an upload's progress bar** (user) while a pause or a speed limit is on - so a
  limit isn't left on by accident. Its tooltip says why; it goes when both are 0 or the upload ends.
- File Router (its own per-route pace) is unchanged.

**Test (3 minutes):**
1. Start an upload to a test folder in Elvis, set a pause with the gear button: the yellow outline pulses. Set both
   to 0: it stops.
2. Settings > Elvis: tick "Keep the upload speed". Upload, set 6000 ms and 500 Mbps; start another upload: it starts
   with them (and the outline). Untick: the next upload starts with no limit.
3. Intel Mac (10.13): step 1.

## 1.0.0-alpha.170 — Turnover: 3-star selects, two fields no longer required, the Basics Photo Package keeps the name

- **No 3-star pictures in 02 Selects** (user): Turnover's check now says so, and it must be fixed (it can't be
  confirmed away): the Basics points and the paperwork count the 3-star selects. It tells you to give the selected
  shots 3 stars in PhotoLab (02 Selects, select, press 3) and Rescan. One 3-star picture is enough.
- **Contact Web URLs and World Region are not checked any more** (user), in Turnover and File Router, for every job -
  not required, and a #####FILL##### left in them doesn't count either (also in routes saved with them).
- **Basics Dashboard** (user): Save entry empties the Description, and Shots in the Can and Photo Package share it - so
  the Photo Package lost the job name. Now switching to the type not saved yet fills the name in again (and the points
  for Shots in the Can), once per type. Fill Again starts over.
- Tutorial: the practice selects carry 3 stars (practice folder 3; an older one is made again).
- Self-tests T-TQC-29, T-FR-29.

**Test (5 minutes):**
1. Turnover on a test job whose 02 Selects has no 3-star picture: "No 3-star pictures" in the list; give one 3 stars
   in PhotoLab, Rescan: gone.
2. A test job with Contact Web URLs and World Region empty: neither is listed as empty (Turnover), and File Router
   routes it.
3. Turnover's Add to Basics Dashboard: Save entry (Shots in the Can), click Photo Package: the job name is there;
   Save entry.
4. Intel Mac (10.13): step 3.

## 1.0.0-alpha.169 — The tutorial, after the first run-through (user's notes)

- **Menu bar steps:** an arrow under the menu's name, pointing up (no box), where the name really is (read from the
  menu bar; estimated only if macOS doesn't say).
- **The bubble stays put when a step is done** ("Nice!" where it was) instead of jumping out of the window.
- **The bubble never covers a window you are using** (AI Search, Edit Metadata, Ingest, the Plugins popover, a plugin's
  window...): it goes beside it; with no room, it folds into a small "Tutorial step" tab at the right edge (click to see
  it). It can be dragged anywhere (it stays there until the next step), and Hide folds it away. In the Settings lesson
  it sits on the left, pointing right.
- **New lesson 2, Working with panes:** Split Right (side by side), Split Down (one above the other), a folder per
  pane, copying between panes, resizing (and the dot where lines meet), closing panes.
- **New lesson: InstaBinder** (pages, two on a page, order, Outs; Export kept for real jobs).
- **Removed:** Faces (not ready yet) and "On your own". 14 lessons.
- **RAW + JPEG lesson** works with "one row" off: it is on for the lesson and put back after.
- Close windows: "Cmd-W (or its close button)" - not "the red button".
- **Rename lesson:** first choose Rename by "Format (name + number)" (it opens on Replace Text).
- **Ingest lesson:** starts with the job's IPTC template (Metadata Template, a practice preset for the standard
  fields, then Supp Cats, Headline and Caption typed in), then Ingest with "Also copy to" ticked and Backup Drive
  chosen, Metadata = the template; checks the copies and that the pictures carry the caption. Your own Metadata
  Template is kept aside meanwhile and put back when the lesson ends (also after a quit).
- **Backup Drive** is in the sidebar during the tutorial (with a drive icon).
- **Practice folder 2:** "01 Raws" with every shot as NEF + JPG + XMP sidecar, "02 Selects" with three pictures,
  "03 Paperwork" (the call sheet); every picture has all the standard IPTC fields filled (made-up, plainly spelled)
  so Turnover's check passes - except one select whose Headline is empty on purpose: the Plugins lesson has Turnover
  find it and you fix it with Edit Metadata. The copy exercise puts Notes.txt in 03 Paperwork, not in the selects.
  A practice folder made by alpha.168 is put in the Trash and made again the first time.

**Test (5 minutes):**
1. Help > PhotoLab Tutorial > lesson 1, steps 5-6: an arrow under Go, then under File, at the right place.
2. Do a step: "Nice!" appears where the bubble is, no jump.
3. Lesson 9 (Finding things), AI Search step: open AI Search - the bubble moves beside it or folds into the tab.
   Drag the bubble somewhere: it stays.
4. Lesson 12: Turnover on the Gala job shows only the empty Headline; fix it as the bubble says.
5. Intel Mac (10.13): steps 1-3.

## 1.0.0-alpha.168 — Several pictures in the preview at once; the PhotoLab Tutorial

**Preview grid (user).** Several items selected in the list and Space: all of them together in the preview window -
2 side by side, 3-4 as 2 x 2, 5-6 as 3 x 2, each as big as the window allows, the name under each. More than 6: the
tiles keep the 6-up size and the grid scrolls. Arrow keys move the frame; Return (or a double-click) shows one
on its own, the arrows then go through the selected ones, Escape goes back to the grid. Folders are left out; File Info
makes room while the grid shows. The Contact Sheet keeps its one-at-a-time range (alpha.93).

**PhotoLab Tutorial (user, Help > PhotoLab Tutorial).** 14 short lessons for someone new: finding your way, looking at
files, file basics, RAW + JPEG pairs, stars and colour classes, captions, many files at once, finding things, ingest,
faces, Archives and Elvis, plugins, Settings (simply), and a last job on your own.
- A speech bubble grows out of the button, file or menu a step is about; an orange outline pulses where to click.
  Each step is a small task PhotoLab checks (the file really renamed, the view really switched): "Nice!", next step.
  Stuck for 20 seconds: Show Me gives a hint. Back, Skip, Pause (a small pill: Continue / End Tutorial), Lessons.
- The lesson list ticks off what's done; Continue goes on where you left off; a lesson done before offers a fresh
  practice folder first.
- **Practice folder:** "PhotoLab Practice" in the home folder - a made-up share with a gala job (RAW + JPEG pairs, a
  misnamed picture, a call sheet), portraits, a memory card and a backup drive. Pictures are drawn by PhotoLab (shapes
  and a big name, no photos, no people). Reset Practice Folder puts it in the Trash and makes it again.
- **While the tutorial runs PhotoLab changes files only in the practice folder** (anything else: "The PhotoLab tutorial
  is running..." and nothing changed; E-FENCE-1) **and nothing in Elvis** (reading stays). End Tutorial lifts both.
  Practice Share and Practice Card are in the sidebar during the tutorial and go when it ends.
- Offered once at a new user's first launch on a Mac (nothing saved yet); existing users just have the Help item.
- The Elvis and Archives lesson uses the real ones, read-only; the Faces lesson explains (practice drawings have no faces).
- Self-check T-SAFE-114 (the fence: nothing made or renamed outside while on; everything as before when off).

**Test (5 minutes):**
1. In a folder (list view) select 5 pictures, press Space: a 3 x 2 grid with names. Arrows move the frame, Return shows
   one big, Escape back, Space closes. Select 9: the grid scrolls. In the Contact Sheet, several selected + Space: one at
   a time as before.
2. Help > PhotoLab Tutorial > Start lesson 1: a window on Practice Share opens with a bubble. Do two steps (a pulse
   shows where; "Nice!" after each). Click Pause, then Continue.
3. While it runs, try renaming a file outside PhotoLab Practice: refused, nothing changed. End Tutorial: renaming works
   again, the Practice shortcuts left the sidebar.
4. Intel Mac (10.13): steps 1 and 2.

## 1.0.0-alpha.167 — Plugins use PhotoLab's Elvis; changes in Elvis checked and confirmed; the list pages per folder

- **File Router and Approved now do everything in Elvis through PhotoLab**: PhotoLab's login (asked for when
  needed, kept in memory only), one session, PhotoLab's safeties. Neither keeps an Elvis login any more (nothing in
  the Keychain; their login fields are gone; their server setting is no longer used - PhotoLab's Settings > Elvis
  is). A guard fails the build if any plugin gets Elvis code, a network session or a Keychain login of its own
  (Turnover QC's tracking-board login is not Elvis and stays).
- **Changes in Elvis** (user: no havoc) - PhotoLab may now write metadata fields, add or remove a suffix in place
  (Approved) and, for File Router's Replace, put a new file into an asset (Elvis keeps the old one as a version):
  - **Preflight**: each asset is read from Elvis just before; fields must be in the imported field definitions and
    editable; Elvis's own fields and the archived flag are never written; a field Elvis writes into the file is
    refused on a tape asset (it would make Elvis read the tape - restore first); a rename only adds or takes off a
    suffix, same folder, never over another asset (the folder's count is compared before and after).
  - **One confirmation per batch, with examples**: "Approved asks to change 12 assets" - Status "Draft" -> "Final",
    A_123.jpg -> A_123_JD Appd.jpg, what is left alone and why. Commit or Cancel.
  - **Writes must match what you confirmed** (or put back the value found then - Approved's roll-back and its
    Test); anything else asks again. Every write is read back.
  - Approved asks once per approval run, once per roll-back, once for Settings > Test Elvis. File Router asks once
    before replacing files (declined ones are skipped).
- **List view in Elvis: each open folder loads its next 200 when its own last row comes into view** (or is a
  screen below it), not when the scroll bar nears the bottom. Folders opened in the tree used to stop at 200.
  The top level of the list goes the same way; the contact sheet is unchanged.
- Self-tests: T-ELVIS-90, 91, 92 (safety); T-AP-8.

**Test (5 minutes):**
1. Quit and reopen PhotoLab, log in to Elvis. File Router: drop a few files whose names are already in Elvis,
   choose Replace - PhotoLab asks once, listing them (sizes now -> new); Commit; they upload. Try again, Cancel:
   they are skipped.
2. Approved: Settings > Test Elvis on the scratch asset - one PhotoLab question (test values, ZZ suffix, back);
   then approve one Elvis asset - one question with Status / Approval / name examples; check it in Elvis.
3. Approve an asset that is on tape (archived): it is left alone, "restore it first".
4. List view, an Elvis folder with a subfolder of more than 200 items: open the subfolder in the tree and scroll
   to its end - more come in under it, while folders below wait their turn.

## 1.0.0-alpha.166 — InstaBinder Live Binder: the full binder without InDesign

- **Page exports are never held up by the full binder any more.** A Live Binder keeps its combined files up to date
  without InDesign: "<File Name>.pdf" is every page's latest PDF put together by PhotoLab, and "<File Name>.idml" is
  joined by InstaBinder from the pages' own one-page IDMLs (InDesign saves one beside each page PDF, about a second
  more per page, in the hidden folder "z_InstaBinder IDML" in the destination). Both follow 20 seconds after the last
  page export; each replaces the one before (that one goes to the Trash once the new one is in place). Before, an
  InDesign rebuild of the whole binder ran in the export queue and new pages waited behind it.
- **Make Combined Binder** (the Live bar, next to Start / Pause / Stop / Settings): brings the combined PDF and IDML up
  to date now, then InDesign opens the IDML and saves it as "<File Name>.indd" - no page is laid out again. The .indd
  it replaces goes into z_Previous Versions. Closing a Live Binder offers Make and Close / Close.
- **Live page exports go first** in the export queue: a job you start by hand waits for them.
- No View PDF in Live Binder (it can't be made by putting print PDFs together); export one by hand when needed.
- Pages exported before this version have no IDML of their own: the combined IDML says so until they are exported
  again (Apply); the combined PDF includes them.

Test checklist (about 5 minutes, one Mac with InDesign):
[ ] 1  Start a Live Binder and drop five pictures into its source: five page PDFs appear in the destination as fast as
       before, and "z_InstaBinder IDML" holds five IDMLs.
[ ] 2  20 seconds after the last one: "<File Name>.pdf" (five pages) and "<File Name>.idml" are in the destination; the
       Live bar says "combined HH:MM". Drop two more: both update, the old ones are in the Trash.
[ ] 3  Open "<File Name>.idml" in InDesign: every page, picture, crop and caption as in the page PDFs.
[ ] 4  Make Combined Binder: "<File Name>.indd" appears (the queue shows it); click it again later: the earlier .indd is in
       z_Previous Versions.
[ ] 5  While Make Combined Binder runs, drop a picture: its page PDF is made right after (it is not queued behind
       anything else).

## 1.0.0-alpha.165 — Caption presets, variables in Rename and Find and Replace, dates, columns, Dirs Only

- **Dates read year-month-day everywhere** (list columns, Info panel, contact sheet tiles, FTP, Copy Queue, Ingest
  Status, Archives, Elvis LTO, print header, Comm): 2026-12-13, 2026-12-13 15:40, 2026-12-13 15:40:07 as the column
  widens. Date taken on tiles shows 2026-12-13 14:05:09 (not 2026:12:13).
- **InstaBinder: caption presets.** A dropdown beside Variables above the Global Caption. Built in: File Name, File
  Name without extension, File Name Without Datesort and Elvis ID. **Manage Presets...** at the bottom of the dropdown
  makes your own: a start text with variables, then steps in order - each a Find / Replace with (variables allowed in
  both, worked out for each page), Regex, Match case - and Try on Selected Page. They are the same on every Mac of the
  lab network (a change shows on the others within seconds; a Mac that was off catches up within a minute) and travel
  with Export PhotoLab Data. A binder keeps a copy of its preset; editing the caption keeps the steps ("(edited)");
  No Preset drops them; an overridden page caption gets no steps.
- **InstaBinder: PDF presets stay on their Mac.** The list InstaBinder remembers is no longer used on another Mac
  after Import PhotoLab Data. Exporting a binder whose PDF / View PDF preset this Mac doesn't have asks first (Use This
  Mac's Defaults / Export Anyway / Cancel) instead of failing with an engine error; Live Binder uses the defaults.
  **Export PhotoLab Data** has a new box, "PDF presets of this Mac": the .joboptions go along, and **Import** lists
  each one - take it, keep yours, or keep both.
- **Rename: variables in every field** - Find, Replace with, Text (Add Text), Name (Format) - each with a Variables
  button, worked out for each file (e.g. Add Text "_{suppcat1}"). "/" and ":" become "-". New right-click item
  **Rename with Options...** opens the rename box for a single item too.
- **Find and Replace: variables in Find and Replace with**, worked out for each file ({ } button beside the steps
  types one into the step being edited). In a Regex step a variable's value is matched as it is (a "." in a folder
  name is a dot; a "$1" in a caption stays "$1"). A step whose Find is empty for a file (no {suppcat2}) does nothing
  there. With variables, names mode reads the files' details once (a moment longer on a share).
- **Metadata editor and Metadata Template: caption, keywords and persons scroll** when the text is longer than the
  field (scroll bar, wheel, and the caret stays in sight while typing).
- **The writing progress sheet** (template, Find and Replace, Edit Metadata) lists the files each worker is writing
  right now, updated 10 times a second from what the workers note (no message per file).
- **AI Search** is the new name of Find by Description (File menu, Cmd-Option-Shift-F).
- **Find Similar Pictures in the list view**: a RAW + JPEG row counted as two pictures, so the item was missing (and
  "Compare 2 Pictures" showed instead).
- **Dirs Only in search results** showed nothing (results never open in place, so no row counted as a folder).
- **Dirs Only per window**: kept with each pane when PhotoLab quits and given back to that pane; a new pane starts off
  (before: the last click anywhere came back in every window).
- **List column widths**: Modified / Size / Kind... always keep the width you dragged them to; only Name grows and
  shrinks. Before, a narrow split pane or a search shrank them and that shrink was remembered for every pane. A pane
  narrower than its columns scrolls sideways. Date columns are at least wide enough for 2026-12-13.
- Self-tests T-PHOTO-121..123, T-IB-38.

**Test (5 minutes, test folders only):**
1. List view: Modified shows 2026-12-13 ...; widen it: time, then seconds. Split the window three ways and search in one
   pane: Modified / Size keep their widths everywhere, only Name changes. Drag Size wider: the other panes follow.
2. Tick Dirs Only in one window only, Quit, reopen: only that window has it. Search with Dirs Only: folders show.
3. List view, right-click one RAW + JPEG row: Find Similar Pictures is there and works. File menu: AI Search.
4. Rename 3 test files, Add Text "_{model}": the preview shows each camera's model. Right-click one file > Rename with
   Options...: the box opens.
5. Find and Replace on test pictures, metadata, step Find "{folder}" Replace "X": the preview shows each picture's own
   folder replaced. Replace: the progress sheet lists the files being written.
6. Edit Metadata: paste a long caption: the field scrolls.
7. InstaBinder: Caption Preset > File Name Without Datesort and Elvis ID: captions lose their leading date. Manage
   Presets: New, step Find "Goss" (Regex, no Match case) Replace "For Press", Try. On a second Mac (lab network on) the
   preset is in the dropdown within a few seconds.
8. Export PhotoLab Data: "PDF presets of this Mac" ticked; Import on another Mac: each .joboptions listed.
9. Intel Mac (10.13): steps 1, 2, 7.

## 1.0.0-alpha.164 — Safeties for uploads to Elvis (File Router, Turnover's turnover and archive)

What File Router now catches, and what it does (each one pauses with a clear question, logged without file names):
- **Someone else uploads the same file meanwhile** (another station): Elvis refusing the name is recognised - Skip
  (theirs stays) / Upload as numbered copy / Stop, used for the rest of the job (W-FROUTER-11).
- **The job's collection already exists, made by someone else:** asked before anything is sent, with who and when.
- **The same drop twice on this Mac** (running or waiting): refused.
- **The Elvis folder moved, renamed or deleted mid-upload** (checked once a minute): Stop / Make it again there (W-FROUTER-15).
- **The collection deleted mid-upload:** Make it again (with what was already uploaded) / Go on without / Stop
  (W-FROUTER-14). A deleted sub-collection is made again by itself.
- **A file of the job gone or changed after the check** (moved, deleted, share disconnected, still being saved):
  Retry / Skip / Stop, or Upload it as it is now (W-FROUTER-16/17). **Files still being written** when the upload
  starts: Wait and check again / Upload as they are / Cancel.
- **The Elvis login expires mid-upload** (e.g. a password that must be changed): File Router tries to sign in again;
  if Elvis refuses, it says so in Elvis's own words ("Your password has expired"...), asks for the login and goes on
  from there (W-FROUTER-13). The first sign-in shows Elvis's reason the same way.
- **No permission in the Elvis folder:** stops at once instead of failing every file (E-FROUTER-3).
- **Elvis full or under maintenance:** pauses with Retry / Stop instead of burning the retries (W-FROUTER-12).
- **Big files** get more time before Elvis must answer.
- A file Elvis took is never sent twice: only the upload itself is retried, linking it into the collection separately.
- **The end of the job:** one light count of what this run put in Elvis (100 files a request, by id, wherever they
  were moved to). Missing ones count as failed, so Turnover doesn't add "_LTO" (W-FROUTER-10).
- **A drop that didn't finish** (crash, forced quit, Stop, failed files): its record is kept. Dropping the same files
  again goes on, skipping what that run put in Elvis without questions; opening File Router offers Continue /
  Later / Forget It.
- **While a drop runs:** the Mac doesn't go to sleep; Quit PhotoLab asks first ("File Router is uploading 412 of 980
  file(s)..."); Stop in File Router asks first once files are in Elvis.
- **Turnover:** Confirm Destination shows "Uploading as <user>"; the archive no longer offers "Replace with new
  versions".
- Fixed: two warnings shared the log code W-FROUTER-5 (the preview one is now W-FROUTER-9).
- Self-tests T-FR-25..28 (and T-FR-18: the same drop twice refused).

**Test (5 minutes, test folders and a test job only):**
1. Route a test job to Elvis: Confirm Destination shows "Uploading as <you>". Click Stop in File Router after a few
   files: it asks first; Stop. Drop the same files again (or reopen File Router: Continue): it goes on with the rest,
   no duplicate question.
2. While a test job uploads, rename its Elvis folder in the Elvis web page: within a minute File Router asks.
3. While a test job uploads, Quit PhotoLab: it asks first (Keep Running).
4. Drop the same test files on File Router twice quickly: the second is refused.
5. Intel Mac (10.13): steps 1 and 3.

## 1.0.0-alpha.163 — "In the background" really goes behind PhotoLab; Confirm as intentional for 02 Selects files without metadata

- **OK on "Hide process in background"** now turns the plugins' "always on top of PhotoLab" rule off for the job:
  File Router's and Turnover's windows go behind PhotoLab's and stay there (click them, the Dock or Command-Tab to
  look in). The rule comes back when they come to the front for a question, and when the job is done.
- **02 Selects files without (or with incomplete) metadata:** File Router still stops and lists them, but when every
  file with a metadata problem is in the job's 02 Selects folder, the dialog has **Confirm as intentional**: the job
  goes through, and those files go with the rest of the job (same folder / collection). Files outside 02 Selects,
  or XMP files, still stop the job as before. Turnover tells File Router its selects folder's name. Log FROUTER-23.
- Self-test T-FR-24.

**Test (5 minutes):**
1. A drop with "Hide process in background": OK - PhotoLab is in front and File Router / Turnover stay behind its
   windows until the job ends (then they come to the front with the message).
2. A test job with one picture in 02 Selects whose Supp Cats / caption are empty: Route to Elvis - File Router
   stops and lists it with Confirm as intentional; click it: the job uploads, that picture with the others.
3. Same picture outside 02 Selects (e.g. a job dropped on File Router directly with it in another folder): no
   Confirm as intentional, the job stops as before.
4. Intel Mac (10.13): steps 1 and 2.

## 1.0.0-alpha.162 — Turnover: the archive goes to Elvis only; its Confirm Destination chooses in Elvis

- **Archive Job's Confirm Destination is Elvis only** (user: the archive is a folder in Elvis): the dialog shows the
  Elvis path the job folder gets (for a "whole folders" route: <folder>/<job folder>), and **No** opens PhotoLab's
  Elvis window, as for Route to Elvis. A folder route set as Turnover's archive zone is refused with a message.
- **File Router:** a "whole folders" route puts the dropped folder into a folder chosen in Turnover (it used to keep
  the planned one in that mode).
- Self-test T-FR-23.

**Test (5 minutes):**
1. Archive Job on a test job: the dialog shows the Elvis path with the job folder. No: PhotoLab's Elvis window;
   choose a test folder, Confirm: Prepare, then the job folder goes into that Elvis folder.
2. Yes on another test job: it goes where the dialog said.
3. Intel Mac (10.13): step 1.

## 1.0.0-alpha.161 — Turnover: Confirm Destination for Archive Job too; "hide" means behind PhotoLab; Elvis chooser draws its names

- **Archive Job now shows where the job goes first**, like Route to Elvis: for a folder route (the archive share)
  the full path of the job folder in it (and a note if a folder with that name is already there, or if the share
  isn't mounted); for an Elvis route the folder and collection. **Confirm Destination: Yes / No** - No opens a
  folder chooser (or PhotoLab's Elvis window for an Elvis route); Confirm, then Prepare for Archive and the copy
  run as before, into the folder chosen.
- **"Hide process in background" no longer hides File Router / Turnover:** OK brings PhotoLab to the front, with
  their windows still open behind it - click them, the Dock or Command-Tab to look in. They come to the front by
  themselves for a question and when the drop is done.
- **PhotoLab's Elvis folder window** shows the folder names from the start (the column was too narrow until the
  tree was opened deep enough).
- Self-test T-FR-22: a folder route copies into a folder chosen instead.

**Test (5 minutes):**
1. Archive Job on a test job: the dialog shows e.g. /Volumes/Archive/2026/<job> with Confirm Destination. No:
   choose another test folder, Confirm: Prepare runs, then the copy goes there.
2. Route to Elvis, No: the Elvis window shows all folder names right away.
3. A drop with the "Hide process in background" question: OK - PhotoLab comes to the front, File Router's
   window is behind it (Command-Tab brings it back).
4. Intel Mac (10.13): steps 1 and 2.

## 1.0.0-alpha.160 — Turnover: Confirm Destination before Route to Elvis; choose the Elvis folder in PhotoLab

- **Route to Elvis Collection now shows where the job will go first:** File Router works it out from some of the
  job's pictures (their Supp Cats and capture date, up to 15 read) and the dialog shows the full Elvis path with
  the new collection (and its sub-collections, when subfolders were ticked), then **Confirm Destination: Yes / No**.
  If the files point to more than one place, each is listed; if they don't say, the dialog says so.
- **Yes** uploads as before. **No** opens a PhotoLab window with Elvis's folders (PhotoLab asks for the Elvis login
  first if this session hasn't logged in), opened at the proposed folder (or the nearest one that exists). Select
  a folder, **Confirm**: the window closes and the upload goes into that folder; the collection keeps its name.
  Cancel returns to the question.
- New for plugins: host.elvis.chooseFolder (PhotoLab's own Elvis folder chooser; reads only).
- Self-test T-FR-22 (destination preview; a chosen folder instead of the planned one).

**Test (5 minutes):**
1. Route a test job to Elvis: the dialog shows e.g. /Root/Events/2026/20261211_Event_Gala (and the sub-collections
   under it when ticked) with Confirm Destination. Yes: it uploads there.
2. Again with No: PhotoLab's Elvis window opens at that folder (log in when asked); select another test folder,
   Confirm: the upload goes there, the collection has the same name.
3. No, then Cancel in the window: back to the question; nothing uploaded.
4. Intel Mac (10.13): step 2.

## 1.0.0-alpha.159 — Turnover / File Router: sub-collections named exactly like the subfolders

- **Sub-collections keep the subfolder's name** ("01 DNGs", not "<job> - 01 DNGs"). They are made inside the job's
  collection the way Elvis does it when you make a collection in a collection (under the job collection's path),
  so the same name in another job's collection doesn't clash. A drop run again finds and reuses them. If an Elvis
  won't make a collection there, it is made in a folder named after the job collection instead (log W-FROUTER-8).
- Self-test T-FR-21 updated.

**Test (5 minutes):**
1. A test job with "01 DNGs" and "02 PSDs" in 02 Selects, both ticked: in Elvis the job's collection holds
   "01 DNGs" and "02 PSDs"; the info panel shows them under the job collection's path.
2. A second test job with the same subfolder names: its own "01 DNGs" and "02 PSDs", no "-1".
3. If the log says W-FROUTER-8, tell us: Elvis made them in a folder named after the job instead.

## 1.0.0-alpha.158 — Turnover: Manual Transfer's drop area only when chosen; Route to Elvis picks 02 Selects' subfolders as sub-collections

- **Step 2 shows no drop area any more.** Manual Transfer opens its own step: the drop area for the destination
  folder, plus Choose Folder... (the chooser opens at once, as before); Back returns to step 2.
- **Route to Elvis Collection looks inside 02 Selects first.** No subfolders: it uploads straight away, as before.
  With subfolders: a list with a checkbox for each subfolder (and its number of files), plus "Files directly in
  02 Selects" when there are loose files - all ticked. **Upload to Elvis** sends what's ticked:
  - two or more subfolders ticked: each becomes a collection of its own, **inside the job's collection**,
    named "<job collection> - <subfolder>" (alpha.159: named like the subfolder); files in
    deeper folders go into their top subfolder's collection; loose files go into the job's collection itself;
  - one subfolder ticked: its files go straight into the job's collection (nothing to nest).
  File Router does this for any drop that asks for it (if the route makes no collection, the files are uploaded
  without one and the log says W-FROUTER-7).
- Turnover's Settings: "Turns over" is now "Manual Transfer copies" (it only applies to Manual Transfer).
- Self-tests T-TQC-26 (02 Selects' parts, which become sub-collections) and T-FR-21 (sub-collections inside the job's
  collection).

**Test (5 minutes):**
1. Turnover a test job to step 2: no drop area. Manual Transfer: the drop area and Choose Folder... appear; Back.
2. A test job whose 02 Selects has two subfolders and a loose picture: Route to Elvis Collection - the list with
   three ticks. Upload to Elvis (to a test route): in Elvis, the job's collection holds the loose picture and two
   collections "<job> - <subfolder>" with their pictures.
3. Same job, tick only one subfolder: its pictures land directly in the job's collection.
4. A job with no subfolders in 02 Selects: Route to Elvis uploads straight away, as before.
5. Intel Mac (10.13): step 2.

## 1.0.0-alpha.157 — File Router: a pace per route (with time estimates), hide or stay on top; no update while files are moving

- **Pace, per route** (File Router > Settings, each drop zone): Full speed, or a pause of 1-120 s between files, so
  a big job is spread out and leaves Elvis (its preview making takes files one at a time, in the order they
  arrive) and the shares free for everyone else between files. A shortcut route with a pace copies file by file.
  Under the setting: how long the pauses add for 100 / 500 / 1,000 files. While a job runs: "about X left" on
  every file, and the pause counts down.
- **"Wait for Elvis to make each preview before sending the next file"** (Elvis routes): the next file goes only
  once Elvis has made the last one's preview, so the job never has more than one file waiting in Elvis's preview
  line and other people's uploads get theirs in between - the closest thing to "lower priority" Elvis allows.
  If this Elvis doesn't say when a preview is made, the pace alone is used (log W-FROUTER-5); a preview taking
  more than 10 minutes doesn't hold the job (W-FROUTER-6). Can be combined with a pause.
- **When a drop starts:** "Hide process in background and alert me when done?" - **OK** hides File Router behind
  PhotoLab (it comes back by itself for a question, and with a message when the drop is done); **No, stay on top**
  keeps its window above PhotoLab until the drop ends.
- **No update while anything copies, moves, deletes or uploads:** besides an ingest, the Copy Queue and metadata
  writing, Update Now now also waits for copies/moves in PhotoLab, Elvis uploads/downloads, any file change a
  plugin asked for, and a File Router drop in progress (plugins say so with the new host.busy).
- Self-test T-FR-20 (paced copy file by file, pace values, estimates).

**Test (5 minutes):**
1. File Router > Settings: an Elvis route, Pace "Pause 5 s between files": the note says 500 files +42 min.
   Save. Drop 3 pictures (dry run off, a test folder): the hide question; OK - File Router goes behind; the
   pause counts down ("next file in 5 s - about ... left"); a message when done.
2. Same route with "Wait for Elvis to make each preview": the job says it waits for Elvis between files.
3. A shortcut route with a 2 s pace, drop a small folder: "No, stay on top" - the window stays above PhotoLab;
   files arrive one by one.
4. While 3 is copying: Update Now (with an update in the folder) - "PhotoLab can't update right now".
5. Intel Mac (10.13): steps 1 and 4.

## 1.0.0-alpha.156 — Drag where pane dividers cross; File Router: Export / Import Routes

- **Cross-point handle** (user): where a divider between panes meets another at right angles - a T, or a cross where
  four panes meet - a small dot sits on the meeting point. Drag it and both dividers move together (all three
  when two dividers line up across the other one), so every pane around it is reshaped at once. The hand cursor
  shows over it; panes keep their minimum sizes; the new sizes are saved with the window as after any divider drag.
- **File Router: Export Routes... / Import Routes...** (Settings, under the drop zones; also in Turnover's File
  Router window): export picks routes (all ticked) and saves one file (never over another file; a taken name gets
  a free one). Import shows the routes in a file with where each one sends files; a route with the same name as one
  already here asks **Replace** (keeps its place and what refers to it, e.g. Turnover's zone names) / **Keep Both**
  (the imported one gets "(2)") / **Skip**, with "do the same for the others". A shortcut's folder that this Mac
  can't see is marked in orange. Logins (Keychain) and the Elvis server address are never in the file; the built-in
  "Jobs" zone isn't exported (every File Router has it). Save or discard unsaved settings first.
- Self-test T-FR-19 (the routes file: no ids / logins / server; new, Keep Both, Replace, Skip; other files refused).

**Test (5 minutes):**
1. A window with four panes (Split Right, then Split Down in each half): a dot at the middle where the dividers
   cross; drag it - all four panes change size together; close and reopen the window: sizes kept.
2. Three panes (one Split Right, then Split Down on the right): a dot where the right-hand divider meets the middle
   one; drag it - the left/right split and the top/bottom split move together.
3. File Router > Settings > Export Routes...: untick one, save to the Desktop. On another Mac (or after renaming a
   route here): Import Routes... with that file - the clash question, then the routes appear on Drop zones.
4. Intel Mac (10.13): steps 1 and 3.

## 1.0.0-alpha.155 — Compare Trees with Elvis: what is missing, uploaded in one go

- **File > Compare Folders (Cmd-Ctrl-K) works with an Elvis folder** on either side (the other pane's folder,
  or one you choose on a drive). Also in Elvis's right-click menu with nothing selected.
  - Matched by **name** (and path, with Include subfolders). **Compare sizes too** (off at first): a file
    whose size differs from Elvis's shows as Different - test whether Elvis's sizes match the files.
  - Never by date (Elvis's dates are its own, not the file's) and never byte for byte against Elvis.
  - Each Elvis folder is read whole, up to Elvis's 10,000; a folder with more says so in the results (the rest
    not compared). Collections are left out.
- **Upload Missing to Elvis…**: everything only on the drive (a folder only there counts once, with all it
  holds) goes up into the matching Elvis folders - **one question, one job** in Transfers, the usual upload
  rules (nothing replaced, same names skipped, files from Elvis skipped unless ticked, sidecars).
- Nothing is ever removed or moved, on either side.
- Self-test: T-ELVIS-89.

**Test (4 minutes):**
1. Left pane: an Elvis folder; right pane: its folder on a drive with a few extra files and a new subfolder.
   File > Compare Folders: the extras and the subfolder show "Only in right"; the rest "Same".
2. Tick Compare sizes too, Compare again: are files that match still "Same"? (Tell me what you see.)
3. Upload Missing to Elvis…: one question listing the files and folders; after it, Compare again - all Same.

## 1.0.0-alpha.154 — Elvis: the Elvis Browser's top bar, tabs come back as left, Sherlock in a new tab, drops on collections

- **Contact Sheet bar in Elvis:** **Search for** (All assets, Images, PDFs, Collections, PSDs, JPGs, PNGs),
  **stars** (click: that many or more; Option-click: exactly), **No Vault** and **Clear** - beside Sort and
  Subfolders. They narrow every question the pane asks Elvis (folder, collection, Subfolders, search, Sherlock).
  Clear: all assets, any stars, and out of a search back to its folder (No Vault stays, as in the Elvis Browser).
  No Vault needs **Settings > Elvis > Vault folder** (an Elvis path; not in the repo). The Elvis Browser's
  "Gems" entry is lab-only and left out.
- **Elvis tabs come back exactly as left:** the items loaded so far (past the first 200), what loads next, the
  selection and the scroll position - nothing asked of Elvis. If the pane was resized meanwhile: the selection,
  its first item brought into view. A changed order or filter, or anything done to Elvis from PhotoLab (upload,
  new folder, add to collection), makes tabs ask Elvis again. Cmd-R always asks again.
- **Subfolders in an Elvis tab** showed only the folder's own items when the tab came back: fixed (an Elvis
  folder with Subfolders on now always shows its whole tree when it loads).
- **Sherlock** opens its results in a new tab; the tab you were in stays as it was.
- **Files dropped on a collection** go up into the collection's folder and are then added to the collection
  (one question first, as every upload). Elvis assets dropped on a collection are only added to it (no copy,
  no move) - as before.
- Self-test: T-ELVIS-88 (the bar's filters as Elvis words).

**Test (5 minutes):**
1. Settings > Elvis: type the vault folder. In an Elvis folder's Contact Sheet: Search for Images, 3 stars,
   No Vault - the sheet narrows each time; Clear brings everything back.
2. Scroll far down a big Elvis folder (past the first 200), select something, go to another tab and back:
   same place, same selection, no "Asking Elvis". Same with Subfolders on, and with a search.
3. Same, but resize the window while the other tab is in front: coming back, the selected picture is in view.
4. Right-click an asset > Sherlock: a new tab with the results; the old tab is unchanged.
5. Drag files from a drive onto a collection: one question, they go into the collection's folder and show in
   the collection. Drag Elvis assets onto a collection: only added.

## 1.0.0-alpha.153 — Turnover: the Basics Dashboard fill really fills; addresses as copied from Chrome

- **Basics Dashboard fill fixed.** Chrome runs the script AppleScript sends it in a separate "world": it sees the
  page's fields but not the page's own variables. alpha.152's script looked for one of those variables, didn't find
  it, and said the page wasn't the dashboard ("check the address"). The script now uses only the page's fields and
  buttons, and was tested that way (in Chrome, in the same kind of separate world) on the old and the new dashboard
  page: filled, saved, still there after a reload; no Post Title chosen -> it says so.
- **Settings... takes the dashboard's address as copied** from Chrome's address bar: "http://" is added when it's
  missing, a trailing "/" or "#..." doesn't matter. When the page really isn't the dashboard, the step shows the
  address it used.
- Self-test T-TQC-25.

**Test (5 minutes):**
1. Turnover a test job to step 5, Basics "Yes, shots and package" (Chrome's Allow JavaScript from Apple Events on):
   the dashboard comes up with the job name, the points and the Photo Package filled in; the dialog says "filled in".
2. Settings...: paste the dashboard's address from Chrome's address bar: it's accepted.
3. Intel Mac (10.13): step 1.

## 1.0.0-alpha.152 — Turnover: Route to Elvis starts at once; Print Paperwork; the Basics Dashboard is filled by Turnover

- **Route to Elvis Collection starts the turnover right away** (no extra Turnover click). Manual Transfer still
  shows the chosen folder with Turnover, so the folder can be checked first.
- **New last step, Print Paperwork** (step 7, after Done renames the job "_LTO"): Paperwork's PDF (Turnover, Archive
  and Alert forms) is made into Downloads (never over an earlier file: a new one gets a free name), opened in
  Preview, and Preview's Print dialog comes up - press Return to print. Skip goes straight to the end.
- **Basics Dashboard:** Turnover now fills the fields itself once the page has loaded (Chrome runs a small script in
  the tab, as for the Ingest Dashboard - Chrome's View > Developer > Allow JavaScript from Apple Events must be on).
  It works with any version of the dashboard page. The step then says what happened: filled; no Post Title chosen in
  that Chrome yet; the page isn't the dashboard (address / server); Chrome refused the script (the setting above);
  Chrome not reachable. **Fill Again** repeats it. Log: TQC-29 / W-TQC-29.
- Self-test T-TQC-24 (the fill script's values).

**Test (5 minutes):**
1. Turnover a test job: Route to Elvis Collection starts File Router at once.
2. Basics "Yes, shots and package" (Chrome's Allow JavaScript from Apple Events on): the fields fill and the dialog
   says so; turn the setting off and click Fill Again: the dialog says what to turn on.
3. After Archive Job > Done: Print Paperwork - the PDF lands in Downloads, opens in Preview with the Print dialog;
   press Esc there (no paper needed). Run it twice: the second PDF gets a new name.
4. Intel Mac (10.13): steps 2 and 3.

## 1.0.0-alpha.151 — The tape library's queue in the LTO tool

- **LTO tool: Tape library** - what the tape library is doing (StorNext's queue): each job's state (COPY green,
  QUEUE / READY grey, anything else orange), place in the queue, tape, files and data copied, run time, and who
  waits on it (matched from the restore list, as the Elvis Browser does). Asked **every 10 seconds** while the
  tool shows (user: no more, it's a busy machine).
- **Settings > Elvis:** the tape library's address (https://server) under the archive service's. Its own
  certificate is accepted for that address only, and only while LTO interaction is on.
- The restore list uses the Elvis Browser's words: Submitted, Retrieved, Missing Media, No Media.
- Self-test: T-ELVIS-87 (the queue read in either StorNext layout; who waits on which job).

**Test (3 minutes):**
1. Settings > Elvis: type the tape library's address.
2. LTO tool: "Tape library: N jobs in its queue" and a line per job; it changes as the robot works.
3. A wrong address: the tool says it can't reach the tape library; the restore list still works.

## 1.0.0-alpha.150 — Restores from tape: the LTO tool, restore and download; Z in Elvis fixed

- **Z in an Elvis preview** now blows the picture up to its real size and asks Elvis for the big preview (before,
  Z showed the 1600 preview 1:1 and only Cmd-+ did it). DNGs are not blown up (their stored size is wrong, and
  their preview is already their biggest).
- **Settings > Elvis: LTO interaction** (off at first) and the **archive service's address** - the lab's
  service that restores Elvis assets from tape. Off: no restores, no requests to it (a Mac away from the lab).
  When the service can't be reached, PhotoLab says so in words and carries on (it never hangs or crashes on it).
- **LTO tool** (Elvis Tools, the tape icon): restore the selected archived assets (a click, confirmed - every
  restore is deliberate; it can't be stopped once asked for); the restore list, newest first, every 5 seconds
  while the tool shows - grey waiting, green done, red tape not in the machine (the archive person has been
  told); your own in bold; double-click one to find it in Elvis.
- **Restore and download:** dragging assets to a folder when some are archived offers, unticked, "Restore the
  archived from tape and download them here when they are back". Ticked: the restore is asked for, and one job
  waits in Transfers (it survives quitting PhotoLab). Once a minute it looks at the restore list and Elvis; an
  asset is back only when its restore is done **and** Elvis no longer shows it archived (this round, as agreed),
  and is then downloaded (checked as every download). The job says what needs a hand: the folder can't be
  reached (Choose Folder..., or drop a folder on the job; a share that comes back is used again by itself);
  went back to tape before it could be downloaded (Request Restore Again - a click); failed (Try Again).
  Details... lists the assets by state; a day-old job is dimmed; Stop Watching / Dismiss ends it.
- The tape queue of the tape library (which the Elvis Browser read but didn't show) is left out - so PhotoLab
  trusts no unchecked certificate.
- Self-tests: T-ELVIS-85 (archive service: list, request, unreachable), T-ELVIS-86 (when an asset counts as back).

**Test (5 minutes):**
1. Settings > Elvis: tick LTO interaction, type the archive service's address.
2. Elvis Tools > LTO (tape icon): the restore list shows and refreshes. Type a wrong address in Settings: the
   tool says it can't reach the service - PhotoLab keeps working.
3. Select an archived asset: Restore 1 from Tape...; confirm; it shows in the list as yours.
4. Drag an archived asset and a normal one onto a folder: tick the restore box; the normal one downloads now;
   Transfers shows "Restore + download"; when it's back (status done and no tape badge) it arrives in the folder.
5. Z on an Elvis picture: blown up at once, then sharp.

## 1.0.0-alpha.149 — Elvis: high-res zoom (never for archived assets), Sherlock, Reveal in New Tab, every file on its own

- **Z in an Elvis preview:** the picture is blown up at once to its real size (from its record), and Elvis is
  asked for a preview of that size, which Elvis makes on demand ("Waiting for Elvis to make the high res
  version..."); it is swapped in when it comes. **An archived asset: nothing is asked for** - Elvis would fetch it
  from tape past the restore queue; it is still blown up, with a red "High res preview not available. This asset
  is archived." Just before asking, Elvis is asked again whether the asset is archived. No DNGs, no documents
  (as the Elvis Browser). (T-ELVIS-82, safety)
- **Sherlock** (right-click): every version of an asset - Elvis's assets that share one of its document ids
  (original, derived, referenced: retouches, layouts that place it), its base name, its collections or its
  capture time - the Elvis Browser's query, searched in all of Elvis; the question shows in the search bar.
  (T-ELVIS-83)
- **Reveal in New Tab** (right-click, or **Shift-F**) in Elvis: the selected asset in its folder, in a new tab,
  selected - for search results and Subfolders views.
- **Elvis's own right-click menu:** Reveal in New Tab, Sherlock, Download from Elvis..., Metadata, Print..., Copy
  Name, Copy Elvis Path; on empty space New Folder, New Elvis Collection..., Refresh.
- **In Elvis every file shows on its own** - RAW, JPEG and XMP are not combined (List and Contact Sheet), whatever
  the setting for folders on the drive; the Contact Sheet's Include choices don't apply in Elvis.
- **An upload refused with "is not a place PhotoLab can upload to"**: PhotoLab refused names holding an invisible
  control character (a carriage return or tab, which macOS allows - the name looks normal). Elvis takes them, so
  PhotoLab does now; a refusal (NUL, //, . or ..) names its reason, with invisible characters shown as [U+000D].
  (T-ELVIS-84)

**Test (5 minutes):**
1. Elvis preview of a big picture (not archived): Z - blown up at once, "Waiting for Elvis...", then sharp.
2. Z on an archived asset: blown up, the red note; the log shows no request for it.
3. Right-click an asset > Sherlock: its versions; change the order (they stay all-of-Elvis).
4. A search result: Shift-F - its folder in a new tab, the asset selected.
5. An Elvis folder with RAW + JPEG + XMP: three separate tiles and rows.
6. Upload that PDF again.
7. Intel Mac (10.13): steps 1 and 4.

## 1.0.0-alpha.148 — Turnover's workflow takes the window over; File Router closes after its drop; Basics fill fixed

- **After Job OK the workflow takes Turnover's window over** (user): a dialog in the middle of the window, the rest
  darkened. Nothing under it can be clicked, scrolled, dropped on or reached by a key; only the dialog's buttons and
  **Cancel** (also Esc, and the window's close button, which asks the same question). Each step shows "STEP n OF 6",
  what happens, and the progress of a copy or of Prepare for Archive. Settings... is on the destination step.
  Step 1 (check and fix) stays in the window with its Job OK bar.
- **File Router's window closes by itself when the drop has gone through**, after the turnover and after the
  archive (when it ends with an error it stays open, so its message can be read; with unsaved File Router settings
  it stays open too).
- **Basics Dashboard fill:** the dashboard is now loaded again with the job's values (before, a Chrome tab already
  on the dashboard only got a new "#" and an earlier page never read it), and AppleScript gets its script the
  documented way. If Chrome can't be told, the log has W-TQC-25 with AppleScript's error number (-1743: Chrome is
  not allowed for PhotoLab's Turnover in System Preferences > Security & Privacy > Automation).
- The dashboard's updated page (delivered separately, with its server) also has a **Clear** button for
  "Recently deleted" (a backup of the database is taken first).

**Test (5 minutes):**
1. Turnover a test job: after Job OK the window darkens with a dialog; clicking the list, scrolling, dropping on it
   or pressing Return for a button under it does nothing. Esc asks to leave; "Keep Going" returns to the dialog.
2. Manual Transfer (drop a folder on the dialog's drop area): the copy's progress shows in the dialog.
3. Route to Elvis Collection on a test job: File Router's window opens, routes and closes by itself; the dialog
   goes on to the Ingest Dashboard question.
4. Basics Dashboard "Yes, shots and package" with a dashboard tab already open in Chrome: it reloads and shows the
   job name and points (with the updated dashboard page on the host).
5. Archive Job: Prepare's progress shows in the dialog; File Router closes after the copy; Done gives "_LTO".
6. Intel Mac (10.13): steps 1 and 4.

## 1.0.0-alpha.147 — Turnover: a guided job workflow; File Router inside it; Deliver is now Export

- **Deliver is now called Export** (same plugin, same settings).
- **Turnover QC is now Turnover**, a step-by-step workflow in a bar above the issue list:
  1. drop the job (as before); 2. it is scanned; 3. fix what's listed; 4. **Job OK**;
  5. **Route to Elvis Collection** or **Manual Transfer** (choose a folder, or drop one on the bar);
  6. **Turnover** copies / uploads; 7. **Add to Ingest Dashboard?** Yes fills the tracking board's new-job dialog
  (as Paperwork's Add to Dashboard; check and Apply in Chrome, then Done) or No;
  8. **Add to Basics Dashboard?** "Yes, shots and package" / "Yes, just shots" / No: the Basics Dashboard opens in
  Chrome (or its open tab comes to the front) with the job name and its 3-star count in 02 Selects filled in
  (Shots in the Can; Photo Packages too) - nothing is saved there by itself; then Done;
  9. **Archive Job**: Prepare for Archive, then File Router's archive zone; then **Done** adds "_LTO" to the job
  folder's name. **Cancel** is there at every step (it stops a running copy or routing; what's done stays done).
- **What is turned over** (Settings... at the bottom): 02 Selects' files without its subfolders (default), 02
  Selects with its subfolders, or the whole job. Manual Transfer never copies over a file (same names: both kept).
- **File Router inside Turnover:** its zones are used by name - "Elvis Turnover" and "Archive" by default, changed
  in Settings...; the File Router window opens in Turnover and runs the drop as usual (Elvis login, checks,
  questions). A **File Router** button opens it there; File Router stays a plugin of its own too.
- The Basics Dashboard fill needs the dashboard's updated page (index.html, delivered separately): it reads what
  Turnover sends in the address. Its address is in Settings... (default http://127.0.0.1:8770).
- Self-tests T-TQC-20..23 (what is turned over, _LTO, the dashboard link, zones by name).

**Test (5 minutes):**
1. Plugins: "Export" and "Turnover" are listed (no Deliver / Turnover QC); Export works as Deliver did.
2. Drop a small test job on Turnover; fix the issues; Job OK. Manual Transfer > choose an empty test folder >
   Turnover: only 02 Selects' files are copied there.
3. Ingest Dashboard: No. Basics: "Yes, shots and package": Chrome shows the Basics Dashboard with the job name and
   points filled in, and the green note; click Done (without saving, or delete the test entry).
4. Archive Job on the test job, with File Router's Archive zone pointing at a test folder: Prepare, then the copy;
   Done: the job folder is now "<name>_LTO".
5. Start again on another copy; at step 6 click Cancel during the copy: it stops and the window closes.
6. Settings...: the zone names on this Mac are listed; Route to Elvis Collection on a test job opens File Router's
   window (dry run first if you like).
7. Intel Mac (10.13): steps 2 and 3.

## 1.0.0-alpha.146 — Upload speed; the whole name on a click; collections' icon; Relations menu; Metadata fixes

- **Upload speed** (Transfers): a cogwheel on a running upload sets a pause between files (milliseconds) and a
  speed limit (Mbps), so a large upload doesn't queue up Elvis while others work. No limit unless set; it
  counts at once, for that upload. The limit paces the upload itself (also within one big file).
- **Click a picture's name** in any Contact Sheet (Elvis or not): the whole name shows, selectable, laid over the
  sheet where the name is - as wide as the name's place, as tall as it needs. It goes on the next click or
  scroll. Clicking the name of the one selected picture again still renames it (not in Elvis).
- **Collections** show their .collection extension and their own icon (list and Contact Sheet) - no more
  four-thumbnail pictures (so nothing is fetched for them).
- **Relations: right-click** - Open in New Window (its folder, the asset selected), Show in This Pane, Copy Name.
- **Metadata:** a category folds shut again (it only opened); a long file name (and the path) wraps - after
  spaces, - _ . / or anywhere in a long run - instead of widening the tools.
- Self-test: T-ELVIS-81 (upload pace); T-ELVIS-30 now expects collections with .collection.

**Test (4 minutes):**
1. Start a big upload; click its cogwheel in Transfers: 500 ms and 20 Mbps; the status line shows both and the
   upload slows; set both to 0: full speed again.
2. Contact Sheet (a normal folder, then Elvis): click a long name: the whole name shows; select part of it,
   Cmd-C; scroll: it goes.
3. An Elvis folder with a collection: the slabs icon and "Name.collection", in the list and the sheet.
4. Relations: right-click a related asset > Open in New Window.
5. Metadata: fold a category open and shut; select an asset with a very long name: the tools keep their width.
6. Intel Mac (10.13): steps 2 and 3 (the cogwheel is the ⚙ character there).

## 1.0.0-alpha.145 — Elvis uploads of long paths fixed; narrower Elvis Tools; Metadata names above values

Carries alpha.144 (the new icons), which was not handed over on its own.

- **Uploads stopped after the first 50 files** with "Elvis answered HTTP 431 ... Request Header Fields Too
  Large": the check "is this name in Elvis already?" goes out in the request's address, and 50 long Elvis paths
  made it longer than Elvis's web server takes. The question is now split by length (about 1,500 characters)
  as well as by count. (T-ELVIS-80)
- **Elvis Tools can be narrower** (190 points, was 260); in Metadata, Find has a row of its own with Empty, Long
  and +/- under it.
- **Metadata: each field's name above its value** (as in the Elvis Browser), both the tool's full width.

**Test (3 minutes):**
1. Drag the big folder (9,000+ files, long paths) onto an Elvis test folder again: it goes past the first 50
   and keeps going; Transfers > Details at the end.
2. Make the Elvis Tools as narrow as they go: Metadata still reads well, name above value.
3. Look at the new icons in the Dock (PhotoLab and the Contact Sheet window).

## 1.0.0-alpha.144 — New icons: PhotoLab and the Contact Sheet Dock icon

- **PhotoLab's icon:** a silver camera on a dark grey tile with a red outline; the lens shows nine dark aperture
  blades and a bright glowing yellow lightning bolt across it (Resources/PhotoLab-icon.svg).
- **Contact Sheet Dock icon** (the second Dock icon while PhotoLab is open): a grid of coloured thumbnails with a
  magnifier over a sunset photo (Resources/SheetDock-icon.svg). The build uses this artwork; the old drawn icon is
  only the fallback.

Test checklist (1 minute):
[ ] 1  After the update: the Dock shows the camera with the yellow bolt and the red outline (if the old icon still
       shows, quit PhotoLab and open it again - macOS caches icons).
[ ] 2  With the Contact Sheet Dock icon on (Settings), the second Dock icon is the thumbnail grid with the magnifier.

## 1.0.0-alpha.143 — Elvis Tools in each Elvis pane; a new Metadata tool with pinned fields; faster uploads; fixes

- **Elvis Tools belong to each Elvis pane.** A skinny strip of icons runs along the right edge of every Elvis pane,
  beside its list or Contact Sheet (the name shows on hover). Click an icon: that tool opens beside the pane's
  contents, following that pane's selection - so it is always clear which pane it is about. Open tools stack top
  to bottom; the button at the foot of the strip folds them away (the icons stay); drag the left edge wider.
  **I** opens Metadata. The window-docked / floating panel of alpha.139 is gone.
- **Metadata tool, after the Elvis Browser's panel:** categories that fold open and shut (click the heading;
  **+/-** folds all), each field's name beside its value, Find, Empty (show empty fields), Long (whole long
  values). One fast list - rows are only made when they scroll into view. Elvis ID is always on top. **Right-click
  a field: Pin to Top** - it shows under Elvis ID (and stays in its category); drag pinned fields to put them in
  your order; right-click again to unpin. Copy Value / Copy Field Name on the same menu. Several assets
  selected: one value where they agree, "[ multiple values ]" where they don't. Still read-only.
- **Uploads start at once.** Getting ready only looks at the files on the drive now. The checks with Elvis (name
  already there, file that came from Elvis) and the sidecar comparisons run as the upload goes, 50 files at a time,
  and RAWs whose newer sidecar must be embedded first are embedded beside the upload while the other files go
  up. (Before, a 9,000-file folder was read file by file for its Elvis ID and asked of Elvis before the dialog.)
  Transfers' **Details...** lists what was skipped on purpose and any problems.
- **Uploads: no byte count** (user): Elvis counts bytes its own way; an upload Elvis answers without an error is
  a success (the two sizes go to the log).
- **Elvis Contact Sheet toolbar trimmed** to what works there: size, Elvis's order, Subfolders. The rest comes
  back as it works with Elvis. Normal folders keep the whole toolbar.
- **Subfolders tab fixed:** coming back to an Elvis tab with Subfolders on showed only folders; it is asked
  again now (one quick query).
- **Drops on the empty area of a Subfolders view** (list or Contact Sheet) go into the folder it shows - in
  Elvis an upload into the folder you are in, on the drive a copy or move as usual.
- **Dirs Only** (status bar, list view): folders (and Elvis collections) only.
- **Space with nothing selected** in a list does what Space on the folder shown does (opens it in the Contact
  Sheet window).
- The Elvis wordmark sits 2 points higher.
- Self-tests: T-ELVIS-78 (pins), T-ELVIS-79 (several assets' metadata).

**Test (5 minutes):**
1. Elvis pane: the icon strip is on its right. Hover: names. Click Metadata: it opens beside; arrow through the
   Contact Sheet: it follows. Open a second Elvis pane: its tools follow it, not the first one.
2. Metadata: right-click Description, Pin to Top; pin Keywords too; drag Keywords above Description. Fold a
   category, +/-, Find "camera". Select three assets: "[ multiple values ]" where they differ.
3. Contact Sheet in Elvis, Subfolders on; switch to another tab and back: the pictures are there.
4. Drag a folder of a few hundred files (some RAW + newer XMP) onto an Elvis test folder: the dialog comes at
   once; Upload; files start going up right away. Transfers > Details when done.
5. Drag a file from a normal pane onto the empty area of an Elvis Contact Sheet with Subfolders on: upload dialog.
6. List view: tick Dirs Only. Click on empty space so nothing is selected, press Space: the folder opens in
   the Contact Sheet window.
7. Intel Mac (10.13) and macOS 26 Mac: steps 1 and 3.

## 1.0.0-alpha.142 — Live Binder builds the combined files as it goes and resumes; Undo History; What's New; plugins in PhotoLab's look

- **Live Binder: the combined InDesign and PDF follow along.** Besides each page's PDF, the whole binder is made as
  "<File Name>.indd" and "<File Name>.pdf" in the destination folder: 20 seconds after the last new picture, and
  right after every Apply. The pair it replaces moves into z_Previous Versions, so the current one always has the
  same name. A rebuild still waiting in the queue gives way to the newer one. The Live bar says when the combined
  files were last made ("combined 14:32"), or that they are updating.
- **Live Binder: Resume.** A Live Binder that was watching when it was closed (or when PhotoLab quit) asks, when it
  is opened again, whether to resume - and lists the pictures that arrived in its source folder meanwhile, all
  ticked: the ticked ones become pages with their PDFs, the others are left out.
- Live Binder's exports never stop for a dialog any more (notes go into the status line), and the source and
  destination folders are checked off the main thread.
- **Edit > Undo History...** (Cmd-Option-Z): this session's file changes - renames, moves, Trash, copies, new
  folders, labels, metadata, capture times - newest first. Select one and Undo it on its own (or Redo it). If a
  later change touched the same items, it says which one to undo first and does nothing. Cmd-Z in a window still
  works; a change already undone from the list is not undone twice.
- **What's New:** after an update, PhotoLab shows once what changed since the version it last ran (these notes,
  without the test checklists). Help > What's New... shows the latest ones any time.
- **Plugins in PhotoLab's look:** Approved, Deliver, File Router and Turnover QC use PhotoLab's theme throughout -
  window backgrounds, text, fields, buttons and tables, and the dark/light appearance as PhotoLab sets it (text fields
  dark in a dark theme on High Sierra too). Deliver's queue and log are no longer black: they follow the theme
  (in a light theme, done = dark green, waiting = the theme's text colour). Approved and File Router share one set of
  theme colours. (InstaBinder keeps its own look; BinderDrop is being replaced.)

Test checklist (5 minutes):
[ ] 1  After installing: the What's New window opens once with these notes. Help > What's New... opens it again.
[ ] 2  Rename a file, move another, rename a third. Edit > Undo History: three rows. Undo the middle one: only
       that move goes back. Rename a file twice, then try to Undo the first rename in the list: it names the
       second one to undo first.
[ ] 3  Live Binder (InDesign Mac): two pictures arrive; ~20 s later "<name>.indd" and "<name>.pdf" appear in the
       destination. Edit a page, Apply: the combined pair is made again; the older pair is in z_Previous Versions.
[ ] 4  Quit PhotoLab while the Live Binder watches; copy a picture into the source; start PhotoLab and open the
       binder: it asks to resume and lists that picture. Add and Resume: it becomes a page.
[ ] 5  Open Deliver, Turnover QC, File Router and Approved in a dark and a light PhotoLab theme: same colours as
       PhotoLab's windows, readable text in both.

## 1.0.0-alpha.141 — Elvis: download, upload, new folders and collections; Relations fixed

- **Download from Elvis.** Drag Elvis assets (list or Contact Sheet) onto a folder in a pane, or use
  File > Download from Elvis... to choose any folder. A dialog says first what will happen: how many originals
  and how big, archived ones left out ("restore them first"), names already in the folder (skipped, or with a
  number if ticked), no room. Cancel is the default button: Return cancels, Download needs a click.
  Just before each file, Elvis is asked again whether it is archived: if it is, it is not asked for (Elvis would
  fetch it from tape). A file is kept only when it is exactly the size Elvis gives for it (an error page in its
  place is never saved), copied into place the checked way, never over another file.
- **Upload to Elvis.** Drag files or folders (from a pane or from Finder) onto an Elvis folder - the pane, or a
  folder in it. The dialog lists: the Elvis folders that will be made, files already in Elvis under the same name
  (skipped - nothing is replaced), XMP sidecars that stay behind (an XMP goes up only when dragged on its own),
  RAWs whose newer sidecar holds other metadata (it is embedded into the RAW on the drive first, checked, so the
  drive and Elvis hold the same file), files that came from Elvis (they carry an Elvis ID; uploaded only if
  ticked, as new assets), hidden files and links (left out). Each file is streamed (never held in memory).
- **New Folder** (Cmd-Shift-N) in an Elvis pane makes an Elvis folder; **File > New Elvis Collection...** makes
  an empty collection; drag Elvis assets onto a collection to add them (nothing is copied or moved).
- **Transfers** tool in Elvis Tools: each download and upload with its progress, Stop, and its problems.
- **Relations fixed:** Elvis wants the bare id at the start of a relation query (`relatedTo:<id>`); PhotoLab
  quoted it, so Elvis found nothing.
- Elvis services (your decision, Decision Log): read ones as before, plus only create, createFolder and
  createRelation; nothing that updates, moves, renames, copies or removes. `tools/check_elvis.sh` pins the lists.
- Found on the way: the client's own word filter refused "profile" (it contains "file"); nothing used it, and
  uploads now rely on the path check before them instead.
- Self-tests: T-ELVIS-5..9 (safety: never over an asset, no replace policy, only "contains" from a collection,
  never an archived original, never a wrong-sized file), T-ELVIS-69..77 (upload, plans, sidecars, body, re-login).
- Not yet: dragging Elvis assets straight into Finder (use Download from Elvis...), copying inside Elvis,
  downloading a whole folder or collection.

**Test (5 minutes):**
1. Elvis Tools > Relations on an asset with a layout or retouch: the related assets now show.
2. Select two small Elvis assets and drag them onto a folder in another pane: the dialog lists them; press
   Return (nothing happens); drag again and click Download: they arrive, Transfers shows the progress.
3. Drag one archived asset with one normal one onto a folder: the dialog says the archived one is left out.
4. In an Elvis test folder: New Folder (Cmd-Shift-N), name it; drag a folder from the drive with a RAW + its
   XMP and a JPEG onto it: the dialog shows the XMP staying behind; Upload: the folder and files appear in Elvis.
5. Drag the same files again: "already in Elvis - skipped". File > New Elvis Collection..., then drag two
   assets onto it: they are added, and still in their folder.
6. Intel Mac (10.13) and macOS 26 Mac: step 2.
## 1.0.0-alpha.140 — Docking stays on this desktop; no stuck tab title; panes dropped outside pop out

- **Dragging a window, pane or tab only lights and docks into windows on the desktop (Space) you are on.** Windows on
  other desktops were taken as if they were under the pointer (macOS calls them "visible"), so their dock areas lit up
  and took the drop.
- **The stuck tab title is gone.** After a tab or pane had been dragged once, dragging a WINDOW onto a dock area
  brought that old drag's title label back, and nothing hid it again: it floated above everything, on every desktop,
  until PhotoLab quit. The label is now shown only during a pane or tab drag, belongs to the desktop in front only, and
  a window drag clears it.
- **A pane or tab let go where there is no dock area pops out** (a Contact Sheet as a floating sheet, a List as a new
  window), unless it is let go over a PhotoLab window on this desktop. Before, any PhotoLab window anywhere counted -
  windows on other desktops, PhotoLab's Desktop (which covers the whole screen) and its dock, palettes - so the drop
  was mostly ignored.
- A pane or tab drag whose mouse-up never arrives (Mission Control or a desktop switch in the middle of it) is now
  cancelled (log W-DOCK-1); before, the next click anywhere was taken as the drop.

**Test (5 minutes):**
1. Two desktops, a PhotoLab window on each, at about the same place. On desktop 1 drag a pane by its bar and a tab
   around: only desktop 1's window lights up. Same with a window dragged by its title bar.
2. Drag a tab out and let go on a dock area; then drag a window by its title bar onto another window's dock area and
   hold: no tab-title label appears near the pointer. Switch desktops: nothing is left floating.
3. Window with two panes: drag one pane by its bar onto the empty Desktop (PhotoLab Desktop on and off): a Contact
   Sheet pane becomes a floating sheet, a List pane a new window, under the pointer. Drag a tab out the same way.
4. Let go of a pane over the middle of another PhotoLab window (no light): nothing happens.
5. Start dragging a pane, swipe to another desktop with the button still down, let go: nothing docks; click
   somewhere afterwards: nothing docks either.
6. Intel Mac (10.13): steps 1 and 3.

## 1.0.0-alpha.139 — Elvis looks like Elvis; the Elvis Tools panel (Metadata, Relations, Print)

- **Elvis panes look like Elvis.** A faint Elvis wordmark sits in the button bar (after Back / Forward / Up,
  fading in and out, cut a little at top and bottom; it runs behind the buttons when the pane is narrow), a
  2-point Elvis-blue line runs along the top of the pane, and Elvis tabs have a blue line along their foot.
  The letters are black on a light bar and white on a dark one (chosen from the bar's brightness, so any
  theme works). The wordmark was made for PhotoLab by the user; it is not WoodWing's logo or font.
- **Elvis Tools panel** (replaces the Elvis Metadata window), after Elvis Browser's right sidebar: a skinny
  strip of icons on its right edge (the name shows beside an icon when the mouse is over it), a click opens or
  shuts a tool, open tools are stacked top to bottom (drag the dividers). Docked on the right of the window
  (drag its left edge to resize; the window grows by its width, like the Inspector) or floating in a window of
  its own: the button at the foot of the strip switches, and the choice is remembered. It follows the pane in
  front. **I** in an Elvis pane opens it with Metadata; Metadata > Elvis Tools shows or hides it.
- Tools: **Metadata** (as before, now in the panel), **Relations** (new, read-only: what Elvis relates the
  selected asset to - one search, the first 200 by name, with thumbnails and the tape badge; double-click
  shows it in its folder), **Print** (the Print window for the selection; Cmd-P as before).
- Next in the panel, in the user's order: Rushes, the LTO restore queue, Downloads.
- Self-tests: T-ELVIS-66 (Relations query, read-only, nothing asked for a folder), T-ELVIS-67..68 (the panel's
  open tools and width).

**Test (5 minutes):**
1. Open Elvis in a pane: the wordmark shows faintly in the button bar, the blue line on top of the pane and
   under its tab. Make the pane narrow: the wordmark slides behind the buttons. Go to a normal folder: all gone.
2. Switch to a light theme (Settings > Appearance): the letters turn black. Back to dark: white.
3. Select an Elvis asset and press **I**: the panel opens docked on the right with Metadata. Arrow through
   the Contact Sheet: Metadata follows. Hover the strip's icons: names show beside them.
4. Click the Relations icon: Relations opens under Metadata. Pick an asset with related files (a layout, a
   retouch): they are listed; double-click one: the pane goes to its folder with it selected.
5. Drag the panel's left edge wider; click the float button at the foot of the strip: the panel moves to its
   own window; click it again: back in the window. Close it with the x; **I** brings it back as you left it.
6. Intel Mac (10.13) and macOS 26 Mac: steps 1 and 3 (icons are letters on 10.13).

## 1.0.0-alpha.138 — Elvis in Elvis's order, the Elvis Metadata window, Print

- **Elvis lists are in Elvis's order, never re-sorted on the Mac.** The order is part of the question to Elvis
  (sort=), so the next 200 always go at the end. **Imported, newest first** is the default in the Contact Sheet, in
  searches and in Include subfolders; browsing a folder in the list stays alphabetical. The Contact Sheet's **Sort** menu
  (and a Sort menu in Elvis's search bar) offers Elvis's orders: Imported, Capture Time, File Created, Shot Date, File
  Name, Rating, Changed in Elvis, File Size, each newest/largest/Z first or the other way; Relevance for searches.
  Picking one asks Elvis again from the start.
- **The next 200 are asked for three screens before the end** (and keep coming while you are that close), so the scroll
  bar shouldn't reach the bottom while there is more.
- **Elvis Metadata window** (Metadata > Elvis Metadata, or I in an Elvis pane): every field Elvis has for the selected
  asset, by Elvis's categories; * = Elvis writes it into the file, 🔒 = not editable in Elvis; archived and
  checked-out shown at the top; Find a field or value; Show empty fields. It follows the selection of the pane in front.
  Read-only in this version.
- **File > Print… (Cmd-P)** - contact sheets, layout prints, boards (not proofs or deliverables): the selected pictures,
  or all shown, on a drive or in Elvis. Layouts 1 per page (picture and its text), 2, 6, 12 per page, and Board (one
  picture as large as the page, turned to the picture). The text under each picture is a **File Info preset** (chosen per
  layout). **Enhance**: one checkbox that spreads each picture's tones so a flat HDR or a dark DNG is readable on a
  black-and-white copier. Paper: US Letter, A4, US Legal, Tabloid. Pictures: the embedded preview, or Elvis's 1600 px
  preview (never an original). A picture that can't be had is marked "Picture not available" in red, and Print says so
  first. The Print dialog's PDF menu saves a PDF.

Test checklist (5 minutes):
[ ] 1  Elvis folder, Contact Sheet: newest imports first; scroll fast to the bottom - more keeps arriving before the end.
       Sort > Capture Time: it starts again in that order. List view: alphabetical.
[ ] 2  Search in Elvis: the bar has a Sort menu (Imported ↓); change it, the search runs again.
[ ] 3  I on an Elvis picture: the Elvis Metadata window; click other pictures, it follows; type in Find.
[ ] 4  Select 7 pictures (a drive folder), Cmd-P: 1 per page shows 7 pages with your File Info text; 6 per page: 2 pages;
       Board: a wide picture gets a landscape page. Tick Enhance on a dark picture: it lightens. Print to a printer or PDF.
[ ] 5  The same in an Elvis folder (Elvis previews, Elvis metadata in the text).

## 1.0.0-alpha.137 — Elvis: its own search bar, 200 at a time, File Info

- **Search in Elvis** has its own bar: just what was searched for and **✕ Back to the folder**. The drive search's
  options (scope, kind, size, dates ...) don't appear there. **Cmd-F searches** in an Elvis pane (no filter bar).
- **Elvis lists load 200 at a time**: folders, collections, searches and Include subfolders show the first 200 at once
  with the total ("200 of 3,412 items loaded"), and the next 200 as the list or the Contact Sheet scrolls near the end.
  The pages come in the list's order (name, date, size, kind); changing the order asks Elvis again.
- **Include subfolders in Elvis** (Contact Sheet): everything below the folder in one Elvis query, 200 at a time - no
  walk through the folders. Elvis stops at 10,000 for one search: past that, the last item says how many more there are
  (narrow the search).
- **File Info in the preview** (and the combo window) keeps your preset and fills its {variables} from the Elvis asset:
  every Elvis field that Elvis keeps in files fills the variables for those file tags (caption, keywords, camera,
  rating, date ...); what Elvis doesn't have stays empty. **Import the field definitions again** (Settings > Elvis)
  once: this needs the file tags they list, which alpha.134 didn't keep.

Test checklist (5 minutes):
[ ] 1  Settings > Elvis > Import Field Definitions again (the same file).
[ ] 2  In an Elvis folder press Cmd-F: the cursor goes to the search field, no filter bar. Search for something: the
       bar shows only the term and Back to the folder; Back returns to the folder.
[ ] 3  Open a folder with more than 200 items: the status says "200 of N items loaded"; scroll down (list and Contact
       Sheet): more arrive before the end, the count goes up. Sort by date: it starts again, newest first if you chose so.
[ ] 4  Contact Sheet > Include subfolders on a big folder: the first 200 at once, more as you scroll. Off: the folder again.
[ ] 5  Space on an Elvis picture with File Info shown: your preset, filled with the asset's caption, keywords, camera,
       date; lines with nothing in Elvis left out. Step through pictures: it follows.
## 1.0.0-alpha.136 — Open With in Settings and Get Info; InstaBinder: tabs, combined Live pages, closing a Live Binder, 2-up export fix, layout names

- **Open With** (Settings > Open With, and Get Info): which app opens each kind of document - the same setting as
  Finder's Get Info > Open with > Change All. Settings lists the usual photo, RAW, layout, video and office types
  (Add Type for any other extension); Get Info of a file has an "Open with" choice for its kind (asks first). It is
  macOS's own preference: Finder, the Dock and PhotoLab follow it. No file is changed.
- **InstaBinder tabs** are as wide as the binder's whole name; only when they no longer fit (narrower window, more
  tabs) do the widest shrink - all to the same width - and their names get cut short.
- **Live Binder: pictures combined onto one page.** When single pages that have their PDFs are combined into a 2-, 3-
  or 4-up, Apply now makes the combined page's PDF under its new shot names and moves the single pages' PDFs into
  z_Previous Versions (once the new PDF is made; if it isn't, they stay and Apply stays offered). A picture pushed
  out of a 4-up gets its own PDF. A page deleted or moved to Outs: Apply moves its PDF into z_Previous Versions.
- **Closing a Live Binder** (Close Binder, or a tab's X > Close Binder) asks which combined files of the whole binder
  to make in its destination folder: Combined PDF, Combined View PDF, Combined InDesign, Combined IDML (the last
  choice is remembered). Export and Close / Close Without Exporting / Cancel.
- **2-up export error fixed** (InDesign: items would leave the pasteboard). A picture filled into a wide, short frame
  reaches far above and below the page, past InDesign's pasteboard (an inch by default). The pasteboard is now made
  large for the export, and if InDesign still refuses, the picture fills its frame centred (noted in the report).
- **Custom layout names** no longer show "%20" for spaces (InDesign handed the file name over URL-encoded); layouts
  imported before are shown with their spaces too.

Test checklist (5 minutes):
[ ] 1  Settings > Open With: the list shows an app for JPEG, PDF, NEF... Change PDF to another app, double-click a PDF in
       PhotoLab: it opens there. Change it back. Add Type "cr3": a row appears; Remove takes it off.
[ ] 2  Get Info (Cmd-I) on a JPEG: "Open with" at the bottom; choosing another app asks (Change All) first.
[ ] 3  InstaBinder: two binders with short and long names - each tab shows the whole name; make the window narrow: the
       long one shrinks first.
[ ] 4  Live Binder: two pictures arrive (two PDFs). Drag one onto the other (2-up), Apply: one new PDF named after both
       shots appears; the two single PDFs are in z_Previous Versions.
[ ] 5  Close Binder on that Live Binder: tick Combined PDF and Combined IDML, Export and Close: both appear in the
       destination folder (watch the progress bar).
[ ] 6  A 2-up with two side-by-side (wide, short) frames and portrait pictures: export as PDF - no error.
[ ] 7  Custom layout imported from "My Test Layout.indd": the shelf shows "My Test Layout".

## 1.0.0-alpha.135 — InstaBinder: top bar buttons, tab X, Live Binder folders, progress bar you can see

From the user's first test of alpha.133:
- **Top bar:** New Binder, Live Binder, Open Binder, Close Binder, in that order, close together at the far right, each
  with an outline so it looks like a button. Apply (when pages wait for new PDFs) appears just left of New Binder.
- **Tabs:** every binder's tab has an X. It asks: **Close Binder** (saved, can be opened again), **Cancel Binder**
  (closed without saving; its working .instabinder file goes to the Trash - exported PDFs and pictures are never
  touched; a binder other Macs have open is only closed here) or **Keep Open**.
- **Live Binder set-up:** the folders are chosen with the dialog's own **Choose Source...** and **Choose
  Destination...** buttons (the old Choose links could not be clicked). The dialog comes back with the folder filled in.
- **Progress bar:** drawn by InstaBinder itself, in two places: the bottom-left of the window and the Export section
  (above the Queue). It fills in the theme's accent colour with the percentage on it, and stays at 100 % for a few
  seconds after an export, so even a one-page export is seen. Self-tests T-IB-32..34 draw the bar, the buttons and the
  tabs' X off screen and check them in CI.

Test checklist (5 minutes, InDesign Mac):
[ ] 1  Top right: New Binder, Live Binder, Open Binder..., Close Binder, outlined, side by side at the right edge.
[ ] 2  Open two binders. Click the X on one tab: the question appears; Keep Open does nothing; Close Binder closes it.
       Cancel Binder on a test binder: it closes and its .instabinder file is in the Trash.
[ ] 3  Live Binder: Choose Source... opens the folder chooser; pick a folder; the dialog comes back showing it. Same
       for Choose Destination.... OK: the Start / Pause / Stop / Settings bar appears under the search field.
[ ] 4  Export one page as PDF: a blue bar with "Exporting .. %" fills at the bottom left AND in the Export section,
       shows "Exported 100 %" and goes away after a few seconds.
[ ] 5  Live Binder test from alpha.133 (steps 3-5): new picture -> page + PDF; edit -> Apply -> _R; Pause/Resume/Stop.

## 1.0.0-alpha.134 — Elvis, read-only

- **Elvis in PhotoLab** (sidebar: Elvis, under Archives; Go > Elvis). Browse Elvis like a drive: folders, collections
  (they open like folders), thumbnails in the Contact Sheet, Space for Elvis's 1600 px preview, Elvis's metadata in the
  inspector, the search field in Elvis's own search language (inside a folder: everything below it; inside a collection:
  its members).
- **Read-only.** Nothing in Elvis can be changed, moved or deleted from PhotoLab, and no original is ever downloaded - only
  Elvis's own thumbnails and previews, so nothing is ever fetched back from tape. Double-clicking an Elvis item says so.
- Archived assets show a tape badge (📼 Archived), checked-out ones a lock with the name.
- A folder with more than 10,000 items (Elvis's limit) shows the first 10,000 and a last item "N more items can't be shown
  by Elvis".
- **Settings > Elvis** (new): the server address, Import Field Definitions (Elvis's admin page saved as HTML, or the JSON
  made from it - needed before logging in; they stay on this Mac and travel with Export PhotoLab Data), the field that marks
  archived assets, and Log Out.
- Logging in: the first visit asks for user name and password and shows the server. They are kept in memory only, until
  PhotoLab quits or you log out. When Elvis ends the session by itself, PhotoLab logs in again and carries on.

Test checklist (5 minutes, any Mac):
[ ] 1  Settings > Elvis: type the server address (http://...). Import Field Definitions: choose the admin page saved as
       HTML (or the assetinfo.json). The line under it says how many fields were imported.
[ ] 2  Type the archived field's name in "Field that marks archived (truncated) assets".
[ ] 3  Click Elvis in the sidebar: the login shows the server. Log in. Elvis's top folders appear.
[ ] 4  Open a job folder: sub-folders, collections and items; Cmd-2 Contact Sheet: thumbnails. An archived asset shows
       "📼 Archived" under its thumbnail. Space on a picture: the preview.
[ ] 5  Open a collection: its members. Search (Cmd-F) in a folder, e.g. a file name: results from below that folder.
[ ] 6  Inspector (or Get Info) on an asset: Elvis metadata by category; fields marked * are the ones Elvis writes into files.
[ ] 7  Double-click an asset: "Elvis items can't be opened here yet". Right-click: no Rename, Move to Trash or Copy.
[ ] 8  Leave PhotoLab on an Elvis folder for 15 minutes, then go to another folder: it lists without asking you to log in.
[ ] 9  Settings > Elvis > Log Out; click Elvis again: the login is asked again.

## 1.0.0-alpha.133 — InstaBinder: export progress bar, Live Binder

- **InstaBinder: progress bar.** While exporting, the bottom-left of the window shows a progress bar with the
  percentage, how many exports wait and which one runs. Within one InDesign document it is estimated from the pages
  and how fast this Mac has been (it learns with every export).
- **InstaBinder: Live Binder** (BinderDrop's, built in). The Live Binder button (top right) asks for a source and a
  destination folder; a bar under the search bar gets Start / Pause / Stop / Settings.
  - Each new picture in the source becomes a page as soon as it has finished copying (BinderDrop's stability check)
    and its PDF is exported into the destination at once.
  - Edit a page that has its PDF (caption, crop, layout...) and an **Apply** button appears top right. Apply exports
    the new PDF as _R, then _RA, _RB ...; the PDF it replaces moves into **z_Previous Versions** in the same folder.

Test checklist (5 minutes, InDesign Mac):
[ ] 1  Export a few pages (or the full binder): the bar at the bottom left fills, shows the percentage and goes away
       when done.
[ ] 2  Live Binder (top right): choose an empty source folder and a destination folder, OK. The bar appears under the
       search field. Start.
[ ] 3  Copy a picture into the source: after about 5 seconds it becomes a page and its PDF appears in the destination
       (the progress bar shows the export).
[ ] 4  Change that page's caption: Apply (1) appears top right. Apply: a ..._R.pdf appears; the first PDF is now in
       destination/z_Previous Versions. Edit and Apply again: _RA.
[ ] 5  Pause, copy another picture in: nothing happens until Resume, then it arrives. Stop: the bar says Stopped.

## 1.0.0-alpha.132 — Approved is a plugin

- **New plugin: Approved** (Plugins > Add Plugin > Approved). The Approved app's page and workflow, unchanged: Setup,
  Find the shot, compare, VERIFIED / WRONG, the staging area, Process staged files (Final Files, PDFs, job folder,
  transfer drive), the review, Retry, Roll back, interrupted work, Purge old backups, the audit trail and the Elvis
  settings with Test Elvis. Its settings are taken over from the Approved app the first time (the app is not changed;
  its Elvis login in the Keychain is shared).
- What PhotoLab adds:
  - Every change goes through PhotoLab: the verified backups, the metadata (PhotoLab's checked writer: a copy is written,
    read back and its picture data proven unchanged before it takes the original's place), the renames, Final Files
    (moves on the same disk, checked copies elsewhere), the job-folder and drive copies, Elvis downloads.
  - Approved still checks every approved file itself afterwards: rating and text read back, every other field unchanged,
    the picture data compared with the backup's.
  - "Delete the originals" and Purge old backups put the files in the **Trash** instead of deleting them.
  - Searching uses PhotoLab's fast folder lister (much quicker on shares) and also **PhotoLab's Archives** (Find Anything
    indexes): instant, and matches on drives that aren't connected are named in the search line.
  - Reveal shows the file in a PhotoLab window. Previews come from PhotoLab's caches.
- PhotoLab's metadata writer now writes PDFs too (XMP), checked natively (the original part of the PDF must stay byte for
  byte the same).

Test checklist (5 minutes; use copies of a few files in a test folder, not real deliverables):
[ ] 1  Plugins > Add Plugin: the chooser opens on the plugins PhotoLab carries (or the disk image's); choose
       Approved.photolabplugin. It opens with your Approved app's settings (Elvis server, folders, field names).
[ ] 2  New session, fill Setup (Terminal e.g. JS). Search a shot number that exists in your test folder (tick its drive;
       on a share pick the folder). The search line shows This Mac / the drive / Archives / Elvis with counts.
[ ] 3  Mark a PSD, a PSB with its _Flat PSD and a PDF VERIFIED. Process staged files: pick a Final Files parent folder
       and a PDF folder, skip the copies. The review lists backups; Approve and copy.
[ ] 4  In PhotoLab: the files are now named ..._JS Appd, in Final Files / the PDF folder; Edit Metadata shows 5 stars and
       the Special Instructions on the PSD and the PDF; the PSB only got the new name.
[ ] 5  Approvals in this session > Roll back: restored copies appear in "Approved Restored" next to where the files were.
[ ] 6  Settings > Purge old backups older than 0 days: the backups go to the Trash.

## 1.0.0-alpha.131 — One rule for RAW + JPG + XMP: combined views treat them as one picture, separate views don't

Decided by the user and Justin. **The view a command comes from decides.**

- **One rule for both views** (the List's "one row" and the Contact Sheet's "one tile" were grouping differently):
  files in the same folder with the same base name (upper / lower case ignored). A camera RAW (NEF, CR3 ...) owns its
  JPG / JPEG / HEIC / HEIF and its .xmp / .acr ("DSC_1.xmp" or "DSC_1.NEF.xmp"). With no camera RAW there, a **DNG**
  owns them (a camera that shoots DNG); beside a NEF of the same name a DNG stands alone (converted later). Two camera
  RAWs of one name, or a JPG + XMP without a RAW: no group.
- **Each view still has its own switch** (Settings > Photography), both **on by default**: List "one row", Contact
  Sheet "one tile". **"The hidden JPEG gets the same metadata" is gone**: combined means always in sync.
- **Combined view: everything goes to the whole picture** - copy, move, drag, paste, Copy To / Move To, the other pane,
  New Folder with Selection, Move to Trash, Delete Immediately, rename, **Batch Rename (one number per picture: DSC_1.NEF
  / .JPG / .xmp all become Job_001.*)**, Find and Replace (names and metadata), stars, labels, rotate, Edit Metadata,
  templates, Adjust Dates, Delete Metadata, Finder colour tags. Before, the Contact Sheet left the JPG behind in a
  rename, a Batch Rename, Find and Replace and colour tags, and the .xmp behind in Move to Trash and Delete.
- **Separate view: exactly the files you pick.** A JPG moved alone leaves its RAW and XMP; an .xmp moved alone is
  its own file. Before, the Contact Sheet always took the .xmp along, even with combining off. Metadata: a RAW's
  metadata still goes to its .xmp (that is where it lives); its JPG is a picture of its own.
- **A JPG never reads or writes the RAW's .xmp any more**: it shows and gets its own metadata. In a combined view they
  are written together anyway.
- **A DNG from a camera that shoots DNG owns its .xmp**: its metadata is written into the DNG and its sidecar (newest
  wins when reading, as for other RAWs). A DNG beside a NEF keeps its metadata inside only, as before.
- **Face tools and the Goodbye Drill always write the whole picture** (the RAW's JPG / HEIC get the same change).
- **Turnover QC**: renaming one file of a raw (also "pick one and give it a name") renames its camera JPGs and its
  sidecar the same way; fixes written to a raw go to its camera JPGs too. **New check: camera JPGs out of step with
  their raw** (any field differs) - **Make them match** gives each pair the values of whichever was changed last (the
  metadata date, else the file date; empty fields included), or confirm to leave them.
- Self-tests: T-PHOTO-115 (the groups; separate = exactly the files picked - safety), T-PHOTO-116 (Batch Rename and
  Find and Replace rename a group as one), T-PHOTO-47 changed (DNG and JPG sidecars - safety), T-TQC-9 (newest wins).

Test checklist (about 5 minutes, one Mac, a test folder on a share with a few NEF + JPG + XMP shots, one JPG + XMP
without a RAW, and a DNG + JPG + XMP without a NEF):
[ ] 1  Contact Sheet (one tile per picture on): rename a NEF tile: its JPG and XMP get the new name. Cmd-Z.
[ ] 2  Select 3 tiles, Batch Rename, Format "Job": each picture is one number (Job_001.NEF/.JPG/.xmp ...). Cmd-Z.
[ ] 3  Find and Replace on names from the Contact Sheet: the JPGs are renamed with their RAWs (the bug you found).
[ ] 4  Move a tile to the Trash: NEF, JPG and XMP all go. Put Back / Cmd-Z.
[ ] 5  Settings > Photography: untick the Contact Sheet box. The JPGs and XMPs are tiles of their own. Drag one JPG
       into another folder: its NEF and XMP stay. Rate a NEF: its JPG keeps its own stars. Tick the box again.
[ ] 6  The DNG + JPG + XMP without a NEF is one tile (DNG+JPG); rate it: the DNG, the JPG and the XMP get the stars.
[ ] 7  The JPG + XMP without a RAW are two tiles.
[ ] 8  List view (one row on): rename a set row; Batch Rename two rows: one number per row.
[ ] 9  Turnover QC on a test job where one camera JPG has a different caption: "JPGs out of step" lists it; Make them
       match; Rescan: gone.

## 1.0.0-alpha.130 — Search fields scroll sideways

- A search (or filter) longer than its field was cut off: the end was there but invisible, with no way to move
  to it. Every search field (the window's Search, its advanced fields, the list's Filter, Settings' search, the
  face database's search) is now one line that scrolls sideways with the cursor, as in Finder.

Test checklist (1 minute):
[ ] 1  Type a long search (longer than the field) in a window's Search: the text scrolls so the cursor stays in
       view; the Left / Right arrows (and Cmd-Left / Cmd-Right) move through all of it.
[ ] 2  The same in the list's Filter field (Cmd-F in a list) and in Settings' search.

## 1.0.0-alpha.129 — Copy toast shows big copies moving; the folder chooser in PhotoLab's colours, and folders can be dropped on it

- The small copy panel (bottom right) now moves during a big copy: before, it only counted whole items, so a
  57 GB folder copy sat at 0 until the end (only Details showed the progress). It now counts the files
  finished inside the folder and the size of the file being written, as the Copies window does.
- The folder / file chooser (Choose a Folder, Save, Open...) follows Settings > Appearance: theme colours,
  readable selected rows, PhotoLab's scroll bars. With the Native theme it looks like macOS.
- Drag a folder onto the chooser (its list or its places): it opens that folder (Choose then takes it). A file
  dragged on opens its folder with the file selected. From Finder or the Desktop; PhotoLab's own windows are
  paused while the chooser is open, so drag from Finder.

Test checklist (about 3 minutes):
[ ] 1  Copy a big folder (several GB) to another drive: the bottom-right panel's bar moves and the GB count rises.
[ ] 2  Dark theme: open any Choose a Folder (e.g. Deliver > output folder): rows readable when selected, scroll
       bars visible. Native theme: looks like macOS.
[ ] 3  In the chooser, drag a folder from Finder onto the list: the chooser is in that folder; Choose takes it.

## 1.0.0-alpha.128 — InstaBinder: per-photo captions, Take control, crop tool upgrades

- **Every drop arrives in alphabetical order** (by file name as Finder sorts, numbers by value), wherever it lands:
  an empty binder, an insertion line or the end. What is already there keeps its order.
- **Each photo has a custom caption** (page tools, per page, pages of 2 to 4 pictures): one caption field per photo,
  a caption under each picture (the pictures make room; stacked pictures get the caption's depth between them),
  in the custom caption's alignment and style; the page's usual custom caption stays. Exported, spell-checked,
  searched. Turning it on or off resets that page's crops.
- **Shared binders: everyone can change the sequence.** A Mac that wasn't the writer moved pages, pictures or
  markers and they jumped back: the writer saw "nothing changed" when only the order had. Fixed.
- **Take control** (status bar, on a shared binder): while ticked, only your Mac changes the binder; the others get
  "iMac2 took control" and are read only (they still see every change). Untick to let everyone edit again. Leaving
  the binder gives control back.
- **Verticals laid out as horizontals** (turned, caption at the bottom) - sometimes: a preview that reached the plugin
  without its rotation made InstaBinder measure the picture lying down. PhotoLab now checks every picture it gives a
  plugin against the file's own pixel size and orientation (a RAW's sidecar first) and turns a preview that lies the
  other way as the file says. A vertical is then laid out as AwesomeBinder5 does: turned, caption along its left.
- **More space between pages** (1.7 times): the insertion line is easier to hit.
- **Crop tool**: **Cmd-Z / Shift-Cmd-Z** undo and redo every change until OK or Cancel. **Round handles** on the
  picture scale it under the crop, keeping its proportions (from the opposite corner or side; where they meet the
  box's handles, Cmd-drag takes the picture's). **Shift**: the box or frame keeps its proportions, a move goes
  straight or at 45 degrees; **Option**: from the centre. **W / H** and **X / Y** are grouped, each pair with a
  padlock that links them.

Test checklist (about 5 minutes; two Macs for 3 and 4):
[ ] 1  Drag ten pictures in from PhotoLab in any order: they arrive A to Z. Drag three more onto an insertion line:
       those three are A to Z there, the rest unchanged.
[ ] 2  A 2-up stacked: tick "Each photo has a custom caption", type in both photo fields: a caption under each picture,
       space between them. Export a PDF: the same.
[ ] 3  Shared binder: on the Mac that opened it second, drag a page to another place: it stays, and moves on the
       other Mac too.
[ ] 4  Tick Take control on one Mac: the other says "... took control" and beeps when you try a change. Untick: it can
       edit again.
[ ] 6  Drop the verticals that came out as horizontals before: turned, caption along the left edge.
[ ] 5  Crop tool: drag a round handle of the picture (it scales), Shift-drag the box's corner (keeps its shape),
       Option-drag (from the centre), then Cmd-Z a few times. Close the padlock between W and H and change W: H follows.

## 1.0.0-alpha.127 — Find and Replace in steps, with recipes

- **Find and Replace takes several steps in order** (Option-Command-F). Each picture is read once, every step runs on
  it in memory, one after the other (each step sees what the one before left), and it is written once, only if the end
  result differs from what is there now. Six steps cost the same reading and writing as one. Preview shows the end
  result; Undo takes the whole run back. **+** adds a step after the chosen one, **−** removes it, **↑ ↓** move it.
- **Keywords and the other lists are split again after every step**: a step that turns "/" into ", " makes new
  keywords, and the next steps see them one by one (so "^" in a regex means the start of each keyword). Empty
  keywords are dropped; at the end each keyword is kept once.
- **Regex** (per step, off by default): a regular expression for those who know them; "$1" in Replace with puts the
  first group back. A regex that doesn't work shows in red and stops Preview and Replace. Match case is per step too.
- **Recipes**: the steps can be saved under a name (**Save As…**), chosen again from the Recipe menu, changed and
  **Save**d, or **Delete**d. Two built-in recipes (they can't be changed; Save As makes your own copy):
  - **Folder path → keywords**: "/" becomes a keyword break, leading folder numbers ("03.", "01_", 1–3 digits, so a
    year stays) go, double spaces become one. Use it after a template put {folderpath} into Keywords; add a first
    step that removes the start of the path (e.g. "/Volumes/Share/Clients/") and Save As your own.
  - **Tidy spaces and underscores**: double spaces and double underscores become one, no space before a comma,
    none at the start or end.
- Recipes are kept on each Mac; **File > Export PhotoLab Data** takes your own along, and Import lists them one by one
  (keep mine, take the imported one, or keep both).
- **What each step did**: choosing a row in the preview shows its text after every step under the list (useful when a
  recipe does something unexpected).
- The steps work on file names too ("Replace in: File names", or names and metadata), as before only on the name, not
  the extension; the batch-rename checks are unchanged.
- **Return now runs Preview, not Replace** (a Return while typing a step must not change thousands of files).
- The one Find / Replace pair from before becomes step 1.
- Self-tests T-PHOTO-112 (steps in order, keywords split again, unchanged pictures not written), T-PHOTO-113 (Tidy on
  text and names, a bad regex, "$1", match case), T-PHOTO-114 (recipes saved and read back, import keep both / replace).

Test checklist (about 5 minutes, one Mac, a test folder on a share with ~20 RAWs in numbered subfolders):
[ ] 1  Metadata template: Keywords = {folderpath}, Replace, on the RAWs. Option-Command-F, Replace in: Metadata.
[ ] 2  Recipe: Folder path → keywords. Click step 1, press "+", then "↑" to move the new step to the top; its Find =
       the start of the path up to the job folder (with the last "/"), Replace with empty.
[ ] 3  Preview (Return): Becomes shows the folder names as keywords, no "03."/"01_"; click a row: the box under the
       list shows the text after each step. Nothing has been written yet.
[ ] 4  Add a step: Find "RAWs", Replace with empty: Preview again: "RAWs" is gone from the keywords.
[ ] 5  Save As "Test path": it is in the Recipe menu. Replace: done, one Undo puts all keywords back.
[ ] 6  Tick Regex on a step and type "(" in its Find: red message, Preview greyed. Fix it.
[ ] 7  Replace in: File names, Recipe: Tidy spaces and underscores, on a file named "A__B  C.jpg": becomes "A_B C.jpg".
[ ] 8  File > Export PhotoLab Data on this Mac, Import on another: "Find and Replace recipe: Test path" is listed.

## 1.0.0-alpha.126 — Metadata: big files in a lane of their own

- **Big pictures no longer hold up the rest when metadata is written.** Pictures of 100 MB or more that are written
  themselves (big PSDs, PSBs, TIFFs) go one at a time to a writer of their own; RAWs, sidecars and smaller files keep
  three writers beside it and never wait behind a big file. Each side helps the other when it runs out of its own
  files. Before, files went in groups of 6 in folder order, so one PSD held up its group and a run of PSDs held up
  everything. How each file is written and checked is unchanged; Stop keeps what is done; Undo is the same.
- **Settings > Photography > Write big files (100 MB or more) in a lane of their own**: on by default; off writes in
  folder order, as before (to compare).
- The log says how the work was split ("METADATA lanes: N big file(s) ...").
- Self-test T-PHOTO-111 (every file in exactly one job; the lanes; each lane helps the other).

Test checklist (about 5 minutes, one Mac, a share):
[ ] 1  A folder with ~300 RAWs and ~20 PSDs/TIFFs over 100 MB mixed in among them. Apply a metadata template to all:
       the bar runs through the RAWs steadily (it may wait near the end for the last big files). Note the time.
[ ] 2  Check a few RAWs and PSDs in the Info panel: the new values are there.
[ ] 3  Settings > Photography: untick "Write big files ... in a lane of their own", apply another template to the same
       pictures and note the time. Tick it again.
[ ] 4  Start a template on the same folder and press Stop half way: what was written keeps its values; Undo takes
       those back.

## 1.0.0-alpha.125 — Tabs take the focus and keep their scroll, the selection moves on after a delete, InstaBinder in PhotoLab's theme

- **A click on a tab focuses its pane** (window, pane or docked sheet): before, the pane that had the focus kept it and
  only the tab changed.
- **Each tab keeps its own scroll position**: switching tabs brings each back where you left it, in List and Contact
  Sheet, also two tabs on the same folder.
- **After Move to Trash or Delete Immediately the selection moves to the next item** (below in the list, the next tile
  in the Contact Sheet); after the last item, to the one before.
- **New Folder with Selection in a Contact Sheet** takes the hidden JPEG twins and XMP sidecars along, as a drag does
  (before, the JPEGs of RAW + JPEG pairs stayed behind).
- **Writing metadata with the progress sheet** (Metadata template, Edit Metadata on many pictures): the panes no longer
  read the folder, the details and the thumbnails again after each file; they do it once, when the sheet closes.
- **Folders of TIFFs listing slowly (first step)**: PhotoLab no longer asks a share for each item's Date Added unless
  the Added column is shown or the list is sorted by it. On some servers that question costs a look into every file
  that a Mac app saved (Photoshop's TIFFs and PSDs). Help > Short Report has a new line, **LISTS**: the slowest folder
  listing on a share so far, how many items the server could not describe in bulk, and how much PhotoLab read from
  shares meanwhile. If TIFF folders are still slow, please retype that line.
- **InstaBinder follows PhotoLab's theme**: the top bar, the tools pane, Outs and the status bar in the theme's sidebar
  colour with its separator lines; text in the theme's colours and font (family and size); buttons as PhotoLab's flat
  text buttons; binders as PhotoLab's tab chips. It follows a theme change at once.
- Self-tests: T-LIST-6, T-LIST-7 (fast listing without Date Added equals the classic listing).

Test checklist (about 5 minutes, one Mac; a share for 6):
[ ] 1  Window with two panes side by side, the left focused. Click a tab of the right pane: the right pane is
       focused (its outline, the window title and the sidebar follow) and shows that tab. Type a letter: the
       right pane takes it.
[ ] 2  One pane, two tabs on long folders. Scroll tab 1 halfway, switch to tab 2, scroll it to the end, back to
       tab 1: halfway. Tab 2: the end. Same in a Contact Sheet.
[ ] 3  List: select the 5th item, Cmd-Backspace: the 6th (now 5th) is selected. Select the last item, Cmd-Backspace:
       the one before it is selected. Contact Sheet: the same with tiles. Undo puts them back.
[ ] 4  Contact Sheet of RAW + JPEG pairs (with .xmp): Cmd-A, Ctrl-Cmd-N: the new folder holds the RAWs, their JPEGs
       and the .xmp files; nothing is left behind.
[ ] 5  Apply a metadata template to 200 pictures: while the bar moves, the thumbnails and the list don't flicker or
       reload; when it closes, the new values show.
[ ] 6  On a share, open a folder of TIFFs in List (Added column hidden): the names come at once. Help > Short Report:
       the LISTS line is there.
[ ] 7  InstaBinder in a dark theme, then a light one (Settings > Appearance): the top bar, the tools on the right,
       Outs and the status bar change with it; binders show as tab chips; text in PhotoLab's font.

## 1.0.0-alpha.124 — Crashes, freezes, updates and quitting: the rest of the first outside review

The remaining findings of the outside review (docs/REVIEWING.md), each checked against the code first.

- **No more freezes on a slow share** when moving to the Trash, Delete Immediately, New Folder with Selection
  (review #18), when a shown folder disappears, and Copy Info as Text on a folder (#19): that work now runs in the
  background, as copying and moving already did. The list updates when it is done.
- **Crashes fixed**: comparing a picture's data during a metadata write no longer maps the files when they are on a
  share or another disk (a share dropping out then crashed PhotoLab; #9); a plugin that ends while PhotoLab is
  talking to it no longer takes PhotoLab down (#17); ExifTool's helper threads keep their pipes until they are done
  (#10).
- **Quitting**: Cmd-Q during an ingest asks first (#12). Update Now never quits while an ingest or a queued copy is
  running - also when one started while the update was being made ready; it is installed at the next quit (#12).
  A queued copy that doesn't stop within 15 s (a slow share) asks "Wait / Quit Now" instead of quitting anyway (#25).
- **Updates**: if putting the new version in place fails and the old one can't be taken back out of the Trash,
  PhotoLab now says so and removes nothing more (before, it said "the old one was put back" and removed the new copy
  too; #11).
- **ExifTool**: an interrupted write to ExifTool is retried; the marker that ends each answer can no longer appear in
  a caption by chance (#23).
- **Lab network hardening**: a share name from another Mac can't lead outside that share (#13); a link inside a
  served folder can't lead outside it (#15); a request must arrive whole within 60 s, and its buffer grows only as
  bytes come (#14); the Archives server never waits for ever for a free slot (#14).
- **XMP written in place**: the padding always goes inside the XMP packet, also when line breaks or NULs follow it;
  a TIFF's XMP entry of an unexpected type goes the normal way (#22).
- **PhotoLab data files** (File > Import PhotoLab Data): a file holding links is refused (#24).
- **InstaBinder**: when the Mac saving a shared binder leaves, the others always take the next Mac's version (#27).
- Self-tests: T-SAFE-110 (PSD check in pieces), T-SAFE-111 (XMP padding).

Test checklist (about 5 minutes, one Mac unless noted):
[ ] 1  On a share: select 20 pictures in a Contact Sheet, Cmd-Backspace: PhotoLab stays responsive; the Delete
       Immediately question comes as before (most shares have no Trash). Cancel.
[ ] 2  Select 3 files, File > New Folder with Selection: the folder appears with them inside, its name ready to type.
[ ] 3  Start an ingest of a card, then Cmd-Q: "An ingest is running" - Keep Running. Let it finish.
[ ] 4  Write a caption to a PSD and to a JPEG on a share: written and checked as before.
[ ] 5  Copy Info as Text with nothing selected: the folder's info is on the clipboard.
[ ] 6  Two Macs, InstaBinder: open one shared binder on both; quit InstaBinder on the Mac that opened it first: the
       other keeps working and its status says it saves the binder.

## 1.0.0-alpha.123 — File safety: fixes from the first outside review

An outside review (another AI model reading the code, docs/REVIEWING.md) found these; each was checked against
the code first. Nothing changes in how PhotoLab looks or works day to day.

- **A change undone only when it really was undone** (review #2, #4): when a metadata change made in place, or a
  batch rename, failed and its old state could not be put back at once (a share dropping out at the wrong moment),
  the note that lets the next start put things back was thrown away anyway. It now stays; the item is reported as
  not done, and nothing more is written to it.
- **Crash recovery never writes over someone else's save** (review #3): after a crash during an in-place metadata
  change, the next start puts the old bytes back only if the file still holds that change. If another Mac or app
  saved the file meanwhile, it is left as it is (log line E-RECOVER-5).
- **Someone else's save wins over a metadata write** (review #5): if another person saves a picture (Photoshop,
  Photo Mechanic, another Mac) while PhotoLab is writing its metadata, PhotoLab now notices just before replacing
  it, keeps their version and reports "was changed by someone else ... Try again." Costs one extra look at each
  file.
- **The card is not erased when the metadata template could not be written at all** (review #7), e.g. without
  ExifTool. Before, nothing written and nothing failed counted as success.
- **Ingest's metadata writes wait their turn** with every other metadata write (review #26), so a star or caption
  given to a just-ingested picture can't collide with the template being written to it.
- **Plugins**: paths with "." or ".." and PhotoLab's own folders (the folder itself, folders not made yet inside
  it, or a folder holding it) are refused (review #6, #8); combining PDFs checks where it writes (#8); replacing a
  file respects Lockdown's No Delete (#16). Delete Immediately refuses paths with "." or ".." too.
- **Unfinished copies on a share without a Trash** (review #20) stay hidden where they are and are reported once,
  instead of being tried again at every start.
- **Ingested-before list**: when it is full (200,000 files) it now drops the oldest entries, not random ones
  (review #21).
- Self-tests: T-SAFE-107 (recovery only over its own change), T-SAFE-108 (paths handed in), T-SAFE-109 (ingested
  list order), T-PHOTO-110 (no erase when the template could not be written).

Test checklist (about 5 minutes, one Mac; these are checks that nothing else changed):
[ ] 1  On a share: give 3 pictures a star and a caption (Edit Metadata). They are written as before (no new message).
[ ] 2  Batch rename 5 files on a share (Rename...), then Undo: names as asked, then back.
[ ] 3  Ingest a card with a metadata template and Erase card on: the copies have the template; the card is erased.
[ ] 4  Turnover QC: make the paperwork PDF twice into the same job folder (it replaces the first one, as before).
       BinderDrop: Make the combined PDF once.

## 1.0.0-alpha.122 — Settings for splits, docking and new windows; smoother file operations; Edit in InstaBinder

- **Settings > General**:
  - **New windows (Cmd-N) open in**: List (the default now), Contact Sheet, Last used view (List or Contact Sheet)
    or Combo Window. With Combo Window, Cmd-Option-N opens an ordinary window in List.
  - **Allow side-by-side panes (Split Right)** and **Allow stacked panes (Split Down)**, both on. Turned off, that
    split button goes, Window > Arrange for it beeps, and dragging a pane, tab or window onto those edges of a
    pane (or of the window) lights nothing and docks nothing there.
  - **Dock a window when it is dragged onto another PhotoLab window**, on. Off: dragging a window by its title
    bar only moves it (panes and tabs can still be dragged by their bars).
  - The path bar is at the bottom by default, and the row spacing (Appearance) is Regular by default. Macs that
    already chose either keep their choice; a theme already saved keeps its spacing.
- **Contact Sheet's Include menu stays open** while you tick and untick types; it closes with a click outside
  it or on its arrow (or Esc). Include Everything and Photos and Folders Only still close it.
- **No more OK to click after a copy, move or replace**: what finished shows in a small panel at the bottom right
  of the window that goes by itself (6 s, 15 s when it has notes to read; Dismiss closes it). A dialog still
  comes when something could not be done.
- **Smoother after file operations**: in the list, open folders stay open with what they showed while their new
  listing is read (before, they closed and opened again after a copy, move, rename or Trash), and the list stays
  scrolled where it was.
- **Option-Shift-Down / Up as in Finder**: selects from the item you started at to the end (or the top) of the
  folder; then Shift-Up / Down move that far end back or forth; a plain Up / Down goes back to the item you
  started at, alone. In the Contact Sheet, Option-Shift-Down / Up select to the last / first picture.
- **Copy in the preview**: text selected in the File Info beside the picture, or in a text file shown, is what
  Cmd-C copies (before: the file's path). After a click back in the list, Cmd-C copies the file again.
- **InstaBinder: right-click > Edit** opens the picture (or the selected pages' pictures) in Photoshop; on a Mac
  without Photoshop, in the Mac's editor for that kind of file. Hold Option: **Edit With...** asks for the app.
- In an FTP tab, Next / Previous Tab, New Tab and Close Tab work (BACKLOG).

Test checklist (about 5 minutes, one Mac):
[ ] 1  Settings > General > New windows (Cmd-N) open in: Contact Sheet. Cmd-N: a Contact Sheet window. Last used
       view: switch a window to List, Cmd-N: List. Combo Window: Cmd-N opens a combo window.
[ ] 2  Untick Allow stacked panes: the Split Down button is gone in every pane; drag a tab onto the bottom edge of
       a pane: nothing lights; onto its right edge: a pane opens there. Tick it again: the button is back.
[ ] 3  Untick Dock a window...: drag a window by its title bar over another window and let go: it only moves.
[ ] 4  Contact Sheet > Include: untick JPG, then tick TIF: the menu stays open and the sheet changes behind it.
       Click outside: it closes.
[ ] 5  List with two folders expanded: copy a file into one of them from another pane, then move one out: the
       folders stay open, nothing blinks. Copy with a name clash > Replace: no OK to click, a panel shows and goes.
[ ] 6  In a list, select the 5th item, Option-Shift-Down: 5th to the last selected. Let go of Option, Shift-Up
       twice: the end moves up two. Plain Down: only the 5th item.
[ ] 7  Space on a picture, drag across text in File Info, Cmd-C, paste into TextEdit: the text, not a path.
[ ] 8  InstaBinder: right-click a picture > Edit: Photoshop opens it. Hold Option: the item reads Edit With...

## 1.0.0-alpha.121 — Shared binders from a Mac's own shared folder

- **A binder in a folder (or on a drive) a Mac shares itself** now works as a shared binder too: the Mac
  sharing the folder opens it from its own disk, the others through the share, and they find each other. The
  pictures in that folder show on every Mac. Before, the sharing Mac counted it as "only on this disk".
- PhotoLab now learns which folders this Mac shares whenever the Lab Network is on, not only in server mode.
  Window > Lab Network lists them ("Shared from this Mac: ..."). If macOS won't list them (it may need an
  administrator), add them there with Add Shared Folder.
- A binder in a folder nobody else can reach says so in its status line.

Test checklist (two Macs, about 3 minutes):
[ ] 1  On Mac A, share a folder (System Settings > General > Sharing > File Sharing). Window > Lab Network on A lists
       it under "Shared from this Mac".
[ ] 2  Make a binder in that folder on A (pictures from that folder). On Mac B, connect to A's share and open the same
       binder: both status lines say "shared with ...", and B shows the pictures.
[ ] 3  Change a caption on B: it shows on A. A binder in a folder A doesn't share: A's status line says it isn't shared.

## 1.0.0-alpha.120 — InstaBinder: several people on one binder

- **Work on one binder together.** Open the same .instabinder on several Macs (Lab Network on): every change shows
  on the others within a moment. The Mac that opened it first saves it; the others send it their changes. When
  that Mac closes the binder or quits, the next one takes over without anyone noticing.
- **Who is where**: a tag with the other Mac's name, and an edge in its colour, on the pages it has selected.
- **The same thing changed on two Macs at once**: the change that arrived first stays; the other Mac is told, for
  example "iMac3 changed the same custom caption on page 12 at the same time, so your change was not applied."
- **Undo** takes back only your own change; what others changed meanwhile stays.
- **Safety**: a binder open on a Mac this one can't reach (Lab Network off there or here, or that Mac crashed)
  opens with "... is open on iMac3" - Open Read Only or Edit Anyway, and the question "Did you enable your Lab
  Network?". If another Mac saves the binder while this one can't see it, this Mac stops saving it and offers
  Save a Copy (your version next to theirs). Lab Network off: the status line says so.

Test checklist (two Macs, about 5 minutes):
[ ] 1  Both Macs: Lab Network on (Window > Lab Network). Mac A opens a binder on a share; Mac B opens the same file.
       B shows "Joining A..." for a moment, then the binder; both status lines say "shared with ...".
[ ] 2  Select a page on A: B shows A's name on it. Type a custom caption on B: it appears on A. Drag pages around on
       A: B follows.
[ ] 3  Click into the same page's custom caption on both; type on A, then on B within a second: B gets "A changed
       the same custom caption on page N at the same time, so your change was not applied."
[ ] 4  Undo on B: only B's last change goes. Close the binder on A: B keeps working (status: B saves it). Reopen
       on A: A joins B.
[ ] 5  Lab Network off on B, open the binder there while A has it open: "... is open on A": Open Read Only. Typing
       does nothing (beep). Turn it on again and reopen: it joins.

## 1.0.0-alpha.119 — InstaBinder: double-click a binder, tidier tools

- **Double-click an .instabinder** in PhotoLab or in Finder: InstaBinder opens (starting if needed) with that binder.
  Finder learns that PhotoLab opens these files when this version is installed (if Finder still offers another
  app: right-click > Get Info > Open with: PhotoLab > Change All...).
- **Delete** on a placeholder removes it instead of moving it to Outs (on a page with pictures too: the pictures go
  to Outs, the placeholders don't). Dragging a placeholder into Outs still keeps it there; Delete in Outs removes it.
- **Placeholders and Markers**: the explanations wrap onto more lines instead of being cut short; the two boxes have
  their names underneath and a line between them.
- **Highlight...**: the text box has four lines (Return starts a new line).

Test checklist (about 3 minutes):
[ ] 1  Quit InstaBinder. Double-click a binder's .instabinder in PhotoLab: InstaBinder opens with it. With InstaBinder
       open, double-click another one: it opens in a new tab. Double-click one in Finder: the same.
[ ] 2  Make the tools pane narrow and wide: the Placeholders and Markers explanations wrap, nothing is cut. The
       boxes read "Placeholder" and "Marker".
[ ] 3  Select a page with only a placeholder > Delete: it is gone, not in Outs. A 2-up with a picture and a placeholder
       > Delete: the picture is in Outs alone. Drag a placeholder into Outs: it stays there.
[ ] 4  Highlight... a picture with two lines of text: both show, as large as fits.

## 1.0.0-alpha.118 — FTP stays in its own tab

- **FTP belongs to one tab now.** Connecting to an FTP server in a tab no longer takes over the pane's other
  tabs: before, clicking another tab changed its path bar and title but still showed the FTP listing (the FTP
  view belonged to the pane, not the tab). Now each tab shows its own folder or server; coming back to the FTP
  tab shows it as you left it, with the same connection and console (nothing is read again).
- The FTP tab is called "FTP - " and its folder on the server (at the top, the server's name). Closing the FTP tab logs out of that server; the other
  tabs stay as they are. Cmd-T in an FTP tab opens a tab of the local folder you were in before connecting.
- A pane with an FTP tab (in front or not) can't be dragged, docked or moved to a new window (as an FTP pane
  before). Its other tabs can still be dragged out.

Test checklist (about 3 minutes):
[ ] 1  A window with 3 tabs of different folders. In the middle tab, connect to an FTP server: that tab shows
       the server and its console; its tab title is "FTP - <folder>".
[ ] 2  Click the first and third tabs: each shows its own folder (list or Contact Sheet), path bar and title
       match. Back to the FTP tab: the same server folder and console, no new login in the console.
[ ] 3  In the FTP tab, open a folder on the server, switch away and back: still there. Back at the server's
       top goes to the local folder in that tab only.
[ ] 4  Close the FTP tab: the console's server logs out (log line "FTP ...: tab closed"); the other tabs work.
[ ] 5  Two FTP tabs on different servers in one pane: switching between them shows each one's own listing
       and console.

## 1.0.0-alpha.117 — InstaBinder: placeholders, markers, highlights, preflight

- **Placeholders and Markers** (new tools section): type a text, pick a colour, drag a box into the binder.
  A **placeholder** (Horizontal or Vertical) is a picture still to come: it goes anywhere a picture goes (zones,
  splits, layouts) and exports as a coloured frame with its text as large as fits. Drop a real picture on it
  (from the binder or from PhotoLab) and it takes its place. Pages with a placeholder have a thin double edge.
  A **marker** goes between pages to mark a spot ("sequenced to here"): see-through, dashed edge, never exported,
  not counted in page numbers. Delete removes it.
- **Highlight**: right-click a picture > Highlight...: a colour and a text (the last ones are remembered). A thick
  edge, a see-through wash and the text, in the binder and in the export; the page gets a thick edge of that
  colour in the grid. Remove Highlight in the same menu. Drop a picture on a highlighted one: it replaces it
  (the old one goes to Outs) and the highlight goes.
- **Preflight** when you export: unhandled highlights, placeholders, typos and missing links - "This export has:
  ...", "Preflight pass with notes: ..." (ignored word spellings listed) or "Preflight pass, all clean." Export
  Anyway or Cancel. Captions the spelling checker went past are not checked again until they change. With missing
  pictures the export now goes on, leaving their frames empty.
- **Numbered custom captions**: in a custom layout, text frames named or reading "custom caption 1", "custom caption
  2"... each get their own field (text, alignment, style) for the selected page. Import the layout again to get them.
- **Stay on top** works: off is now an ordinary window (before it still stayed above PhotoLab).
- **Dragging pages** shows a small picture under the pointer, so the drop lines and zones stay visible.

Test checklist (about 5 minutes):
[ ] 1  Open Placeholders and Markers. Type "Detail to come", pick magenta, Vertical; drag the Placeholder box onto the
       right half of a page: a 2-up with an upright magenta frame and the text. Drag a picture from PhotoLab onto it:
       the picture takes its place.
[ ] 2  Drag the Marker box between two pages: a dashed yellow page; the pages after it keep their numbers. Select it
       and press Delete: it is gone.
[ ] 3  Right-click a picture > Highlight..., red, "Fix sky": edge, wash and text; the page has a red edge. Quit and
       reopen InstaBinder: Highlight... offers red / "Fix sky".
[ ] 4  Type "teh" in a custom caption, Export Full Binder: "This export has: 1 unhandled highlight / 1 typo: teh".
       Cancel, Check Spelling..., Ignore it, export again: "teh" is now listed as 1 ignored word spelling. Remove
       Highlight, export: "Preflight pass with notes". Highlight again, Export Anyway: the PDF shows the highlight;
       no marker page.
[ ] 5  A custom layout with frames "custom caption 1" and "custom caption 2": import, drag it in, type both with
       different alignments; export: each frame has its text.
[ ] 6  Untick Stay on top, click a PhotoLab window: it covers InstaBinder. Tick it: InstaBinder stays in front.

## 1.0.0-alpha.116 — Updates: drop GitHub's download as it is

- **The update download is dropped as it is.** GitHub wraps every artifact in a zip of its own, so
  the old "PhotoLab-update" download was a zip around PhotoLab-<version>.zip around the app (Finder can
  open both layers at once and show just the app). Renamed and dropped, it failed with "does not hold
  exactly one app". Now the artifact is called **PhotoLab-<version>**, its download is
  **PhotoLab-<version>.zip**, and the updater opens one zip inside another. Download it, don't unzip, don't
  rename, drop it in PhotoLabApp.
- **This one time** (Macs on alpha.108-115 have the old updater): on one Mac, run in Terminal
  `ditto -x -k ~/Downloads/PhotoLab-1.0.0-alpha.116.zip /Volumes/Stills/Z_SOFTWARE/PhotoLabApp/`
  (that puts the inner zip in the folder), then Update Now on each Mac. From alpha.117 on, drop the
  download as it is.

Test checklist (about 3 minutes):
[ ] 1  Download artifact PhotoLab-1.0.0-alpha.116 from the run; it is PhotoLab-1.0.0-alpha.116.zip.
[ ] 2  Remove the renamed zip from your last try from PhotoLabApp. Run the ditto line above. Within ~2 min:
       the toast and the status-bar Update button. Update Now: PhotoLab quits and opens as alpha.116
       (About).
[ ] 3  Next release (alpha.117): drop its download as it is (no Terminal); it updates.

## 1.0.0-alpha.115 — InstaBinder: the first test's notes

- **Tools in sections** that open and close - Captions, Layout, Custom Layouts, Presets, Export - all closed the
  first time; InstaBinder remembers which are open. Long texts (the export location, a missing picture's name)
  no longer widen the tools; they are cut short, the whole text in a tooltip.
- **The picture's name under the pointer**, at once, in the page grid.
- **Search bar** over the grid: type part of a file name or caption - the first page with it is selected; Return
  or the arrows go to the next / previous one.
- **Export queue**: click Export as often as you like; exports wait their turn in the list at the bottom of the
  Export section. Stop ends the running one (after its current document) and drops the waiting ones.
- **File Name** is filled with the job's name when the first pictures are dropped (change it as you like).
- **Selected pages (Combined)** get their page numbers in the name: `name_p1-p8.pdf`, `name_p1-p8_View.pdf`
  (gaps: `name_p1-p3_p7`). Individual pages stay `name_DSC1234`.
- **Stay on top** (footer): on, InstaBinder stays above every window; off, it behaves as before.
- **Space on a Photoshop file** shows PhotoLab's own screen-size preview when PhotoLab has one; a file on a local
  disk or up to 80 MB is read for one; a big file on a share keeps the thumbnail (nothing big pulled over the network).
- **Check Spelling...** (Captions): American English, macOS's spelling checker. Type the correction and press
  Return (Return again on an unchanged word goes to the next one), Ignore, Ignore All (this round), Learn;
  Learned Words... lists the learned words to delete. At the end: "All words were checked. Starting from the
  beginning."; nothing left: "All Clear".
- Oval and polygon slots of custom layouts show in their shape.
- Dark themes: plugin windows (all plugins) use macOS's dark look, so text fields are no longer white (10.14+).
- The leftover "Custom layouts come in a later release" line is gone.

Test checklist (about 5 minutes):
[ ] 1  InstaBinder in a dark theme: the tools' sections are closed; open Captions and Export. Text fields are dark
       and readable. Set a very long Export Location: the tools pane does not get wider.
[ ] 2  Point at a picture in a 4-up: its name shows at once. Type part of a name in the search bar: that page is
       selected; Return: the next one.
[ ] 3  Drop pictures into a new binder: File Name shows the job's name. Select pages 1-3 and 7 > Export Selected
       Pages (Combined): name_p1-p3_p7.pdf. Click Export Full Binder twice quickly: both appear in the queue and run
       one after the other.
[ ] 4  Space on a page with a big PSD on a share: the thumbnail, at once. A PSD PhotoLab previewed before: sharp.
[ ] 5  Type "teh" in a custom caption > Check Spelling...: "teh" is shown with "the"; Return changes it; at the end
       "All Clear". Learn a word, open Learned Words..., delete it.
[ ] 6  Tick Stay on top, click the Finder: InstaBinder stays in front. Untick it: the Finder covers it.

## 1.0.0-alpha.114 — InstaBinder (release 5): custom layouts

- **Custom Layouts** shelf in InstaBinder's tools. Drop a single- or multi-page **.indd / .idml** on it: InDesign
  imports each page as a layout. In the layout file, **empty frames are picture slots**; a text frame that says
  (or is named) **caption** gets the captions, one that says **custom caption** gets the custom caption alone.
  Everything else (logos, lines, other text) stays as the layout's design.
- **Drag a layout into the binder**: an empty page of it (dashed slots). Drag pictures (pages, or pictures out of
  other pages) onto its slots; a slot that has a picture gives it its own page right after. Only US Letter
  landscape layouts go into a binder ("This template is not the same size as the binder you are making.";
  such layouts have an orange edge on the shelf).
- Taking a picture out empties its slot; Break Up empties all of them. The crop tool moves and scales pictures
  in their slots (the slots stay as the layout has them).
- Right-click layouts on the shelf: **Export to a Folder...** (to share them), **Delete Layout** (to the Trash).
  Export PhotoLab Data takes the layouts along.
- Export through InDesign brings each layout page in with its design, the pictures in its slots and the captions
  in its caption frames.

Test checklist (about 5 minutes; a Mac with InDesign):
[ ] 1  Make a 1-page US Letter landscape InDesign file: a logo (placed picture), two empty frames, a text frame
       saying "caption". Drop it on the Custom Layouts shelf: a layout with its preview and 2 dashed slots.
[ ] 2  Drag it into the binder: an empty page. Drag two single pages onto its slots: they fill them; the caption
       shows in the caption frame. Drag a third onto a full slot: it replaces it, the old picture gets its own page.
[ ] 3  Crop Tool on that page: the picture moves inside its slot; the frame does not change.
[ ] 4  Export Full Binder: the PDF page has the logo, the pictures in their slots and the caption.
[ ] 5  Right-click the layout > Export to a Folder...: .idml, .jpg, .json there. Delete Layout: gone from the shelf;
       the page in the binder keeps its shape.

## 1.0.0-alpha.113 — InstaBinder (release 4): open InDesign binders, Relink, pictures that change

- **Open Binder...** (or drop the file) now also takes **.indd** and **.idml**. A binder InstaBinder exported comes
  back exactly as it was (crops, captions, settings) - from an IDML even without InDesign. Other binders
  (BinderDrop's, hand-made) are rebuilt: pages with 1-4 pictures in the layout they stand in, each page's text
  kept as its own caption; pages without a picture or with more than 4 are left out (InstaBinder says so).
- **Missing pictures** show red with "Missing: name"; the Page line in the tools says where they were.
  Right-click > **Relink...**: point at where it is now; other missing pictures in that folder are relinked too.
- **Pictures that change** while a binder is open are redrawn by themselves (PhotoLab watches them: changes
  made on this Mac, by PhotoLab, or reported by the lab network). **Cmd-R** (Binder > Check Links) checks every
  picture - for changes another Mac made outside PhotoLab.

Test checklist (about 5 minutes):
[ ] 1  Open Binder... > an .idml InstaBinder exported (on a Mac without InDesign too): pages, crops and captions as exported.
[ ] 2  Open a BinderDrop binder (.indd): its pages appear (4-ups as 4-ups), captions kept; a note says it was rebuilt.
[ ] 3  Rename a picture used in a binder in the Finder: its page turns red, the Page line names it. Right-click >
       Relink... > the renamed file: back to normal; Cmd-Z undoes it.
[ ] 4  Open a picture of the binder in Photoshop, change it, save: within a few seconds the page shows the change.
[ ] 5  Cmd-R: "Links checked: nothing changed".

## 1.0.0-alpha.112 — InstaBinder (release 3): the crop tool

- **Crop tool** in InstaBinder: select pages, then **Crop Tool...** (in the tools, under Presets) or right-click >
  **Crop...**. The selected pages are in a filmstrip at the bottom; click one to work on it.
  - **A one-picture page**: the whole picture with its crop box. Drag the box's edges or corners to size it,
    its middle to move it; its edges snap to the picture's edges (3 px). **Picture size** scales the picture
    behind the box (120 % crops in to the middle); **W / H / X / Y** are the box in % of the picture.
  - **A multi-picture page**: the page with each picture in its frame; click a picture to work on it (the
    others dim). Drag a frame's edge: its neighbour's edge follows, keeping the gap; edges snap to the
    normal layout. Drag inside the frame to move the picture (it snaps to the frame's edges). Picture size,
    and W / H / X / Y of the frame in inches. **Fit in Frame** / **Fill Frame**.
  - **Rotate Left / Right** (a quarter turn; a turned horizontal becomes a vertical and the page lays out for
    it), **Center Crop**, **Reset** (no crop; a multi-picture page goes back to its normal layout).
  - Arrow keys (in the fields or on the picture) and the little arrows: fine steps; with **Shift**: coarse.
  - **OK** keeps every change (one Cmd-Z undoes them all); **Cancel** (or Esc) drops them.
- The grid, Space preview and the export show the crops and turns: InDesign gets each picture turned and
  placed exactly as drawn, its frame cropping it.

Test checklist (about 5 minutes):
[ ] 1  Select a horizontal single page > Crop Tool. Drag the box's right edge in: the page in the filmstrip gets
       narrower. Drag the box near the picture's edge: it snaps. Picture size 120: crops in to the middle. OK:
       the grid shows the crop; Cmd-Z undoes it.
[ ] 2  Rotate Right on a horizontal: it becomes vertical on the page (turned, caption on the left). OK.
[ ] 3  A 4-up > Crop Tool: click the top-left picture, drag its right edge: the top-right frame follows, the gap
       stays. Drag the picture inside its frame. W field: up arrow, then Shift + up arrow. Reset: normal 4-up.
[ ] 4  Change something, then Cancel: nothing changed in the grid.
[ ] 5  Export Full Binder (Mac with InDesign): the PDF shows the same crops and turns as the grid.

## 1.0.0-alpha.111 — InstaBinder (release 2): export through InDesign

- **InstaBinder exports** (the Export section at the bottom of its tools):
  - **Export Selected Pages (Combined)** (one InDesign document of the selected pages, in binder order),
    **Export Selected Pages (Individual)** (one document per page) and **Export Full Binder**. Outs are never
    exported. Tick what is made: **Indd**, **IDML** (opens in older InDesigns), **PDF**, **View PDF**.
  - InDesign builds the pages exactly as the grid shows them: frames, turned verticals, fit / fill, captions
    with their fonts, styles and alignment. A missing picture stops the export before InDesign starts (they
    are listed); a font InDesign lacks is reported.
  - **PDF preset** and **View PDF preset** menus (the View PDF is a second PDF made with its own preset, e.g.
    [Smallest File Size]); **Refresh List from InDesign** (in each menu), **Import .joboptions...**, **View PDF
    Settings...** (the presets' main settings).
  - Names: the **File Name** field (empty: asked when exporting). `<name>.indd / .idml / .pdf`,
    `<name>_View.pdf`; individual pages `<name>_<shot>` (several pictures: `DSC1234-DSC1240`). A name already
    used by any of those files gets `_R`, `_RA`... - nothing is ever written over.
  - **Export Location** (empty: asked; the chooser starts in the pictures' folder). Choosing one moves the
    binder's working file there too.
  - Several InDesign versions on one Mac: choose which in the Export section (the newest by default).
  - **Stop** ends an Individual export after the document InDesign is making.

Test checklist (about 5 minutes; a Mac with InDesign):
[ ] 1  In a binder with a single horizontal, a turned vertical, a 2-up and a 4-up (one page with a custom caption,
       Right / Bold): Export Full Binder with File Name empty: asked for a name and folder. InDesign makes
       <name>.indd, .idml, .pdf and <name>_View.pdf. Open the PDF: pages look like the grid; the View PDF is smaller.
[ ] 2  Export Full Binder again: <name>_R.* appear; the first files are untouched.
[ ] 3  Select 2 pages > Export Selected Pages (Individual): <name>_DSC....pdf per page (the 2-up: both shots).
[ ] 4  PDF preset menu > Refresh List from InDesign: your own presets are listed. Import .joboptions... with a
       .joboptions file: it is chosen. View PDF Settings... shows both presets' settings.
[ ] 5  Choose an Export Location: the .instabinder file moves there. Open the .idml on the Mac with the oldest
       InDesign: it opens.

## 1.0.0-alpha.110 — InstaBinder (release 1): arrange binder pages

- **InstaBinder**, a new plugin (Plugins > Add Plugin > InstaBinder.photolabplugin; docs/INSTABINDER.md). This
  first release arranges binders; exporting through InDesign comes next.
  - Drop pictures or folders (from PhotoLab or the Finder) on the left: each picture becomes a page, drawn as it
    will print - BinderDrop's page, verticals turned with the caption along the left edge, captions in Minion
    Pro 12 pt. A folder adds its pictures, not its subfolders; other files are ignored; a picture already in
    the binder is not added twice.
  - Drag pages to reorder (a line shows where they land). Drag one page onto another page: its zones light
    where the picture will go - halves (2 pictures), left / middle / right or the corners (3), quadrants (4-up);
    on a 4-up the picture replaces that quadrant and the replaced one gets its own page right after. Hold
    **Option** for the other set of zones. Drag a picture out of a multi-picture page (start the drag on the
    picture; on the margin or caption the whole page moves), or right-click > **Break Up**.
  - **Outs** (under the tools): Delete or drag pages there; drag them back. Not exported.
  - Global Caption with variables (`{filename}` by default; PhotoLab's own variables and `{shot}`,
    `{jobname}`, `{page}`, `{pages}`; a multi-picture page shows the part its names share, no shot), font,
    size and style; per page: Override global caption, Custom Caption (on a new line or appended, alignment,
    style), Pictures Fit / Fill. Gap (1/8 in), margins, caption space, hole punch (1/2 in, top), rotate
    verticals. **Presets** save and recall all of these; one can be used for new binders. Export PhotoLab Data
    carries them.
  - Space: the page large (arrow keys, Esc). Cmd-Z / Cmd-Shift-Z for every change. Several binders as tabs.
  - Each binder saves itself a moment after every change as `<name>.instabinder` next to its first picture
    (through PhotoLab: written beside, read back, then swapped in). Open Binder... or drop it to open it again.
  - The status bar shows which InDesign this Mac has (or that it has none: arranging works without it).
- Plugin protocol 4 (docs/PROTOCOL.md): a plugin's working file (host.files.writeState) and PhotoLab's
  variables for plugins (host.template.render / menu). Older plugins keep working.

Test checklist (about 5 minutes):
[ ] 1  Plugins > Add Plugin > InstaBinder; open it. The status bar names the InDesign version on this Mac.
[ ] 2  Drop a folder of 6+ JPEGs (with a text file and a subfolder in it): one page per picture, in name order;
       verticals turned, filename captions. Drop the folder again: "already in this binder".
[ ] 3  Drag page 3 between pages 5 and 6. Drag page 1 onto the right half of page 2: a 2-up; Cmd-Z undoes it,
       Cmd-Shift-Z redoes it. Make a 4-up by dropping onto quadrants; drop one more on a quadrant: it replaces
       it and the old picture appears right after. Hold Option over a 2-up: rows instead of columns.
[ ] 4  Drag one picture out of the 4-up onto Outs; right-click the page > Break Up. Delete a page: it goes to Outs.
[ ] 5  Type a custom caption for a page, untick On new line, set Right / Bold; set the global caption to
       "{jobname} {headline}". Space shows the page large; arrows go through the pages.
[ ] 6  Close InstaBinder; the pictures' folder has "<name>.instabinder". Reopen InstaBinder, Open Binder...:
       everything is back, Outs too. Presets > Save These Settings as a Preset, change the gap, recall it.

## 1.0.0-alpha.109 — Include remembered; New Folder button; turned pictures keep their shape; the Desktop does what Finder's does

- **Include remembered**: the Contact Sheet's Include choices (folders, each file type) are kept for the next
  Contact Sheet and the next launch. With two windows set differently, the one closed last wins (at Quit:
  the front window).
- **New Folder button** left of the view buttons (a folder with a sparkle; not one of the view buttons): a new
  folder in the folder shown, its name ready to type. The right-click menu has **New Folder in This Folder**
  too, whatever is selected (for a folder with no empty space to right-click).
- **Turned pictures**: a rotated picture could show squeezed into its old shape. The thumbnail now always keeps
  its proportions (and its frame follows the pixels shown). If it still happens, say which file type and
  whether it was a RAW+JPEG set.
- **The Desktop does what Finder's does** (checked against Finder's Desktop):
  - Moving icons with keys, as in Finder: **Option** copies (on the Desktop the copies land where let go;
    green + pointer), **Command** moves (also to another drive), **Option-Command** makes aliases (curved
    arrow pointer). Over a PhotoLab or Finder window it becomes a normal drag, where macOS's keys apply.
  - Right-click an item: Open With (with the default app first), Show Original (aliases), Compress,
    Duplicate, Make Alias, Quick Look, New Folder with Selection (several items), as well as Open, Get Info,
    Rename, Copy, Move to Trash / Eject.
  - Keys: Cmd-D Duplicate, Cmd-L / Ctrl-Cmd-A Make Alias, Cmd-V Paste (copies, at the pointer), Option-Cmd-V
    Move Here, Shift-Cmd-N New Folder (at the pointer), Ctrl-Cmd-N New Folder with Selection, Cmd-E Eject,
    Cmd-R Show Original, Cmd-Y Quick Look, Tab / Shift-Tab next / previous by name, and typing a name's first
    letters selects it. (Already there: Space, arrows, Return rename, Cmd-O, Cmd-I, Cmd-C, Cmd-A,
    Cmd-Delete, Cmd-Z.)
  - Not done (yet): spring-loaded folders (hovering over a folder while dragging opens it), Finder tags.

Test checklist (about 5 minutes):
[ ] 1  Contact Sheet: Include > turn off Folders and .xmp. Close the window; open a new Contact Sheet: the same.
       Two sheets set differently: close A then B - the next one opens as B. Quit and start: as the front one.
[ ] 2  The folder-with-sparkle button left of the view buttons: an "untitled folder" in the folder shown, name
       ready to type. Right-click a file > New Folder in This Folder: the same.
[ ] 3  Rotate a horizontal picture (and a RAW+JPEG set) right in the Contact Sheet: it turns upright, not squeezed.
[ ] 4  Desktop: hold Option while moving an icon and let go elsewhere on the Desktop: a copy there (green +).
       Option-Command onto a spot: an alias. Command-drag a file onto a drive icon: moved (not copied).
[ ] 5  Desktop: right-click a file: Open With lists apps, the default first; Duplicate, Make Alias, Compress work;
       Cmd-Z undoes each.
[ ] 6  Desktop keys: Cmd-D, Cmd-L, Shift-Cmd-N (at the pointer), Cmd-C then Cmd-V on another file from a
       PhotoLab window, Tab, and typing "re" selects the first item starting with re.

## 1.0.0-alpha.108 — Updates from the share; Contact Sheet tag dots fixed; Comm Keep on top; Dock menus

- **Updates from the share** (Settings > Updates, new). PhotoLab looks once a minute in
  `<update path>/PhotoLabApp` (default `/Volumes/Stills/Z_SOFTWARE`; Reset to Default puts it back) for a
  file `PhotoLab-<version>.zip` newer than itself. CI makes that file: the run's **PhotoLab-update**
  artifact - unzip the download once and drop the `PhotoLab-<version>.zip` inside it into the folder,
  as it is. When it has finished copying, every PhotoLab shows **one** toast and an **Update** button in
  each status bar (until updated). Update Now: copies it to this Mac, checks it (PhotoLab, the version the
  name says, newer, runs on this macOS, signature intact), quits, puts the old PhotoLab in the Trash, the
  new one in its place, and opens it. If anything fails, this PhotoLab is unchanged and says why.
  It refuses while an ingest, the Copy Queue or metadata writes run. A cancelled quit keeps the update
  ready: it is installed at the next quit. Only newer versions are offered (install older ones by hand).
  Plugins built with PhotoLab come with it; other plugins: remove and add again by hand.
- **Contact Sheet: Finder tag dots fixed** - they used the wrong colour table (Red showed nothing,
  Orange grey, Yellow green, Green purple, Purple yellow, Gray red; only Blue was right). Now every tag
  shows, as overlapping dots, in the list's colours.
- **Comm: Keep on top** (box at the bottom left): Comm stays above PhotoLab's own windows (not other
  apps'). Message toasts still show whenever PhotoLab is not in front, even with Comm open.
- **Dock menus**: right-click PhotoLab's icon > New Window; the Contact Sheet icon > New Contact Sheet
  (an empty floating one; starts PhotoLab if needed).

Test checklist (about 5 minutes; the update test needs two builds - do it with the next one):
[ ] 1  A file with Red, one with Orange + Green, one with Gray: the Contact Sheet shows the same dots as
       the list (Red visible; two overlapping dots for the second).
[ ] 2  Comm: tick Keep on top, click a browser window: Comm stays in front. Switch to Finder: Finder covers
       it. Untick: Comm goes behind browser windows again. Send yourself a message from another Mac
       with PhotoLab in the background and Comm open: the toast shows.
[ ] 3  Right-click PhotoLab's Dock icon > New Window. Right-click the Contact Sheet icon > New Contact
       Sheet: an empty floating sheet; drop a folder on it.
[ ] 4  Settings > Updates: the path is the share's path; type another, Reset to Default; Check Now says
       "Up to date" (or that the folder is not there when the share is not connected).
[ ] 5  With alpha.109 (next): drop its PhotoLab-1.0.0-alpha.109.zip in PhotoLabApp. Within ~2 minutes a toast
       and the status-bar Update button on each Mac. Update Now: PhotoLab quits and opens again as
       alpha.109; the old one is in the Trash. On macOS 13+ macOS may ask to allow PhotoLab to
       "modify apps" (App Management) - allow it, Update again. Keychain / privacy prompts may appear
       once more (ad-hoc signing; see BACKLOG "Stable code signing").

## 1.0.0-alpha.107 — Empty Contact Sheet tabs; folders dropped on the bar open themselves

- **A folder dropped on a pane's tab bar or bar opens that folder** (it opened its parent with the folder
  selected when the drag did not mark it as a folder). Files still open their folder with them selected.
  A folder of the path bar still takes a drop as copy / move into it.
- **Empty Contact Sheet tabs**: in a Contact Sheet, the + button and Cmd-T open an empty tab ("Empty", no
  path). Closing the last tab leaves an empty Contact Sheet; closing that closes the pane (or the window).
  An empty tab takes the first folder given to it as "show this": Space / Open in Contact Sheet, a drop on
  the bar, or a drop on the empty sheet itself. After that, drops on the sheet copy / move as usual.
  In List, + and Cmd-T still open a copy of the current folder.

Test checklist (about 3 minutes):
[ ] 1  Drag a folder from Finder and from a PhotoLab list onto a Contact Sheet's tab bar: a tab showing
       that folder's contents.
[ ] 2  In a Contact Sheet press Cmd-T: a tab "Empty" with no path. Drop a folder on the sheet: it shows it
       (no copy). Drop a picture on it now: copied / moved into that folder.
[ ] 3  Cmd-T again, then Space on a folder in a list in the same window: the empty tab shows the folder.
[ ] 4  Close every tab of a Contact Sheet with Cmd-W: an empty sheet stays; Cmd-W once more closes the pane
       (or the window when it is the only pane).
[ ] 5  In List, Cmd-T: a new tab of the same folder, as before.

## 1.0.0-alpha.106 — One thumbnail view again, called Contact Sheet

Thumbnails and Contact Sheet confused everyone, so they are one view again: **Contact Sheet** (List /
Contact Sheet, Cmd-1 / Cmd-2; the third view button and Cmd-3 are gone).

- **The Contact Sheet** is the thumbnail view with everything it had: folders (double-click goes in),
  Back / Forward / Up, the path bar and search. From the old Contact Sheet it keeps: its tab bar is always
  shown, **Subfolders is per tab** (going into another folder turns it off for that tab), and it takes
  "Open in Contact Sheet".
- **It shows everything by default**: folders, pictures and every other file type (Include menu, per pane).
  A RAW, its JPEG and its .xmp sidecar are **one picture** (the RAW, with its badges) - on by default,
  Settings > Contact Sheet.
- **Where Space / "Open in Contact Sheet" goes** (same rules, now for every Contact Sheet pane):
  - asked from a Contact Sheet pane (Space on a folder in it, too): a new tab in that pane;
  - the window has a pane showing a Contact Sheet: a new tab there (the nearest on the right);
  - otherwise the floating Contact Sheet window (the last one used...), or a new one.
- **The floating Contact Sheet window is an ordinary window**: full bar, view buttons, splits, docking. Its
  sidebar is always hidden. If its pane is switched to List it no longer takes "Open in Contact Sheet".
  **Esc hides it** (as before; its tabs stay). Its size is remembered; it is not reopened at launch.
- **Drops on the thumbnails copy / move** into the folder shown (or onto a folder tile), like the list - no
  more Copy / Move - Open question. Drops on a pane's bar open tabs (alpha.105).
- **The combo window's middle column** is the same Contact Sheet (full bar, view buttons).
- Windows saved by earlier versions: Thumbnails and Contact Sheet panes both come back as Contact Sheets.

Test checklist (about 5 minutes):
[ ] 1  View menu: as List (Cmd-1), as Contact Sheet (Cmd-2), nothing else. Two view buttons per pane.
       Settings has a "Contact Sheet" tab, with "a RAW, its JPEG and its .xmp sidecar are one picture" on.
[ ] 2  A folder with subfolders, RAW+JPEG+XMP sets and a PDF: the Contact Sheet shows the folders, one tile
       per set (NEF+JPG badge) and the PDF. Include > Folders off: the folders go.
[ ] 3  Double-click a folder tile: it goes in; Back comes back. Space on a folder tile: a new tab in this pane.
[ ] 4  Window with a list (left) and a Contact Sheet (right): Space on folders in the list - new tabs on the
       right. Switch the right pane to List and press Space again: the floating Contact Sheet opens.
[ ] 5  Floating Contact Sheet: no sidebar (View > Show Sidebar does nothing), full bar, Esc hides it, Space
       in a list brings it back with its tabs. Switch it to List, Space on a folder elsewhere: a new floating
       Contact Sheet opens.
[ ] 6  Subfolders on in a tab; double-click a folder in it: Subfolders goes off for that tab. Another tab with
       Subfolders on keeps it.
[ ] 7  Drag a picture from one pane onto another pane's Contact Sheet: it is copied / moved there (no
       question). Drag it onto that pane's bar: a tab of its folder opens.
[ ] 8  Combo window: its middle column has the bar with Back / Forward and the two view buttons.

## 1.0.0-alpha.105 — Tabs kept when switching to Contact Sheet; files dropped on a pane's bar open as tabs

- **Switching a pane to Contact Sheet (or back) keeps all its tabs** (alpha.100-104 closed all but the front
  one). Each tab keeps its Back / Forward while it is a sheet tab, for when it is a list again, and its
  Subfolders switch while it is a list (the list shows the top folder; back in the sheet, Subfolders is on
  again). Thumbnails' Include subfolders carries over to the sheet and back.
- **Drop files or folders on a pane's tab bar or the empty part of its bar** (from Finder, PhotoLab or other
  apps): they open as tabs - a folder a tab each, files their folder with the files selected (one tab per
  folder). A folder already open in a tab goes to that tab. Up to 20 tabs per drop (a message says if more
  were left). The bar lights up while files are over it. Nothing is ever copied or moved this way - a drop
  on a folder of the path bar still copies / moves into that folder, as before.

Test checklist (about 5 minutes):
[ ] 1  A pane with three tabs in List. Click the Contact Sheet button: three sheet tabs, the same one in
       front. Back to List: three tabs, and Back in a tab still goes where it went before.
[ ] 2  In the sheet, turn Subfolders on in one tab; switch to List (the top folder, plain); switch back to
       the sheet on that tab: Subfolders is on again.
[ ] 3  Drag two folders from Finder onto a pane's tab bar: two new tabs, the first in front; the folders are
       still in Finder (nothing moved). Drop one of them again: its tab comes to the front, no third tab.
[ ] 4  Drag three pictures from one folder (Finder or a PhotoLab list) onto the empty part of a pane's bar:
       one tab of their folder, the three selected. Do it on a docked and on a floating Contact Sheet.
[ ] 5  Drag a file onto a folder of the path bar: it is copied / moved there, as before (no tab).
[ ] 6  Quit with a list pane holding a tab whose Subfolders was on in the sheet; start again; switch the
       pane to Contact Sheet: that tab has Subfolders on.

## 1.0.0-alpha.104 — A window dragged past a docking area stays in front; custom icons in the sidebar; Applications icon well

- Dragging a window over another window's docking area and on past it (without letting go) sent the dragged
  window behind the other one. The docking highlight was attached to the window under it, which brought that
  window to the front; it is now a floating highlight of its own, so no window changes order.
- Sidebar: favourite folders now show the custom folder icon (they were looked up as files, which have
  none), and servers / FTP places show the custom network-share icon.
- Settings > Appearance > Icons: the wells are 4 a row, so all 11 fit the page - Applications included.

Test checklist (1 minute):
[ ] 1  Two windows. Drag one by its title bar over the other's docking area until the highlight shows, then on
       past it without letting go: the dragged window stays in front the whole time.
[ ] 2  Drag again and let go on the highlight: it docks as before.
[ ] 3  With a custom folder icon set: favourite folders in a window's sidebar show it; with a custom network icon,
       servers show it.
[ ] 4  Settings > Appearance > Icons: an Applications well; drop a picture on it: /Applications shows it (sidebar, lists).

## 1.0.0-alpha.103 — Big drags start at once; Desktop: Cmd-Delete fixed (safety), native icon moving, arrows, drives in the preview

- **Safety fix:** with a PhotoLab window open, Cmd-Delete on the Desktop sent that window's selection to the
  Trash. The Desktop now becomes the main window when clicked (as Finder's), so File menu commands never reach
  a window behind it, and its own keys (Cmd-Delete, Cmd-O, Cmd-I, Cmd-C, Cmd-A) are handled by the Desktop
  first.
- Dragging 200 or more files: the drag carries one item with the list of every file (the form Finder and
  older apps read; drops in PhotoLab read it too). The log showed PhotoLab ready in 0.4 s but the drag
  moving only ~13 s later - macOS and the other apps were reading 1,433 separate items.
- Desktop: icons being moved follow the pointer as layers (no drag session): sharp, with their names, at
  once. Letting go on the Desktop places them; on a folder or drive moves them in (copies to another volume;
  Option copies). Over any other window (PhotoLab, Finder, the Dock) it turns into a normal drag.
- Desktop: the selection box works out each icon's area once per box (not at every mouse move) and redraws
  only when an icon's selection changes; drawing runs off the main thread.
- Desktop: Up and Down arrows were swapped - fixed. Drives and shares open in the preview (their info card).
- Preview: an alias to a folder shows the custom icon of the folder it points to, with the alias arrow.

Test checklist (about 5 minutes):
[ ] 1  SAFETY: open a PhotoLab window with a file selected; click a Desktop item, Cmd-Delete: only the Desktop item
       goes to the Trash. Edit > Undo. Also File > Move to Trash from the menu with the Desktop clicked.
[ ] 2  Drag 1,400 files to another pane: the drag moves at once; all 1,400 arrive. Drag 300 to a Finder window:
       all 300 arrive (if Finder takes only one, say so).
[ ] 3  Desktop: move icons around - sharp, names shown, following at once; drop one on a folder: moved in.
       Drag one onto a PhotoLab window: becomes a normal drag and is moved/copied there.
[ ] 4  Desktop: selection box across many icons: smooth.
[ ] 5  Desktop: Up / Down / Left / Right move as expected. Select a drive, Space: its info card.
[ ] 6  Desktop: preview an alias of a folder: the custom icon with the arrow.

## 1.0.0-alpha.102 — Remember Last Sorting Method; metadata reads only what it needs; big drops answer at once; Desktop: preview, arrows, smooth box and drags, alias icons

- Settings > General: **Remember Last Sorting Method**. On: each folder opens in the order last chosen in it
  (list columns and the Thumbnails Sort menu, each kept per folder); a folder never sorted opens by name.
- Metadata writes: the timing showed PhotoLab's own reader taking ~0.27 s a file and the disk log 5.9 GB read
  for 621 files - opening a file "mapped" read whole RAWs from the share. PhotoLab now reads only the pieces it
  needs (64 KB at a time, a fresh reader each time so it always sees the file as it is). This speeds the old
  values (for Undo), the in-place plan and the check.
- Dropping a big selection: the look-ups before the copy or move (twins, sidecars, name clashes, a Trash on
  each volume) run in the background - the drop answers at once and the pane's status bar says
  "Preparing to move 1400 items..." until the Copies window takes over. Before, they ran in the window's own
  thread (on a share that froze it for seconds). The Trash is asked once per volume instead of once per file;
  the log no longer lists each dropped file (counts only).
- Desktop:
  - Space opens PhotoLab's own preview (the one used in folders; theme, name and position in its caption,
    custom icons). With one item selected the arrows go through the whole Desktop; with several, through those.
    Clicking another item while it is open shows that one. Space or Esc closes it.
  - The arrow keys move the selection to the nearest item in that direction (Shift adds).
  - The selection box is a layer of its own: moving it redraws nothing; icons redraw only when their
    selection changes.
  - Dragging icons: each is dragged as it looks - icon at the screen's resolution with its name - from a
    picture made at once. The log has "GLOBAL drag ... began in N ms" (send it if the start still lags).
  - Aliases (and symbolic links) to folders show the custom icon of the place they point to, with macOS's
    alias arrow on top - also in lists.

Test checklist (about 5 minutes):
[ ] 1  Settings > General: tick Remember Last Sorting Method. Folder A: sort by Date Modified descending; folder B:
       by Size. Go to A: Date Modified descending; B: Size; a new folder C: by name. Thumbnails: same with its Sort menu.
[ ] 2  Apply a template to the same 621 files; send the METADATA TIMING line (and the disk log's MINUTE line).
[ ] 3  Drag 1,400 files to another pane: the drop answers at once with "Preparing to move 1400 items..." in the
       status bar, then the Copies window. Send the log's DROP-T and DRAG-T lines if it still feels slow.
[ ] 4  Desktop: select a picture, Space: PhotoLab's preview with its name; arrows move through the Desktop; Esc closes.
[ ] 5  Desktop: arrows move the selection; Shift-arrow adds.
[ ] 6  Desktop: selection box across many icons, and dragging icons around: smooth, sharp, names shown while dragging.
[ ] 7  Make an alias of a folder (with a custom folder icon set): the alias shows the custom icon with the arrow.

## 1.0.0-alpha.101 — Panes split any way; drag and dock windows, Contact Sheets, panes and tabs

Releases 2 to 4 of the layout rework (docs/LAYOUT.md), in one.

- **Panes split any way.** Each pane's two split buttons: **Split Right** (a pane to its right) and **Split
  Down** (a pane under it). Only that pane is split; the others keep their places, so a window can hold, say,
  two panes side by side with the right one split in two. A window no longer switches between side by side
  and stacked by itself when it gets narrow (it grows instead, within the screen). Window > Arrange Panes
  Side by Side / Stacked turns the row (or column) of the focused pane. The arrows at the bottom right swap a
  pane with its neighbour in its row or column. Up to 6 panes, as before. Windows are reopened with their
  splits; windows saved by earlier versions come back as they were (one row or one column).
- **Drag and dock.** While you drag, the place it would go lights up:
  - onto the outer part of a pane: a new pane on that side of it (half of its room);
  - onto the very edge of a window's pane area: a new pane along that whole side;
  - onto a pane's bar (its tabs and the row under them) or a window's title bar: added as tabs;
  - onto a floating Contact Sheet: added to its tabs.
  What can be dragged:
  - a **floating Contact Sheet** by its title bar: docked as a Contact Sheet pane with all its tabs, or
    joined to another floating sheet (the dragged one closes). Hold over the place a moment (as before);
  - an **ordinary window** by its title bar: its panes, keeping their arrangement and views. Onto another
    window's title bar or a pane's bar its tabs join that pane (before: panes were added);
  - a **pane** by an empty part of its bar: to another place in its window, into another window, or out of
    every window (a Contact Sheet becomes a floating sheet, a list or thumbnails a new window there);
  - a **tab**: along its own bar to reorder; onto another pane's bar to join it (in that pane's view: a
    Subfolders sheet tab joining a list shows its top folder); onto an edge for a pane of its own (in the
    view of the pane it came from); out of every window for a window or floating sheet of its own.
  Pane and tab drags light up at once; Esc cancels them. A click on a tab still selects it.
- The combo window is left as it is (nothing docks into it or out of it).

Test checklist (about 5 minutes):
[ ] 1  New window. Split Right, then in the right pane Split Down: three panes, the left one full height.
       Close the bottom right one: two panes side by side again.
[ ] 2  Make the window narrow: the panes stay side by side (the window won't go smaller than they need).
       Window > Arrange Panes Stacked: the row becomes a column.
[ ] 3  Quit with three panes split as in 1 and start again: the same arrangement.
[ ] 4  Space on a folder (floating Contact Sheet opens). Drag the sheet by its title bar over the right half
       of a pane in another window and hold: the right half lights up; let go - a docked sheet with its tabs.
[ ] 5  Drag that docked sheet by the empty part of its bar to the left edge of the window's pane area: it moves
       there. Drag it out onto the Desktop: a floating sheet again. Open a second floating sheet (Window > Move
       Pane to New Window from a docked one), drag it onto the first: one sheet with all the tabs.
[ ] 6  A pane with three tabs: drag the third tab to the first place: reordered. Drag one onto another pane's
       bar: it joins there. Drag one onto the lower part of a pane: a new pane with it. Drag one onto the Desktop:
       a new window. Start a tab drag and press Esc: nothing changes. Click a tab: it is selected as before.
[ ] 7  Drag a two-pane window by its title bar onto the right edge of another window: both panes come along,
       side by side as they were; the first window closes. Drag a window onto another's title bar: its tabs join.
[ ] 8  On the 10.13 Mac: steps 1, 4 and 6.

## 1.0.0-alpha.100 — Thumbnails; Contact Sheet as a third view; where "Open in Contact Sheet" goes

First of four releases of the layout rework (docs/LAYOUT.md).

- **Photo Mode is now called Thumbnails** everywhere: View > as Thumbnails (Cmd-2), the view button, the
  status menu, Settings > Thumbnails and the texts that mention it.
- **Contact Sheet is a pane's third view** (the third view button, View > as Contact Sheet, Cmd-3 in a list).
  The pane becomes a docked Contact Sheet of the folder it showed: tabs always shown, no folders, no Back /
  Forward / path bar / search; its bar shows where it is, the three view buttons, the split buttons and
  close. Only the front tab goes along (the pane's other tabs are closed). Switching back to List or
  Thumbnails keeps that tab; a tab with Subfolders on comes back as its top folder, plain.
  Thumbnails with Include subfolders on become a Subfolders sheet tab. The floating Contact Sheet window
  looks as before (no view buttons). Docked sheets are reopened with their window, tabs and Subfolders.
- **Where "Open in Contact Sheet" goes** (Space on a folder, Shift-Space on a file, right-click, the path
  bar's menu):
  - asked from a Contact Sheet itself: a new tab there;
  - the window has a docked Contact Sheet: a new tab in it - the one on the right of the pane you asked
    from (level with it first), else the nearest. The keys stay where you were, so Space can go on
    through the folders;
  - otherwise the floating Contact Sheet: the one used last, unless it is minimized or on another desktop
    (then one shown on this desktop, then one hidden with Esc); if none, a new one. The Dock icon and Find
    a Person always use the floating sheet.
- Window > Move Tab / Move Pane to New Window on a docked Contact Sheet makes a floating sheet of it (a
  second one if one is open, placed a little down and right of it). Esc does nothing in a docked sheet.
- With Cmd for colour classes (Settings > Keys), Cmd-1/2/3 set colour classes while thumbnails have the
  keys, as Cmd-1/2 did before: use the view buttons there.

Test checklist (about 5 minutes):
[ ] 1  View menu: as List (Cmd-1), as Thumbnails (Cmd-2), as Contact Sheet (Cmd-3). Settings has a
       Thumbnails tab. Each pane has three view buttons (list, small squares, a sheet).
[ ] 2  A window with two panes side by side. Right pane: click the sheet button. It shows its folder as a
       Contact Sheet tab: no folders, no Back/Forward, the path on the left of its bar, the three view
       buttons and close on the right.
[ ] 3  Left pane (list): Space on a folder - a new tab in the right pane's sheet; the list keeps the keys,
       arrow down, Space again - another tab. Right-click a picture's folder > Open in Contact Sheet: a tab there.
[ ] 4  Right pane: click the list button - a list of the front tab's folder, the other tabs gone. Back to
       the sheet; tick Subfolders; switch to Thumbnails: the top folder, without subfolders.
[ ] 5  Close the docked sheet's pane. Space on a folder: the floating Contact Sheet opens as before; Esc
       hides it; Space on another folder: it comes back with its tabs.
[ ] 6  Two floating sheets: make a docked sheet, Window > Move Pane to New Window - a second floating sheet.
       Click the first, then Space on a folder in a list: it goes to the first. Minimize the first, Space
       again: it goes to the second.
[ ] 7  Quit with a docked sheet (two tabs, one with Subfolders) and start again: it is back as it was.

## 1.0.0-alpha.99 — Adjust Camera Dates and Times and Delete Metadata follow the metadata settings

Every metadata operation now follows Settings > Photo Mode, so you choose the balance between safety and
network I/O for these two tools as for every other metadata write (alpha.97 always used the strictest checks).

- **Write mode**: working copy / fingerprint / fingerprint on this Mac's disks only / fast is followed. Fast and
  "this Mac's disks" on a share skip the picture fingerprints (about two reads per file less). Photoshop files
  are always checked, as for every metadata write.
- **Change the metadata in place** (Adjust Camera Dates and Times): JPEGs and TIFF-type RAWs (NEF, NRW, DNG,
  ARW, PEF, TIFF) are changed where their metadata is: the Exif date entries are rewritten in their own 20
  bytes (nothing moves), XMP and IPTC dates as any in-place change does. Checked as Settings say (ExifTool
  reads every value back, or the fast check of the bytes written); anything not as asked is put back and the
  file goes the normal way. With "Also set the files' creation date" ticked the normal way is used (the date
  belongs to a new version). Delete Metadata takes blocks out, which changes a file's layout: never in place.
- **PhotoLab's own sidecar writer** (and its ExifTool double check) writes the sidecar dates when it is on.
- **Flush** as set (in place and PhotoLab's own sidecars).
- **Where metadata goes**: a camera RAW is changed only when RAW metadata is written inside it (XMP and IPTC
  dates as those are set; Exif with them); a DNG always inside. When RAWs are not written inside, the adjusted
  time goes into the sidecar: its date fields are moved, and a sidecar without a capture time gets XMP
  exif:DateTimeOriginal (a RAW without a sidecar gets a new one). Edit > Undo puts the times back and sends
  sidecars it made to the Trash. JPEG / TIFF / PSD: IPTC dates only when IPTC is written inside. Delete
  Metadata leaves RAW files alone when RAW metadata goes to sidecars only (their sidecar still goes, with XMP
  ticked).

Test checklist (about 5 minutes):
[ ] 1  Settings > Photo Mode: in place ON, ExifTool check. Adjust Camera Dates and Times +1 hour on 3 NEFs and 3
       JPEGs on the share: fast; Photo Mechanic shows the new times; the log has "TAGS IN PLACE" lines. Undo.
[ ] 2  Same with write mode "fast", in place OFF: works; the log has "TAGS new version" lines and no fingerprints
       in the timing.
[ ] 3  Settings: RAW metadata to the sidecar only. Adjust -1 hour on a NEF with a sidecar and one without: the NEFs
       are unchanged (date modified the same); Photo Mechanic shows the new time (from the sidecar); a new
       .xmp appeared for the second. Undo: times back, the new .xmp in the Trash.
[ ] 4  Same setting, Delete Metadata on a NEF + JPEG: the report says the RAW file was not changed; its .xmp
       is in the Trash; the JPEG lost its metadata.

## 1.0.0-alpha.98 — Big drags start at once; faster old-value reads; Desktop: smooth, Space previews, Trash

- Dragging 20 or more files (Photo Mode or a list) carries one picture: a small stack of grey sheets with the
  count in white on red. Before, AppKit handled an item for every file, which still made 1,000+ files slow to
  start. Every file still goes along (Finder and other apps get them all).
- Metadata writes: the user's timing showed reading the old values (for Undo) took most of the time. When
  PhotoLab can't read a file's metadata itself, ExifTool now reads it with -fast2 (it skips the camera's
  maker notes, slow to decode in raws and holding none of the fields needed). The METADATA TIMING line now
  ends with who read the old values and, for ExifTool's share, why PhotoLab couldn't (layout / xmp / iptc /
  format), so the next step can make PhotoLab read those files itself.
- Desktop: the selection box redraws only the box and the icons it (de)selects, not the whole screen at every
  mouse move; each icon is drawn once at the size it is shown (not a 1,024-pixel icon scaled at every redraw),
  and a drop target lights up without redrawing the screen - dragging icons is smooth too.
- Desktop: Space shows the selected items in Quick Look (as in Finder; arrows move between them, Space or Esc
  closes). Clicking the Desktop makes PhotoLab the active app, so its keys work (Space, Return to rename,
  Cmd-Delete to the Trash).
- Desktop: items can be dragged to the Dock's Trash (unless Lockdown forbids deleting); Cmd-Delete and the
  right-click Move to Trash work as before. Edit > Undo puts them back.

Test checklist (about 5 minutes):
[ ] 1  Select 1,500 files in Photo Mode, drag to another pane: the drag starts at once with the grey stack and
       "1500" on red; drop: all 1,500 are moved/copied. Same from a list. Same onto a Finder window.
[ ] 2  Drag 5 files: the thumbnails as before.
[ ] 3  Apply a template to the same 621 files as last time; send the METADATA TIMING line (it now ends with
       "old values: N by PhotoLab, M by ExifTool (...)").
[ ] 4  Desktop: drag a selection box across many icons: smooth; icons highlight as the box reaches them.
[ ] 5  Desktop: drag a few icons around and over a folder: smooth; the folder lights up.
[ ] 6  Desktop: click a picture, press Space: Quick Look shows it; select three, Space, arrows move; Space closes.
[ ] 7  Desktop: drag a file to the Dock's Trash: it goes there. Select another, Cmd-Delete: to the Trash. Edit > Undo.

## 1.0.0-alpha.97 — Metadata menu; Adjust Camera Dates and Times; Delete Metadata; Faces submenu; Contact Sheet naming, Esc and Space

- New menu bar menu **Metadata**: Edit Metadata, Metadata Template, Adjust Camera Dates and Times, Delete
  Metadata, Rotate Left / Right and File Info in Preview (they left the File and View menus).
- New: **Metadata > Adjust Camera Dates and Times** (Photo Mechanic's tool). Select pictures, then: the window
  shows them one at a time (arrows) with their camera time. Adjust Relative moves every picture by days /
  hours / minutes / seconds (negative = earlier, -3 hours for Eastern to Pacific). Adjust Absolute: type the
  right date and time of the picture shown (a picture of a clock, say) - the difference is applied to every
  picture; or tick "Use the adjusted time for all selected pictures" to give them all that time. "Also set the
  files' creation date" is offered too. Changed: the date/time fields each picture has - Exif Date/Time
  Original and Digitized (RAW files too), their XMP twins inside the picture and in a RAW's sidecar, and the
  IPTC dates (date and time moved together); none is added; a time zone or fraction of a second is kept.
  Each new version is read back and its picture proven unchanged before it replaces the original. Edit >
  Undo puts the old times back. RAW + JPEG sets and hidden JPEG twins follow, as for other metadata.
- New: **Metadata > Delete Metadata** (Photo Mechanic's tool): tick Exif, IPTC, XMP (Embedded and Sidecar),
  TIFF Fields (Image Description, Artist), ICC Profile - all ticked except ICC Profile. Exif metadata cannot be
  deleted from RAW files (kept, and said so); the colour profile of RAW and Photoshop files is kept. XMP
  sidecars go to the Trash (on a share without one they are kept and the report says so; Lockdown's No Delete
  refuses it). Cannot be undone; the picture data is proven unchanged before each new version replaces the
  original.
- Export PhotoLab Data always carries the preview's File Info presets (also ones never changed). Import lists
  them one by one under "File Info preset": a new one is added, a different one of the same name is kept,
  taken (this Mac's presets are backed up first) or kept both ("X (imported)").
- Right-click: Identify Faces, Review Unknown Faces, Goodbye Drill and Teach Goodbye Drill are now in one
  **Faces** submenu.
- Contact Sheet window: **Esc hides it** (the window behind comes forward); it keeps its tabs, and the next
  folder opened in the Contact Sheet shows it again with them. Cmd-W closes it as before.
- **Space on a folder opens it in a new Contact Sheet tab** (it replaced the tab shown); a folder already
  open in a tab goes to that tab.
- Names: the Contact Sheet window and the combo window's sheet are the **Contact Sheet** again everywhere -
  right-click "Open in Contact Sheet" (and with All Subfolders, Enclosing Folder), the combo tree's menu, the
  drop zone ("Open in Contact Sheet"). **Photo Mode** stays the name of a normal window's thumbnail view
  (View > as Photo Mode, with folders and navigation). Settings texts that apply to both say so.

Test checklist (about 5 minutes):
[ ] 1  Menu bar: a Metadata menu with Edit Metadata, Metadata Template (Shift-Cmd-I), Adjust Camera Dates and
       Times, Delete Metadata, Rotate Left/Right, File Info in Preview. File and View no longer have them.
[ ] 2  Copy 3 NEFs (one with an .xmp sidecar) and 2 JPEGs to a test folder. Select all, Metadata > Adjust
       Camera Dates and Times: arrows step through them with their times. Relative: Hours -3, Adjust. Get Info
       / File Info: each is 3 hours earlier; Photo Mechanic shows the same capture times. Edit > Undo: back.
[ ] 3  Absolute: on picture 2 type a time 10 minutes later than shown: every picture moves 10 minutes. Then
       tick "Use the adjusted time for all": all get that one time. Try "Also set the files' creation date"
       and check Finder's Created date.
[ ] 4  Same 5 copies, Metadata > Delete Metadata: ICC unticked by default. Delete. Photo Mechanic / Get Info:
       no IPTC or XMP; the JPEGs have no Exif; the NEFs keep their Exif (the report says so) and their .xmp
       went to the Trash; pictures look the same.
[ ] 5  Right-click pictures: one Faces submenu with the four face / Goodbye Drill items.
[ ] 6  Space on a folder: it opens in a new Contact Sheet tab (the tab before stays). Space on it again: that
       tab. Esc: the Contact Sheet window hides. Space on another folder: it comes back with all its tabs.
       Cmd-W still closes tabs / the window as before.
[ ] 7  Right-click a folder: "Open in Contact Sheet"; View menu still says "as Photo Mode"; drag a folder from
       Finder onto the Contact Sheet: the zone says "Open in Contact Sheet".
[ ] 8  File > Export PhotoLab Data, import it on the other Mac: File Info presets are listed one by one.

## 1.0.0-alpha.96 — Cmd-drag paints a selection; quicker drags; names keep their extension; File Router queue and World Region; folders stay as they were

- Photo Mode: Cmd + drag from a picture no longer draws a box. Every picture the pointer passes over is
  added to the selection, along any path (a plain drag still drags the pictures).
- Dragging a big selection out of Photo Mode or the list starts at once. The drag shows pictures for the
  first 20 (Photo Mode) or 12 rows (list) and a count for the rest; before, an image was made for every
  file. While hovering over a pane, the dragged files are read from the drag once instead of at every
  mouse move.
- Photo Mode: a name too long for its thumbnail is shortened in the middle, so the end and the extension
  always show ("DSC_12...4567.NEF"), however small the thumbnails.
- Dropping into a closed folder of a list (from another pane or window) leaves it closed: a drag hovering
  over a folder no longer opens it. Open folders stay open.
- A folder renamed while another pane or window is inside it (in PhotoLab or in Finder): that pane stays
  in the folder under its new name - same selection, scroll and open subfolders; Back and Forward follow.
- Plugins grid (the Plugins icon): drag a tile to another place to arrange the plugins. The menu bar's
  Plugins menu follows the same order.
- File Router: World Region is never checked, for any file (not offered in Settings; an empty or
  #####FILL##### World Region no longer stops an Elvis upload).
- File Router: drops made while one is being routed wait their turn and start by themselves, one after the
  other. The job panel lists the waiting drops, with Remove waiting drops.
- Photo Mechanic research (metadata speed): its documentation says it writes RAW metadata to XMP sidecars by
  default "for speed", and modifies RAW files only when allowed (its Tools menu can strip "Photo Mechanic end
  of file" data from TIFF-based RAWs, so it appends its own block there instead of rewriting the file). PhotoLab already changes files in place where there is room; the remaining
  difference is that PhotoLab reads every picture back and checks it before it counts as written. The log's
  METADATA TIMING line after a big write shows which step takes the time.

Test checklist (about 5 minutes):
[ ] 1  Photo Mode: hold Cmd, press on a picture and wander in a curve over others: each one passed over is
       added; no box is drawn. A plain drag still moves pictures.
[ ] 2  Select 1,000 pictures (Cmd-A in a big folder), drag them to another window: the drag starts at once.
       Same from the list view.
[ ] 3  Photo Mode, smallest thumbnails, a long file name: "start...end.NEF" - the extension shows.
[ ] 4  Two panes; in the right one a list with a closed folder. Drag files from the left pane onto that folder
       and hold over it for 2 s before dropping: it stays closed, the files are in it.
[ ] 5  Left pane inside folder "A"; in the right pane rename "A" to "B": the left pane stays inside, now "B",
       same selection. Rename it in Finder: the same (within a few seconds).
[ ] 6  Plugins icon: drag File Router's tile to the first place; the Plugins menu (menu bar) shows the same order.
[ ] 7  File Router: drop the DNGs whose World Region blocked the upload: no World Region complaint.
[ ] 8  File Router: drop a folder, and while it runs drop two more: "Waiting its turn"; the panel lists them;
       they run one after the other by themselves.
[ ] 9  Metadata: apply a template to 200 JPEGs and 200 raws; send the METADATA TIMING lines from the log.

## 1.0.0-alpha.95 — File Info beside the preview; Find a Person in use; Comm /clear; the Contact Sheet Dock icon

- New: File Info beside the preview, as Photo Mechanic's Info panel. The preview window has a column on its
  right with the picture's details worked out from a preset with {variables} (Photo Mechanic's names and
  short forms). The default preset is the lab's: shutter count, unique ID, folder, date | time, camera |
  serial, frame #, lens (mm), ISO | f | shutter, exposure and flash compensation, program, focus mode,
  white balance, colour profile, then Persons Shown, caption and keywords. A line whose variables are all
  empty is left out. Under it: a menu to pick the preset, and Customize... (add, duplicate, rename, remove
  presets; Insert Variable; a preview with the picture shown last). View > File Info in Preview hides it.
  The combo window's info column shows the same (its own preset choice); its menu's "All Details" brings
  back the old sections.
  - IO: nothing is read until you stop on a picture for 150 ms (arrowing through a shoot reads nothing for
    the pictures you pass), one read at a time, only what the preset needs (description fields with
    PhotoLab's own reader; camera details with one ExifTool request), remembered for 400 pictures. A
    metadata write by PhotoLab forgets just those pictures. In the combo window the old details are no
    longer read for a picture while a preset is shown.
- Find a Person: click a found picture and it is selected in the PhotoLab window already showing its folder
  (that window comes forward; the list keeps the keys, so you can click on down the list), else it opens
  in a new window, selected. Drag one onto any PhotoLab window: it goes there. Select several (Shift/Cmd)
  and press Add to Metadata: the person's name goes into Persons Shown and Keywords of those pictures (with
  their RAW / JPEG; names already there are kept, a picture that has both is not written).
- Comm: type /clear and send: the history is cleared on this Mac and on every PhotoLab answering. Messages
  in [square brackets] (the message box) read without the brackets in the history and the toast. The toast
  now stays on top of everything, other apps' windows and full-screen apps included, and it also comes when
  the Comm window is open but another app is in front.
- New: a second Dock icon, "PhotoLab Contact Sheet" (a contact sheet picture). It comes and goes with
  PhotoLab. Drop a folder on it: the folder opens in a contact sheet tab; drop a file: its folder, with the
  file selected (a folder already open in a tab goes to that tab). Clicking it brings PhotoLab forward.
  Settings > General can turn it off (on by default). PhotoLab's own icon keeps opening windows as before.

Test checklist (5 minutes):
[ ] 1  Space on a NEF: the File Info column shows the shutter count, date, camera, lens, exposure ... and the
       Persons Shown / caption / keywords. Hold the right arrow through 30 pictures: the text dims while
       moving and fills in once you stop.
[ ] 2  Customize...: duplicate the preset, delete the "Program" line - the column follows; the menu under
       the column switches between presets. View > File Info in Preview hides and shows it.
[ ] 3  Combo window: a picture shows its File Info; the menu's All Details shows the old sections. Change a
       picture's caption in Edit Metadata: its File Info shows the new caption.
[ ] 4  Find a Person on a folder: click a result while a window shows that folder - selected there; click
       one in another folder - a new window. Drag a result onto a window. Select three, Add to Metadata:
       the name is in Persons Shown and Keywords (Edit Metadata); press it again: "had the name already".
[ ] 5  Comm: send "[Test] hello" - the history reads "Test hello". Send /clear: the history is empty on both
       Macs. A message comes in while Photoshop is in front (or full screen): the toast is on top.
[ ] 6  A second Dock icon (contact sheet picture) appears with PhotoLab. Drop a folder from Finder on it: a
       contact sheet tab; drop a file: its folder, the file selected. Quit PhotoLab: the icon goes too.
       Settings > General, untick the second Dock icon: it goes; tick: it comes back.
       Test on the 10.13 Mac too (the icon must start there).
## 1.0.0-alpha.94 — Return as a comma in the template; steadier metadata writes; Esc closes Find and Replace

- Metadata template: Return in Keywords and Persons Shown adds a comma divider and the next value starts
  (it no longer leaves the field). A second Return right after a comma does nothing.
- Metadata writes no longer move in chunks. Before, 24 pictures went through each step together (read, write,
  check, swap in) and every step waited for the slowest picture, so the count jumped by 24 and the disk sat
  idle in between. Now groups of 6 go through all the steps on their own, 3 at a time, each taking the next
  group the moment it is done: reading, writing and checking overlap, and the count moves picture by picture.
  The checks are the same as before (each picture is still written once, read back and checked before it
  takes the original's place). The log's METADATA TIMING line still says where the time goes.
- Find and Replace: Esc closes the window, also while typing in the Find or Replace field.

Test checklist (about 5 minutes; alpha.93's items first, then the new ones):
[ ] 1  View menu says "as Photo Mode"; right-click a folder shows "Open in Photo Mode"; Settings has a Photo Mode tab.
[ ] 2  Photo Mode, filter "3 stars or more", select a 3-star picture, press 1: it disappears and the picture before it is selected.
[ ] 3  Select 5 pictures, press Space: the arrows go only through those 5 (beep at the ends). Close, select one, Space: the arrows go through all.
[ ] 4  Settings > Photo Mode: "Memory for screen-size previews" shows 25% with the GB figure. Arrow through 30 raws in the preview: they come up at once after the first few.
[ ] 5  Turn on a filter: the bottom-left reads "N of M items shown".
[ ] 6  Select 2 pictures, then Cmd + drag from another picture across 4 more: 6 are selected. A plain drag still moves pictures.
[ ] 7  Window > Move Tab to New Window (two tabs open) and Move Pane to New Window (split pane).
[ ] 8  Metadata template: type in a few fields, press Cmd-Backspace: every field is empty.
[ ] 9  BinderDrop: Instant Binder, drop a folder of 6 JPEGs: Editing shows 6 page previews; nothing appears in the watch folder.
[ ] 10 Make a 4-up, arrange it, take a page out, reorder - all instant, no InDesign.
[ ] 11 Name it, Generate: <name>.indd and Combined/<name>.pdf in the output folder; the .indd links point at the original photos.
[ ] 12 Live Binder: Start watching is back and works as before.
[ ] 13 Template, Keywords: type "crowd", Return, "stage", Return, "lights": the field reads "crowd, stage, lights". Same in Persons Shown.
[ ] 14 Apply a caption to 200 JPEGs on the local disk: the count climbs steadily, one by one, with no long pauses. Then 200 raws on the share.
       Compare the time with Photo Mechanic on the same files; if it is still much slower, send the METADATA TIMING line from the log.
[ ] 15 Edit > Undo after test 14: all 200 go back.
[ ] 16 Option-Command-F (Find and Replace): click in the Find field, press Esc: the window closes. Open it again, click the list, Esc: closes.

## 1.0.0-alpha.93 — Photo Mode; faster screen previews; Cmd-drag selecting; undocking; BinderDrop Instant Binder

- Contact Sheet mode is now called Photo Mode everywhere (View menu, right-click "Open in Photo Mode",
  Settings > Photo Mode). "Make Contact Sheet PDF" keeps its name: that is the printed contact sheet.
- Photo Mode, rating or colour class under a filter: when the change hides the picture, the selection moves
  to the picture before it (or the one after, if it was first), so you can keep going with the keys.
- Spacebar preview with several pictures selected: the arrow keys step only through the selection
  ("3 of 12 selected"), with a beep at either end. With one picture selected they go through the whole sheet.
- Screen-size previews: Settings > Photo Mode > "Memory for screen-size previews" (default 25% of the Mac's
  RAM; 5 to 50%). Photo Mechanic's speed comes from showing the JPEG embedded in each raw and reading ahead
  of you; PhotoLab already used the embedded JPEG, and now keeps that many previews in memory and reads
  further ahead (8 pictures ahead and 2 behind when the memory is 2 GB or more, else 3 and 1). Nothing is
  written to disk; macOS can take the memory back when it needs it.
- With a filter or Include in effect, the bottom-left count reads "120 of 1,480 items shown".
- Photo Mode: Cmd + drag from a picture draws a selection rectangle that adds to what is selected (a plain
  drag still drags the pictures; Cmd-click still adds or removes one).
- Window > Move Tab to New Window and Move Pane to New Window undock a tab or a pane into a window of its own
  (same folder, same view).
- Metadata template: Cmd-Backspace empties every field of the template (as the Clear button).
- BinderDrop 1.5.0: two ways of working, switched at the top of its window.
  - Live Binder: as before - the watch folder; each new photo gets its page in InDesign as it arrives.
  - Instant Binder: drop a folder of finished photos (or chosen photos) on the drop zone. Nothing is copied
    and InDesign is not touched: the Editing tab shows a drawn preview of every page. Put them in order,
    make 4-up / 3-up pages, arrange them, take pages out or Clear the draft. The big Generate button at the
    top of Editing then has InDesign build one binder (.indd, the photos linked where they are) and export
    one combined PDF (and the IDML when that setting is on) into the output folder. If Generate stops (for
    example InDesign is busy), the pages made so far stay in the binder and Generate carries on with the
    rest. A second Generate with the same name makes "<name>_2"; nothing is overwritten.

Test checklist (about 5 minutes; iMac 10.13 and MacBook Pro; any folder of raws or JPEGs):
[ ] 1  View menu says "as Photo Mode"; right-click a folder shows "Open in Photo Mode"; Settings has a Photo Mode tab.
[ ] 2  Photo Mode, filter "3 stars or more", select a 3-star picture, press 1: it disappears and the picture before it is selected.
[ ] 3  Select 5 pictures, press Space: the arrows go only through those 5 (beep at the ends). Close, select one, Space: the arrows go through all.
[ ] 4  Settings > Photo Mode: "Memory for screen-size previews" shows 25% with the GB figure. Arrow through 30 raws in the preview: they come up at once after the first few.
[ ] 5  Turn on a filter: the bottom-left reads "N of M items shown". Turn it off: the usual count.
[ ] 6  Select 2 pictures, then Cmd + drag from another picture across 4 more: 6 are selected. A plain drag still moves pictures.
[ ] 7  Open two tabs; Window > Move Tab to New Window: that tab comes out as its own window. Window > Move Pane to New Window with a split pane.
[ ] 8  Metadata > template: type in a few fields, press Cmd-Backspace: every field is empty.
[ ] 9  BinderDrop: click Instant Binder. Drop a folder of 6 JPEGs: Editing opens with 6 page previews (caption under each). Nothing appears in the watch folder.
[ ] 10 Select 4 pages > Make 4-up (instant, no InDesign); arrange it; take one page out; drag the order around.
[ ] 11 Type a name, click Generate: InDesign makes <name>.indd in the output folder and Combined/<name>.pdf, pages in your order. Open the .indd: Links point at the original photos.
[ ] 12 Click Live Binder: Start watching is back and works as before.

## 1.0.0-alpha.92 — Lockdown; drag to the Trash; colour classes as Photo Mechanic; small fixes

(Built on the alpha90-lockdown-fixes branch - the code says alpha.90 - and released after alpha.91.)

- New: Settings > Lockdown. Tick No Delete, No Copy, No Move or No Rename and PhotoLab refuses that kind of
  file change on this Mac - menus, keys, drag and drop, the FTP pane, the PhotoLab Desktop, Batch Rename,
  Find & Replace, the Copy Queue, and plugins asking for it. You get "<Op> is turned off on this Mac ...
  Nothing was changed." It is a safety catch for a role, not a lock (anyone can untick it). Ingest and card
  handling, metadata, ratings, colour classes and Finder tags are never blocked. Drags out to Finder or
  other apps only offer what is allowed (with No Copy and No Move both ticked, files can't be dragged out).
  Each Mac keeps its own setting; Help > Short Report has a LOCKDOWN line.
- Dragging pictures from the contact sheet (or files from the list) onto the Dock's Trash now moves them to
  the Trash, as Cmd-Backspace does (Edit > Undo puts them back). On a share without a Trash you are asked
  about deleting immediately, as before.
- Colour classes now work exactly as in Photo Mechanic with "Synchronize Color Class with IPTC/XMP Label" on:
  - The default classes are Photo Mechanic 6's: 1 Red, 2 Yellow, 3 Green, 4 Blue, 5 Purple, 6 Cyan,
    7 Brown, 8 Trash (names and colours). Before, PhotoLab's class 2 showed as orange and 7 as cyan.
  - The XMP Label written is the class's name, as Photo Mechanic writes it (before: a fixed colour word).
    So PhotoLab's eight names must be exactly Photo Mechanic's. Settings > Contact Sheet has a Names menu
    with Photo Mechanic's snapshots: Photo Mechanic 6 default, Photo Mechanic Classic (Winner, Winner alt
    ...), Adobe Bridge (Select, Second, Approved, Review, To Do on classes 1-5). Picking one fills the
    eight names; change any of them and the menu says "Your own names".
  - A picture with only a Label (from Lightroom, Bridge, or Photo Mechanic with no class number) shows
    the class whose name it is, as Photo Mechanic does.
  - Pictures Photo Mechanic has marked carry its combined "Prefs" field (tag, class, rating, frame).
    Photo Mechanic can show what that field says, so when PhotoLab changes the class or rating it now
    changes them there too (tag and frame kept). PhotoLab never adds the field to a picture without it.
  - Names you typed yourself are kept. PhotoLab's old untouched defaults (Winner ... / red, orange ...)
    become Photo Mechanic 6's.
- FTP: an address without a port uses port 21, also when it ends in ":" (ftp://192.168.1.20:/Jobs).
- Add Plugin: closing the chooser window with its close button no longer crashes PhotoLab (the same fix
  applies to every PhotoLab choose window).
- Right-click a folder > Open in Contact Sheet (and ... with All Subfolders) always opens a new tab; it no
  longer replaces the tab that is showing. A folder already open in a tab goes to that tab.
- The Comm window is an ordinary window: other windows can go in front of it. The toast for a new message
  still stays on top.

Test checklist (5 minutes):
[ ] 1  Settings > Lockdown: tick No Delete and No Rename. Cmd-Backspace, a drag to the Dock's Trash and
       renaming a file each say "... is turned off on this Mac"; nothing changes. Copy/paste still works.
       Untick: all work again.
[ ] 2  Tick No Move: dragging a picture onto a folder in the same share is refused; dragging it to a Finder
       window on the same volume does nothing. Short Report shows "LOCKDOWN move".
[ ] 3  With Lockdown on, run an auto ingest of a card: it copies as usual.
[ ] 4  Contact sheet: drag two pictures onto the Dock's Trash - they leave the sheet and are in the Trash;
       Edit > Undo brings them back.
[ ] 5  Settings > Contact Sheet: Names reads "Photo Mechanic 6 default" (Red, Yellow, ... Brown, Trash);
       the colours match Photo Mechanic's. Mark a RAW 3 (Green) in PhotoLab, open it in Photo Mechanic:
       Green. Mark one 5 in Photo Mechanic: PhotoLab shows Purple. Change a picture PM marked to 2 in
       PhotoLab: Photo Mechanic shows Yellow (not its old class).
[ ] 6  Add a server ftp://<an FTP server> with no port: it connects. Plugins > Add Plugin, then the red
       close button: no crash. Right-click a folder in the list > Open in Contact Sheet: a new tab.
       Open Comm, click a browser window: it comes in front of Comm.

## 1.0.0-alpha.91 — Contact Sheet: Include menu

(alpha.90 is taken by the alpha90-lockdown-fixes branch, not yet in main.)

- Contact Sheet, bottom right of the pane: "Include:" and a menu of what the sheet shows - Folders,
  Photos (every picture type at once, with each picture type under it), and every other file type in
  the folder (and its subfolders when Include subfolders is on), each with its count and a tick. Click
  one to switch it on or off. Include Everything, or Photos and Folders Only (as before). The menu's
  title says what is on. Pictures start on and other types off (as before); your choices stay while you
  move between folders in that pane. Other file types are left out while the pictures are filtered by
  stars, labels or type in the bar (those filters are about pictures). PhotoLab's own contact sheet
  PDFs still show unless PDF is switched off.

Test checklist (3 minutes):
[ ] 1  Contact Sheet on a folder with RAW + JPG, a video and a text file: bottom right "Include: Folders,
       Photos". Open it: Folders, Photos (NEF, JPG under it), MOV, TXT with counts.
[ ] 2  Untick JPG: only the RAWs show, Photos shows a dash. Tick MOV: the video shows. Untick Folders.
[ ] 3  Move to another folder: the same choices apply. Photos and Folders Only: back as before.


## 1.0.0-alpha.89 — watches only where you look; a limit per share; Subfolders views update live

- Apple's SMB client allows only so many change watches per share, for all apps on the Mac together. Past
  that, every change anywhere on the share sends a "something changed" to every watch over the limit,
  which for PhotoLab would mean re-reading each of those folders. So:
  - PhotoLab keeps all its watches together under 120 per share (and 1000 in all). When the limit says no,
    each place falls back the safe way (below).
  - Help > Short Report has a new line: WATCH (now, most on one share, refused). Please retype it after a
    day of normal work.
- Folder trees (the list view's triangles and the combo window's trees) watch an open folder only while
  its contents are on screen. This is worked out 0.3 s after scrolling, resizing, opening or closing
  settles. A folder off screen keeps its watch for 10 s, then it is dropped. When it comes back on screen
  it is read again (the old list may show for a moment). Closing a folder drops its watch at once.
  Minimised windows keep their watches. The list view's limit of 64 watched folders no longer leaves
  folders that are on screen unwatched.
- A Subfolders contact sheet you are looking at watches every folder of its tree (up to 300, and the share
  limit). A change in one folder re-reads that folder only: its pictures update in the sheet, new
  subfolders are read and added, removed ones leave. If the tree can't be watched, the status line says
  "not watched (too many folders): Refresh to update". Auto rescan does not change this.
- A folder that reports changes again and again (a copy into it) is passed on at most once a second,
  the last report never lost.
- Goodbye Drill, Keep watching: up to 300 folders watched; the status line says how many more are looked
  at every 5 s.

Test checklist (5 minutes):
[ ] 1  List view on a share: open a few folders, scroll them off screen for 15 s, add a subfolder from
       another Mac, scroll back: it appears within a moment.
[ ] 2  Combo window: same as 1 in its tree; close a folder and open it again: read once, no repeated reads
       while you scroll up and down within 10 s.
[ ] 3  Subfolders contact sheet of a share tree (fewer than 120 folders): from another Mac add a picture to a
       subfolder, then a new subfolder with pictures, then delete a subfolder: the sheet follows each, the
       count in the status line too.
[ ] 4  Subfolders sheet of a big tree (your archive job): status says "not watched ... Refresh to update";
       Cmd-R reads it.
[ ] 5  Help > Short Report: the WATCH line is there; retype it after some work.

## 1.0.0-alpha.88 — no more polling for changes; Open in Combo Window; drop to open or to copy

- Changes are now pushed, not looked for, in three more places (alpha.82's way, which you confirmed on the
  lab's server: macOS asks the file server to report changes in a watched folder - SMB2 CHANGE_NOTIFY):
  - Goodbye Drill, Keep watching: every folder under the one watched is watched; a round lists again only
    the folders that reported a change, and with nothing to wait for the drill sleeps until a notice
    instead of looking every 5 seconds. The 5-second look remains only while a picture is still being
    written (its size is still changing) or for a folder that could not be watched.
  - Contact Sheet tabs with Subfolders on: when you switch away, every folder of the tree is watched (up
    to 400); coming back shows the tree as it was, with nothing read, unless one of them reported a
    change - then the tree is read again. (Before, these tabs were never checked: Cmd-R.)
  - Combo window tree: every folder it has listed is watched (up to 300) and listed again when it
    changes - new and removed folders appear on their own. Folders beyond the limit are read again when
    opened, as before.
  - PhotoLab raises its open-file limit at launch (each watch keeps a folder open).
- Right-click a folder or file > Open in Combo Window: a new tab in the front combo window (a new combo
  window if none is open). A file: its folder, with the file selected.
- Contact sheet and combo windows: dragging files or folders in WITHOUT a modifier key shows two drop
  areas: "Copy / Move here" (what dropping did before) and "Open in Contact Sheet" (folders each in a new
  tab - or the tab where they are already open; files: their folder, the files selected). With Option,
  Command or Control held it is the file operation straight away, as before. Drags that start in the same
  sheet (a picture onto a folder in it) are file operations as before. Folders dragged from the combo
  window's own tree just open. The empty combo sheet offers only Open.

Test checklist (5 minutes):
[ ] 1  Goodbye Drill with Keep watching on a share folder with subfolders; copy a picture into a subfolder
       from another Mac: it is picked up within a few seconds. Leave it idle: the log shows no rounds.
[ ] 2  Contact Sheet tab with Subfolders on a share tree; switch to another tab, add a file to a subfolder
       from another Mac, come back: the tree is read again and the file is there. Switch away and back
       with no change: shown at once, nothing read.
[ ] 3  Combo window: open a share folder in the tree; from another Mac add and remove a subfolder: the tree
       follows within seconds.
[ ] 4  Right-click a folder in any window > Open in Combo Window, then a file: two tabs, the file selected.
       Close all combo windows and do it again: a combo window opens.
[ ] 5  Drag a folder from Finder onto a contact sheet: two areas. Drop on Open: a new tab. Drag again and
       drop on Copy / Move: copied (or moved) as before. Drag with Option held: no areas, copied at once.
[ ] 6  Drag a folder from the combo tree onto its contact sheet: opens in a tab, no areas.

## 1.0.0-alpha.87 — Comm: theme colours, steady layout

- Comm follows PhotoLab's theme like the other windows (appearance and colours), and again when the theme
  changes. Messages that came in were white on white under Graphite: their boxes got their colour once,
  when made, outside the window's dark appearance. Boxes, paths, the Macs' lights and the "[...]" box now
  take their colours when drawn.
- The message area no longer grows over the history: only the history grows and shrinks with the window
  (both had the same priority, so the spare height could go to either, and moved on a resize).

Test checklist (2 minutes):
[ ] 1  Graphite theme: open Comm with incoming and outgoing messages - text readable in both, paths readable.
[ ] 2  Switch to Light (Settings > Themes) with Comm open: the window and the history change with it.
[ ] 3  Drop 3 paths on the line, send, resize the window taller / shorter several times: the line stays at
       the bottom at its own height; only the history changes.

## 1.0.0-alpha.86 — stars inside PSDs show; build log names failing self-tests

- Stars, colour class and label written INSIDE a PSD (its own XMP, as Photoshop and Bridge save them) now
  show in the Contact Sheet and the inspector. macOS does not report a PSD's XMP at all, so PhotoLab
  reads it from the file's metadata block itself (part of the few KB alpha.83 reads).
- alpha.83's PSD stand-in falls back to reading the whole file if macOS cannot read it (W-PSD-1 in the log).
- Build: the build log names failing self-tests again (tools/build.sh looked for "FAIL" at the start of a
  line, but the reports number their lines). Shared tooling - a one-line change in the grep pattern.

Test checklist (2 minutes):
[ ] 1  A PSD starred in Photoshop or Bridge (no sidecar): its stars show under its thumbnail and in the
       inspector.
[ ] 2  alpha.83's checklist further down, if not done yet.

## 1.0.0-alpha.85 — PhotoLab Desktop: Finder's arrangement, full names, Finder's menu; custom icons; dock names and moving

- PhotoLab Desktop:
  - Starts from Finder's own arrangement (read from the Desktop folder's .DS_Store, never changed), on
    the display each icon was on. Right-click the Desktop > Use Finder's Arrangement does it again any
    time. (Finder keeps no place for drives; they keep PhotoLab's.)
  - Clicking anywhere on the Desktop now deselects, and dragging on an empty part draws a selection box
    (the Desktop's clear parts used to let clicks through).
  - Names are shown in full (as many lines as they need), below the icons or to their left or right
    (View Options > Names, or Settings); the grid follows. The rename box shows the whole name and
    grows as you type.
  - Icon sizes: 24, 32, 40, 48, 56, 64, 80, 96, 128 points. Changing the size keeps the arrangement.
  - Right-click the Desktop: Finder's menu - New Folder, Get Info, Paste Item, Change Desktop
    Background, Clean Up, Clean Up By, Sort By (None / Name / Kind / Date Modified / Date Created /
    Size: the Desktop then keeps itself in that order), Show View Options (icon size, names, drives,
    the dock) - plus Use Finder's Arrangement and Open the Desktop in PhotoLab.
- PhotoLab dock:
  - Optional (Settings > General, or right-click it > Turn Off the PhotoLab Dock).
  - Pointing at a tile shows its name at once, large; the four tiles on each side show theirs smaller
    and fainter the farther they are, following the pointer as it moves.
  - Its own items: drag a tile along the dock to move it; drag it off the dock to take it off (the folder
    is not touched); drop folders (or files) between tiles or after the last one to add them (onto the
    middle of a tile still copies or moves into it). Right-click a drive or recent folder > Keep in the
    Dock. It started from the sidebar's favourites but no longer follows them.
- Settings > Appearance > Icons: drop a picture (at least 1024 x 1024 pixels) on Folders, Home,
  Desktop, Documents, Downloads, Pictures, Applications, Startup disk, Drives, Network shares or Trash.
  PhotoLab makes an icon file with every size (16 to 1024 pixels, Retina included) and uses it
  everywhere in PhotoLab: lists, Contact Sheet, sidebar, path bar, Info, folder chooser, PhotoLab
  Desktop and dock. Right-click a well to go back to the standard icon. Finder keeps its icons.

Test checklist (8 minutes):
[ ] 1  Open PhotoLab with Global Mode on: your Desktop items are where Finder had them.
[ ] 2  Click an empty part of the Desktop: the selection goes. Drag on an empty part: a selection box.
[ ] 3  View Options > Names > Right of the Icons, then Left, then Below: full names, nothing cut off.
       Rename a long name (Return): the box shows it all.
[ ] 4  View Options > Icon Size > 32: smaller, same arrangement.
[ ] 5  Right-click the Desktop: Finder's items. Sort By > Name: icons line up by name; Clean Up: back to
       None and packed.
[ ] 6  Dock: point at a tile - its name large, neighbours fading; move the pointer along. Drag a tile
       to a new place; drag one off; drop a folder between two tiles: added.
[ ] 7  Settings > Appearance > Icons: drop a 1024 x 1024 PNG on Folders: every folder in lists,
       sidebar, Desktop and dock uses it. A smaller picture is refused with the size named. Right-click
       > Use the Standard Icon.

## 1.0.0-alpha.84 — Comm: send paths to the other PhotoLabs

- Window > Comm (Cmd-Option-K). Left: All, then every PhotoLab of the lab network (green = answering).
  Right: the history, and a line to type in with Send (Return sends).
  - Click All or a Mac on the left: the next message goes there ("To: All" / "To: <Mac>" next to the line).
    The history is one list: messages that came in say who sent them and when; yours say who they went
    to, and if a Mac didn't get it ("not delivered to ...").
  - Paths: drag files or folders from any PhotoLab pane or from Finder onto the line (or the history):
    they wait above the line (x takes one out) until you press Return. Drop them on a Mac or on All on the
    left: sent at once.
  - A path in the history: click = a new window on it; right-click = Open in New Window, Open in Active
    Pane, Copy Path, Add to Message. Drag it (by its handle, or anywhere on it) onto a list or contact
    sheet: that pane goes there. Nothing is copied or moved by such a drag. A folder is opened; for a
    file, its folder is opened with the file selected.
  - Each Mac opens the path on its own mount of the share (as the lab's notices do). A path on the
    sender's own disk, or on a share not mounted here, is shown greyed and isn't opened.
- When a message comes in and Comm isn't open: a small panel at the top right (over other apps too) with
  Open Comm and Dismiss; it goes away by itself after 45 seconds.
- The history keeps the last 300 messages, also after quitting. It is not part of Export PhotoLab Data.
- (For the boss only - not in the user guide.) A message that starts with text in square brackets, e.g.
  `[Turnover due in 30 minutes!]`, opens a box in the middle of the receiving Macs' screens, over every
  app, with the other screens dimmed, until they click OK.
- Photo Self-Test T-PHOTO-98 (Comm messages, the bracket rule, the history).

Test checklist (5 minutes, two Macs A and B with the lab network on):
[ ] 1  A: Window > Comm. B appears on the left with a green light. Type "hello" + Return (To: All): it
       shows on A as "To: All ... delivered to 1"; B (Comm closed) gets the panel at the top right.
[ ] 2  B: Open Comm from the panel: the message is there, from A. On A, drag a picture from a share
       folder onto the line, type "latest:", Return. On B, click the path: a new window on its folder,
       the picture selected.
[ ] 3  B: drag that path onto an open contact sheet, then onto a list pane: each goes to the folder with
       the picture selected; nothing is copied. Right-click > Open in Active Pane: the front pane goes there.
[ ] 4  A: drag a folder from Finder onto B's name on the left: B gets it at once; clicking it opens the
       folder itself.
[ ] 5  A: click B on the left, send "[Test - click OK]". B: a box over everything, screens dimmed, until
       OK. A third Mac (if any) gets nothing. Quit and reopen PhotoLab on B: the history is still there.

## 1.0.0-alpha.83 — Photoshop files' details without reading their pictures; combo tree on its own lane; open folders jump to their tab

- Photoshop files (PSD, PSB): their details - size, stars, colour class, label, camera, IPTC, colour
  profile - are read from the start of the file only (the header and the image resources, usually a few
  KB). Before, macOS was handed the whole file and could read far into the layers and the picture -
  on a share, for every PSD shown in a contact sheet and every PSD selected for the inspector. This is
  what kept the share busy after you moved on from half-loaded PSD contact sheets. Previews (Space,
  Decode) still read the picture, as they must.
- Combo window tree: lists on a lane of its own (it no longer waits behind picture work), and shares the
  listing memory with the panes - a share folder shown in a pane in the last minutes opens at once in
  the tree, and the other way round.
- Opening a folder that is already open in a tab of that contact sheet (with the same Subfolders setting)
  goes to that tab instead of opening another one. Combo window and contact sheet window alike.
- Photo Self-Test T-PHOTO-97 (a 9 MB PSD: its details read with less than 512 KB).

Test checklist (4 minutes):
[ ] 1  The PSD folder from before: open it (Subfolders) in the combo window, then, without waiting, two
       more tabs and a few tree folders - it stays responsive; the PSD stars/details show as before.
[ ] 2  Select a large PSD: the inspector shows its size, profile, metadata quickly.
[ ] 3  Double-click a folder already open in a tab: that tab comes to the front (no new tab).
[ ] 4  Help > Short Report after browsing PSDs: READS per file is low (tell me the line if not).

## 1.0.0-alpha.82 — combo window stays fast on a busy share; tabs re-read only when their folder changed

- Combo window getting slower and slower (user): its inspector, always shown there, looked up the folder
  on the main thread whenever nothing was selected (every new tab, every tab switch) - on a busy share
  the whole window waited for the server. That lookup now happens in the background. (Normal windows had
  it too, while their Info panel was open.)
- Combo window tree: a folder is read the first time you open it; opening it again shows what was read
  (with Auto rescan on, it is read again each time). Right-click > Refresh reads a folder again; folders
  PhotoLab or the lab network change are read again by themselves. (It read every folder again on every
  open - a full listing over the share.)
- Contact Sheet tabs you leave are watched (the same watcher as the folder you are looking at: on a share
  the file server sends a notice when something changes in it - nothing is polled). Coming back, the tab
  is read again only if such a notice came; otherwise nothing is read. The folder-date check of alpha.81
  is gone (a share does not show it). If the file server sends no notices, a tab simply shows what it
  showed until Cmd-R. Auto rescan on: read again every time, as before.

Test checklist (4 minutes):
[ ] 1  Combo window on a share: open a folder of large PSDs (Subfolders), then keep opening folders in the
       tree and new tabs for a few minutes: opening stays as quick as at the start.
[ ] 2  Open a tree folder, close it, open it again: instant (nothing read). Right-click > Refresh: read.
[ ] 3  Tab A on a share folder, switch to tab B. From another Mac (or Finder) add a picture to A's folder.
       Back to A: the picture is there (the server sent a notice) - or, if your server sends none, it
       appears after Cmd-R. Tell me which one happened: it says whether the server's notices work.
[ ] 4  Without changes, switching tabs back and forth reads nothing (activity light stays calm).

## 1.0.0-alpha.81 — tabs come back without reading; folder sizes on request; combo window fixes and reopening

- Contact Sheet tabs (every window): coming back to a tab shows what it showed when you left it, at once,
  without reading the folder or the pictures' details again. Then only the folder's own date is checked
  (one request): files added, removed or renamed in it change that date, and only then is the folder read
  again. A Subfolders tab is not checked at all. Cmd-R always reads the folder again.
  - "Auto rescan" in the Contact Sheet bar (off by default): on, coming back to a tab reads its whole
    folder again in the background, as before.
  - Stars, colour classes and metadata written meanwhile (here or by another PhotoLab), and files moved
    or dropped: tabs that kept those folders forget what they kept and read normally.
  - If something is gone anyway (you star a picture someone else deleted): "This folder changed since it
    was shown - N items are no longer where PhotoLab shows them. Nothing was changed for them." with a
    Refresh button. The same for Trash, moves, renames and metadata.
- Folder sizes (combo inspector, the Info side panel, Get Info): nothing is counted until you click
  "Calculate" in the Size row - counting goes through every file below the folder, which is a lot of
  traffic on a share. A count is remembered for the session, with its time and "Count again".
  (The list view's Size column keeps its own settings.)
- Combo window:
  - the tree no longer flickers when a folder is opened (it was listed again and again); it has
    alternating rows like the list. A folder is listed again only when you open it yourself.
  - favourites open like the tree (subfolders, double-click to open one in a tab); greyed-out ones can't.
  - reopens at the next launch with its tabs (each with its Subfolders) and its size; an empty one comes
    back empty. Contact sheet windows still don't reopen.
- Photo Self-Test T-PHOTO-96.

Test checklist (5 minutes):
[ ] 1  Combo window: open a share in the tree, then folders inside it: no flicker; alternating rows.
[ ] 2  Drag a folder to Favorites: it opens with a triangle; double-click a subfolder: a new tab.
[ ] 3  Select a folder: Size says "Not counted  Calculate". Click Calculate: it counts; select another
       folder and come back: the count is still there with its time.
[ ] 4  Two tabs on two big share folders: switch back and forth - no "reading" and the activity light
       stays calm; the log says "Listed ... from the tab's memory". From Finder, add a file to the
       other tab's folder, switch to it: the new file appears. Tick Auto rescan: switching reads again.
[ ] 5  Tab A on a folder; in Finder (or another Mac) delete a picture of it; star it in tab A: "This
       folder changed since it was shown" - Refresh shows the folder without it.
[ ] 6  Quit with a combo window open (two tabs, one with Subfolders): reopen PhotoLab - the combo window
       comes back with both tabs; a contact sheet window does not.

## 1.0.0-alpha.80 — the combo window (P13)

- File > New Combo Window (Cmd-Option-N): one window with
  - on the left, Favorites over a folder tree. The favourites are this window's own (not the sidebar's):
    drag folders in (from the tree, a pane or Finder); right-click > Remove from Favorites. A favourite
    whose drive or share isn't connected, or that is gone, is greyed out. The tree shows only folders, icon
    and name: Home and every drive and share at the top; a folder's subfolders are read when you open it.
  - in the middle, the contact sheet with tabs. Double-click a folder or favourite: it opens in a new tab.
    Right-click > Open in Contact Sheet with All Subfolders: that folder with everything below it, in a new
    tab. Each tab keeps its own "Subfolders". Cmd-W closes the tab; closing the last one leaves an empty
    contact sheet (Shift-Cmd-W closes the window).
  - on the right, the inspector (picture, file details, metadata) of the selected picture, with an empty
    tools area under it (drag the divider up; tools come later).
  - every column and split can be resized; at first tree 15 %, contact sheet 70 %, inspector 15 %, and
    favourites a quarter of the left column. Your sizes and the window's frame are remembered.
- Settings > General > "Cmd-N opens": New Window (default) or New Combo Window. Cmd-Option-N opens the other.
- Contact sheet windows: each tab now keeps its own "Subfolders" too.
- Photo Self-Test T-PHOTO-95.

Test checklist (5 minutes):
[ ] 1  Cmd-Option-N: a combo window, about 15 / 70 / 15, empty contact sheet with a hint. Drag each
       divider (including favourites / tree and inspector / tools): all resize. Close, reopen: same sizes.
[ ] 2  Tree: open Home and a share - only folders. Double-click a folder: it fills the contact sheet;
       double-click another: a second tab. Right-click a folder > Open in Contact Sheet with All
       Subfolders: a third tab with everything below it. Switch tabs: each keeps its own Subfolders.
[ ] 3  Drag two folders from the tree (and one from Finder) to Favorites; double-click one to open it.
       Right-click > Remove from Favorites. The sidebar's favourites in other windows did not change.
[ ] 4  Add a favourite on a share, eject the share: the favourite turns grey; reconnect: normal again.
[ ] 5  Select a picture: the inspector shows it. Cmd-W until no tab is left: the window stays, empty.
[ ] 6  Settings > General > Cmd-N opens: New Combo Window. Cmd-N: combo; Cmd-Option-N: an ordinary window.

## 1.0.0-alpha.79 — picture details shared between Macs (not only from a host)

- A contact sheet on a share now gets the pictures' details (stars, colour class, label, camera, lens,
  exposure, dates) from any other PhotoLab that already read them - not only from a Mac in server mode.
  Each Mac answers from memory only: it never reads a picture for another Mac. A picture's details are
  used only when its size and date match and its sidecar is the same one (same date); otherwise this Mac
  reads it as before. The host (server mode), if there is one, is asked for the rest; then the share.
- Photo Self-Test T-PHOTO-94.

Test checklist (3 minutes, two Macs with the lab network on, no server mode needed):
[ ] 1  Mac A: open a share folder of 200+ pictures in the Contact Sheet and let the details fill in.
       Mac B: open the same folder - stars, colours and camera rows appear at once. Mac B's log:
       "LAB facts: N of M picture details from other Macs' memory".
[ ] 2  On Mac A, give a few RAWs (with sidecars) stars. Mac B shows the new stars (change notice).
       Quit Mac B's PhotoLab and reopen the folder: still the new stars.
[ ] 3  Mac A quit: Mac B opens another folder and reads its details itself as before (no wait).

## 1.0.0-alpha.78 — Global PhotoLab Mode (Desktop + dock); folder sizes by kind of place; search criteria wrap

- Settings > General > Global PhotoLab Mode (asks first; Finder restarts once):
  - PhotoLab draws the Desktop on every display and every desktop (Space): the Desktop folder's items,
    plus drives and shares (optional), with PhotoLab thumbnails for pictures. Click / Shift / Cmd-click
    or drag a box to select; drag to arrange - also onto another display - or into any app or PhotoLab
    window; drop items in to copy or move them (same disk: move, another disk or a share: copy; Option /
    Cmd change it); drop onto a folder or drive icon to put them inside; double-click opens (folders and
    drives in PhotoLab). Return renames in place, Cmd-Delete moves to the Trash, Cmd-O opens, Cmd-I is Get
    Info, Edit > Undo works. Right-click an item: Open, Open / Show in PhotoLab, Get Info, Rename, Copy,
    Eject, Move to Trash. Right-click the Desktop: New Folder, Paste Items, Clean Up, Clean Up By, Icon
    Size, Show Drives, Change Desktop Background.
  - Each item keeps its display and place. New items go to the main display (where they were dropped,
    if dropped). A display that is unplugged: its items show on the main display meanwhile and go back
    when it returns.
  - The PhotoLab dock (left, bottom or right of the main display; it can hide until the pointer reaches
    that edge): Home, Desktop, the sidebar's favourites, drives and shares, recent folders, the Trash.
    Click opens in PhotoLab; drop items on one to copy or move them there, onto the Trash to trash them.
    Right-click: Eject, Remove from Favourites, Empty Trash (Finder asks), dock position, hiding.
  - Finder's own Desktop icons are hidden while PhotoLab runs and come back when PhotoLab quits (Finder
    restarts briefly each time). Turning the mode off brings them back at once.
- Settings > General: folder sizes in lists are set apart: local folders (the startup disk), locally
  mounted drives, and network shares (the same setting as in Settings > Network). View > Calculate Folder
  Sizes switches the one for the kind of place the front window shows.
- Search bar: with More criteria open, the criteria wrap onto the next line when the window is narrow
  instead of being cut off; the bar grows to fit.

Test checklist (8 minutes):
[ ] 1  Settings > General: the three folder-size boxes. Tick only "network shares": Settings > Network
       shows it ticked too. A list on a USB drive shows no folder sizes; on a share it does.
[ ] 2  Search, More: make the window narrow - the criteria move to new lines, nothing is cut off.
[ ] 3  Turn on Global PhotoLab Mode: Finder restarts once; the Desktop shows PhotoLab's icons (pictures as
       thumbnails) and the dock appears at the left edge when the pointer goes there.
[ ] 4  Drag an icon to a new spot, and one to the second display; switch desktops (Spaces): they stay.
       Unplug the second display: its icons come to the main one; plug it back: they return.
[ ] 5  Drag a file from a PhotoLab window to the Desktop (moves on the same disk), and a USB file (copies).
       Return on an icon renames it; Cmd-Delete trashes it; Edit > Undo puts it back.
[ ] 6  Dock: click Home - a PhotoLab window. Drop a file on the Trash tile. Right-click > Dock Position >
       Bottom.
[ ] 7  Quit PhotoLab: Finder's Desktop icons come back. Open PhotoLab: PhotoLab's come back.

## 1.0.0-alpha.77 — whole-folder thumbnails ask the lab first; Quick Look on a slow lane (P3)

- Contact Sheet, the background pass that fills the rest of a folder's thumbnails (so scrolling later, or
  coming back tomorrow, needs no read from the share):
  - asks the other PhotoLabs first, 150 pictures at a time - their saved thumbnails, or the Mac that hosts
    the drive (server mode) making them from its own disk - and reads the share only for the rest. It stops
    asking for that folder when a batch brings nothing.
  - starts where you are looking and works on down, then the pictures above.
  - runs one picture at a time for the whole app: two contact sheets no longer read the share side by side.
  - waits while that window is hidden, minimized or covered, and while a copy or move of PhotoLab's works in
    the folder; stops when you leave the folder (as before).
- Movies, AI/EPS, InDesign and SVG files get their thumbnails from Quick Look on a lane of their own, one at
  a time, after the pictures on screen: a folder full of movies no longer holds the pictures up. New types:
  AVI, MTS/M2TS, MXF, InDesign, SVG. A picture PhotoLab itself can't read gets a second try from Quick
  Look the same way (big PSD/TIFF files still never do: Quick Look would read the whole file).
- A file that gives no thumbnail is remembered until it changes, so it isn't tried again on every scroll.
- Photo Self-Test T-PHOTO-93.

Test checklist (5 minutes):
[ ] 1  A share folder with 500+ pictures nobody has opened: open it in the Contact Sheet and don't scroll.
       Wait a minute, then scroll to the end: thumbnails are there at once (the activity light stays calm
       meanwhile). Short Report / logs: "Background thumbnails: N made here, M from other Macs".
[ ] 2  Same folder on a second Mac with the lab network on (best: first Mac done with 1): open it - most
       thumbnails come from the first Mac ("from other Macs" in its log), scrolling to the end is instant.
[ ] 3  A folder with movies (or AI/EPS) and pictures mixed: the pictures' thumbnails come first, the
       movies' follow one by one. Scrolling up and down doesn't make PhotoLab try them again.
[ ] 4  Two Contact Sheet windows on two big share folders: minimize one - only the other keeps filling.
[ ] 5  Leave a folder while it fills: the activity light calms down within a second.

## 1.0.0-alpha.76 — drags out copy or move (no alias); stacked panes resize; PhotoLab instead of Finder; BinderDrop drop spinner

- Dragging items from PhotoLab to Finder (a Finder window, the Desktop, a mounted volume or a share) no
  longer makes an alias: onto another volume or a share it copies, within the same volume it moves - as
  Finder's own drags do (Option / Cmd change it the same way). The list is read again after a move.
- Stacked (top/bottom) panes: drag the divider between them to resize them, as with side-by-side panes.
  A new stacked pane takes an equal share (half of a window with two). Resizing the window keeps the
  heights you set; reopened windows get their stacked heights back.
- Settings > General: "Use PhotoLab instead of Finder". On: "Show in Finder" / Reveal in other apps
  opens PhotoLab at that item, and folders opened from the Dock, Spotlight, other apps or `open` in
  Terminal open in PhotoLab. Off gives both back to Finder. Finder keeps running (Desktop, Trash,
  ejecting); a folder double-clicked in a Finder window still opens in Finder; apps that ask Finder by
  name (most Adobe apps) still go to Finder. Other apps pick the change up once quit and reopened.
- BinderDrop 1.4.6: from the moment files are dropped on the drop zone until they show in the Pages
  list, a spinner bar sits on top of the list ("Copying 12 photos into the watch folder", then "Adding
  12 photos to the list (5 so far)").

Test checklist (5 minutes):
[ ] 1  Drag a file from PhotoLab to a Finder window on the same disk: it moves (no alias), and
       PhotoLab's list updates. Drag one to a USB drive or a share: it copies.
[ ] 2  Window > stacked panes (or a new pane below): the two panes are half and half. Drag the divider
       up and down: they resize. Resize the window: your split stays.
[ ] 3  Settings > General, tick "Use PhotoLab instead of Finder". Quit and reopen Safari/Chrome/Mail,
       then use Show in Finder on a download or attachment: PhotoLab opens with it selected. Click a
       folder in the Dock (Open) or a folder found by Spotlight: it opens in PhotoLab. Untick: Finder
       again.
[ ] 4  BinderDrop: drop 10+ photos on the drop zone: the spinner bar appears at once and goes away
       when they are all in the list.

## 1.0.0-alpha.75 — window resizes from its left edge with the sidebar hidden; BinderDrop: delete pages

- Browser windows with the sidebar collapsed: the window's left edge resizes the window again. The
  sidebar's divider used to sit on that edge and take the mouse; it is now grabbed a few points in from
  the edge (drag there to bring the sidebar back, or Option-Cmd-S).
- BinderDrop 1.4.5 (updates itself with PhotoLab):
  - Editing tab: Delete page (or the Delete key) takes the selected pages out of the binder in InDesign
    after asking. Their PDFs - the latest and the earlier _R ... versions - go into a z_Trash folder in the
    output folder; nothing is erased. The combined PDF, if there is one, is made again. A binder keeps at
    least one page. While the binder is open for editing, delete the page in InDesign instead.
  - Pages deleted in InDesign while the binder is open for editing: when it is closed (or you resume
    building), their PDFs go into z_Trash the same way. Pages that only made way for a 4-up / 3-up page
    are not counted as deleted.

Test checklist (3 minutes):
[ ] 1  Collapse a window's sidebar (Option-Cmd-S): drag the window's left edge - the window resizes.
       Drag just inside the edge - the sidebar comes back.
[ ] 2  BinderDrop, Editing tab: select a page, Delete page, confirm: it is gone from the Editing tab and
       from the binder in InDesign; its PDF(s) are in <output folder>/z_Trash.
[ ] 3  Open for Editing, delete a page in InDesign, save and close: after the update, that page's PDF(s)
       are in z_Trash too.

## 1.0.0-alpha.74 — crash fix: endless loop in the FTP console's split view

- Fix: PhotoLab could crash now and then (macOS crash report: SIGSEGV, hundreds of lines of
  "-[NSSplitView(NSSplitViewSidebar) respondsToSelector:]", FTPSplit). The split view holding the
  FTP console was its own delegate; when AppKit asked it about a message neither it nor its
  delegate handles, it asked itself again, until the stack ran out (seen on macOS 12). Its delegate
  is now a separate object. Since alpha.16; nothing was lost by the crash itself.
- The crash note in the logs (crash-pending.txt) now gets written for this kind of crash too: the
  crash catcher runs on a spare stack of its own, so a crash because the stack ran out no longer
  leaves the file empty.
- Face Self-Test T-FACE-40 (the old code fails it).

Test checklist (2 minutes, best on the macOS 12 Mac):
[ ] 1  Open an FTP server in a pane, drag the console divider, switch tabs and windows for a while:
       no crash.
[ ] 2  Settings > Storage & Maintenance or the logs folder: crash-pending.txt stays empty (no crash).

## 1.0.0-alpha.73 — Rotate in the Contact Sheet; New Folder Inside named in place; Cmd-I is Get Info again; BinderDrop: new photo versions relinked

- Contact Sheet: Rotate Left / Right (Cmd-[ / Cmd-], or right-click a picture). As in Photo Mechanic, the
  picture's orientation is written - EXIF and XMP inside JPEG/TIFF/PSD, XMP in a RAW's sidecar (and inside
  the RAW, as Settings say) - never its pixels; checked like every metadata write. The thumbnail turns
  when the write is done. Edit > Undo turns it back. In list view Cmd-[ / Cmd-] stay Back / Forward.
- Cmd-I is Get Info again everywhere except the Contact Sheet, where it still opens the Metadata
  Template. The Metadata Template is also Shift-Cmd-I (File menu), everywhere.
- New Folder Inside (no "..."): list view makes "untitled folder" inside the folder you right-clicked,
  opens that folder's row in place and lets you type the name right there - the list stays where it was.
  (In the Contact Sheet, where the inside of a folder isn't shown, it still asks for the name.)
- Contact Sheet: after a rename the details under the renamed thumbnails stay (the real cause this time:
  the sheet's own copy of the details).
- Sorting: every new window, tab or pane starts sorted by Name (list view) and by File name (Contact
  Sheet), whatever the others use. Changing the sort changes only that pane.
- BinderDrop 1.4.4 (updates itself with PhotoLab):
  - Open for Editing, Make combined PDF and Close Binder are in the Editing tab only (they work on the
    binder chosen there; a changed page order is applied first). The Pages tab is for input and the list.
  - Start fresh sits at the top beside the tabs; it is no longer in Settings.
  - A new version of a photo (same name, replacing it in the watch folder): the picture on its binder
    page is relinked to the new version - the page keeps its place, crop and anything done to it in
    InDesign. With Links copies on, the earlier copy goes into Links/z_Previous Versions and the new copy
    has the same name. That page alone gets a new PDF at once, with the next _R, _RA ... ending. While the
    binder is open for editing, it waits for Resume Building. (A 4-up/3-up page: the photo is relinked
    in its box.)

Test checklist (6 minutes):
[ ] 1  Contact Sheet, select a JPEG and a RAW: Cmd-] - both thumbnails turn right after the write.
       Photo Mechanic shows both turned. Cmd-[ twice turns them back past upright. Edit > Undo works.
       List view: Cmd-[ still goes Back.
[ ] 2  Cmd-I on a file in list view: Get Info. In the Contact Sheet: Metadata Template.
[ ] 3  List view, right-click a closed folder > New Folder Inside: the folder opens in place with
       "untitled folder" ready to name; type a name, Return. The list did not move into the folder.
[ ] 4  Contact Sheet: rename 2 pictures - stars and details stay under the thumbnails (no refresh).
[ ] 5  Sort one pane by Date Modified, then open a new tab and a new window: both start by Name.
[ ] 6  BinderDrop: Pages tab shows no Open for Editing / Make combined PDF / Close Binder; Editing tab
       does. Start fresh is at the top beside the tabs, not in Settings.
[ ] 7  BinderDrop with Links copies on: crop a page's photo in InDesign (Open for Editing, save, close),
       then copy a retouched version of that photo, same name, over the one in the watch folder. The
       page keeps its place and crop, shows the new picture, a new _R PDF of that page appears, and
       Links/z_Previous Versions holds the earlier copy.

## 1.0.0-alpha.72 — folder sizes in the info side panel

- The info side panel shows a folder's size too (a small spinner in the Size slot until it is known):
  the total of everything in it, with the number of files and folders. Only the folder shown in the
  panel is measured - not the list's other folders. Counted in the background - a new selection stops
  it at once - and only on the folder's own drive. Several items selected: the folders among them are
  counted too.

Test checklist (1 minute):
[ ] 1  Info side panel open, click a folder: Size shows a spinner, then e.g. "1.2 GB for 340 files
       in 12 folders". Select two folders and a file: the Size line adds them all up.
[ ] 2  A big folder on a share: click it, then quickly another item - PhotoLab stays responsive.

## 1.0.0-alpha.71 — New Folder Inside; space-bar preview never shows the previous picture; drops keep folders open

- Right-click a folder > New Folder Inside... (top section of the menu): name it, and it is made inside
  that folder; the window opens the folder with the new one selected. Undo removes it (to the Trash).
- Space-bar preview: while the next picture is being read, the window shows nothing (or that picture's
  own thumbnail when PhotoLab already has one) - never the previous picture.
- List view: dropping files onto an expanded folder's row from another pane or window leaves it
  expanded. The folders open when a drag starts are kept open: for 30 seconds after the drop (the copy
  and the reload after it), one that closes by itself is opened again - one you close yourself stays
  closed. A reload right after the drop is no longer taken for "a folder that opened while dragging".
  A collapsed folder still stays collapsed.

Test checklist (3 minutes):
[ ] 1  Right-click a folder > New Folder Inside..., type a name, Create: PhotoLab opens that folder with
       the new folder selected. Edit > Undo puts it in the Trash.
[ ] 2  Space-bar preview on a folder of big RAWs, arrow through quickly: the previous picture never
       stays up while the next one loads.
[ ] 3  List view, a folder expanded: drag files from another pane onto the folder's own row - it stays
       expanded (and into its open area too). A collapsed folder: it stays collapsed.

## 1.0.0-alpha.70 — BinderDrop: changed pages after editing, versions side by side, combined PDF without InDesign

- Contact Sheet: after a rename the details under the renamed thumbnails (stars, labels, camera line)
  stay; they no longer disappear until a refresh.
- BinderDrop (updates itself with PhotoLab):
  - Closing the binder after editing it in InDesign makes new PDFs at once for the pages changed there
    (moved, cropped, relinked, retyped - and pages added in InDesign), and only those. BinderDrop notes
    what each page looks like when it opens the binder for you and compares when it comes back.
  - New versions are named _R, _RA, _RB ... and the earlier PDFs stay where they are, beside them -
    nothing goes into "z_Previous Versions" any more (replaced photos in the Links folder still do).
  - The combined PDF (Close Binder, Make combined PDF, a new page order) is the pages' latest PDFs put
    together by PhotoLab in BinderDrop's order - no export from InDesign. Made again, it is _R, _RA ...
    beside the earlier one.
  - The Editing tab shows the changed pages as they are now (and pages added in InDesign).
  - Open for Editing goes to the page selected in the Editing tab (the first of several).
  - From the moment the binder is closed in InDesign until its changed pages are made, a "Updating the
    binder..." screen covers the window, so nothing can be changed meanwhile.

Test checklist (5 minutes):
[ ] 1  Contact sheet: rename 2 pictures - their stars and details stay under the thumbnails.
[ ] 2  BinderDrop with a binder of 4+ pages: select page 3 in Editing, Open for Editing - InDesign
       shows page 3. Re-crop that photo, add a page, save and close.
[ ] 3  The "Updating the binder..." screen appears within a few seconds and goes away by itself.
       The output folder has the new _R PDF of that page beside the old one, plus "<binder>_added_1.pdf";
       no other page got a new PDF. The Editing thumbnail shows the new crop.
[ ] 4  Close Binder with the combined PDF: Combined/<binder>.pdf has the pages in BinderDrop's order,
       with the new crop. Make combined PDF again: <binder>_R.pdf appears beside the first.

## 1.0.0-alpha.69 — AI Models window; "only matches above"; descriptions shared over the lab

- Window > AI Models (also Faces > AI Models...): every model file PhotoLab uses, grouped by what it
  is for (Faces, CLIP pictures, CLIP text), each group with a light - green: all there, orange: works
  but a recommended file is missing, red: missing - and one line on top: "You have all the models
  PhotoLab uses" or "Missing X - drop them below to import".
- Drop model files, or a folder of them (e.g. buffalo_l), on the window: they are copied (checked)
  into PhotoLab's own Models folder; a different file of the same name goes to the Trash first;
  other files are named and left alone. Your dropped files can be deleted afterwards.
  "Show Models Folder" opens it in a PhotoLab window. Models in a face models folder picked before
  keep working (marked "in the folder used before") until imported.
- Find by Description: "Only matches above [20] %" (ticked by default; 20 % = PhotoLab 1's 0.20).
  Pictures below it are not listed at all; the number and tick are remembered.
- Searching a folder on a share now asks the other PhotoLabs first: descriptions they already hold
  (nothing read on their side), then the host Mac (server mode) describes pictures of its own shares
  from its own disk (capped, low priority). The rest are described here as before. The log says how
  many came from other Macs ("LAB clip: ..."). docs/PROTOCOL.md: clip.get.
- Face Self-Test T-FACE-39 (and T-FACE-38 extended).

Test checklist (5 minutes):
[ ] 1  Window > AI Models: the lights match what you have. Drop the buffalo_l folder and the two
       CLIP text files: all green; "Show Models Folder" shows them in a PhotoLab window.
[ ] 2  Faces and Find by Description still work (now from the Models folder).
[ ] 3  Find by Description with "Only matches above 20 %": fewer, better results; untick: as before.
[ ] 4  Two Macs, lab network on: Mac A searches a share folder; Mac B then searches the same folder:
       almost instant, log "LAB clip: N picture description(s) from other Macs".

## 1.0.0-alpha.68 — Find by Description and Find Similar Pictures (P25)

- File > Find by Description... (Cmd-Option-Shift-F): describe what is in the pictures, in English
  ("bride and groom outdoors", "close-up of hands holding rings"). The pictures of the folder (and
  its subfolders, a tick box) are shown best match first in the search results - list and contact
  sheet - with the match in the Match column. Best 50 / 100 / 200 / 500 / 2000. Words in quotes are
  used exactly as typed; otherwise PhotoLab asks CLIP for "a photo of ..." (better results).
- Right-click one picture > Find Similar Pictures: the same, ranked by likeness to that picture.
- What a picture looks like is worked out from its thumbnail - a cached one when there is one, else
  the thumbnail is made as usual (from another Mac or the host when they have it). The original is
  never read for this. It is remembered on this Mac, so a second search in the same folders is
  instant; the results improve on screen while the rest are being described.
- Needs two new files next to the CLIP model (clip-vit-b32-visual.onnx): clip-vit-b32-text.onnx and
  clip-merges.txt, from the "clip-model" download of the clip workflow on GitHub. Without them
  PhotoLab says so and does nothing else.
- Settings > Storage & Maintenance lists the descriptions; Clear All Disposable Caches empties them.
- CLIP's text side is checked in CI against Hugging Face's: the same word pieces (ids) for a set of
  phrases and the same vectors, on Apple Silicon and Intel. Face Self-Test T-FACE-37, 38.
- Fix (Justin's alpha.67): the Deliver plugin did not compile (its window title's version).

Test checklist (5 minutes):
[ ] 1  Copy clip-vit-b32-text.onnx and clip-merges.txt next to clip-vit-b32-visual.onnx.
[ ] 2  A job folder: File > Find by Description, "people dancing". The best matches come first;
       the status line counts the pictures being described, then "N best of M pictures".
[ ] 3  Same search again: instant ("described before" in the log).
[ ] 4  Right-click a picture > Find Similar Pictures: similar shots first.
[ ] 5  A folder on a share: the log shows no reads of originals for this (only thumbnails, if any).

## 1.0.0-alpha.67 — plugins update with PhotoLab; Rename box; windows on top; PhotoLab-style plugin dialogs

- Plugins update themselves: PhotoLab now carries its plugins inside the app and, when it starts,
  brings every plugin added on this Mac to its own version (the old copy goes to the Trash). Until now
  the copies PhotoLab runs (~/Library/Application Support/PhotoLab/Plugins) stayed at the version first
  added - which is why alpha.65's Deliver queue, dark log, scroll bars and "_Layer" -> "_Flat" never
  showed. Deliver's window title shows its version.
- Contact Sheet: after a rename the renamed items change at once (new name, same thumbnail) - only
  their tiles; the folder is read again as before.
- Rename box: the "Name:" fields are twice as long; "Now" and "Becomes" share the width evenly when
  the box is resized (the divider can still be dragged); the last column stays at the right edge, as
  wide as its text; the box opens at the size it had when last closed.
- Windows on top: PhotoLab's dialogs and tool windows (Rename, Metadata Template, Copy Queue, Info,
  Settings ...) and plugin windows stay above the PhotoLab browser windows while you work in PhotoLab,
  without taking the keyboard from them; they drop back when another app (e.g. Photoshop) is in front.
  Choose windows and confirmations are above everything.
- Plugin dialogs look like PhotoLab's (Turnover QC's Prepare for Archive and the others), in the theme.

Test checklist (5 minutes):
[ ] 1  Install, start PhotoLab, open Deliver: its title says 1.0.0-alpha.67; the queue and log are
       light text on black; scroll bars dark; Edit Formats > PSD_Flat shows "Replaces ending: _Layer".
[ ] 2  Contact sheet: rename 2 pictures (F2 / batch): only those 2 tiles change, at once.
[ ] 3  Rename box: the Name field is long; resize the box - the Now/Becomes divider stays centred;
       close and reopen - same size.
[ ] 4  Open Deliver and the Metadata Template, click into the PhotoLab window: both stay on top and
       you can work in PhotoLab. Switch to Photoshop: they don't cover it.
[ ] 5  Turnover QC > Prepare for Archive: the confirmation is a PhotoLab-style dialog.

## 1.0.0-alpha.66 — server mode 2: picture details from the host Mac

- A contact sheet on a share whose host Mac is in server mode gets its pictures' details - stars,
  colour class, label, camera, lens, size, exposure, dates - from that Mac, read from its own disk,
  200 pictures per request, instead of reading each picture and its sidecar over the network. The
  host remembers them, so the next Mac (or the next launch) gets them at once.
- A picture the host does not answer for within 3 s is read here as before; a changed file (size or
  date differs) is never taken from the host.
- The host answers one folder at a time for others, at low priority. A Mac in server mode says so
  in its Bonjour record; typed-in Macs are asked too and simply say when they serve nothing.
- The log says per folder how many details came from the host ("LAB facts: ..."). docs/PROTOCOL.md:
  facts.get. Face Self-Test T-FACE-36.

Test checklist (5 minutes; host Mac in server mode + another Mac):
[ ] 1  Other Mac: quit and reopen PhotoLab, open a big folder of that share in a contact sheet.
       Stars and colour classes fill in quickly; the log has "LAB facts: N of M ..." with N about M.
[ ] 2  Give a picture a star on the other Mac: it shows at once and stays after reopening the folder.
[ ] 3  Host Mac: turn server mode off; the other Mac opens another folder: details read as before.
## 1.0.0-alpha.65 — fixes from testing alpha.60: PSD metadata, choosers, Deliver, plugins

- Metadata on PSDs works now. ExifTool rewrites a PSD's EXIF block whenever it writes XMP or IPTC
  there, and EXIF written by Photoshop / Camera Raw comes back laid out differently - PhotoLab took
  that for a change to the picture and refused (E-OP-VERIFY). EXIF is metadata, so it may change; the
  header, colour profile, every other resource, the layers and the pixels must still be identical. A
  refusal now says which part differed (no names).
- PhotoLab's own choosers list subfolders again when opened from a plugin (Deliver's output folder,
  Turnover QC, File Router, BinderDrop) or in place of an old sheet (Faces, Archives, FTP upload).
- Deliver: a queue (green = done, white = still to do, amber = being made, red = failed) and the log
  on a black background; Stop ends the picture being made (Photoshop finishes its current step, the
  picture is closed without saving) and starts nothing more; JPG_Inet converts to sRGB with "Flatten
  Image to Preserve Appearance" (a tick box in Edit Formats for every format); PSD_Flat turns
  "Shot_Layer.psd" into "Shot_Flat.psd" (Edit Formats > "Replaces ending").
- Plugins: scroll bars drawn in PhotoLab's colours (no more solid white bars); File Router uses
  PhotoLab's theme colours and follows Settings > Appearance as it changes (layout unchanged).
- Turnover QC Paperwork: Generate Paperwork and Add to Dashboard are in a bar fixed at the bottom of
  the window (they were below the fold of a scrolling page).
- The copy / move panel (bottom right) keeps its width; long names are shortened in the middle.
- BinderDrop: a drop zone at the top of Pages - a copy of what is dropped goes into the watch folder;
  a binder opened for editing resumes building by itself once it is closed in InDesign (its .idlk lock
  file is gone and InDesign confirms the document is closed; InDesign is never started for this); the
  "Sequencing" tab is now "Editing".

Test checklist (5 minutes, on the iMac):
[ ] 1  Metadata template on 2-3 PSDs from Photoshop: written, no E-OP-VERIFY; File Info shows it.
[ ] 2  Deliver > Choose...: open folders and subfolders in the chooser. Drop 4 NEFs on JPG_Inet: the
       queue turns green one by one. Drop 4 more, click Stop while one is being made: no file for it.
[ ] 3  Edit Formats: PSD_Flat shows "Replaces ending: _Layer"; drop a "_Layer.psd": "_Flat.psd" made.
[ ] 4  Turnover QC > Paperwork: the buttons are at the bottom. Scroll bars in the plugins look right.
       Settings > Appearance: change the theme with File Router open - it follows.
[ ] 5  BinderDrop: drop 2 photos on the drop zone (copied into the watch folder, pages built). Open
       the binder for editing, close it in InDesign: within a few seconds it resumes by itself.

## 1.0.0-alpha.64 — server mode 1 (P21): the Mac that hosts the shares makes their thumbnails

- Window > Lab Network > Server mode, on the Mac whose disks the lab's shares are (off by default).
  The other Macs then get the thumbnails of those shares from it: it makes them from its own disk
  (a fast local read) instead of every Mac reading the pictures over the network. Thumbnails another
  Mac already has still come from that Mac's cache, as in alpha.62.
- Which folders: what macOS lists as shared (File Sharing; this may need an administrator - the
  window says so), plus folders added with "Add Shared Folder..." (share name = the folder's name).
- "Work for others": everything / half / a quarter of that Mac (pictures made at once), always at
  low priority, so the person at that Mac keeps working.
- The server Mac checks that it is the same file (same size, same date within the network's
  rounding) before making anything. It writes nothing anywhere but its own thumbnail cache.
- A Mac that sends a batch only partly (busy, or time up) no longer makes the asking Mac give up the
  rest. Face Self-Test T-FACE-35.

Test checklist (5 minutes; the Mac hosting a share + another Mac):
[ ] 1  Host Mac: Window > Lab Network, tick Server mode. "Serving: ..." lists its shares (or use
       Add Shared Folder... and pick the shared folder).
[ ] 2  Other Mac: open a folder of that share no Mac has opened before. Thumbnails appear; its log
       has "LAB thumbs: N of M from other Macs" with N about M.
[ ] 3  Host Mac: keep working in PhotoLab meanwhile (scroll a contact sheet) - it stays smooth.
[ ] 4  Set "a quarter" and repeat on another new folder: slower to fill on the other Mac, still fine.

## 1.0.0-alpha.63 — lab network: Macs typed in (other parts of the network)

- Window > Lab Network has a field for Macs that are not found by themselves (another subnet:
  another floor, wired vs Wi-Fi): names or addresses separated by commas ("edit-mac-3.local,
  10.0.4.21", or "name:port"). Typing a Mac in on ONE of the two is enough: when it is asked, it
  learns the asking Mac's address and asks back.
- A Mac that is both found and typed in is counted once. A typed Mac that does not answer is tried
  again once a minute (one connection attempt, 3 s at most).
- The list marks typed Macs "(typed in)". docs/PROTOCOL.md: the hello carries the Mac's port; new
  request "ping". Face Self-Test T-FACE-34.

Test checklist (3 minutes; any two Macs, even on the same subnet):
[ ] 1  Mac A: Window > Lab Network, type Mac B's address (System Settings > Network shows it), Apply.
       Mac B shows in A's list as "(typed in): ok" with its name, and only once.
[ ] 2  If the two are on different subnets: Mac B lists Mac A within a minute without typing anything.
[ ] 3  Type a made-up address: it shows "unreachable"; nothing else slows down.

## 1.0.0-alpha.62 — shared thumbnails between the lab's Macs

- A contact sheet on a share first asks the other PhotoLabs of the lab network for the thumbnails it
  does not have yet (one short question to every Mac, then the thumbnails from the Mac holding the
  most, 150 at a time). Those pictures are not read from the share at all; the rest are made as
  before. So a folder's thumbnails are read from the file server about once per lab instead of once
  per Mac.
- A Mac answers only from its own thumbnail cache - it never reads the share for another Mac. It may
  send a bigger size than asked (a Retina Mac's), never a smaller one.
- Never slower than before by more than a moment: a thumbnail waits at most 1.2 s for the other Macs'
  answer, and up to 3 s for its own picture once a Mac said it is sending it; then it is made here.
  Local disks and Macs with the lab network off work exactly as before.
- The log says per folder how many thumbnails came from other Macs ("LAB thumbs: ...").
  docs/PROTOCOL.md: thumbs.have / thumbs.get. Face Self-Test T-FACE-33.

Test checklist (5 minutes, two Macs with the lab network on):
[ ] 1  Mac A: open a share folder of 100+ pictures in a contact sheet; let the thumbnails finish.
[ ] 2  Mac B (that never showed it): open the same folder. Thumbnails appear at once; the log has
       "LAB thumbs: N of M from other Macs" with N about M.
[ ] 3  Mac B: a folder no other Mac has opened - thumbnails come as before (no visible wait).
[ ] 4  Turn Mac A's lab network off; Mac B opens another folder: still fine, just made from the share.

## 1.0.0-alpha.61 — lab network on by default; Goodbye Drill watches cheaply

- The lab network is on by default with the office's code "stills" (Window > Lab Network still turns
  it off or changes the code on a Mac). The repository is public, so the code keeps other groups'
  PhotoLabs apart but is no secret from anyone who reads the source.
- Fix: the lab network's Bonjour type is now declared in the app (macOS 15 and later refuse
  undeclared ones, so the Macs could not find each other there). The local-network permission text
  names the lab network too.
- Goodbye Drill, Keep watching: a round no longer lists the whole tree and checks every file. It
  checks each folder's stamp (one small request per folder) and lists again only the folders that
  changed (bulk listing; everything once a minute as a safety net). It looks at once when PhotoLab
  copied pictures there - an ingest or a drop on this Mac or another Mac of the lab network - instead
  of waiting up to 5 seconds. The log says how many folders each round listed.
- Face tools that walk a folder (Auto Tag, Sort by Person, Review Unknown Faces, the drill) list each
  folder in bulk instead of checking every entry one by one.
- Ingest tells the drill and the lab network where copies landed (at most every 2 s); other Macs
  re-list such a folder at most once every 3 s.
- Archives sharing stays on its own HTTP transport (PLAN.md decision log, "Archives and the lab
  network"). Face Self-Test T-FACE-32.

Test checklist (5 minutes):
[ ] 1  A Mac that never set a code: Window > Lab Network shows "On" and lists the other Macs as ok.
       On a macOS 15+ Mac, allow Local Network when asked.
[ ] 2  Goodbye Drill on a share folder with Keep watching. Copy a few pictures into it with PhotoLab
       (drop or ingest): they are looked at within a second or two.
[ ] 3  Same, but the copy made by another Mac running PhotoLab: same result.
[ ] 4  Leave it watching an unchanged folder for a minute: the log shows rounds listing 0 folders
       (and one full round per minute).

## 1.0.0-alpha.60 — Deliver plugin; PhotoLab's own chooser everywhere; PSD metadata; Save XMP

- New plugin: Deliver. Pick a format, pick an output folder, drop pictures (from PhotoLab or the Finder,
  files or folders) or click "Deliver PhotoLab's Selection". Photoshop makes JPGs and PSDs (raws open
  through Camera Raw with their own adjustments - the .xmp sidecar or the DNG's); Adobe DNG Converter
  makes DNGs (camera raws only). Built in, as asked: DNG (Camera Raw 7.1 and later, full-size preview,
  fast load data), JPG_Inet (sRGB, q12, 3600 px, "_Inet"), JPG_Print (Adobe RGB, q12, full size),
  JPG_Light (Adobe RGB, q10, 3000 px), PSD_Smart (raw as smart object, Adobe RGB, 16-bit, "_Layer"),
  PSD_Flat (flattened, Adobe RGB, 16-bit, "_Flat"), PSD_CMYK Flat (your action, flattened, "_CMYK_Flat").
  Edit Formats… adds, changes, duplicates and removes formats (Load from Photoshop lists your actions;
  pick the CMYK one for PSD_CMYK Flat). Never enlarged. Outputs already in the folder: asked once per drop -
  Keep Both ("name 2"), Replace (the earlier ones to the Trash first) or Skip. Photoshop is told to Save As
  a copy and close without saving, so a dropped file is never changed.
- PhotoLab's own chooser replaces every system open/save panel in PhotoLab and its plugins (Copy To / Move
  To, Open With, Settings, Ingest, Faces, Archives, FTP upload, Add Plugin, Import/Export PhotoLab Data,
  Turnover QC, File Router, BinderDrop, Deliver): Favorites, Devices, Network and home folders on the left,
  folders listed in the background (a slow share never freezes PhotoLab), New Folder. "Show" buttons in the
  plugins and the face tools open a PhotoLab window instead of the Finder. (Show in Finder in the menus
  still means the Finder.)
- Metadata now writes to PSDs (XMP and IPTC inside, as for TIFFs). PhotoLab checks every PSD itself after
  the write: header, colour data, every non-metadata resource (ICC profile, paths...) and all layers and
  pixels must be byte-for-byte the same, or nothing is replaced. Always checked, whatever the speed
  setting. PSBs are still not written.
- Metadata Template window: Save XMP… (next to Clear Template) saves the ticked fields with a value and the
  rating as an .xmp file, wherever you choose; Fill from XMP File reads one back.

Test checklist (5 minutes, on the iMac with Photoshop and DNG Converter):
[ ] 1  Add the Deliver plugin (Add Plugin: PhotoLab's chooser opens on the disk image's Plugins folder).
       Deliver > Choose…: PhotoLab's chooser (not the Finder); make a test folder with New Folder.
[ ] 2  Edit Formats… > PSD_CMYK Flat > Load from Photoshop: pick your CMYK action. Done.
[ ] 3  JPG_Inet: drop 2 adjusted NEFs: two "_Inet" JPGs, 3600 px, sRGB, the ACR adjustments visible.
       Drop them again: asked Keep Both / Replace / Skip; try Keep Both ("name 2").
[ ] 4  PSD_Smart and PSD_CMYK Flat on one NEF each: a 16-bit layered PSD with the raw as a smart object;
       a flattened CMYK PSD. DNG on a NEF and a JPG: one DNG; the JPG skipped with a reason.
[ ] 5  Metadata template: tick Headline, type one, Apply to a PSD: written (Photoshop's File Info shows it).
       Save XMP…: saved where you chose; Fill from XMP File reads it back.

## 1.0.0-alpha.59 — Turnover QC plugin: Paperwork and Add to Dashboard

- Turnover QC's Paperwork, as in the Turnover QC app: "Paperwork…" in the plugin's start window, or in a
  job's window (that job is read straight away). Drop a job folder or its 02 Selects: the ten job-system
  fields and the 3-star count, each with Copy; Generate Paperwork fills Turnover.pdf, Archive.pdf and
  Alert.pdf from the same templates folder into one "<collection> - RF.pdf" in Downloads. Generating the
  same job again puts the earlier PDF in the Trash (the app overwrote it).
- Add to Dashboard and Copy for Bookmark work as in the app, with the same board address and suite login
  (Tracking Board… in the Paperwork window = the app's Settings > Tracking board; shared with the app).
- Export / import of the plugins' settings: done by Justin's alpha.57 (Export PhotoLab Data > "Plugins added
  on this Mac, and their settings"), which also carries the templates folder setting now.

Test checklist (5 minutes, on the iMac with Chrome and the templates):
[ ] 1  Re-add the Turnover QC plugin from this disk image (Add Plugin > Replace). Turnover QC > Paperwork…:
       the templates folder is the app's and the pill says "Templates ready".
[ ] 2  Drop a finished job: the ten fields and the 3-star count match what the app shows for it.
[ ] 3  Generate Paperwork: the PDF is in Downloads; Open PDF: the three pages are filled. Generate again:
       still one PDF (the earlier one is in the Trash).
[ ] 4  Add to Dashboard: Chrome's board opens ADD NEW with the ten fields filled (Always Allow if macOS
       asks about the Keychain). Don't click Apply unless it's a real job.
[ ] 5  A job's window (QC) > Paperwork…: that job is read without dropping it.

## 1.0.0-alpha.58 — lab network 1 (P20): one face database for the lab, change notices between Macs

- Window > Lab Network: tick "Take part in the lab network" and type the lab code (the same on every
  Mac). Off until then; nothing answers on the network without the code, and the code itself never
  crosses it (each side proves it knows it, HMAC-SHA-256). The window lists the other PhotoLabs found
  (Bonjour) and their state: ok / wrong code / other version / unreachable.
- The main face database is kept the same on every Mac: a name, face, rename, merge or delete made on
  one Mac reaches the others within a second or two (a notice, then they ask for what they have not
  seen); each Mac also asks every other once a minute in case a notice was lost - one small request,
  no file reads. A person named on two Macs at once becomes one person; when two Macs rename the
  same person, the newest rename wins everywhere. A road database (Database Manager) stays on its Mac.
- Pictures on a share whose metadata PhotoLab rewrote (stars, labels, keywords, face tools, plugins):
  the other Macs showing them re-read just those pictures' details and keep their thumbnails (same
  pixels) instead of reading the folder and making thumbnails again. Folders changed by a drop or a
  copy are re-read on the other Macs showing them. The share is found under each Mac's own mount
  (other volume name, server by name or by address, mounted one folder deeper).
- docs/PROTOCOL.md section 1 (as built); PLAN.md decision log "Lab network 1". Face Self-Test
  T-FACE-27..31.

Test checklist (5 minutes, two Macs on the same subnet, e.g. the 10.13 Mac and an arm64 one):
[ ] 1  Both: Window > Lab Network, same code, tick. Each lists the other as "ok" within a few seconds.
[ ] 2  Mac A: name a face (Faces window). Mac B: Database Manager open - the name appears within ~2 s.
[ ] 3  Mac B: a wrong code - Mac A lists it as "wrong code"; nothing arrives either way. Put it back.
[ ] 4  Both show the same share folder in a contact sheet. Mac A: give 3 pictures a star. Mac B: the
       3 stars appear without the sheet reloading and without new thumbnails being made.
[ ] 5  Mac A: drop a file into that folder. Mac B: it appears.

## 1.0.0-alpha.57 — plugins: one write queue, pictures refreshed one by one, PhotoLab hands them what it has

Agreed with Justin:
- A plugin's metadata writes (and Turnover QC's embedding) now go through PhotoLab's one metadata
  queue, so a plugin and a window never write the same picture at the same time; the pictures show
  the "writing" ring meanwhile. Plugins need not check for locks.
- After a plugin (or a face tool: Auto Tag, Goodbye Drill marks, Review Unknown Faces) writes
  metadata, the windows read just those pictures' details again - not the whole folder. (The face
  tools did not refresh the windows at all before.)
- A plugin that ends with an error leaves its last lines in PhotoLab's log (W-PLUGIN-1, no file or
  folder names), for the Short Report.
- Plugin protocol 3 (plugins made for 2 keep working): PhotoLab hands a plugin the front window's
  folder and selection when it opens, and on request; pictures from PhotoLab's thumbnail / preview
  cache (host.picture: no second read, never a RAW decode); metadata through PhotoLab's own fast
  reader (host.meta.read). docs/PROTOCOL.md "Protocol 3"; PluginKit selection(), picture(), metaRead().
- Export PhotoLab Data: new tick "Plugins added on this Mac, and their settings" - the plugins and the
  settings files they share with their apps (File Router, BinderDrop, Turnover QC's dictionary).
  Import adds them as Plugins > Add Plugin would (another version: Take imported / Keep mine);
  settings files replaced are backed up first.
- Plugin Self-Test T-PLUG-5.

Test checklist (4 minutes):
[ ] 1  Turnover QC: a Supp Cat fix on 5 pictures of a folder open in a contact sheet: those 5 show the
       writing ring, then the new values; the sheet does not reload.
[ ] 2  While it writes, give one of them a star in the sheet: both land (one after the other).
[ ] 3  Auto Tag on a folder open in a window: Persons Shown shows in the inspector without Refresh.
[ ] 4  Export PhotoLab Data with "Plugins..." ticked; import on a Mac without the plugins: they are in
       the grid and the Plugins menu.

## 1.0.0-alpha.56 — BinderDrop plugin

- BinderDrop is now a PhotoLab plugin ("BinderDrop.photolabplugin" in the disk image's Plugins folder),
  with its own window and page unchanged: Pages, Sequencing (4-up / 3-up, Undo, arranging boxes), Settings,
  Start fresh, Quit.
- Your settings, page list and binders carry over: the plugin uses BinderDrop's own settings.json and
  state.json. Don't run the BinderDrop app and the plugin at the same time.
- InDesign makes the pages as before. Earlier versions still go into "z_Previous Versions", Links copies
  into Links, but PhotoLab does the moving and copying (with its checks). Thumbnails are made on the fly.
- Closing the window keeps BinderDrop watching, as long as PhotoLab is open (quitting PhotoLab stops it;
  open it again from the Plugins grid). The Quit button stops it.
- The first time it builds a page, macOS may ask to let "BinderDrop" control InDesign: click OK.

Test checklist (5 minutes, on the iMac with InDesign):
[ ] 1  Add Plugin > "BinderDrop.photolabplugin"; open it: your watch folder, output folder, preset and
       earlier binders are there.
[ ] 2  Settings > Reload from InDesign: the presets list fills (OK the macOS question if asked).
[ ] 3  Start watching; copy two photos into the watch folder: two pages appear with thumbnails, a binder
       is made, each photo has its PDF.
[ ] 4  Copy one of them over again with a change (re-export): an _R PDF, the earlier one in
       "z_Previous Versions".
[ ] 5  Sequencing: Make 4-up / Undo on a few pages; Apply order.
[ ] 6  Close the window: copy another photo in: its page is made. Reopen from the Plugins grid: it's listed.
[ ] 7  Close Binder (combined PDF): Combined/ has it.

## 1.0.0-alpha.55 — File Router plugin

- File Router is now a PhotoLab plugin ("File Router.photolabplugin" in the disk image's Plugins folder).
  It is the File Router app's own window and page, unchanged: drop zones, History and Settings, Cmd-1/2/3,
  Cmd-, and Cmd-O. Drop files or folders on a zone from PhotoLab's panes or the Finder.
- Your setups are kept: the plugin reads and saves the same settings, zones (automatic zones with their own
  tree, shortcuts, exceptions) and History as the File Router app, so a change in one shows up in the other
  (when you click back into its window). The Elvis login is the app's (Keychain); the first time, macOS may
  ask to let "FileRouter" use it: click Always Allow.
- Metadata is read with PhotoLab's ExifTool; folders and copies for Shortcut zones are made by PhotoLab with
  its checks (copied to a temporary name, verified, then put in place). Replace in a Shortcut zone now puts
  the old file in the Trash instead of overwriting it; on a share without a Trash PhotoLab asks first.
- "Then open" opens the apps in Applications as before.

Test checklist (5 minutes):
[ ] 1  About says 1.0.0-alpha.55. Add Plugin > "File Router.photolabplugin": its icon (blue, "FR") is in the
       grid and the Plugins menu. Click it: the File Router window opens with YOUR drop zones and settings.
[ ] 2  Settings: the server, login name, categories and zones are the ones from the File Router app. Test
       connection: it signs in (Always Allow if macOS asks about the Keychain).
[ ] 3  With Dry run on, drag a few checked JPGs from a PhotoLab pane onto the Jobs zone: the plan shows the
       collection and folder; Close.
[ ] 4  A file with a missing field: the router lists it and stops, nothing is uploaded.
[ ] 5  A Shortcut zone: drop a file whose name is already in its folder, choose Keep both: "name 2" appears
       (and the PhotoLab pane of that folder shows it).
[ ] 6  History shows these drops; the File Router app's History shows them too.

## 1.0.0-alpha.54 — Plugins; Turnover QC is the first

- Plugins (user's design): the icon at the bottom left of a PhotoLab window (a rounded box with four
  small boxes) opens a grid of the plugins added on this Mac, in the style of the Dock's stacks; the
  menu bar has a Plugins menu with the same list. Both have Add Plugin and Remove Plugin.
- A plugin is its own small program: the PhotoLab disk image has them in its Plugins folder ("Turnover
  QC.photolabplugin"). Add Plugin copies one onto this Mac; Remove Plugin moves it to the Trash. Macs
  that don't need a plugin simply don't add it. Each plugin opens in its own window; PhotoLab stays
  usable. A plugin never changes a file itself: it asks PhotoLab, which does it with its checks.
  New PhotoLab versions keep working with the plugins already added.
- Turnover QC is now a plugin (no more right-click or File menu item): open it from the grid or the
  Plugins menu, then drop a job folder (from PhotoLab or the Finder, or a picture inside one) on its
  window, or Choose Job Folder. Everything else is as in alpha.50 (checks, fixes, Prepare for
  Archive); its settings are still shared with the Turnover QC app. On a volume without a Trash,
  PhotoLab itself asks before deleting anything permanently.
- Next: File Router, then BinderDrop, as plugins.

Test checklist (5 minutes):
[ ] 1  About says 1.0.0-alpha.54. Bottom left of a window: the Plugins icon; click: an empty grid
       ("No plugins on this Mac yet") with Add Plugin. The menu bar has Plugins.
[ ] 2  Add Plugin: the PhotoLab disk image's Plugins folder opens; pick "Turnover QC.photolabplugin":
       its icon is in the grid and in the Plugins menu.
[ ] 3  Click it: the Turnover QC window opens; PhotoLab's windows still work. Drag a job folder from a
       PhotoLab pane onto it: the job window opens and scans as before.
[ ] 4  A fix (e.g. Supp Cat Replace) and double-click a file: PhotoLab opens it with the file selected.
[ ] 5  Remove Plugin > Turnover QC: gone from the grid and menu; Add it again: back.
[ ] 6  (MacBook Pro) the plugin opens after adding it (no "can't be opened" message).

## 1.0.0-alpha.53 — faces on the preview; Review Unknown Faces

- Faces on the preview: F in the preview (or Faces > Faces on the Preview, ticked while on) marks the
  faces of the picture shown with their names; unknown ones get a dashed box and "?". It costs no
  extra reads: the picture the preview already holds is analysed, once per file (the last 400 are
  remembered, so arrowing back is instant). The boxes follow zoom and pan. Naming a face anywhere
  makes the preview work its names out again.
- Faces > Review Unknown Faces (also right-click pictures): a folder or the selection is read once and
  the faces nobody is named for are grouped by person, the biggest groups first. Each row: the
  clearest 10 faces, how many pictures, the closest person in the face database as a suggestion
  ("Bob? (0.58)" - Return takes it). Click a face that does not belong to leave it out (Option-click
  shows its picture in PhotoLab). Name stores the group's best 10 faces for that name; Skip hides the
  row. "Also add the name to the pictures' Persons Shown" writes it too (added; pictures that already
  have it are not written). Faces under detection score 0.6 or very small are left out.
- Face Self-Test T-FACE-26 (grouping).

Test checklist (4 minutes):
[ ] 1  Open the preview on a picture with known people, press F: names on the faces; arrow on and
       back - instant. Z to zoom: the boxes follow. F again: gone.
[ ] 2  Faces > Review Unknown Faces on a job folder: groups appear as it reads. Name a group; the next
       groups' suggestions update. Leave a wrong face out before naming.
[ ] 3  With "Also add the name to Persons Shown": Edit Metadata on one of them shows the name.

## 1.0.0-alpha.52 — less disk and network I/O after stars, colour classes and metadata

- A picture that already has what you ask for (red on a red picture, the same stars, the same
  caption) is not written at all. The writer decides on the values it reads fresh from the file just
  before (not on what the screen shows: someone else may have changed the file on the share), so a
  second picture-full of "red" costs one small read, no write, no read-back, no check. The status says
  "already so". The colour's xmp:Label is part of the test (kept in step, P11).
- After a write, only the pictures written have their details read again. Before, the whole folder's
  were looked at again after every star or colour (a sidecar check per picture on the share).
- A picture whose metadata was rewritten keeps its saved thumbnail (the cache entry is renamed to the
  file's new date - same pixels); before, every recoloured JPEG had its thumbnail read from the file again.
- Changing a setting no longer reads every open folder again; only showing / hiding hidden files does.
  Other settings sort and draw the rows again from memory.
- Photo Self-Test T-PHOTO-64 (safety): the same colour twice leaves the file untouched; a real change
  keeps the cached thumbnail.

Test checklist (3 minutes):
[ ] 1  Select 20 red pictures on a share, press red again: "already so - nothing written"; the log has
       "METADATA already so" lines and no "IN PLACE" / "TIMING" write for them.
[ ] 2  Make 3 of 300 pictures green: only those 3 get the writing ring; the rest of the sheet does not
       flicker or show "Reading details".
[ ] 3  Recolour a JPEG: its thumbnail stays (no grey box while it is made again).
[ ] 4  Settings: change a colour class name: the open panes do not show their loading state.

## 1.0.0-alpha.51 — one picture view, called Contact Sheet

- The plain thumbnail view is gone (user): a pane is a List or a Contact Sheet. The view buttons have
  two parts; View > as List is Cmd-1, as Contact Sheet is Cmd-2 (with no picture selected, as before).
  A window or tab saved in the thumbnail view opens as Contact Sheet.
- "Photography Mode" is called "Contact Sheet" everywhere: the View menu, the view button's tip, the
  Settings tab (Settings > Contact Sheet) and its texts, Keys, ExifTool Behavior, the logs.
- The PDF made from the pictures is now "Make PDF" on the Contact Sheet bar and File > Make Contact
  Sheet PDF, so the two can't be mixed up.
- For Find's author: the thumbnail view's code (ThumbnailGrid without photoMode) stays; it is just not
  offered any more. Prefs / saved states map "grid" to "photo".

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.51. The view buttons: two (list, camera). Cmd-1 list, Cmd-2 Contact Sheet.
[ ] 2  View menu: "as List", "as Contact Sheet"; no thumbnails view. Settings: a "Contact Sheet" tab.
[ ] 3  Contact Sheet bar: "Make PDF" makes the PDF as before. File > Make Contact Sheet PDF too.
[ ] 4  Search the menus and Settings for "Photography": none left.

## 1.0.0-alpha.50 — Turnover QC: Prepare for Archive

- When every problem of a job is resolved, Prepare for Archive (bottom right, or in the summary)
  does what the Turnover QC app does: each raw's XMP sidecar is embedded into the raw, and the raw is
  read back to check that every value of the sidecar is in it. Only after a raw passes are its
  sidecar and camera JPG moved to the Trash; unmatched JPGs only if you chose "delete during archive
  prep". A raw that fails keeps its sidecar and JPG, and is listed with the reason.
- Done the PhotoLab way (safer than the app's in-place write): the raw with the embedded metadata is
  written as a new file beside it, checked (metadata, and the picture data unchanged where ExifTool
  can fingerprint it), and only then takes the raw's place; an interrupted run is put right at the
  next start. Sidecars are only read.
- Stop works between raws; nothing is removed after a stop, and running it again is safe.
- On a volume without a Trash (some shares) PhotoLab asks before deleting permanently; "keep" leaves
  them where they are.
- The result shows as "Ready for Archive" (or what didn't pass) in the window.

Test checklist (5 minutes; a COPY of a small job, all problems resolved):
[ ] 1  About says 1.0.0-alpha.50. Resolve or confirm everything: Prepare for Archive is enabled.
[ ] 2  Prepare for Archive: the question lists the raws, sidecars and camera JPGs; go ahead.
[ ] 3  "Ready for Archive": the sidecars and camera JPGs are in the Trash; the raws are still there.
[ ] 4  Photo Mechanic (or PhotoLab's Info) on a raw: the caption, keywords, Supp Cats are inside the raw.
[ ] 5  On a share without a Trash: the permanent-delete question; "Keep" leaves the files.

## 1.0.0-alpha.49 — Turnover QC fixes problems in the files

- Double-clicking a file in a Turnover QC list now opens its folder WITH that file selected (also
  Show in Enclosing Folder).
- Illegal names: "Rename all N with suggested names" (asks first, shows the list), or pick one in the
  list (click) and give it your own name: Rename selected.
- Paths too long: rename the job folder (its new longest path is shown as you type, red while still
  over 230), or pick one path and shorten that item.
- Supp Cat problems: pick or type the right category (the app's suggestions are in the list), then
  Replace / Set Supp Cat N in files, or Insert as Supp Cat N (the others move down). A value that
  is not an accepted category is refused (add new ones in the Turnover QC app's Settings).
- Spelling: Replace in files (pick a suggestion or type), Spelled correctly (this job), Add to
  dictionary (kept for future jobs, in the Turnover QC app's dictionary too).
- Unmatched JPGs: Keep all / Delete all during archive prep; raws without a sidecar: Confirm.
- The fixes are written by PhotoLab's checked metadata writer, where PhotoLab writes metadata
  (Settings > Photography: the sidecar and/or inside the raw; DNGs inside only), in the background;
  then the job is scanned again. A list value with a comma or semicolon in it (e.g. a keyword
  "Springfield, IL") is left alone and named in the report, as PhotoLab would split it in two.
- Prepare for Archive comes next.

Test checklist (5 minutes; a COPY of a job folder, on the iMac with the Turnover QC app):
[ ] 1  About says 1.0.0-alpha.49. Double-click a file in a list: its folder opens with it selected.
[ ] 2  A job with a name containing "!" or "&": Rename all: the names change, the problem goes away.
[ ] 3  A Supp Cat 1 "event": Replace with "Event": Rescan shows it fixed; Photo Mechanic shows "Event".
[ ] 4  A misspelled word: Replace in files with the suggestion: gone; Photo Mechanic shows the new word.
[ ] 5  Add to dictionary on another word; open the job in the Turnover QC app: that word isn't flagged.
[ ] 6  Long path: type a shorter job name, the length turns green; Rename job folder: the window follows.

## 1.0.0-alpha.48 — Turnover QC lists the affected files

- The file list under "AFFECTED FILES" (and the rename and long-path lists) stayed empty in alpha.47
  though the count was right: the list asked for its rows before it knew which job's files to show.
  It now shows every file; double-click one to see it in PhotoLab.

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.48. Turnover QC on the sample job: a problem with 49 files lists all 49.
[ ] 2  Double-click a file: PhotoLab opens its folder with the file selected.
[ ] 3  Right-click a picture inside "01 Raws" > Turnover QC: the same job's window comes forward.

## 1.0.0-alpha.47 — Turnover QC in PhotoLab (the check)

- Right-click a job folder (or pictures in one, or the empty part of a job folder, or a folder in the
  path bar) > Turnover QC; also File > Turnover QC. The job folder is the one with "01 Raws" and
  "02 Selects"; picking a picture or "01 Raws" opens the job it is in.
- The same check as the Turnover QC and Archive Prep app (2.2.3, its own code ported): every metadata
  field of the Photo Mechanic template (raws through their sidecars, selects through their own
  metadata), #####FILL##### placeholders, illegal characters in names, paths over 230 characters, Supp
  Cat 1 against the accepted categories (with the app's suggestions), Supp Cat gaps, raws without a
  sidecar, camera JPGs without a raw, unreadable files, spelling (the app's word list, its custom
  dictionary and the Mac's spell checker).
- The categories come from the Turnover QC app's own settings file on this Mac (shared: nothing to
  move or copy). Without the app's settings, example categories are used and the window says so.
- The window lists the problems by kind, as the app does; a problem shows its files (double-click: shown
  in PhotoLab). Confirm empty fields (one or all), missing sidecars, folder structure, unreadable files,
  spelled correctly (one or all), keep / delete-at-archive for unmatched JPGs, Undo; kept across Rescan.
- Nothing in the job is changed. Next: fixing names, Supp Cats and spelling in the files, Prepare for
  Archive, Paperwork and Add to Dashboard, then File Router and BinderDrop.

Test checklist (5 minutes; a real job folder, the office iMac with the Turnover QC app's settings):
[ ] 1  About says 1.0.0-alpha.47. Right-click a job folder > Turnover QC: the window opens and scans.
[ ] 2  The same problems as the Turnover QC app shows for that job (open it there too to compare).
[ ] 3  The counts line names your raws, sidecars, camera JPGs and selects; no "example categories" note.
[ ] 4  Confirm an empty field, Rescan: it stays confirmed. Undo works.
[ ] 5  Double-click a file in a problem: PhotoLab shows it in its folder.
[ ] 6  Right-click a picture inside "01 Raws" > Turnover QC: the same job opens.

## 1.0.0-alpha.46 — the path bar starts at the left again

- alpha.38's path bar left a gap after the first folder in a wide pane (the first folder at the left,
  the rest pushed to the right). The path now starts at the left, all together; only when it is wider
  than the bar does it show its end (the folder you are in), with the top folders off the left.

Test checklist (1 minute):
[ ] 1  About says 1.0.0-alpha.46. A wide window: the whole path at the left, no gap.
[ ] 2  Make the pane narrow: the folder you are in stays at the right end; swipe sideways for the
       rest; widen it again: the path is back at the left, whole.

## 1.0.0-alpha.45 — Goodbye Drill learns; Export / Import PhotoLab Data; CLIP

- Goodbye Drill (it only takes out the obviously bad shots; the selects stay the stills director's):
  - Untrained, new rule "Unusual for that person" (on by default): each person in the job - a named
    one, or the same face found again - is compared with their own other frames (8 or more): a mouth
    open mid-word, lopsided or stretched, corners pulled down, and, with the CLIP model, a face that
    looks unlike their usual (tongue out, grimace). Loose / Normal / Strict.
  - Trainings: Faces > Goodbye Drill Trainings. New, name it ("Bob"), "Only for" a person (or
    everyone), strictness; drop a few bad shots on it, or right-click pictures > Teach Goodbye Drill
    (Bad Shots). It takes that person's face from each (or the biggest face); Delete takes a wrong one
    off. Trainings are kept and chosen in the Goodbye Drill ("Training:"), also with Keep watching
    (a folder tree, sub-folders included - e.g. the ingest destination on the road).
  - The judgement looks at the whole job and is made again as pictures come in (every 25, at the end,
    every watching round); a picture once marked stays marked.
- CLIP (OpenAI's ViT-B/32 image encoder) runs in PhotoLab on both runtimes (10.13 Intel 1.8.1,
  Apple Silicon 1.16.3): CI compares it with Hugging Face's own - 0.9965 alike. The model file
  clip-vit-b32-visual.onnx (352 MB) goes next to the buffalo_l folder; without it the drill uses the
  face's shape only. Semantic search (P25) will use the same file.
- File > Export PhotoLab Data: one .photolabdata file with settings and presets, workspaces, face
  databases, Goodbye Drill trainings and (ticked) the AI models. This Mac's own things stay (window
  places, its face-database identity, counters, recents; passwords in the Keychain).
- File > Import PhotoLab Data: shows what would change. New things come in; for what differs: Keep
  mine / Take imported / Keep both (trainings), row by row or all at once. Face databases are merged
  (nothing lost on either side). What an import replaces is kept first in PhotoLab's Backups folder.
- Face Self-Test T-FACE-24 (drill over a job, trainings), T-FACE-25 (data import).

Test checklist (5 minutes):
[ ] 1  Goodbye Drill, untrained, "Only list them", on a job with a speaking presenter: frames with an
       odd mouth are listed "unusual for <name>".
[ ] 2  Goodbye Drill Trainings: New, name "Test", drop 3 bad shots of one person: 3 faces listed. Run
       the drill with Training: Test - shots like them are listed "like Test's bad shots".
[ ] 3  File > Export PhotoLab Data (models unticked) to the Desktop; File > Import PhotoLab Data of the
       same file: "Nothing to import" (all the same). Change a setting, import again: it is listed as
       different; Keep mine.
[ ] 4  On a second Mac: import it; the trainings, face database and presets are there.

## 1.0.0-alpha.44 — dialogs show their whole message

- A dialog's message could be cut off at the bottom (seen in the report after dropping files into a
  locked folder): the dialog took its height from a narrower guess of the text. The text is now
  measured at the width it is shown in. A message taller than about half the screen scrolls inside
  the dialog, so its buttons always stay on screen. (All PhotoLab dialogs.)

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.44.
[ ] 2  Drag 50+ files into a locked folder (Get Info > Locked): the report shows all its lines, the
       last one "The full list is in the log ...", and OK below it.
[ ] 3  Any other dialog (e.g. Move to Trash of a folder on a share): nothing cut off.

## 1.0.0-alpha.43 — drag items out of an open folder into its parent

- List view, as in Finder: on a folder's row only its icon and name take a drop into that folder.
  Dropping on the rest of the row (the blank part after the name, or another column) puts the items
  in the folder that row is in. So the contents of an open folder can be dragged out into its parent
  by dropping them next to the folder's name (before, that counted as the same folder: nothing).

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.43.
[ ] 2  Open a folder's triangle, drag two of its files onto the blank part of the folder's own row,
       right of its name: the whole list (or the parent row) lights up; drop: they move up one level.
[ ] 3  Drag a file onto another folder's name: it goes into that folder, as before.

## 1.0.0-alpha.42 — Faces window columns all showing; name suggestions

- Faces window: the three columns now open as equal thirds, all showing (alpha.37 could open with
  only the middle one). PhotoLab keeps the columns' shares itself; dragging a divider keeps yours.
- Typing a person's name (Faces window, Database Manager's name field, Find a Person, Goodbye Drill's
  "Only these people") shows the people whose name fits: "bill" finds "Bob Bill Smith" among the other
  Bills. Up / Down to choose, Return or Tab (or a click) to take one, Esc to close the list. In the
  Goodbye Drill's list of names, each name is completed after its comma. Face Self-Test T-FACE-23.

Test checklist (2 minutes):
[ ] 1  Faces > Show Faces Window: three equal columns. Drag a divider, close, reopen: as you left it.
[ ] 2  Faces window, select a face, type part of a middle name in the name field: the list shows the
       matching people; Down, Return takes one; Return again stores the face.
[ ] 3  Goodbye Drill: Only these people, type "an", take one, type "bo": the second name is added.

## 1.0.0-alpha.41 — Subfolders view follows moves and Cmd-R; a "no colour" filter dot

- Photography mode with Subfolders on: pictures moved to another pane or window now leave the view
  at once; pictures moved into its folders show up (the tree is read again); Cmd-R reads the whole
  tree again (it did nothing before).
- Photography bar: a ninth colour dot, crossed out, after the eight colour classes: "no colour"
  shows the pictures without a colour class. It combines with the others (e.g. no colour + Red).

Test checklist (3 minutes):
[ ] 1  About says 1.0.0-alpha.41.
[ ] 2  Photography mode, Subfolders on. Drag 5 pictures to a folder in another pane: they leave at
       once. Cmd-R: the view is read again and matches the folders.
[ ] 3  Click the crossed dot: only pictures without a colour class. Add the Red dot: those and the
       red ones. Click both again: everything.

## 1.0.0-alpha.40 — move and copy reports are a summary

- The dialog after a move or copy with problems listed every item, and with hundreds of failures it
  grew past the screen with its OK button out of reach. It now shows a summary: how many were done,
  failed and skipped; each kind of failure once (how many, one example); a few skipped names; the
  first notes. The full list is in the log (Help > Show Logs Folder). Any message dialog is cut at
  about 20 lines.

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.40.
[ ] 2  Copy 50+ files into a folder you can't write to (a read-only share folder, or a locked
       folder: Get Info > Locked): a short report ("0 done, 50 failed", one line on why), OK on screen.

## 1.0.0-alpha.39 — a renamed folder stays open

- Renaming an open (expanded) folder in list view closed it when you pressed Return; it now stays as
  it was, open or closed, and so do the open folders inside it.

Test checklist (1 minute):
[ ] 1  About says 1.0.0-alpha.39. Open a folder's triangle, rename the folder (Return): it stays open.
[ ] 2  Rename a closed folder: it stays closed.

## 1.0.0-alpha.38 — the path bar keeps the folder you are in in view, and scrolls sideways

- When a pane is too narrow for the whole path, the path bar now hides the top folders off its left
  side instead of cutting off the folder you are in; folder names are no longer shortened and long
  paths no longer get a "..." in the middle.
- Scroll sideways over the path bar (trackpad, Shift + wheel, or the plain wheel) to see the top
  folders; when the pointer leaves the bar it slides back to the folder you are in.

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.38. Open a deep folder, make the pane narrow: the folder you are in
       (bold) stays at the right end, the top folders go off the left.
[ ] 2  Two-finger swipe sideways (or the wheel) over the path bar: the top folders come into view;
       click one: it opens. Move the pointer away: the bar slides back to the end.
[ ] 3  Click the empty part of the bar: typing a path still works. Right-click and drops on crumbs too.

## 1.0.0-alpha.37 — the face tool's other tools, and the Goodbye Drill

- Faces window: the three columns start as equal thirds and keep their share when the window is
  resized; the dividers move them (each at least 140 wide).
- The face engine also runs buffalo_l's 1k3d68 (68 3D landmarks) and genderage, with the face
  tool's steps. CI checks the values against the face tool's own code: eyes within 0.002, head pose
  within 0.3 degrees, the same gender, age within a year, on all 6 faces of InsightFace's test picture.
- Names now follow all of the face tool's rules, not only the distance: weak detections are not named
  (score under 0.54, or under 0.67 with a distance over 0.4), nor faces whose eyes do not fit the
  landmarks (unless the detection is over 0.8). A face's tooltip shows gender, age, head pose, eyes.
- Faces menu, each tool in its own window:
  - Database Manager: the face tool's, as it was (search with commas, Delete / Rename / Merge with the
    3-2-1 countdown, "Is this a mistake?" over 3, Create a backup, "<- Switch to this DB": a named
    database in PhotoLab's Faces folder, e.g. "road").
  - Auto Tag: names found go into Persons Shown (added; nothing removed), RAW and JPEG; the face
    database or a Persons Shown folder of named faces as the reference.
  - Sort by Person (FTP Sorter): copies into <folder>_presorted/<Name>/ (NNKs), with RAW/JPEG/sidecar.
  - FaceGrabber: full-size head-and-shoulders crops into <folder>_faces/<Name>/ (z_NNK).
  - Find a Person: the pictures someone is in; double-click shows one in PhotoLab.
  - Identify from Camera: one picture from the camera, named in the Faces window.
  - Goodbye Drill (also right-click on pictures): marks the shots to say goodbye to - closed eyes
    (the face tool's Tag on Ingest: 0.25 and under), for everyone or only the people named; looking
    away, no sharp face, too dark / too bright when ticked (their values are shown in the list's
    tooltips to tune them). Marks with a colour class (Gray by default, as the face tool's grey
    "Trash" label) or only lists. Keep watching: new pictures in the folder are picked up as they
    arrive (every 5 s). Unmark Selected takes the colour class off false alarms.
- The tools start with the front pane's folder; a folder can be dropped on the field. RAW+JPEG pairs
  are read once. Nothing is replaced or deleted. Face Self-Test T-FACE-17..22.

Test checklist (5 minutes):
[ ] 1  Faces window: the columns are thirds; drag a divider; resize the window - they keep their share.
       Hover a face: gender, age, head pose, eyes.
[ ] 2  Database Manager: search "a, b"; Rename (click, then click again during 3-2-1); let one count
       down to CANCELLED; Merge two into a new name.
[ ] 3  Goodbye Drill on a folder with a few closed-eye shots (Only list them first): they are listed
       with the eye values; then with Gray, and Unmark one.
[ ] 4  Auto Tag a copied test folder: Persons Shown gets the names (Edit Metadata shows them).
[ ] 5  Sort by Person and FaceGrabber on a test folder: the _presorted / _faces folders next to it.

## 1.0.0-alpha.36 — right-click a folder in the path bar

- Right-click (or Control-click) a folder in the path bar at the top of a pane: Open, Open in New
  Tab / Pane / Window, Open in Contact Sheet, New Folder Here, Paste Items Here (Copy), Move Items
  Here, Get Info, Copy Path, Show in Finder, Open in Terminal, Add to Sidebar. In Archives: the
  Open items only.

Test checklist (2 minutes):
[ ] 1  About says 1.0.0-alpha.36. Right-click a folder two levels up in the path bar: the menu shows.
[ ] 2  Open in New Pane: that folder opens beside. Copy Path, then paste in a text field: its path.
[ ] 3  Copy two files (Cmd-C), right-click a folder in the path bar, Move Items Here: they move there.
[ ] 4  New Folder Here on the folder you are in: a new folder, its name ready to type.

## 1.0.0-alpha.35 — Photography mode sorts on its own; big share moves without the slowdown

- Photography mode has its own Sort pull-down on its bar (as in Photo Mechanic): Filename, Capture
  Time, File Date, Rating, Color Class, File Type, File Size; Ascending or Descending. Default:
  Filename A-Z in natural order (DSC_2 before DSC_10), whatever the list view is sorted by. Folders
  stay first. Pictures whose detail is not read yet go last and take their place as it comes in.
  One setting for every Photography pane; kept between launches.
- From alpha.32 (not delivered before): moves and copies on a share no longer slow down while the
  panes read the folders again and again (they wait and read once at the end); moved pictures keep
  the details already read; DROP-T progress lines every 10 s; menus without "...".

Test checklist (5 minutes):
[ ] 1  About says 1.0.0-alpha.35. Menus (File, Go, Window, Help, Faces, right-click): no "...".
[ ] 2  Sort the list view by Date Modified, switch to Photography mode: the pictures are by filename,
       DSC_2 before DSC_10. "Sort: Filename" with an up arrow on the bar.
[ ] 3  Sort: Capture Time, then Rating + Descending: 5 stars first. A second Photography pane follows.
[ ] 4  600 files (NEF+JPG+XMP) Photography pane -> list view pane on the share, then back: each about
       the same time, the files keep the same pace to the end. If slow: the DROP-T lines.

## 1.0.0-alpha.34 — the Faces window is the face tool's window

- The Faces window is laid out as the face tool's (the office's choice): Select Area, Fullscreen, the
  picture with the faces marked and Clear on the left; the faces found in the middle; the name, +,
  the distance bar, the closest people and Save Grabs on the right. A click on a closest person puts
  the name in the field; Return or + stores the face. A click on the picture shows it large.
  Delete takes a face off the list, Cmd-C copies the selected names, Cmd-S saves grabs, Esc closes.
- Identify Faces in Selected Pictures (Faces menu, and right-click on pictures: "Identify Faces")
  replaces "Identify Faces in Picture". One picture per RAW+JPEG pair (the JPEG). Pictures can also
  be dropped on the window.
- Several pictures: a filmstrip under the three columns. Spinners on the pictures still waiting;
  a click shows a picture's analysis (a waiting one is analysed next). Stop takes everything still
  waiting off the queue; closing the window stops it too. Under the strip: how many are done.
- Save Grabs: head-and-shoulders crops (the face tool's) from the full-size picture, "Name.png" or
  "NNK.png", in a folder you choose; an existing file is never replaced ("Name 2.png").
- Identify Full Screen (Faces menu, and the window's Fullscreen button).
- Face Self-Test T-FACE-14..16 (queue, grab crop, RAW+JPEG choice).

Test checklist (5 minutes):
[ ] 1  Faces > Show Faces Window: three columns as the face tool. Select Area: drag over faces on the
       screen; they are listed, the first selected, its name and closest people on the right.
[ ] 2  Click a closest person: the name goes into the field. Type a name for an unknown face, Return:
       "Added"; the list and the picture show the name.
[ ] 3  In a folder, select one picture, right-click > Identify Faces: no filmstrip. Select 20 pictures
       (a RAW+JPEG pair among them): Identify Faces in N Pictures - a filmstrip, spinners, filling in
       one by one; the pair counts once. Click a picture still waiting: it is done next.
[ ] 4  Select a few hundred, start, press Stop: the rest say "stopped", the Mac goes quiet. Again,
       then close the window: it stops too.
[ ] 5  Select two faces, Save Grabs, choose a folder: two PNGs; again: "... 2.png" next to them.

## 1.0.0-alpha.33 — list view sets back to Find's default

- alpha.32's change of the list-view sets default is undone (the user found the setting): it is on
  by default again, as in Find. Settings > "List view: a RAW, its JPEG and its .xmp sidecar are one
  row" turns it off.

Test checklist (1 minute):
[ ] 1  About says 1.0.0-alpha.33. Settings: untick "List view: a RAW, its JPEG and its .xmp sidecar
       are one row": list view shows NEF, JPG and XMP as separate rows.

## 1.0.0-alpha.32 — big moves on a share without the slowdown; list view rows apart; menus without "..."

- Moving several hundred files on a share took from 30 s to 4 minutes for the same files (user log):
  while files landed, the folder watchers fired again and again, the panes read the whole folder from
  the share each time, and Photography mode read every picture's details again - all over the same
  connection as the move. Now the panes leave the folders a move or copy works in alone, and read
  them once when it is done. Moved pictures keep the details already read (no reading them again in
  the new folder). The log has DROP-T progress lines every 10 s.
- (List-view sets default: changed here, undone in alpha.33.)
- Menus: no "..." after the names (menu bar and right-click menus).

Test checklist (5 minutes; the share):
[ ] 1  About says 1.0.0-alpha.32. List view shows NEF, JPG and XMP as separate rows.
[ ] 2  The menus (File, Go, Window, Help, Faces, right-click) have no "..." after the names.
[ ] 3  600 files (NEF+JPG+XMP), Photography pane -> list view pane on the share: note the time.
[ ] 4  The same files back, list view -> Photography pane; then list view -> list view. Each about the
       same time as 3, and the files keep going at the same pace to the end.
[ ] 5  The DROP-T lines of the slowest one, if one is still slow.

## 1.0.0-alpha.31 — moved pictures leave Photography mode at once

- Moving pictures out of a Photography-mode pane still took seconds (user, alpha.28): after the move
  the pane read its whole folder from the share again, and the moved pictures stayed until that was
  done; then the stars and labels of every picture were read again. Now the moved items leave the
  pane (and any other pane showing them) as soon as the move is done; the folder is still read again
  in the background, and the stars and labels already read are kept.
- Thumbnails and Photography mode: with several pictures selected, Up / Down scroll the view a row
  and keep the selection (Shift-Up / Shift-Down still change it; one picture selected: as before).

Test checklist (5 minutes; the share):
[ ] 1  About PhotoLab says 1.0.0-alpha.31.
[ ] 2  Pane A Photography mode on a big folder on the share, pane B list view. Drag 4 pictures onto a
       closed folder in B: they leave A at once, the stars on the rest stay, the folder in B stays closed.
[ ] 3  The same with 30, and with RAW+JPEG pairs / XMP sidecars: all of them go, at once.
[ ] 4  Select 10 thumbnails, press Down and Up a few times: the view moves a row, the 10 stay selected.
       Shift-Down adds a row to the selection.
[ ] 5  If a move is still slow: the log lines starting DROP-T (no file names in them).

## 1.0.0-alpha.30 — About shows the right version; drop timings in the log

- About PhotoLab (and the logs) said alpha.27 in alpha.28: the version shown is written in the code
  and was not raised. The build now stops (E-BUILD-14) if it differs from VERSION.
- A drop logs how long each step takes (DROP-T lines: twins, sidecars, name check, trash check,
  done), and when a folder opened by a drag is closed again - so a slow move shows where the time goes.
- Includes alpha.28 (Photography-mode moves, folders stay closed) and alpha.29 (face database).

Test checklist (5 minutes; the share):
[ ] 1  Quit PhotoLab, drag the new app into Applications (Replace), open it: About says 1.0.0-alpha.30.
[ ] 2  Photography mode in pane A, list view in pane B: drag 4 pictures onto a closed folder in B. They
       move at once; the folder stays closed.
[ ] 3  If it is still slow: Help > the log, the lines starting DROP-T and the "finished in" line after.

## 1.0.0-alpha.29 — the face database in SQLite

- The face database is now a SQLite database of PhotoLab's own (Application Support/PhotoLab/Faces/
  faces.sqlite): quick to open however big it gets. Nothing changes in use. alpha.27's file is taken
  over by itself the first time.
- .plfaces files (Export / Import Face Database, the migration tool's output) are unchanged.
- The SQLite rule agreed with Justin: the Archives' databases stay read-only; PhotoLab's own may be
  written, only through one checked function (the build guard checks both).
- Face Self-Test T-FACE-8, T-FACE-9.

Test checklist (2 minutes): as alpha.27's (steps 1-5), then quit and reopen PhotoLab: Face Database
Info shows the same people and faces.

## 1.0.0-alpha.28 — Photography-mode moves without the wait; folders stay closed after a drop

- Dragging pictures from Photography mode into a folder took several seconds (the same for 4 files
  or 30): PhotoLab read the whole source folder twice to find the JPEG twins and XMP sidecars that
  go along - slow on a share, and on the main thread. It now uses the folder listing the pane already
  has; the move starts at once, as in list view. (A folder the pane does not show is still read.)
- Dropping into a folder in list view no longer opens that folder: the moved items are selected only
  where they show already, and a folder that opened by itself while you held the drag over it closes
  again afterwards. A folder that was open stays open.
- Includes alpha.27 (Faces 1, your coworker's face engine).

Test checklist (5 minutes; the share):
[ ] 1  Pane A: Photography mode on a big folder on the share. Pane B: list view. Drag 4 pictures onto a
       closed folder in B: they move at once; their XMP / JPEG twins go along; the folder stays closed.
[ ] 2  Same with 30 pictures: also at once.
[ ] 3  Drag a file over a closed folder in list view and hold until it opens, drop on it: the folder
       closes again. Drop into a folder that was open: it stays open, the file selected in it.
[ ] 4  Faces (alpha.27): Faces > Face Models Folder..., then Ctrl-Option-Cmd-F over known faces.

## 1.0.0-alpha.27 — Faces 1: the face engine, Identify from Screen, the face database

- PhotoLab finds and recognises faces itself (no Python): InsightFace buffalo_l, the same models and
  steps as the face tool, through onnxruntime (bundled; 1.8.1 on Intel incl. 10.13, 1.16.3 on Apple
  Silicon). The models are not bundled: Faces > Face Models Folder... (the face tool's buffalo_l
  folder; it needs det_10g.onnx and w600k_r50.onnx).
- Faces > Identify from Screen (Ctrl-Option-Cmd-F, also when PhotoLab is in the background): drag over
  any part of the screen; a floating panel shows each face with its name (or Unknown), how close it
  is, and the next closest person. Copy Names copies the names, left to right. On 10.15+ macOS asks
  once to allow Screen Recording for PhotoLab.
- Name... on a face stores it for that person, so they are known from then on (a new person if the
  name is new). Every stored face keeps where it came from, who added it and when.
- Faces > Identify Faces in Picture... does the same with a picture file.
- The face database is PhotoLab's own (Application Support/PhotoLab/Faces). Import Face Database...
  takes a road database or the migration tool's file (changes already here are left out); Export
  Face Database... writes one for the road or to merge back home.
- tools/facedb_migrate/migrate.py: the one-time migration of the face tool's database (its road
  SQLite file or the home SQL server) to a .plfaces file to import, plus a SQL file for the home
  server. It only reads the face tool's data; running it again gives the same ids.
- Matching uses the face tool's tuned distance (0.64).
- Face Self-Test (--facetest) in CI: the database always; the engine on InsightFace's test picture.

Test checklist (5 minutes; 10.13 Intel and an Apple Silicon Mac):
[ ] 1  Faces > Face Models Folder...: choose the face tool's buffalo_l folder. Face Database Info
       says the engine's version and that the models are there.
[ ] 2  Run the migration tool on a copy of the road database (in the face tool's Python):
       python3 migrate.py --sqlite /path/to/fdb.sqlite --out Faces.plfaces
       Faces > Import Face Database...: the people and faces counts match the face tool's.
[ ] 3  Ctrl-Option-Cmd-F over a picture of known people (any app): their names, left to right.
[ ] 4  Name... an unknown face; Identify again: the name is there.
[ ] 5  Apple Silicon: the same faces and names as on the Intel Mac (the face tool's trouble there).

## 1.0.0-alpha.26 — Archives status in the sidebar, folders open in place, view keys, Up stops at Archives

- Sidebar: "Archives (Hosted)" in light grey with a green dot while this Mac shares its Archives;
  the dot fades in and out while other Macs are browsing or searching them. "Archives (Client)" with
  a green dot on a Mac that is connected to another Mac's shared Archives (checked every 20 seconds
  with a light "are you there" that does not count as browsing). Both: "(Hosted, Client)".
- List view in Archives: the little arrows open folders in place (contents from the index, or from
  the Mac sharing it); they stay open after Refresh. Option-click opens the subfolders too.
- Photography mode: with nothing selected, Cmd-1 / Cmd-2 / Cmd-3 switch views again (list,
  thumbnails, photography). With pictures selected the number keys set colour classes / stars as
  before.
- Cmd-Up (and the Up button) stops at the top of Archives (all the indexes) instead of leaving
  Archives for the disk.
- Self-test T-ARCH-20.

Test checklist (5 minutes; your iMac sharing + one other Mac):
[ ] 1  Your iMac: tick the box - "Archives (Hosted)" with a green dot. Untick: back to "Archives".
[ ] 2  Other Mac: within ~20 s "Archives (Client)" with a green dot. While it browses / searches,
       the dot on your iMac fades in and out; a few seconds after it stops, it stays on.
[ ] 3  Archives, list view: click the arrow of a folder - its contents appear below it; F5: still open.
[ ] 4  Photography mode, click an empty spot (nothing selected), Cmd-1: list view; Cmd-2: thumbnails.
       Select a picture, Cmd-2: the colour class / stars change as before (no view change).
[ ] 5  Deep inside an index, Cmd-Up repeatedly: ends at Archives (all indexes); once more: a beep.

## 1.0.0-alpha.25 — Archives server mode: share your indexes with the office

- A small tick box on the Archives row of the sidebar shares this Mac's Archives with the other
  PhotoLabs on the office network. Their Archives then show a group "On <your Mac>" with your
  indexes inside: they browse, search (Find Anything's words too) and see the saved thumbnails as
  if the indexes were theirs - but the searching and browsing happen on your Mac and only the result
  lists (and the thumbnails of the pictures on their screen, a few KB each) cross the network. One
  index per drive for everyone, nothing copied, nothing to keep in sync. Read-only, as always.
- Other Macs sharing are found by themselves on the same part of the network (Bonjour). One on
  another subnet: Manage Indexes > Shared Macs... and type its name (e.g. office-imac.local).
- Only the indexes your Mac shows are shared (an index unticked in Manage Indexes is not), and only
  your own (not the ones you see from other Macs). Your Mac must be awake with PhotoLab open.
- Double-clicking a file in another Mac's index opens it here when the same share/drive is connected
  on this Mac; otherwise PhotoLab says which one to connect.
- macOS may ask once whether PhotoLab may accept incoming network connections (and, on newer macOS,
  find devices on the local network): allow both. Unsigned builds may ask again after an update.
- Network port 51843 (another free one if it is taken). Logs say how many requests, never names.
- Self-test T-ARCH-16..19: a share read back over the network matches the indexes exactly.

Test checklist (5 minutes; your iMac sharing + one other Mac with PhotoLab):
[ ] 1  Your iMac: tick the box next to Archives (allow the network question if asked).
[ ] 2  The other Mac: Archives shows "On <your iMac>" (within a few seconds; click Refresh if not).
[ ] 3  Open it: your indexes; open a drive and a few folders, Cmd-2: thumbnails appear.
[ ] 4  Search at the top of Archives on the other Mac: results from your indexes (and its own, if any).
[ ] 5  Untick the box on your iMac, Refresh on the other Mac: the group is gone; tick again: back.
[ ] 6  If the other Mac is on another subnet: Manage Indexes > Shared Macs..., type your iMac's
       .local name, Save: the group appears.

## 1.0.0-alpha.24 — Manage Indexes without the wait; docking windows; Show in Enclosing Folder

- Manage Indexes: adding or removing an index no longer reopens all of them (indexes still listed keep
  their open connection), and the item counts are worked out on their own low-priority queue - so
  Archives itself never waits for them (that was the long pause after Done). The counts are made
  quietly about 20 seconds after PhotoLab starts and kept until an index changes, so the window
  shows them at once. Thumbnails column: "yes" / "none" (no longer counts every saved picture).
- The button is now "Manage Indexes" (no dots).
- Show in Enclosing Folder (right-click) opens the folder in a new window, with the item selected;
  the pane you were in (e.g. search results) stays as it was.
- Docking windows: drag a PhotoLab window by its title bar and hold the pointer over another
  PhotoLab window's top bar - after a moment the bar lights up ("Let go to add as a pane"); let go
  and the window's panes, with their tabs and view mode, become panes of that window (up to 6).
  Moving windows past each other quickly does nothing. FTP panes and contact sheets are not docked.

Test checklist (5 minutes; 10.13 iMac and the MacBook Pro):
[ ] 1  Wait half a minute after starting, then Manage Indexes: counts are there at once.
[ ] 2  Untick one index, Done: Archives shows the change right away (no long pause).
[ ] 3  Add Index File / Remove: the window and Archives stay responsive.
[ ] 4  Right-click a search result > Show in Enclosing Folder: a new window, the item selected; the
       search results are still in the first window.
[ ] 5  Two windows. Drag window B by its title bar onto window A's top bar and hold: the bar lights
       up; let go: B's folder (and its tabs) is now a pane in A, B is closed.
[ ] 6  Drag a window quickly across another one's top bar without stopping: nothing is docked.

## 1.0.0-alpha.23 — Ingest: several cards, presets, auto-ingest, status panel, erase

- Ingest (Cmd-G) lists every card (and added folders) with a tick: tick several and each is ingested at
  the same time, as in Photo Mechanic. Cards ingested together share the folder number ({seqn} in the
  folder name, so they land in the same folder) and one shot counter (no number used twice).
- Ingest presets: Save Preset... / choose one / Delete Preset (the {seqn} numbers are not part of a
  preset: they go on from ingest to ingest).
- Auto-ingest: starts by itself when a card is inserted, with these settings or a chosen preset.
- Ingest Status (Window > Ingest Status, Cmd-Option-G; opens by itself): a floating panel with each
  running ingest (progress bar, the file, Stop) and the finished ones (shots copied, every problem,
  whether the card was erased or ejected, Open the Folder). Kept between launches; Clear Finished.
- Erase the card when everything was copied and checked (off; turning it on asks you first). Only when
  every file went to every place and was checked, every metadata write worked, nothing was stopped and
  the card is still there; each file only if it is unchanged and its copies exist. Any problem: nothing
  is erased and Ingest Status says why. Shots ingested before stay on the card.
- Caption: Return makes a new line (Edit Metadata and the Template). Keywords and Persons Shown are
  taller and wrap.
- {featuredorg} (also {featuredorgname}) in the variables and the Variables menu.
- Photo Self-Test T-PHOTO-58 (erase; safety).

Test checklist (5 minutes):
[ ] 1  Two cards in: Cmd-G lists both, ticked; Ingest: Ingest Status shows two progress bars; both
       land in the same folder, numbered without doubles.
[ ] 2  Stop one: it stops, the panel says how many were copied; the card was not erased.
[ ] 3  Save Preset "Test"; tick Auto-ingest with "preset Test"; insert a card: it starts by itself.
[ ] 4  Tick Erase (confirm); ingest a card: the panel says the card was erased; the copies are there.
[ ] 5  Clear Finished empties the list. Edit Metadata: Return in Caption gives a new line.

## 1.0.0-alpha.22 — Archives: Find Anything's indexes in the sidebar (read-only)

- **Archives** (new row at the top of the sidebar): every drive and folder indexed by Find Anything,
  browsable and searchable even when the drive is not connected. It uses PhotoLab's own browsing:
  list and thumbnail views, tabs, Back / Forward / Up, the path bar ("Archives > drive > folder"),
  sorting, Cmd-F filter, and Space shows the thumbnail Find Anything saved (RAW: its JPEG's).
- Your existing indexes are used as they are, where they are (~/Library/Application Support/Find
  Anything): no rescan, nothing copied or converted. Find Anything keeps scanning; Archives always
  shows its latest index. **Read-only**: PhotoLab never changes an index or a file there (its own
  SQLite opens them read-only; the build checks no other way exists; Self-Test T-ARCH-15).
- **Search** in Archives (the search field): Find Anything's search and words - type:nef  camera:z8
  lens:24-70  kw:wedding  rating:4  date:2026-09..2026-10 - also inside documents. At the top of
  Archives: all indexes; inside one: that index, below the folder shown.
- **Manage Indexes...** (top bar, only in Archives): which indexes are shown (Show), item counts,
  last scan, thumbnails; Add Find Anything Folder... (e.g. one copied from another Mac) and Add
  Index File... (.saindex exports - thumbnails included - or .sqlite3); Remove takes a source off
  PhotoLab's list only.
- Double-click a file: it opens from its drive when that drive is connected; otherwise PhotoLab says
  which drive to connect. Rename, Trash, copy, move, drag out and metadata edits are off in Archives.
- Thumbnails of the Archives are not copied into PhotoLab's thumbnail cache.
- New self-test --archivetest (in CI): a Find Anything 2.1 library and export in its exact format;
  browsing, search, thumbnails, hidden indexes, and that no file changes by a single byte.

Test checklist (5 minutes; the office iMac with Find Anything's indexes):
[ ] 1  Sidebar: "Archives" at the top. Click it: one folder per indexed drive, the status line says
       how many and how many are connected now. Top bar: "Manage Indexes..." button.
[ ] 2  Open a drive that is NOT connected, go a few folders deep: folders and files as indexed;
       the path bar says Archives > drive > folder; Back / Up work.
[ ] 3  Cmd-2 (thumbnails): the pictures Find Anything saved show; Space on a RAW shows its picture.
[ ] 4  Search "DSC_0" at the top of Archives: matches from all drives, Folder column readable.
       Then: type:nef rating:4   and   camera:z8   and a word from inside a document.
[ ] 5  Double-click a file on a connected drive: it opens in its app. On a disconnected drive:
       the message names the drive. Cmd-Delete / rename: nothing happens (beep or greyed out).
[ ] 6  Manage Indexes...: counts and last scans fill in; untick one, Done: it is gone from Archives;
       tick it again: back. (Optional) Add Index File... with a .saindex export.
[ ] 7  Help > Run Safety Self-Check still all passed; Find Anything still opens and searches as before.

## 1.0.0-alpha.21 — Ingest

- File > Ingest... (Cmd-G, as in Photo Mechanic): copies a memory card (found by its DCIM folder) or any
  folder into the lab.
  - "Copy to" a destination, and optionally "Also copy to" a backup place.
  - "Into a folder named": variables, e.g. {datesort}_{suppcat1}; "/" makes sub-folders. {seqn} there is
    this run's number (one per ingest; 001, then 002 next time).
  - "Rename the files": e.g. {datesort}_{seqn}; {seqn} is the shot number (RAW, JPEG and sidecar of one
    shot share it, and their names stay together). Empty or off: the names stay.
  - Metadata: none, the Metadata Template or a preset, written to the copies (with its variables and
    Replace / Prepend / Append). {suppcat1} etc. in the folder and file names use the template's values.
  - Skip shots ingested before (kept in PhotoLab's own folder - nothing is ever written to the card).
  - Pictures only; Eject the card when everything was copied.
  - An example of where the first shot goes, before you start. A log, a progress bar, Stop.
- Every copy is checked; a name already taken gets "_1" for the whole shot (nothing is overwritten);
  a shot not completely copied is not marked as ingested.
- Photo Self-Test T-PHOTO-57.

Test checklist (5 minutes):
[ ] 1  Insert a card, Cmd-G: the card is chosen, "N shots, X GB" shown.
[ ] 2  Folder "{datesort}_{seqn}" with 001, rename "{datesort}_{seqn}" with 0001: the example line
       shows the path; Ingest; Open the Folder: the shots are there, RAW + JPEG with the same names.
[ ] 3  Ingest again: "N shots ingested before", nothing copied twice.
[ ] 4  Choose the Metadata Template with a caption: the copies have it.
[ ] 5  Eject ticked: the card is ejected after a clean run.

## 1.0.0-alpha.20 — one picture in Edit Metadata, Photo Mechanic's variables everywhere

- Edit Metadata (I) works on one picture: opening it with several selected keeps only the first one
  selected; the fields show that picture's own metadata. Selecting several later: it shows the first
  (the title says so).
- Every text and list field has Replace / Prepend / Append (lists: Replace / Append), as in PhotoLab 1.
  The choice counts for values that come from elsewhere - carried, pasted, or from a template; what you
  type over the picture's own value is written as it stands. The choices are remembered.
- Apply Template (menu under the buttons): the Metadata Template (Cmd-I) or one of its presets, written
  to this picture with its Replace / Prepend / Append and variables; Edit > Undo takes it back.
- Synchronize location info (Edit Metadata and the Template): typing a sublocation, city, state,
  country or country code fills the same field in the other two location blocks.
- New fields: Location Shown (sublocation, city, state, country, ISO code) and the ISO country code of
  Location Created, as in Photo Mechanic.
- Variables, with Photo Mechanic's names and short forms, in Edit Metadata, the Template and Batch
  Rename ("Variables" mode): {filenamebase} {seqn} {datesort} {year4} {monthname} {make} {model}
  {lenstype} {iso} {serialnum} {byline} {city} {citytaken} {suppcat1}... and its changes
  {filenamebase:0,3} {filenamebase:-4} {city:0:UC} {caption:0:tr: /_}. A "Variables" button puts one
  where the cursor is. {seqn} takes its digits from the start number (001 = 3 digits). Field variables
  use the template's value first, else the file's.
- Photo Self-Test T-PHOTO-55, T-PHOTO-56.

Test checklist (5 minutes):
[ ] 1  Select 3 pictures, press I: only the first stays selected; its caption, keywords etc. are shown.
[ ] 2  Tick Synchronize location info, type a city in Location Created: the other two City fields fill.
[ ] 3  Cmd-I: Headline "{filenamebase} {monthname} {day0}", tick it; in Edit Metadata choose Apply
       Template > Metadata Template: the headline is the file's name and capture date.
[ ] 4  Keywords "extra" with Append in the Template; Apply Template in Edit Metadata: added, not replaced.
[ ] 5  Batch Rename > Variables: "{datesort}_{seqn}", start 001: the preview shows 20261126_001...
[ ] 6  Variables button: a variable goes in where the cursor is.

## 1.0.0-alpha.19 — Metadata Template like PhotoLab 1's stationery

- Metadata Template (Cmd-I): every field has "How": Replace (as before; empty = cleared), Prepend or
  Append (added before / after the picture's own text; empty = no change). List fields (Keywords,
  Creator, Persons Shown, Featured Org., Supplemental Categories): Replace or Append (only values not
  there yet). The old "add keywords" box is now Keywords > Append.
- Named presets: Save Preset..., choose one in the Preset menu to recall it, Delete Preset.
- Tokens in values, worked out for each picture (hover "Tokens" for the list): {filename},
  {filenamebase}, {folder}, {folder-1}, {date}, {datesort}, {time}, {seq} / {seq:4} (start number next
  to the presets), {=seq+100}, {pathto:Job}, {pathfrom:...}, {IPTC:City} or any tag, {filename[0:5]},
  and the fields: {persons}, {tags}, {city}, {suppcat1}, {caption}, {headline}... A field token uses
  what is typed in the template first, else the picture's own value. Fields that refer to each other in
  a loop are named in the status line; the picture's own value closes the loop.
- Edit Metadata (I): tokens work there too ({filename} in a carried caption gives each picture its own).
- Photo Self-Test T-PHOTO-52..54 (tokens, field references and loops, how values join).

Test checklist (4 minutes):
[ ] 1  Cmd-I: Caption "{persons} at {city}", Persons Shown "Ann", tick both; Apply to Selected on two
       pictures with different cities: each caption names its own city.
[ ] 2  Headline "{filenamebase}-{seq:3}", tick, start 5: the two get ...-005 and ...-006.
[ ] 3  Keywords "extra", Append: added to each picture's keywords, the old ones kept.
[ ] 4  Save Preset "Test", Clear Template, choose "Test" in the menu: everything is back.

## 1.0.0-alpha.18 — Edit Metadata like PhotoLab 1

- I (Edit Metadata) opens PhotoLab 1's editor: the fields on the left (Find's fields, in Photo
  Mechanic's order, Supplemental Categories as SuppCat 1 / 2 / 3), the picture on the right (wheel or
  pinch to zoom, drag to pan, double-click = fit / 100%), and the smart field at the bottom.
- The window follows the selection: click another picture behind it, or use Prev / Next (Page Up /
  Page Down), and it shows that picture's values. It stays open.
- Apply (Cmd-S) writes only the fields you changed, in the background (the ring on the thumbnail;
  Edit > Undo works). Apply ▶ (Cmd-Return) writes and goes to the next picture; ◀ Apply
  (Cmd-Shift-Return) to the previous one. "Saved ✓" when the write is done.
- Carry ticks (left of each field): a ticked field keeps its value when you move on and is written to
  every picture that doesn't have it yet. The ticks are kept between sessions.
- Copy / Paste (Cmd-Shift-C / V) copy the values shown into another picture's fields (written with
  the next Apply). Push ▶ (Cmd-Shift-P) = Apply, Copy, Next, Paste.
- The smart field: type names (or any values), tick the fields they go into in "Fields", choose Append
  or Set. At every Apply they go into those fields (lists: only the ones not there yet). It stays as it
  is while you move on.
- Typing in a field and moving on keeps the cursor in the same field on the next picture.
- Several pictures selected: shared values shown, the others say "different" and are left alone.
- Settings > Photography: a box to go back to Find's editor. The Metadata Template (Cmd-I) is unchanged.
- Photo Self-Test T-PHOTO-51 (the smart field's merging).

Test checklist (5 minutes):
[ ] 1  Select a picture, press I: fields left, picture right, smart field at the bottom.
[ ] 2  Type a caption, Cmd-Return: next picture shown; the ring on the first thumbnail, then
       "Saved ✓"; go back (Page Up): the caption is there.
[ ] 3  Tick carry next to Copyright, type one, Apply ▶ three times: all three have it.
[ ] 4  Smart field: "Ann, Bob", tick Keywords and Persons Shown, Append; Apply ▶: both fields
       have the names, without doubles.
[ ] 5  Click another picture in the window behind: the editor follows.

## 1.0.0-alpha.17 — FTP keeps its connection open

- FTP: PhotoLab now logs in once and keeps the connection open while the pane shows the server.
  Listings, renames, new folders, deletes and size checks all go over it (before, every one of them
  was a new connection and a new login). Opening folders on an FTP server is faster, and the console
  shows one login instead of one per click.
- If the server drops the connection (servers close idle connections after a few minutes), the next
  click logs in again by itself - at most 3 tries, then a message says what happened.
- Uploads and downloads still run on their own connections, so a long copy never holds up browsing.
- If a server refuses data connections over the kept-open link, PhotoLab falls back to the old way.
- New self-test --ftptest (CI runs it against a local test FTP server): list, new folder, upload,
  size, rename, a broken connection logged in again, delete, password never shown.

Test checklist (3 minutes):
[ ] 1  Open an FTP server: the console shows one USER/PASS ****, then each folder you open is just
       EPSV/MLSD - no new login.
[ ] 2  Rename, make a folder, delete a test file: all work; still no new login in the console.
[ ] 3  Leave the pane idle for 10+ minutes, then open a folder: the console says "logging in again"
       and the folder opens.
[ ] 4  Upload and download a file while browsing: both still work.

## 1.0.0-alpha.16 — copy progress as a small panel; FTP console resizable; F5 = Refresh

- Copies, moves and FTP transfers now show in a small panel at the bottom right of the screen (as in
  PhotoLab 2): what is copied, one bar, "File 3 of 40, 1.2 GB of 4 GB", Stop, and Details... which
  opens the full Copies window. It doesn't take the keyboard and goes away a moment after the
  copy ends. Window > Copy Progress: Small Panel (default) or Copies Window (as before).
- FTP: the console under the listing is in a split view - drag the line between them to make it
  bigger or smaller; its height is remembered.
- F5 is Refresh (as Cmd-R). F5 / F6 no longer copy / move to the other pane (the menu items stay,
  without keys).

Test checklist (3 minutes):
[ ] 1  Copy a big folder: the small panel appears at the bottom right; Details... opens the Copies
       window; Stop stops. Window > Copy Progress > Copies Window: the old behaviour.
[ ] 2  FTP: drag the line above the console up and down; close and reopen: same height.
[ ] 3  F5 refreshes the folder; F6 does nothing.

## 1.0.0-alpha.15 — DNG stars stick; details read on-screen first; first files show sooner; FTP console

- DNG stars and colour classes now stick. After a write, PhotoLab compared the file's size and date
  from the listing it already had (unchanged) with what it remembered, so it put the old values back;
  for NEFs the sidecar's date changed and hid this. Written files are now always read again.
- Photography mode: the details (stars, colours, camera) of the pictures on screen are read first,
  also while you scroll - like the thumbnails.
- Opening a folder on a slow share: the first 100 items appear as soon as they are read, instead of
  after the first 1000 (or the whole folder). Listing itself was already the fast bulk listing.
- Photo Self-Test T-PHOTO-10 (failed on the 12.6 Mac): a file macOS can't read now says so in the Info panel instead of showing nothing.
- FTP: under every FTP pane, a read-only console shows the traffic as in PhotoLab 1 (commands,
  server replies, connection notes; the password is never shown). Select to copy.

Test checklist (5 minutes):
[ ] 1  DJI DNG: give it 3 stars and colour 2; wait for the ring to go: the values stay. Reopen the
       folder: still there. Check in Photo Mechanic.
[ ] 2  Big folder on the share in Photography mode: scroll to the middle at once - the stars there
       fill in first.
[ ] 3  A big folder on the slow share: the first items show quickly (the rest follows).
[ ] 4  Open an FTP server: the console under the list shows "> USER ...", "< 230 ...", "> PASS ****".

## 1.0.0-alpha.14 — no hang when rating; pending writes shown; details fill in as they come

- Rating / colouring on a slow share no longer hangs. The hang came from PhotoLab listing the
  folder again (on the window's own thread) to find the JPEG twins; it now uses the listing it
  already has.
- Every picture with a metadata change still to be written shows a small turning ring on its
  thumbnail (and "writing..." after its name in the list) until the change is written and checked
  - queued, or ExifTool / the share still busy with it. Then the ring goes away.
- Photography mode: stars, colours and camera details fill in a few pictures at a time (chunks of 4)
  instead of all at once at the end; a very thin bar along the top of the thumbnails shows how far
  the reading is (as in PhotoLab 1).
- The Space preview reads ahead in the direction you are going: the next 3 pictures and 1 behind,
  and those reads are no longer dropped when you arrow on before they finish.
- / always shows Volumes, whatever the hidden-files setting.
- Right-click a folder > "Open in Contact Sheet with All Subfolders": every picture under it in one
  contact sheet (Include subfolders on in that tab).
- To-do added: metadata editor and IPTC stationery after PhotoLab 1 (SuppCat 1/2/3 as three fields).

Test checklist (5 minutes, slow share):
[ ] 1  Photography mode, rate 10 pictures quickly: no beachball; each shows a ring until written.
[ ] 2  Open a big folder: the stars/colours appear a few at a time; the thin bar runs along the top.
[ ] 3  Space on a RAW, hold the right arrow briefly, then step slowly: the next pictures are ready.
[ ] 4  Go to / (Macintosh HD's top): Volumes is there.
[ ] 5  Right-click a folder with subfolders > Open in Contact Sheet with All Subfolders.

## 1.0.0-alpha.13 — contact sheet cells like PhotoLab 1's

- Photography mode / contact sheet window: under each picture the name (2 lines), then up to 4
  rows you choose (Settings > Photography > Contact sheet rows: Camera, Lens, Dimensions, File size,
  Date taken, Exposure, Date modified; default Camera + Date taken), a badge line (NEF+JPG, XMP),
  and the star row.
- The star row sits on the colour class's colour (the whole band - much easier to see than the
  small square, which stays too). Click a star to rate that picture; click the same star again to
  remove the rating. Rejected pictures show "X Rejected".
- Plain thumbnail view: unchanged.

Test checklist (3 minutes):
[ ] 1  Photography mode: each picture shows camera and date under the name, then five stars.
[ ] 2  Click the 4th star: 4 stars, written as usual (check in Photo Mechanic). Click it again: none.
[ ] 3  Give a picture colour class 1: its star band turns red.
[ ] 4  Settings > Photography > Contact sheet rows: tick Lens and Exposure: the cells grow by two
       rows at once. A 5th box can't be ticked.

## 1.0.0-alpha.12 — fastest metadata writes by default; red light when a share hangs

- Metadata (rule S3, your decision): the fastest, cheapest way is now the default - changed in place
  where the file type allows it (only the metadata block, a few KB, is written - not the whole
  50 MB NEF), checked by PhotoLab's own read-back, no picture fingerprint, no extra flush. Each
  of these can be set back in Settings > Photography. If you changed these settings before, your
  choice is kept.
- Activity light: RED while a read on a share has had no answer for 0.7 s or more (hover: how long
  it has been waiting). Orange / blue as before. The tooltip no longer says "Busy: idle": it says
  what is going on (network / this Mac / waiting) when PhotoLab has no job name for it.
- Rule S6 finished: the metadata-date rule (alpha.11) now also decides what the inspector shows and
  which values a metadata write starts from (so a RAW and its sidecar always agree with what you see).
- To-do added: contact sheet cells like PhotoLab 2's (metadata rows, clickable stars, clearer colours).

Test checklist (3 minutes):
[ ] 1  Rate a big NEF on the share: noticeably quicker than before; stars show; Undo works.
[ ] 2  On the slow share: the light goes red during the hangs, orange while data comes.
[ ] 3  Hover the light while it is orange: "Reading / writing on a network volume" (or a job name).

## 1.0.0-alpha.11 — contact sheet path, Esc goes back; Settings "?" fixed; metadata dates

- Contact sheet window: shows where it is - a read-only path (select it to copy), at the top or
  the bottom as Settings put the path bar.
- Esc in the contact sheet window (with no preview open) brings the window behind it to the front,
  like Cmd-`.
- Settings "?": hiding the explanations again no longer hides checkbox labels (only the grey
  explanation texts are ever hidden), and switching sections keeps them as "?" says.
- Sets / RAW + sidecar (rule S6): when the picture and its sidecar both carry a metadata date
  (xmp:MetadataDate), the newer one decides whose stars, colour class and label are shown - file
  dates change when files are copied, metadata dates don't. Otherwise, as before, the newer file.
  (The inspector and writing still go by file dates; next step.)
- Activity light: a small dot at the left of each status bar - orange while PhotoLab reads or writes
  on a network volume, blue on this Mac's disks, grey when idle (its tooltip says what PhotoLab is
  busy with). It costs nothing while idle: it only reacts to PhotoLab's own reads and writes.
- To-do added: FTP from PhotoLab 2, opened like any folder, with the read-only console at the bottom.

Test checklist (3 minutes):
[ ] 1  Contact sheet window: the path shows at the top; Settings > General > Path bar at the bottom:
       it moves to the bottom. Select it, Cmd-C, paste somewhere: the path.
[ ] 2  Esc in the contact sheet window: the main window comes to the front.
[ ] 3  Settings: "?" on, "?" off: every checkbox still has its words. Switch sections: unchanged.
[ ] 4  Open a share folder in Photography mode: the dot flickers orange while thumbnails load,
       then goes grey.

## 1.0.0-alpha.10 — the contact sheet window; filter; Settings search; Native look

- **Contact sheet window**: Photography mode only, with tabs; no sidebar, no path bar, no
  navigation (Back/Up do nothing, folders are not shown in it). The first one opens at 80% of the
  screen, centred; after that it keeps the size and place you give it.
  - List view: Space on a folder shows it in the contact sheet window (in its current tab);
    Shift-Space in a new tab. Shift-Space on a file: its folder in a new tab, the file selected.
  - Right-click: "Open in Contact Sheet" (folders) / "Open Enclosing Folder in Contact Sheet" (a file).
  - Space on a file is still the preview. Contact sheet windows are not reopened at the next start.
- **Cmd-F filters** the folder shown (as in PhotoLab 2): names containing what you type, at every
  level of the list, and in the thumbnails; a set row matches if any of its files does; opened
  folders stay. Esc clears it; Down arrow / Return go to the list. The filter ends when you go to
  another folder. **Cmd-Shift-F** is Find (search); "Search in Selected Folder" is in the File menu.
- Settings > General: **Path bar at the bottom** (above the status bar) or at the top.
- The sidebar divider **snaps to 160 px** when dragged near it.
- Appearance: a **Native (macOS)** theme - the standard macOS look, light or dark as the system is
  set ("Dark system controls" is then greyed out: macOS decides).
- Photography mode: **no blue frame** around the thumbnails any more.
- **Spinners**: "Reading <folder>..." with a spinner when a folder takes a moment; a small spinner
  in the status bar while thumbnails are being made.
- **Settings**: a search field at the top left finds any setting by its words (sections with hits
  show a count, the first hit is outlined); the long explanations are now tooltips of their
  setting, and the "?" button shows them under the settings again (remembered).
- Settings checked for conflicts: Space/Quick Look reworded (folders always go to the contact
  sheet); the two set options are separate per view (alpha.9); "Dark system controls" vs Native.

Test checklist (5 minutes):
[ ] 1  List view: Space on a folder: contact sheet window, 80% of the screen, centred. Move/size it,
       close, Space on another folder: same place and size.
[ ] 2  In it: Shift-Space on a folder in the main window adds a tab; Shift-Space on a file opens its
       folder in a new tab with the file selected. Cmd-[ / Cmd-Up do nothing there.
[ ] 3  Right-click a folder > Open in Contact Sheet; a file > Open Enclosing Folder in Contact Sheet.
[ ] 4  Cmd-F, type "DSC_00": the list (and thumbnails) narrow down; Esc: everything back.
       Cmd-Shift-F: the search field.
[ ] 5  Settings: type "trash" in the search: sections with hits show a number. Hover a setting:
       its explanation is the tooltip. Click "?": explanations show under the settings.
[ ] 6  Settings > General > Path bar at the bottom: moves at once in all windows.
[ ] 7  Appearance > Native (macOS): standard look; switch macOS to dark mode: PhotoLab follows.
[ ] 8  Drag the sidebar edge near 160 px: it snaps.

## 1.0.0-alpha.9 — Return renames a set in place; PhotoLab everywhere; Space opens folders

- Return (and M) on ONE set row renames it in place. Before, a set row counted as its 2-3 files, so
  Return opened the batch-rename sheet (the reason it differed between your Mac and Justin's: it
  only happened on sets). Several selected rows still open the batch rename.
- The app calls itself PhotoLab everywhere: menus (About / Hide / Quit PhotoLab), Settings, dialogs,
  reports, logs and the folder names in texts. PhotoLab's own folders are
  ~/Library/Application Support/PhotoLab, Caches/PhotoLab and Logs/PhotoLab; folders named "Find"
  there belong to the Find app itself and are not used by PhotoLab (you can trash them if you no
  longer run Find). Menu items for the find function ("Find...", "Find and Replace...",
  "Find Duplicates...") keep their names.
- List view: Space on a folder opens it in a NEW window as a contact sheet (Photography mode),
  focused. Space on a file: the preview, as before.
- Settings > Photography: the two "sets" settings are now together under one heading and say which
  view they are for: "List view: a RAW, its JPEG and its .xmp sidecar are one row" (new, on) and
  "Photography Mode: a RAW and its JPEG are one picture" (Find's badge setting, unchanged).
  Turning the list one off shows every file at once.

Test checklist (5 minutes):
[ ] 1  List view, one set row selected, Return: the name becomes editable in place; type a new
       name, Return: all files of the set renamed. Two rows + Return: batch rename sheet.
[ ] 2  App menu: About PhotoLab / Hide PhotoLab / Quit PhotoLab. Settings window title "PhotoLab Settings".
[ ] 3  List view, select a folder, Space: a new window opens on it as a contact sheet, in front.
[ ] 4  Settings > Photography: the "Sets" heading with both boxes; untick the list one: rows split
       into files at once; tick it again: back to sets.

## 1.0.0-alpha.8 — sets as one row; stars and Decode Full RAW in the preview

- List view: a RAW, its JPEG/HEIC and its XMP/ACR sidecar with the same name are ONE row (as in
  PhotoLab 1): the RAW is shown (else the JPEG), the size is all files together, and a new Ext
  column says "NEF+JPG+XMP". The Ext column is on by default (Kind stays off; your column choice
  starts fresh once because of this).
  - Copy, move, trash, Cmd-C / Cmd-V and drag act on the whole set. Dragging to other apps sends
    all files in the older "file names" form; some apps may take only the first.
  - Renaming the row renames all files (DSC_1.NEF/.JPG/.xmp -> Job_1.NEF/.JPG/.xmp, one Undo).
    Changing the extension renames only that one file, as before.
  - Stars, colour classes and metadata given to a set row go to its RAW and its JPEG (and the
    RAW's sidecar, as usual). DNGs keep their own rules (alpha.6).
  - Status bar: "7 items (1 set, 9 total)".
  - The thumbnail views are unchanged (they show files; Photography mode's "RAW + JPEG as one"
    setting still applies there).
- Thumbnail views: after the pictures on screen, the rest of the folder's thumbnails are made in the
  background, one at a time, and kept on disk - scrolling there later (or reopening tomorrow) reads
  nothing from the share. It pauses whenever pictures on screen are loading and stops when you
  leave the folder. Log: "Background thumbnails: n made for later".
- Space preview: the picture's stars and colour class are in the caption (Photography mode) and
  update when you rate. Zoomed into a RAW, the caption says how big the embedded preview is; press
  D to develop the RAW itself at full size (slow - reads the whole file).

Test checklist (5 minutes):
[ ] 1  List view on a folder with DSC_1.NEF + DSC_1.JPG + DSC_1.xmp: one row "DSC_1.NEF", Ext
       "NEF+JPG+XMP", size = all three; status bar "... (1 set, 3 total)".
[ ] 2  Rename that row to Job_1.NEF: all three are renamed; Cmd-Z puts all three back.
[ ] 3  Copy the row to the desktop (Cmd-C, Cmd-V, and by dragging onto a folder in PhotoLab): all
       three arrive. Trash the row: all three go.
[ ] 4  Switch to Photography mode and back: thumbnails as before; the list shows sets again.
[ ] 6  Open a big folder in Photography mode, wait a minute without scrolling, then scroll to the
       end: thumbnails are there at once.
[ ] 5  Photography mode, Space on a RAW, press 3: the caption shows three stars. Z, then D: the
       caption says "RAW developed by macOS".

## 1.0.0-alpha.7 — smooth contact sheet again, far fewer bytes read from RAWs, fewer stalls

- Photography mode and thumbnail view: each cell on screen is now a graphics layer (as in
  PhotoLab 2's contact sheet). Scrolling only moves layers - nothing is drawn while you scroll;
  a thumbnail arriving only puts its picture in place; a cell's name, stars and badges are drawn
  again only when they change. Cells half a screen above and below are prepared ahead.
- RAWs: alpha.3 let macOS read RAW details (stars, camera, size) through PhotoLab's shared reader,
  and for RAWs macOS then reads the WHOLE file (your report: 34 MB per file). macOS reads RAW details
  from the file itself again (only what it needs, as in Find). Thumbnails and previews still come
  from the embedded JPEGs through the shared reader.
- Stalls: the live-tags watcher (FSEvents) was started on the main thread; on a slow share that can
  wait for the server. It is started in the background now.

- Sets (list view): a RAW, its JPEG/HEIC and its XMP/ACR sidecar with the same name are one row
  (the RAW shown, total size, Ext column "NEF+JPG+XMP"). Copy, move, Trash, drag, rename and
  metadata on that row act on every member; renaming the row renames them all (DSC_1 -> Job_1).
  Status line: "7 items (1 set, 9 total)". The thumbnail views still show every file.
- A DNG never joins a set with a same-named NEF (or other RAW) or with an XMP sidecar: it stays its
  own row, so rating the NEF's row never reaches the DNG (alpha.6 rule). DNG + JPEG alone are a set.
  Self-test T-PHOTO-49 (safety).

Test checklist (5 minutes, 12.6 Mac on the share):
[ ] 0  List view, folder with DSC_1.NEF, DSC_1.JPG, DSC_1.xmp, DSC_1.DNG: two rows - "NEF+JPG+XMP"
       and "DNG". Rate the NEF row: the DNG keeps its own stars. Rename the NEF row: NEF, JPG and
       xmp renamed; the DNG keeps its name.
[ ] 1  Photography mode on a big NEF folder: scroll fast up and down - no stutter, no blank cells
       staying blank; thumbnails fill in.
[ ] 2  Same in the plain thumbnail view (View > as Thumbnails), and with a dark/light theme switch.
[ ] 3  Select with a click, Shift-click and a drag rectangle; drag a thumbnail onto a folder: the
       selection and the drop highlight show as before.
[ ] 4  Rate and colour a few pictures: stars and colour squares appear on the right cells.
[ ] 5  After browsing ~100 RAWs: Help > Short Report - retype READS and STALLS (KB/file should be
       hundreds, not 34000; STALLS ideally none).
[ ] 6  10.13 iMac: open the contact sheet once, scroll - it should look the same as on 12.6.

## 1.0.0-alpha.6 — DNGs are written inside only; drop files onto path bar folders

- DNGs never get an XMP sidecar any more, and never read one. Stars, colour classes and metadata
  given to a DNG are written inside the DNG only (XMP always, IPTC as set in Settings), whatever
  the sidecar settings say. Fixes: rating a DNG did not work when its NEF was in the same folder
  (alpha.5 still let the DNG use a sidecar of its own, which clashed with the NEF's).
  If writing inside a DNG fails, that is reported; no sidecar is made instead.
  An .xmp that happens to sit next to a lone DNG is ignored for that DNG (it stays on disk).
  The "RAW without sidecar" filter no longer lists DNGs.
- Files can be dropped onto any folder in the path bar: same rules as any drop in PhotoLab (same
  drive = move, other drive = copy, Option = copy, Command = move; verified, never overwriting).
  The folder lights up while you hover over it.
- Not changed: in the thumbnail view, double-clicking one of several selected pictures still
  opens just that one (the list view opens them all).
- Self-test T-PHOTO-47 updated (safety: a DNG never has a sidecar).

Test checklist (5 minutes; 10.13 iMac and 12.6 Mac):
[ ] 1  Help > Run Safety Self-Check and the Photo Self-Test: all passed.
[ ] 2  Folder with DSC_1.NEF, DSC_1.DNG and DSC_1.xmp: rate the DNG 5 stars -> it shows 5; the NEF keeps
       its own stars. Rate the NEF 2 -> the DNG still shows 5. Check both in Photo Mechanic.
[ ] 3  Colour class + caption on the DNG: shown on the DNG, nothing on the NEF; no new .xmp file appears
       (no DSC_1.DNG.xmp either).
[ ] 4  A DNG alone in a folder: rate it -> works; no .xmp file is made.
[ ] 5  Drag a file onto a folder in the path bar (same drive): it moves there. Hold Option: copies.
       Drag from another drive: copies.
[ ] 6  Drag a file onto the folder you are in (last item in the path bar): refused (nothing happens).
[ ] 7  Path bar drag out (alpha.5) still works: a folder onto an app in the Dock opens it there.

## 1.0.0-alpha.5 — DNG and NEF keep their own metadata; drag folders out of the path bar

- A DNG and a NEF (or any other RAW) with the same name no longer share stars, colour classes or
  metadata. Both used to pair with the same sidecar "DSC_1.xmp", so rating one showed on the other.
  Now "DSC_1.xmp" belongs to the NEF (and its JPEG twin); the DNG keeps its metadata inside the DNG,
  or in its own "DSC_1.DNG.xmp" only when Settings write nothing inside RAW files. Works both ways,
  in reading (stars, inspector, XMP badge), writing, and copy/move (the NEF's sidecar no longer
  travels with the DNG). A DNG without a same-named RAW beside it is unchanged.
  Note: a DNG rated before alpha.5 showed the shared sidecar's values; from now on it shows its own.
- Folders in the path bar can be dragged out, as in Finder: onto an application in the Dock to
  open the folder with it, into Finder, or into an app's Open dialog. A click still goes to that
  folder (Cmd-click: new window). Dragged inside PhotoLab, the folder is only copied, never moved.
- Self-test T-PHOTO-47 (safety: DNG and NEF never share a sidecar).

Test checklist (5 minutes; 10.13 iMac and 12.6 Mac):
[ ] 1  Help > Run Safety Self-Check and the Photo Self-Test: all passed.
[ ] 2  Folder with DSC_1.NEF, DSC_1.DNG (same picture) and DSC_1.xmp: rate the NEF 3 stars -> the DNG
       keeps its own stars. Rate the DNG 5 -> the NEF still shows 3. Check both in Photo Mechanic.
[ ] 3  Colour class and a caption on the DNG: nothing changes on the NEF (inspector).
[ ] 4  Copy only the DNG to the desktop: DSC_1.xmp does not go along. Copy the NEF: it does.
[ ] 5  Drag a folder from the path bar onto Photoshop (or Preview) in the Dock: it opens there.
       Drag one onto the Finder icon / a Finder window: copied there as usual.
[ ] 6  Click a path bar folder: goes there; Cmd-click: new window.

## 1.0.0-alpha.4 — a range of RAWs opens in one Camera Raw session

- Opening several files now sends them to their application in ONE request per application.
  Before, each file was its own request, so Photoshop showed Camera Raw for one RAW, and only after
  Done or Cancel the next one. Now a range of RAWs opens together in one Camera Raw window with the
  filmstrip. Applies to Return / Cmd-O, double-click, Open With and Open With > Other.
- Mixed selections are split by application (RAWs to Photoshop, PDFs to Acrobat, ...), each
  application getting all of its files at once. The default application is found from the file
  type, without reading the files (nothing extra touches the share).
- Double-clicking a file that is part of a larger selection opens the whole selection (as in
  Finder); Cmd-Down in the contact sheet does the same. Double-clicking a folder works as before.
- Open With uses the exact copy of the application you picked, even when two Photoshop versions
  are installed.
- Log: "OPEN n file(s) in one request to <app>"; W-OPEN-1 if macOS refuses (then one by one, as before).
- Self-test T-PHOTO-46 (grouping by application).

Test checklist (5 minutes; 10.13 iMac and 12.6 Mac):
[ ] 1  Select 5 RAWs (NEF) whose default app is Photoshop, Cmd-O: ONE Camera Raw window with all 5
       in the filmstrip.
[ ] 2  Same 5 RAWs, right-click > Open With > Photoshop: one Camera Raw window with all 5.
[ ] 3  Select the 5 RAWs, double-click one of them: all 5 open in one Camera Raw window.
[ ] 4  Contact sheet: select 5 RAWs, Cmd-Down: one Camera Raw window.
[ ] 5  Select 3 RAWs and 1 PDF, Cmd-O: RAWs in one Camera Raw window, the PDF in its PDF app.
[ ] 6  Double-click a single folder: still opens in the same window.

## 1.0.0-alpha.3 — PhotoLab 2's read economy, safety rules S1-S6

- Thumbnails read far less from shares. Find took the LARGEST preview inside a RAW (the full-size
  JPEG, several MB) for every thumbnail; PhotoLab takes the smallest one that is still big enough
  (e.g. Nikon's 640 px preview), found with one 256 KB read. New sources: Nikon maker-note
  preview, camera JPEGs' own small previews (MPF/EXIF), Photoshop's thumbnail inside PSD/TIFF/JPEG,
  Panasonic, CR3, RAF, and as a last resort JPEGs found by their markers. PDF thumbnails: page 1
  drawn directly (no Quick Look).
- One shared reader per file: the thumbnail, the ratings/labels/camera facts, the inspector and
  the preview all reuse what was already read, so each part of a file crosses the network once.
  The network I/O log's MINUTE lines now end with "reads/file=... KB/file=..." (PhotoLab 2 got
  2.6 reads per file; Photo Mechanic needs 8-16).
- Thumbnails are kept on disk (Caches/PhotoLab/Thumbs, up to 1 GB): a folder seen before shows
  its thumbnails without touching the share.
- Safety rules (your decisions, PLAN.md 5):
  - S1 Replace on a share (no Trash): the clash dialog says so and the button reads "Replace (Delete
    Old)". The old file is deleted only after the new one is in place and verified. Folders are
    never replaced there.
  - S2 Moving from a share to another disk: asked once ("Move / Copy Instead / Cancel"); each
    original is deleted only after its copy is verified, and only if it did not change meanwhile.
    Where there is a Trash nothing changes (originals to the Trash, Undo works).
  - S4 No "(before metadata edit)" copies of RAWs in the Trash any more.
  - S3 (fastest write mode as default) waits for a speed measurement; S5 was already the same;
    S6: Find already takes the newer file whole - MetadataDate comparison still to come.
- Space preview (Find's window, the list keeps the keys): Z or double-click toggles Fit / 100%,
  Cmd = / Cmd - zoom in steps while a picture shows (thumbnail size otherwise), Cmd-0 fits,
  Cmd-scroll or pinch zooms at the pointer, drag pans. Zoom and pan carry over to the next shot;
  Z out and Z in again comes back to the same spot. Z goes straight to the final size (soft until
  the sharp version arrives). The thumbnail shows at once; the preview is read only after the
  selection rests (Settings > Thumbnails > Preview delay, default 150 ms). Option-Space still
  fills the screen.
- Finder tags update live: changes made on this Mac at once (FSEvents), changes by other Macs on a
  share within about 5 s (one cheap check per row on screen); removing a tag updates too.
- Menu bar icon: Favorites, Devices, Network, Servers; click = new window, Option-click = front
  window. Folders dropped on the Dock icon open as a list or a contact sheet (choice in the menu).
- Type-to-select: the same letter again goes to the next name with that letter; a name that
  matches nothing goes to the nearest; Space while typing a name is part of the name.
- Colour classes also write xmp:Label (Red, Orange, Yellow, Green, Blue, Purple, Cyan, Gray) for
  Bridge and Lightroom; Photo Mechanic's ColorClass stays the master.
- Help > Short Report (to Retype): 4 short lines, no paths.
- Self-tests: T-PHOTO-45 (Label), T-PHOTO-40..44 (preview choice, shared reader, MPF, PSD, changed file) and
  T-SAFE-60..65 (no-Trash rules) added; all pass on Apple Silicon, Rosetta and Intel.

Test checklist (5 minutes, 12.6 Mac):
[ ] 1  Help > Run Safety Self-Check: all passed (now includes T-SAFE-60..65).
[ ] 2  Photography mode on a big NEF folder on the share: thumbnails at least as fast as alpha.2.
       Open Logs/PhotoLab/network-io-*.log: a MINUTE line shows "reads/file=" - retype that part.
[ ] 3  Quit, reopen, same folder: thumbnails appear without the share being read (MINUTE line
       shows few or no small-reads).
[ ] 4  PDF and PSD folders: thumbnails appear (PDF page 1, PSD Photoshop's own).
[ ] 5  Copy a file onto a share where the same name exists: the dialog mentions no Trash and says
       "Replace (Delete Old)"; Replace leaves the new file under the old name, no "name 2".
[ ] 6  Move a file from the share to the desktop: asked once; Move deletes the share copy.
[ ] 7  Rate a RAW: no "(before metadata edit)" file appears in the Trash.
[ ] 8  Space on a RAW, Z, drag somewhere, arrow right: same zoom and spot on the next shot; Z out,
       Z in: back to that spot. Hold the right arrow through 50 shots: it stops at once.
[ ] 9  Menu bar icon: a favourite opens a new window; Option-click uses the front window.
[ ] 10 Help > Short Report: retype the READS and STALLS lines.

## 1.0.0-alpha.2 — PhotoLab = Find 0.18.16 + first PhotoLab 2 fix

- The app is now Find 0.18.16 (your coworker's), renamed PhotoLab, built universal (Intel and
  Apple Silicon) by CI with all four of Find's self-test suites passing on Apple Silicon, under
  Rosetta and on a native Intel Mac. Fresh settings: PhotoLab keeps its own folders
  (~/Library/Application Support/PhotoLab, Caches/PhotoLab, Logs/PhotoLab).
- Fast folder listing on SMB shares fixed (PhotoLab 2's 0.1.x fix): Find rejected every folder
  record on a share (108 bytes, no size field) and then switched fast listing off for the whole
  session - every share was listed the slow way after the first folder with subfolders. Now a
  bad record only affects its folder; a volume falls back only after 3 bad folders.
  Self-test T-LIST-5 checks the three records captured from your servers.
- Everything else is Find 0.18.16 as your coworker left it (see docs/FIND-0.18.16-README.txt for
  its features and its own test lists). The PhotoLab 2 features come over one by one (PLAN.md 4).

Test checklist (5 minutes, 12.6 Mac; 10.13 and M1 when you can):
[ ] 1  Opens as "PhotoLab"; Help > Run Safety Self-Check: all passed.
[ ] 2  Browse a share with many subfolders: listing speed like PhotoLab 2 (not like Find).
       The log (Logs/PhotoLab) should have no "W-LIST-2".
[ ] 3  Photography mode on a RAW folder: thumbnails, ratings - all as in Find.


## 0.9.2 — one preview mode, preview delay, Decode Full Image

- Quick previews is gone - it is how the preview works now (your reports: the same 2.6 reads
  per file, half the bytes, no visible difference). Screen size = the cheapest embedded preview
  of at least ~1000 px; a RAW is never decoded for the screen (DNGs with small previews cost
  31 MB and 1.7 s each before). JPEG/PNG without an embedded preview: decoded at screen size.
- Settings > Preview delay (ms, default 150): the preview reads nothing until the selection has
  rested that long. Holding the right arrow through 300 shots no longer queues 300 requests in
  front of the one you stop on (the size checks were the culprit). The thumbnail still shows
  instantly while you move.
- When the biggest preview inside a RAW is smaller than the camera's real image, the bottom
  line says so ("largest embedded preview 1200 x 800 is smaller than the image 6000 x 4000")
  and a Decode Full Image button decodes the RAW itself (reads the whole file). Before, the
  embedded preview was reported as "full size".
- Z out to fit and Z in again: back to the same 1:1 spot.
- PSD: Z goes to the final size at once (the size check now runs when the shot opens, nearly
  free with the shared reader).
- The Metadata counter follows the tiles (batches of 4 instead of 20).

Test checklist (4 minutes):
[ ] 1  Hold the right arrow through many RAWs, stop: the stopped shot sharpens promptly.
[ ] 2  Z, drag to a detail, Z (fit), Z: same detail. Right arrow: same detail on the next.
[ ] 3  A DNG/RAW with a small embedded preview: the note + Decode Full Image; press it:
       sharp at the camera's resolution (slow on the share, that is expected).
[ ] 4  PSD: Z goes straight to the final size. Small-preview files fill the window in Fit.
[ ] 5  Short Report: READS line.


## 0.9.1 — fewer reads per file, Quick previews

- One shared reader per file for everything PhotoLab reads from it (thumbnail, stars/colour,
  preview size check, screen-size and full-size preview): each part of a file crosses the
  network once. A JPG zoomed to 100% is no longer read twice. Files are closed after 3 s idle
  (an open file on a share can block other Macs from renaming/deleting it) and before PhotoLab
  renames, moves or trashes them.
- First read 256 KB (headers, maker notes and image directories of most RAWs in one round
  trip); an embedded JPEG is read in one request instead of "check, then read".
- Settings > Quick previews: the fewest reads - the cheapest embedded thumbnail (often inside
  the first read), the cheapest mid-size embedded preview even if smaller than the window
  (files without one keep the thumbnail), full size and the size check only when you zoom in.
- Short Report: READS line - files read, reads and KB per file, all features together
  (compare: Photo Mechanic ~8-16 reads per image).

Test checklist (4 minutes):
[ ] 1  Contact sheet of NEF/JPG/DNG on the share, let it load, step through a few previews:
       READS line (reads/file) - and the THUMBS lines.
[ ] 2  Settings > Quick previews on, new folder, same again: READS lower; previews softer.
[ ] 3  Rename / trash a file right after previewing it: works (no "in use").


## 0.9.0 — stars and colour classes shown (reading)

- The contact sheet shows each file's colour class (a coloured dot) and stars (an x for a
  reject) under its name. Read by PhotoLab itself, no ExifTool: a set with an .xmp sidecar
  from the sidecar, otherwise from the XMP inside the file (JPEG, TIFF-based RAWs/DNG/TIFF,
  CR3, PSD, PNG) near its start. Fields as in PhotoLab 1: xmp:Rating, XMP:ColorClass
  (Photo Mechanic) as the master; xmp:Label is only read when there is no ColorClass.
- Tiles on screen first, then the whole folder in the background; the status bar shows
  "Thumbnails n/N   Metadata n/N" while loading (like PhotoLab 1).
- The preview's bottom line shows the stars and colour name.
- Writing (setting stars/colours with keys and clicks, ColorClass + Label kept in step) is the
  next release.

Test checklist (3 minutes):
[ ] 1  A folder rated/labelled in Photo Mechanic: the same stars and colours on the tiles.
[ ] 2  A RAW+XMP set and a JPEG rated in Bridge/Lightroom (Label only): colour shown.
[ ] 3  Big folder: "Metadata n/N" counts up and disappears.


## 0.8.2 — zoom to the final size, one preview for everything

- The preview reads the size the full picture will have from the file's header when a shot
  opens (RAW: its biggest embedded JPEG; others: the image header - a few small reads) and
  lays the picture out at that size from the start. Z goes straight to the final 100%: a
  low-res version is shown blown up (soft) and the sharp one replaces it in place. Pan keeps
  its spot.
- Every file opens in the same preview window and you can arrow through a mixed folder:
  images in the viewer, PDFs/documents/video in the Quick Look view inside it. Space on a PDF
  opens the preview too (Cmd-Y still gives the separate Quick Look panel).

Test checklist (3 minutes):
[ ] 1  Preview a JPG/NEF, press Z at once: it jumps to the final size, soft, then sharp - no
       jump in size or position when the sharp one arrives. Drag, right arrow: same spot.
[ ] 2  Folder with JPG, PDF, JPG: arrow through all three in the preview.


## 0.8.1 — preview for review (zoom, pan), documents inside the preview

- The preview works like PhotoLab 1's: Z or double-click toggles fit / 100%; Cmd + / Cmd -
  step the zoom; Cmd 0 fits; Cmd-scroll or pinch zooms at the pointer; drag or scroll pans.
  Zoom and pan stay put while sharper versions arrive and when you go to the next shot.
  When the zoom needs more pixels than the screen-size picture has, the full-size one loads
  (RAW: the largest embedded JPEG; others: full decode). Cmd-E opens the file.
- The preview is the key window now: arrows, Space and Esc work in it directly. Esc closes it
  from the browser too.
- PDFs (every page), Word/Excel/text, video and other documents show inside the preview
  (macOS's Quick Look view), so a mixed folder needs no second window. Cmd-Y still opens the
  separate Quick Look panel.
- PDF thumbnails: page 1 drawn directly, reading only what it needs (Quick Look averaged 18 s).
  Quick Look thumbnails (IDML etc.) run one at a time on their own lane and no longer hold up
  the image thumbnails.
- PSD/TIFF composites are no longer prefetched for the next shot (hundreds of MB each), and a
  slow one can no longer block the preview of the next file.
- Freeze log: the contact sheet, preview and Quick Look name what they were doing.

Test checklist (5 minutes):
[ ] 1  Preview a NEF: Z = 100% (sharp after a moment), drag to pan, right arrow: next shot at
       the same zoom and spot. Cmd 0: fit.
[ ] 2  Esc closes the preview (from the preview and from the browser).
[ ] 3  Arrow onto a PDF: its pages scroll inside the preview; a Word/Excel file shows too.
[ ] 4  Big PDFs and IDMLs in the sheet: image thumbnails not held up; PDFs much faster.
[ ] 5  Short Report: FREEZE line names (no 3 s "idle").


## 0.8.0 — preview and Quick Look

- Space on a file (list or contact sheet) opens the preview window; Space again (or Esc) closes
  it. It follows the selection of the window it came from - arrow keys in the browser or in
  the preview step through the folder. A set shows its JPG.
- The preview shows the tile's thumbnail at once, then a screen-size picture: RAW = the smallest
  embedded JPEG that covers your screen (our reader), camera JPEG = its preview if big enough,
  else a reduced-size decode. The next two and the previous file are prefetched, so stepping
  is quick. The bottom line shows the size shown, the method and the time it took.
- PDFs, videos and other non-image files open in Quick Look on Space. Cmd-Y (View > Quick Look)
  opens Quick Look for any selection.
- Short Report: "preview <type>/<method>" lines next to the thumbnails.

Test checklist (4 minutes):
[ ] 1  Space on a NEF in the sheet: preview appears, sharp after a moment; arrows step, quick.
[ ] 2  Space on a PDF or video: Quick Look.
[ ] 3  Cmd-Y on any file: Quick Look; Space or Esc closes the preview.
[ ] 4  Short Report: the "preview" THUMBS lines.


## 0.7.4 — fast PSD thumbnails

- PSD/PSB: the thumbnail Photoshop saves in every file (image resource 1036) is read directly
  from the start of the file. 0.7.3 let ImageIO read the whole file for it - 216 MB per PSD on
  average in your report. Now a few hundred KB at most.
- The same Photoshop thumbnail is used for TIFFs saved by Photoshop and for JPEGs exported from
  Photoshop (the "jpg no-preview" files that were decoded whole, 37 MB each).
- Photoshop's thumbnail is at most ~160 px: those tiles are a little softer at large sizes.

Test checklist (2 minutes):
[ ] 1  A folder of PSDs on the share: thumbnails in about the time of the NEFs.
[ ] 2  Short Report: psd/embedded line, and fewer jpg/decode.


## 0.7.3 — thumbnails by file type, Space fix

- Each file type gets the method that suits it (numbers from your 0.7.2 report: our RAW reader
  65 ms / 480 KB vs ImageIO 476 ms / 9.8 MB per thumbnail):
  - RAW: our embedded-preview reader, now also Nikon maker-note previews (~640 px), Panasonic's
    JPEG tag, and - last resort, PwCarve style - JPEGs found by their markers in the first 2 MB.
  - JPEG: the preview the camera put into the file (MPF: Nikon ~640 px, Sony ~1616 px, Fuji...),
    found in its first few KB; only JPEGs without one are decoded whole (at reduced size).
  - HEIC: its embedded thumbnail. PSD/TIFF: their embedded thumbnail, else Quick Look (never the
    full composite). PNG/GIF/...: decoded at reduced size.
  - PDF, video, documents, everything else: Quick Look.
- Short Report: THUMBS lines per file type and method ("nef/embedded 300: 65 ms, 480 KB, 3.2
  reads"), and "reader passed:" with the reason when our reader could not use a file
  ("nef no-candidates x12") - so we can see which cameras/types need more work.
- Space right after the arrow keys no longer jumps to the first row (it was taken as typing).
- Thumbnails start without a scroll in new windows / right after switching to the sheet.

Test checklist (5 minutes):
[ ] 1  Arrow to a folder, Space at once: the new contact sheet window opens (first press).
[ ] 2  Folders of NEF, camera JPG, DNG, PDF: thumbnails faster than 0.7.2? All upright?
[ ] 3  Open a folder in the sheet and don't touch it: thumbnails appear.
[ ] 4  Short Report: all THUMBS lines, incl. "reader passed" if present.


## 0.7.2 — layer-based sheet, RAW preview reader, background thumbnails

- Contact sheet tiles are now Core Animation layers: scrolling moves them on the graphics card,
  which also scales the pictures; nothing is redrawn while you scroll.
- Thumbnails are 256 px (cheaper to read, decode, keep and cache). New cache entries; the old
  ones age out of the 3 GB cache by themselves.
- RAW thumbnails: PhotoLab now reads the camera's embedded JPEG itself - one read of the file's
  start, its structure parsed (TIFF-based RAWs: NEF, CR2, ARW, DNG, ORF, RW2, PEF...; RAF; CR3),
  the smallest embedded JPEG that is at least 256 px chosen, and exactly its bytes read, rotated
  to the camera's orientation. ImageIO (now reading in 64 KB blocks, counted) and Quick Look
  remain the fallbacks.
- The rest of the folder's thumbnails load in the background when nothing on screen is waiting
  ("Thumbnails 340/826" in the status bar), so after a pause the whole sheet is ready.
- Space on a folder opens it in a new window, as a contact sheet, in front.
- Short Report: THUMBS per method (embedded / imageio / quicklook): count, average and slowest
  ms, KB and reads per thumbnail; SHEET now counts tile updates.

Test checklist (5 minutes, share folder with RAWs of your usual cameras, incl. portrait shots):
[ ] 1  Scroll the sheet: smooth? (SHEET "over 16 ms" small.)
[ ] 2  Portrait RAWs stand upright; thumbnails look right for each camera you use.
[ ] 3  Open a big folder, wait without scrolling until "Thumbnails n/n" disappears, then scroll:
       everything is there.
[ ] 4  Space on a folder: new window in front, contact sheet.
[ ] 5  Short Report: the THUMBS lines (embedded vs imageio: ms, KB, reads).


## 0.7.1 — sheet keys, spinner, smoother scrolling

- Contact sheet keys like the list: Return or M renames; Cmd-E, Cmd-O, Cmd-Down or a double-click
  opens. (Cmd-O opens in the list too.)
- The "Reading..." spinner shows in the contact sheet too.
- Scrolling: each thumbnail is now scaled once, in the background, to the tile's exact pixel
  size and drawn 1:1. Before, every tile was re-scaled at the highest quality each time it was
  drawn - and macOS draws a screen ahead while scrolling, hence the stutter every screenful.
- Short Report: SHEET line (draw passes, how many took longer than one frame, slowest).

Test checklist (2 minutes):
[ ] 1  Scroll a loaded contact sheet up and down: no stutter at the start or every screenful.
[ ] 2  Return on a tile: rename; Cmd-O: opens.
[ ] 3  Open a big folder on the share in the sheet: spinner + "Reading...".
[ ] 4  Short Report: SHEET line ("over 16 ms" should be a small number).


## 0.7.0 — contact sheet

- Every window can show its folder as a list or as a contact sheet: the two buttons next to
  the arrows, View > as List (Cmd-1) / as Contact Sheet (Cmd-2). New windows open the way you
  last chose. Space on a folder opens it in the contact sheet (from the list too).
- Tiles: thumbnail, name, extensions ("CR3+JPG+XMP": one tile per set, like the list). Slider in
  the status bar sets the size (80-400), for all windows.
- Thumbnails are made in the background for the tiles on screen first, then a screen ahead;
  tiles scrolled away are dropped from the queue. RAW: the preview embedded by the camera (a
  small part of the file, not a full read); a set uses its JPG. Kept in memory and on the local
  disk (~/Library/Caches/PhotoLab2/thumbs, capped at 3 GB), so a folder seen before shows at
  once. A changed file gets a new thumbnail.
- In the sheet: click / Cmd-click / Shift-click, arrows (Shift extends), Cmd-A, type a letter,
  Return or double-click opens, M renames, Backspace trashes, Cmd-C / Cmd-V / Cmd-D, drag out
  (whole sets) and drop in (on a folder tile: into it), right-click menu.
- Settings: "dropped on the app icon open in the contact sheet".
- Short Report: THUMBS line (made, average and slowest ms, from cache).
- Not yet: preview window and Quick Look on Space (0.8), stars / colour labels (0.8), tabs,
  rubber-band selection, Finder tags in the sheet.

Test checklist (5 minutes, use a share folder with RAW+JPG sets):
[ ] 1  Cmd-2: tiles; thumbnails fill in from the top; scroll fast: the visible ones come first.
[ ] 2  Leave and come back to the folder: thumbnails appear at once (disk cache).
[ ] 3  Slider: tiles resize smoothly.
[ ] 4  Arrows, Shift-arrows, Return opens, M renames a set, Backspace trashes (+ Cmd-Z).
[ ] 5  Drag a tile to Finder (all files of the set arrive); drop a file on a folder tile.
[ ] 6  In the list, Space on a folder: contact sheet of that folder.
[ ] 7  Short Report: THUMBS line - how fast on the share?


## 0.6.1 — Network, menu bar clicks reversed

- Sidebar > Network (also Go > Network / Connect to Server, Cmd-K, and in the menu bar icon):
  file servers announced on the network (SMB, AFP), an address field (smb://server/share or just
  a server name) and recent servers. Connecting uses macOS's own sign-in dialog and keychain;
  the mounted share opens in PhotoLab.
- Menu bar icon: a place opens in a new window; Option-click uses the front window.

Test checklist (2 minutes):
[ ] 1  Sidebar > Network: servers listed (those that announce themselves); double-click one or
       type an address + Return: sign-in (if needed), then the share opens in the window.
[ ] 2  Menu bar icon > a favorite: new window. Option + favorite: the front window goes there.


## 0.6.0 — menu bar icon, editable sidebar, Dock drops

- Menu bar icon (top right, always there while PhotoLab runs): Favorites and Volumes, like the
  sidebar. A place opens in the front window; Option-click opens a new window. Also New Window
  and Quit. FTP will join it later.
- PhotoLab keeps running when the last window closes (the menu bar icon stays). Quit with
  Cmd-Q or from the icon. Clicking the Dock icon with no window open opens one.
- Sidebar Favorites are yours now: drag folders in (from the list or Finder), drag them to
  reorder, right-click > Remove from Sidebar / Open in New Window / Show in Finder. Folders in
  the list: right-click > Add to Sidebar (Ctrl-Cmd-T). Volumes: right-click > Eject.
- Drop folders or files on the Dock icon (or Finder > Open With > PhotoLab): a folder opens in a
  new window; files open their folder in a new window with them selected. (A setting for
  "open in the contact sheet" comes with the contact sheet.)
- Ext column 10 px wider (NEF+JPG+XMP fits); Kind hidden by default (header right-click shows it).
- Fixed: several places asked the disk on the main thread whether an item is a folder (Cmd-C,
  dragging, Show in Finder, Open, Open With) - a possible source of the short "idle" freezes on
  slow shares.

Test checklist (4 minutes):
[ ] 1  Menu bar icon: Favorites + Volumes; pick one: the front window goes there; Option-pick:
       a new window.
[ ] 2  Close all windows: PhotoLab stays (icon still there). Click the Dock icon: a window.
[ ] 3  Drag a folder from Finder into the sidebar Favorites; drag it up; right-click > Remove.
[ ] 4  Drag a folder and then a file from Finder onto the Dock icon: new windows, file selected.
[ ] 5  A NEF+JPG+XMP row: Ext fits. Kind column hidden (first launch of this version only if
       you never changed the columns).
[ ] 6  Short Report: FREEZE count on the share compared with before.


## 0.5.1 — live tags, tag dots in the menu, nearest-name jump

- Long names truncate in the middle again (0.5.0 wrapped them onto a second line).
- Tags update by themselves:
  - changes made on this Mac (Finder, other apps), on local disks and on shares: at once,
    through macOS file events (FSEvents) for the folders on screen - no polling;
  - changes made from another Mac on a share (macOS does not report those): checked every 5 s,
    only for rows on screen, only while the window is visible, one stat per row (usually from
    the SMB client's cache) and a tag read only where the file's change time moved; the next
    check is skipped while one is still running.
- The context menu has Finder's row of colour dots instead of a Tags submenu: tick = all
  selected files have it, dash = some do; hovering shows + (adds) or x (removes).
- A click on a colour decides from the files themselves (not from what the menu showed), and
  a set row now shows and changes the tags of all its files. Tag memory no longer expires after
  2 minutes (the cause of the unchecked colour you saw).
- Type-select: a letter with no match jumps to the nearest name ("z" in a, f, j goes to j).

Test checklist (3 minutes):
[ ] 1  A long name in a narrow Name column: "Long...name.CR3" on one line.
[ ] 2  Tag a file red in Finder: the dot appears in PhotoLab within a second (local and share).
[ ] 3  Right-click: colour dots row; hover shows + / x; click: tagged; Cmd-Z: gone.
[ ] 4  Leave a tagged file 3+ minutes, right-click: its colour is ticked.
[ ] 5  In a folder with a, f, j: press z -> j.
[ ] 6  (Optional, two Macs) tag a file on the share from the other Mac: dot appears within ~5 s.


## 0.5.0 — Finder tags, totals, type-select cycling

- Finder tags in the list: coloured dots after the name, like Finder. Read in the background,
  only for rows on screen (one small request per file on a share), so big folders stay fast.
  Re-read when the folder is (Cmd-R, or a change is seen).
- Right-click > Tags: the seven Finder colours; a tick when every selected file has it, a dash
  when some do. Choosing one adds it to all selected files (whole sets), or removes it when all
  have it. Other tags (names without colour) are kept. Cmd-Z undoes, Cmd-Shift-Z redoes.
  Copies keep their tags.
- Status bar: "7 items (1 set, 9 total)" - rows, sets, and files counting every set member.
- Type-select cycles: pressing the same letter again goes to the next name starting with it.
- Tooltip on a folder shows its item count when it has been listed (expanded or visited).
- (XMP colour labels are separate and come with the contact sheet.)

Test checklist (3 minutes):
[ ] 1  A folder with Finder-tagged files: dots after the names (compare with Finder).
[ ] 2  Right-click a set row > Tags > Red: Finder shows Red on all three files. Cmd-Z: gone.
[ ] 3  Select two files, one red: Tags menu shows a dash at Red; choose Red: both red.
[ ] 4  Press "c" three times: the third name starting with c is selected.
[ ] 5  Status bar on a folder with sets: "N items (S sets, T total)".


## 0.4.3 — path bar: Paste Into, Open in New Window

- Right-click any folder in the path bar: Paste Into (copies the clipboard's files there),
  Move Items Into, Open in New Window - next to Copy Path / Copy Full Path.

Test checklist (1 minute):
[ ] 1  Cmd-C a file, right-click a parent folder in the path bar > Paste Into: copied there.


## 0.4.2 — filter bar

- Cmd-F (Edit > Filter...) opens a filter field above the list. Typing keeps only rows whose
  name contains the text (any case; a set matches by any of its files). Expanded folders stay
  open and are filtered too. Down arrow or Return jumps to the list; Esc clears and closes it.
  Going to another folder clears the filter. The status bar shows the active filter.

Test checklist (1 minute):
[ ] 1  Cmd-F, type part of a file name: only matching rows; expanded folders filtered too.
[ ] 2  Down arrow: into the list. Cmd-F, Esc: everything back, expansion unchanged.


## 0.4.1 — Finder actions, columns, folders only

- Right-click: Open With (default app first, Other...), Open in New Window (folders), Show in
  Finder, Get Info, Eject (volumes). Same in the File menu: Open in New Window Cmd-Option-Down,
  Show in Finder Cmd-Shift-R, Get Info Cmd-I, Eject. Cmd-double-click a folder: new window.
- Get Info asks once for permission to control Finder (macOS asks, like the folder prompt).
- Eject: windows showing the volume move to /Volumes first.
- View > Show Folders Only (remembered).
- Right-click the column header to hide or show Ext / Date Modified / Size / Kind (remembered).
- Status bar counts every row on screen, expanded folders included, and how many are sets.
- Cmd-/ refreshes too (PhotoLab 1's key).
- Tooltips: a file's full path; a set row lists its files.

Test checklist (3 minutes):
[ ] 1  Right-click a JPG > Open With: apps listed, default first; one opens it.
[ ] 2  Cmd-I: Finder's info window (allow the prompt once). Cmd-Shift-R: Finder shows it.
[ ] 3  In /Volumes select a share > Eject: it disappears.
[ ] 4  Header right-click: hide Kind; new window: still hidden.
[ ] 5  View > Show Folders Only; expand a folder: status bar counts the expanded rows.


## 0.4.0 — one row per set, Ext column

- With sets on (Settings > Files, default), raw + jpg/heic + xmp with the same name are one row:
  the name without extension, and a new Ext column right after Name: "CR3+JPG+XMP". Size is the
  whole set; Date Modified the newest member. Hover the name to see the member files.
  Ordinary files show their extension in Ext; click the Ext header to sort by it.
- Renaming a set row edits just the name; every member keeps its extension.
- Dragging a set row to Finder (or anywhere) now carries all of its files.
- Turning sets off in Settings shows every file as its own row again, at once.

Test checklist (3 minutes):
[ ] 1  A folder with RAW+JPG+XMP sets: one row each, Ext "CR3+JPG+XMP", a PSD of the same name
       is its own row.
[ ] 2  Return on a set row: only the name is selected; type a new one: all three renamed.
[ ] 3  Drag a set row to a Finder window: all three files arrive.
[ ] 4  Settings > Files off: separate rows; on again: back to one row.


## 0.3.1 — Short Report fixes

- "up N min" counts from launch (it showed 0 min: the clock started when the report opened).
- Freezes during copying, dragging and the clipboard are now named in the FREEZE line
  (copy, drag, clipboard) instead of "idle", so the 0.3 s stalls can be found.

Test checklist (1 minute): use PhotoLab for a few minutes with some copies and drags, then
Short Report: "up" shows the real minutes; FREEZE names what it was during.


## 0.3.0 — copy, paste, drag and drop, duplicate

- Cmd-C copies the selected files (with their whole set) to the clipboard; they paste in PhotoLab
  and in Finder. Cmd-V pastes (copies) into the folder of the selection, or into the window's
  folder. Cmd-Option-V moves them there instead (Finder's "Move Items Here"). Cmd-D duplicates
  ("IMG_1 copy.CR3", a set stays a set). Also in the right-click menu and the Edit / File menus.
- Drag and drop: drag rows to another folder, window or Finder; drop on a folder row (into it) or
  anywhere else (into the folder shown). Like Finder: moves on the same volume, copies to another
  one; hold Option to copy, Command to move. Drops from Finder work too.
- Sets travel whole: dropping or pasting a RAW brings its JPG and XMP.
- Never overwrites. A taken name asks once: Keep Both ("IMG_1 2.CR3", the whole set gets the same
  number), Skip, or Stop. There is no Replace.
- Safe copies: each item is written under a hidden name and only gets its real name when every
  file in it is complete and the same size as the original, and the original did not change
  meanwhile. Stop, a crash or a pulled cable never leave half-copied files under real names;
  the next launch removes the hidden leftovers and says so.
- Moves on one volume are instant renames. Moves to another volume copy, verify, and only then
  remove the originals - and only the ones that did not change during the move.
- Progress window (appears for copies longer than 0.6 s): bar, files, bytes, MB/s, Stop.
- Undo: copy (the copies go to the Trash; on a share, after the delete warning), move on one
  volume (moved back). A move to another volume can't be undone.
- Short Report: new COPY line (jobs, files, MB, MB/s per local/share, failures). Warnings the
  self-test causes on purpose (its own test delete, simulated stops) no longer count in CODES -
  the W-OPS-2 in your 0.2.1 report was most likely the self-test, not your share delete.

Test checklist (5 minutes; scratch folders, one local, one on a share):
[ ] 1  Select a RAW with JPG+XMP, Cmd-C, click into another folder, Cmd-V: all three copied.
[ ] 2  Cmd-V again: the Keep Both / Skip / Stop question. Keep Both: "... 2" for all three.
[ ] 3  Cmd-Z: the copies go away (on a share: the delete warning first).
[ ] 4  Drag a folder of a few GB from local to a share: progress window, MB/s. Press Stop:
       nothing named like the folder is left on the share.
[ ] 5  Drag a file within one share to a subfolder: moved at once. Cmd-Z: back.
[ ] 6  Option-drag: copies instead. Cmd-D on a file: "name copy".
[ ] 7  Short Report: COPY line shows the share MB/s; CODES has no E-OPS.

## 0.2.1 — delete on shares without a Trash

- On a share with no Trash, Move to Trash now asks, like Finder: "This share has no Trash. The items
  will be deleted for good. You can't undo this action." Delete / Cancel (Return does NOT delete;
  Esc cancels). Each deleted item is logged (W-OPS-2). Local disks still use the Trash and Cmd-Z.
- The self-test's simulated interrupted rename no longer shows as W-OPS-1 in the Short Report.

Test checklist (2 minutes, scratch files on a share):
[ ] 1  Backspace on a file on a share: the warning appears. Cancel: the file stays.
[ ] 2  Again, click Delete: it is gone. Same with a RAW set: the whole set is listed and deleted.
[ ] 3  Short Report: CODES shows W-OPS-2 per deleted item, no W-OPS-1.

## 0.2.0 — rename, new folder, Trash, undo (first release that changes files)

- Rename: Return or M (M right after typing other letters is still type-to-select). The name
  without its extension is selected; Esc cancels. Cmd-E, Cmd-Down and double-click open.
- Sets (Settings > Files, on by default): raw + jpg/jpeg/heic + xmp/acr with the same name rename
  and go to the Trash together, exactly PhotoLab 1's grouping (tif/psd/png never join a set).
  Changing the extension while renaming renames only that one file.
- Never overwrites: a name already in use refuses the whole rename and changes nothing. A set is
  renamed all-or-nothing; if one file fails, the others are put back.
- Move to Trash: Cmd-Backspace, Backspace or Delete, at once. Nothing is ever deleted permanently;
  if a share has no Trash the items stay where they are and PhotoLab says so.
- Undo / Redo (Cmd-Z / Cmd-Shift-Z): rename, Move to Trash (puts back), New Folder.
- New Folder: Cmd-Shift-N, starts renaming it.
- Right-click an item: Open, Rename, Copy Path, New Folder, Move to Trash.
- Crash safety: a multi-file rename is journaled; if PhotoLab stops in the middle, the next launch
  gives the files their old names back and says so.
- App Nap is off for PhotoLab, so folder polling keeps its timing in the background (and the
  occasional 0.26 s "idle" freeze was most likely the Mac napping the app).

Test checklist (5 minutes) - please use a scratch folder first, then a share:
[ ] 1  Rename a RAW that has a JPG and XMP: all three get the new name. Cmd-Z: all three back.
[ ] 2  Rename onto a name that exists: refused, nothing changed.
[ ] 3  Settings > Files off: rename the RAW alone. Turn it back on.
[ ] 4  Backspace on a RAW of a set: the set goes to the Trash (the PSD stays). Cmd-Z: back.
[ ] 5  On a share: Backspace. Moved to the share's Trash, or a message that it has none?
[ ] 6  Cmd-Shift-N: "untitled folder" appears in rename mode. Type a name, Return.
[ ] 7  Help -> Run Self-Test (new ops-* lines) and Short Report.

## 0.1.6 — spinner on enter, Computer, copy paths

- Fixed: no spinner (and no "Empty folder" text) in the list - they were inside the list's scroll
  view and got drawn over. They now float above the list, centred.
- Fixed: Cmd-Option-S toggles the sidebar (caught before the menu).
- Path bar below the list moves only the path; the Back/Forward/Up/Sidebar buttons stay on top.
- Sidebar button is an icon.
- "/" is called Computer; in the path bar it is the computer icon alone.
- Edit > Copy Path (Cmd-Option-C): paths of the selected items, one per line (the folder itself
  when nothing is selected).
- Right-click a path bar item: Copy Path (up to that item) / Copy Full Path.
- Short Report is longer: what the app was doing during freezes, folders served from memory,
  watcher events, slow icon loads.

Test checklist (4 minutes):
[ ] 1  Enter a slow share folder: spinner + "Reading..." in the middle of the list.
[ ] 2  Cmd-Option-S toggles the sidebar.
[ ] 3  Settings: path bar below -> buttons stay on top, path moves under the list.
[ ] 4  Cmd-Option-C on two selected files, paste into a text editor: two paths.
       Right-click a path bar item: both copy options.
[ ] 5  Help -> Short Report (now ~13 lines).

## 0.1.5 — expand loop fixed, sidebar and path bar options

- Fixed: expanding a folder could flicker endlessly and rows slid over each other (0.1.4). Cause:
  refreshing an open folder's rows makes macOS announce "expanding" again, which PhotoLab answered
  with a new listing, forever. Expansions caused by PhotoLab itself are now ignored.
- Path bar shows the whole chain from / (/ > Volumes > Share > ...); click any level. Cmd-Up goes all
  the way to /. The start-up disk is called "/" everywhere (no invented "Macintosh HD").
- /Volumes is always shown in /, although macOS marks it hidden.
- Sidebar: hidden by default; Sidebar button and Cmd-Option-S toggle it; 160 px by default, snaps to
  160 when dragged near it, width remembered; the last window closed decides the state at next launch.
- PhotoLab > Settings (Cmd-,): "Path bar below the list".
- The Name column always takes the free width; other columns keep their size. Resized widths last
  until the window closes; new windows start from the defaults.

Test checklist (4 minutes):
[ ] 1  Expand folders quickly, several in a row, on a share: no flicker, no sliding rows.
[ ] 2  Click "/" in the path bar, and press Cmd-Up repeatedly from deep in a share: Volumes is listed in /.
[ ] 3  Sidebar: Cmd-Option-S and the button; drag it near 160 (snaps); quit with it shown, relaunch.
[ ] 4  Settings: path bar below. Resize the window: only the Name column grows.
[ ] 5  Help -> Short Report.

## 0.1.4 — expandable list

- Folders in the list have disclosure triangles (click, or Right/Left arrow; Option-click a
  triangle is Finder's "expand all" and is not supported yet). Double-click a folder to go into it.
- Expanding a folder that takes longer than 0.15 s shows a "Loading..." row with a small spinner
  directly under it.
- Expanded folders stay open when the list is re-read, and each one is watched: changes inside
  an expanded folder update just that folder. Cmd-R re-reads the folder and every expanded one.
- Diagnostics for the ~0.3 s freeze seen in every session: slow icon loads are logged.

Test checklist (4 minutes):
[ ] 1  On a share, expand a few folders, including a slow one: "Loading..." row with spinner, then
       its contents. Expand a folder inside an expanded folder.
[ ] 2  Have someone add a file inside an expanded folder: it appears within ~5 s, nothing collapses.
[ ] 3  Sort by another column with folders expanded: they stay expanded, sorted inside too.
[ ] 4  Double-click an expanded folder's subfolder: the window goes into it.
[ ] 5  Help -> Short Report: type it back.

## 0.1.3 — empty-folder safety net, spinners

- A bulk listing that comes back empty is checked once with readdir; if readdir finds items they
  are shown and W-LIST-3 is logged (appears in the Short Report CODES line).
- Empty listings are never remembered, so revisiting a folder always reads it again.
- A folder made only of hidden items now says how many there are.
- Spinners after 0.15 s: big one in the list when entering a slow folder, small one in the status
  line while the folder on screen is re-read.
- Short Report LIST lines add the item count of the slowest folder and how many were empty.

Test checklist (2 minutes):
[ ] 1  Go back to the folder that showed 0 items. Does it list now? What does the status line say?
[ ] 2  Enter a slow share folder: a spinner shows until the list appears.
[ ] 3  Help -> Short Report: type the LIST share and CODES lines.

## 0.1.2 — bulk listing fixed for folders on SMB and HFS+

- Cause found from the 0.1.1 log: for folders, smbfs (and HFS+ on 10.13) leave out the 8-byte size
  field, so the record is 112 bytes, not 116. That is valid; PhotoLab wrongly called it broken.
  Shares now list in bulk. The three records from the lab's servers are permanent self-test cases.
- Help -> Short Report: ~8 lines, no paths or names - safe to retype from an air-gapped Mac.
- Self-test results open in a normal window (the old modal box was logged as a 35-second FREEZE).
- The freeze watchdog no longer mistakes an open menu for a freeze.
- "brain exited with status 15" was PhotoLab stopping its own test brain; it is no longer a warning.

Test checklist (3 minutes, one of the Intel Macs is enough):
[ ] 1  Browse a few SMB folders, including a share's top folder. Status line should say "bulk".
[ ] 2  Help -> Run Self-Test (shares mounted): listing-network-shares and listing-smb-records OK.
[ ] 3  Help -> Short Report: type those lines back to me.

## 0.1.1 — bulk listing on shares

- A broken bulk-listing record no longer switches fast listing off for the whole session. An odd
  field in one record now only means that one item is looked up on its own; a broken record
  structure re-reads that folder the slow way; only 3 broken folders on the SAME volume switch
  bulk off for that volume (this session). Local disks are never affected by a share.
- The first odd record per volume is logged in full (W-LIST-2: reason, file system, raw bytes).
- Self-test forces bulk for real, and now also compares both methods on the top folder of each
  mounted network share (differences there are WARN, not FAIL).
- The status line says how a folder was listed: "bulk", "bulk+2" (2 items looked up on their own),
  or "readdir (bulk record broken)".
- Logs and self-test show the real macOS version instead of "10.16".

Test checklist (3 minutes, the same two Intel Macs):
[ ] 1  Browse the same SMB folders as last time. Status line: does it say "bulk", "bulk+N" or
       "readdir (bulk record broken)"?
[ ] 2  Browse a local folder afterwards: it must still say "bulk".
[ ] 3  With your shares mounted: Help -> Run Self-Test. Send me the listing-network-shares line.
[ ] 4  Help -> Save Report..., attach it (the W-LIST-2 lines tell me exactly what the server sends).

## 0.1.0 — Phase 1a: read-only browser

A Finder-like browser that only reads: it cannot change, move or delete anything yet.

Test checklist (5 minutes; the 10.13 Mac plus one newer Mac, at least one test on a busy share):
[ ] 1  Open PhotoLab. A browser window opens at the folder you used last (first time: your home).
[ ] 2  Sidebar: click a share under VOLUMES. The list fills; the status line shows the item count
       and how long the listing took (e.g. "bulk 35 ms").
[ ] 3  Double-click folders to go in; Cmd-Up, Cmd-[ and Cmd-] (or the Back/Forward/Up buttons and the
       path bar) to move around. Going up selects the folder you came from.
[ ] 4  On a share, have someone (or Finder) add, rename and delete a file in the folder you are
       looking at. The list updates by itself within ~5 seconds.
[ ] 5  Go back to a folder you just visited: it appears instantly (status says "from memory").
[ ] 6  Cmd-Shift-. shows/hides hidden files. Click column headers to sort. Type a name to jump to it.
[ ] 7  Double-click a file: it opens in its usual app.
[ ] 8  Unplug the network or eject a share while browsing: no beachball; the window says what happened.
[ ] 9  Help -> Run Self-Test: all OK. If anything is slow or wrong: Help -> Save Report..., attach it.
       (Lines starting with FREEZE in the log name any moment the window hung.)

## 0.0.1 — Phase 0 skeleton (toolchain proof)

What it is: an empty window that starts the Python brain and shows whether it answered.
Nothing in it touches your files.

Test checklist (5 minutes, on each of: the 10.13 Mac, an Intel Mac on 11+, an Apple Silicon Mac):
[ ] 1  Open PhotoLab2.dmg, drag PhotoLab to Applications, open it (first time: right-click → Open,
       or System Settings → Privacy & Security → Open Anyway).
[ ] 2  The window says "Brain: connected (Python 3.x)" within a few seconds.
[ ] 3  Help → Run Self-Test: every line says OK.
[ ] 4  Apple Silicon only: Activity Monitor → PhotoLab → Kind column says "Apple", not "Intel".
[ ] 5  If anything fails: Help → Save Report…, attach the zip in the chat.
