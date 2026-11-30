# PhotoLab - Plan

Living document. Every session reads this first. Decisions change only through the Decision Log
at the bottom (date, what, why).

## 1. What we are building

A native macOS photo-lab browser for a post-production lab working on busy SMB shares: a very fast
file browser + contact sheet + preview + metadata tools, with lab tools (ingest, stationery,
search, AI culling, shared cache between machines). It replaces PhotoLab 1 (Python + PyQt5).

**Since 2026-11-27 the code base is Find 0.18.16**, a coworker's Swift/AppKit app (file browser
with tabs and split panes, photography mode / contact sheet, IPTC metadata editor and templates,
verified metadata writes through a bundled ExifTool, search and index, FTP, batch rename, copy
queue, themes, safety self-check). It is renamed PhotoLab and becomes the one codebase. What
PhotoLab 1 and PhotoLab 2 (this repo's own app up to 0.9.2, branch `archive/pl2-0.9.2`) do better
or more economically is ported into it, feature by feature (section 4).

## 2. Hard requirements

| # | Requirement | Consequence |
|---|---|---|
| R1 | macOS 10.13 -> current, Intel and Apple Silicon | AppKit only, GCD/OperationQueue; universal binary: x86_64 >= 10.13, arm64 >= 11.0 (Find was Intel-only) |
| R2 | Upgrade path = "run this .sh instead of that one" | `build-legacy.sh` (Xcode 26, 10.13) / `build-modern.sh` (Xcode 27+, 12.0); both in CI |
| R3 | Built and tested by CI only | GitHub Actions (public repo: free): Apple Silicon (native + Rosetta), native Intel, modern profile. Modern Swift (5 mode); Find's Swift 4.1 shims may stay but need not be kept |
| R4 | Frugal with network IO; never freeze on a slow share | Main thread never touches a share; bulk listing; reads per file measured (PL2: ~2.6/file) |
| R5 | Never lose or damage user files | Find's safety design + the rules decided in section 5 |
| R6 | Air-gapped lab Macs | Diagnostics fit a short, path-free report the user can retype |

## 3. Architecture (Find's, extended)

Find: one process, AppKit. `Sources/Core` (logic, much of it Linux-testable), `Sources/Darwin`
(macOS primitives: BulkLister, DarwinPlatform - the only file-changing primitives -, ExifToolServer,
ImageMeta), `Sources/App` (UI). Self-tests: `--selfcheck` (57+ safety checks), `--searchtest`,
`--indextest`, `--phototest`, run by CI on every build.

Decided 2026-11-28 (user + Claude, after reviewing the face tool): **no Python "brain"**. The app,
the lab network (sync, server mode) and the face engine are Swift. Python stays where it is the
right tool: as a **plugin** language for the user's existing tools (section 9) and for one-time
tools (face database migration, merging a road database back home). The old brain package in
`brain/` is not wired in; it is kept until the plugin SDK replaces it.

## 4. Porting plan (Find + the best of PhotoLab 1 and 2)

Each item: verify Find's version first (keep it if it is as good), else port.

| # | Item | From | State |
|---|---|---|---|
| P1 | Bulk listing: 108-byte SMB folder records; fallback per folder, per volume after 3 | PL2 | done 1.0.0-alpha.2 |
| P2 | Read economy: one shared reader per file (FileReads), 256 KB first read, embedded JPEG in one request; READS/THUMBS figures | PL2 | done 1.0.0-alpha.3 (Find read the full-size preview for every thumbnail; ImageIO, facts, inspector and PDF now read through the shared reader; reads/file in the network I/O log's MINUTE lines) |
| P3 | Thumbnail sources by type: Nikon maker-note preview, camera-JPEG MPF previews, Photoshop thumbnail resource (PSD/TIFF/JPEG), PDF page 1, Quick Look on a slow lane, background track for the whole folder | PL2 | alpha.3: sources + PDF page 1 + thumbnails kept on disk (Caches/PhotoLab/Thumbs, 1 GB). Todo: Quick Look slow lane, background track for the whole folder |
| P4 | Contact sheet tiles as CALayers (GPU scrolling, no redraw) | PL2 | done alpha.7 (Find's ready-drawn cells kept as the caption bitmaps; the picture is its own layer; the view draws nothing while scrolling) |
| P5 | Preview for culling: zoom intent + pan memory between shots and Z in/out, final size probed from the header, Decode Full Image, selection-rest delay, documents in-window | PL2 + PL1 | done alpha.3 + alpha.8 (zoom canvas, pan memory, final size, delay, stars/colour in the caption, D = Decode Full RAW); mixed folders: Find's window already shows PDFs, text, audio/video and Quick Look documents as you arrow |
| P6 | Sets as one row + Ext column; set-aware rename/copy/trash; set rows drag whole sets | PL1 + PL2 | done alpha.8 in the list view (FileSets, Ext column, set-aware commands/rename/drag/metadata, status counts, T-PHOTO-48); thumbnail views keep Find's RAW+JPEG twins |
| P7 | Finder tags: live updates (FSEvents, light on-screen check on shares), dots, inline menu row | PL2 | done alpha.3 (TagCache: ctime per item, FSEvents per list folder, 5 s check of rows on screen on shares, list and contact sheet; removed tags now update too) |
| P8 | Menu bar icon (Favorites, Volumes, Network), app stays open, Dock drops, editable favourites | PL2 | done alpha.3 (menu bar icon with Favorites/Devices/Network/Servers, Option = front window; Dock / Open With drops, list or contact sheet; Find already stays open and has editable favourites) |
| P9 | Freeze watchdog (labelled activities) + Short Report for the air-gapped Macs | PL2 | alpha.3: Find's StallWatch kept (BEACHBALL lines); Help > Short Report (to Retype): version, READS, STALLS, thumbs on disk - no paths |
| P10 | Type-select cycling and nearest name | PL2 | done alpha.3 (same letter cycles, no match = nearest name, Space inside a typed name) |
| P11 | XMP:ColorClass master, xmp:Label kept in step | decision 2026-11-26 | done alpha.3 (both writers: ExifTool and Find's in-place XMP; Label = Red/Orange/Yellow/Green/Blue/Purple/Cyan/Gray for classes 1-8; T-PHOTO-45) |
| P12 | (was: brain) shared cache, ingest, AI, Goodbye Drill | PL2 plan / PL1 | ingest done alpha.21 in Swift (IngestEngine, File > Ingest Cmd-G: card/folder, destination + backup, folder/rename variables with run/shot {seqn}, metadata template on the copies, skip ingested, eject; T-PHOTO-57). Brain, shared cache, AI: later |
| P20 | Lab network 1: local databases per Mac, change log, sync between PhotoLabs on the subnet (section 7) | user + PL1 asset_sync | todo (next after the face engine spike) |
| P21 | Lab network 2: server mode on the Mac that hosts the drive (section 7) | user + PL1 server_mode | todo |
| P22 | Faces: native engine (onnxruntime C API, buffalo_l), Identify from Screen / Camera, faces on the preview, review, Auto Tag, FaceGrabber, sorter, database manager; migration tool (section 8) | user's face tool | spike 2026-11-29 (tools/facespike, own CI job): Swift + onnxruntime C API (NuGet 1.8.1 x86_64, minos 10.12; 1.16.3 arm64) finds the same 6 faces as the face tool's code with vectors 0.9995 alike, on arm64 and x86_64 (Rosetta). **Runs on a real 10.13.6 Mac** (onnxruntime 1.8.1, Swift runtime embedded): detect 0.33 s, recognise 0.95 s, models 1.3 s at 1600 px ; alpha.27: engine in the app (FaceEngine, Vendor/ORTGlue, tools/fetch_onnxruntime.sh), face database (FaceDB; SQLite since alpha.29, .plfaces for exchange), Identify from Screen / in Picture, naming, import/export, migration tool (tools/facedb_migrate), --facetest; alpha.29: SQLite; alpha.34: the face tool's window (FaceWindow: three columns + filmstrip and queue with Stop for several pictures), Identify Faces in Selected Pictures (menu + right-click), Identify Full Screen, Save Grabs; alpha.37: 1k3d68 + genderage (eyes, pose, bogus-face check, gender/age; CI compares with the face tool's code), names by all its rules, Database Manager (the face tool's), Auto Tag, Sort by Person, FaceGrabber, Find a Person, Identify from Camera; 1.0.0-alpha.53: faces and names on the preview (PreviewFaces: the preview's own picture, no extra reads, remembered per file), Review Unknown Faces (FaceClustering < 0.45, named once per person, optional Persons Shown). Next: P20 sync |
| P23 | Plugins: separate programs added per Mac, behind a versioned protocol; Plugins grid + menu (section 9) | user | alpha.54: host, grid, menu, Add/Remove, Turnover QC; alpha.55: File Router; alpha.56: BinderDrop |
| P24 | Culling / Goodbye Drill: closed eyes, pose, sharpness, exposure, expressions; rules the user sets | user | alpha.45: unusual-for-that-person (landmark mouth geometry + CLIP, per person in the job), saved trainings (Goodbye folder, Teach from the right-click menu), whole-job judgement. alpha.37: Goodbye Drill window (GoodbyeRules: closed eyes as the face tool's Tag on Ingest 0.25, only-these-people, looking away, no sharp face, exposure; colour class or list; folder, selection or Keep watching). Todo: limits measured on the lab's pictures, expressions |
| P25 | Semantic search (PL1 semantic_search / embed_service) | PL1 | todo; CLIP ViT-B/32 image encoder proven in PhotoLab (ClipEngine, clip workflow: 0.9965 vs Hugging Face on 1.8.1 x86_64 and 1.16.3 arm64; the text encoder still to export) |
| P26 | Archives server mode (query another PhotoLab's Find Anything indexes) | Justin | alpha.25: done - sidebar tick box, Bonjour + typed names, HTTP GET-only JSON (ArchiveNet / ArchiveSharing), T-ARCH-16..19; separate from P21; moves onto section 7's network module when it exists |
| P27 | The department's job tools in PhotoLab: Turnover QC and Archive Prep (TQC 2.2.3, Objective-C), File Router (1.6.0, Python), then BinderDrop (1.4.3) - ported to Swift, settings shared with the apps | user | alpha.49: Turnover QC check + window + right-click, fixes in the files (names, long paths, Supp Cats, spelling, dictionary); alpha.50: Prepare for Archive (FileOperations.embedSidecars: new version beside, read back, swap); next: Paperwork + Dashboard, Paperwork + Dashboard, File Router, BinderDrop |
| P13 | Split panes / combo window (tree + sheet + inspector + tools) | user | Find has split panes; combo window to discuss |
| P15 | Activity light + activity window (only if cheap) | user | done alpha.11 (status bar dot: orange = network, blue = local disk; event-driven from the I/O logs, max 4 updates/s, nothing runs when idle; tooltip = what PhotoLab is busy with). Activity window: later, if wanted |
| P16 | FTP: PhotoLab 1's FTP logic (ftp_client.py / ftp_tree.py - PhotoLab 2 had none) (more reliable than Find's), opened in a pane / window like any folder, every FTP pane with PhotoLab 2's read-only console at the bottom | PL2 + user | alpha.15: Find's FTP kept (it already opens in a pane like any folder; the add-server problem was not a bug) + PhotoLab 1's read-only console under every FTP pane (curl -v traffic, password masked, 2000 lines; T-SAFE-66). alpha.16: console in a split view. alpha.17: one kept-open control connection per server (FTPSession, POSIX sockets, EPSV/PASV, PL1's reconnect budget of 3) for listings and commands, curl kept for transfers and as fallback; --ftptest in CI against pyftpdlib |
| P17 | Contact sheet cells like PhotoLab 2's: configurable metadata rows under the thumbnail, clickable stars, clearer colour classes / tags (PL2 ContactSheet.swift for reference) | PL2 + user | alpha.13: PhotoLab 1's tile (contactsheet.py): name, up to 4 chosen rows (camera, lens, dimensions, size, date taken, exposure, modified), badges, clickable stars on the colour-class band. Todo if wanted: PL1's 4 action buttons, hover highlight |
| P18 | Metadata editor: PhotoLab 1's window (metadata_editor.py) with Find's fields; Supplemental Categories shown as three fields SuppCat 1/2/3 (as Photo Mechanic and PhotoLab 1); the smart field at the bottom of the window | PL1 + user | alpha.18: MetaEditWindow (follows the pane's selection, picture with zoom/pan, Prev/Next, Apply / Apply+Next / Apply+Prev, Copy/Paste/Push, carry ticks kept between sessions, smart field Append/Set, focus kept while moving on; background writes; T-PHOTO-51). Find's editor kept behind a setting. Todo with P19: {tokens} and field references in values |
| P19 | IPTC stationery (templates) after PhotoLab 1's metadata_stationery.py | PL1 + user | alpha.19: Find's Metadata Template + PhotoLab 1's per-field Replace/Prepend/Append (lists Replace/Append), named presets, tokens (MetaTemplate: TemplateSubstitutor's set + field references with loop break and note), {seq} start; tokens also in Edit Metadata; T-PHOTO-52..54 |
| A1 | Archives: Find Anything 2.x indexes (60 drives) browsable and searchable in PhotoLab, read-only, existing thumbnails; Manage Indexes dialog | user | alpha.22: virtual place /.photolab-archives shown by PhotoLab's own list/grid/preview (FileListController virtual folders, ImageMeta thumbnail hook); Find Anything 2.1.0's queries ported line for line (ArchiveIndex, ArchiveQuery); bundled SQLite 3.54.1 (FTS5 trigram) opened read-only only; --archivetest (T-ARCH-1..15) |

## 5. File-safety rules where Find and PhotoLab 2 differ (decided one by one)

| # | Situation | Find 0.18.16 | PhotoLab 2 0.9.2 | Decision |
|---|---|---|---|---|
| S1 | Name clash on copy/move | Keep Both / Skip / Replace (existing item to the Trash first) / Stop | Keep Both / Skip / Stop, never Replace | **decided 2026-11-27: Find's** (existing item to the Trash). Where there is no Trash (SMB/NFS/WebDAV): the dialog says so and its button reads "Replace (Delete Old)"; the old FILE is deleted only after the new one is in place under a "name 2" and verified; folders are never replaced there. No Undo. Done alpha.3 (T-SAFE-60..62) |
| S2 | Move to another volume | copy, verify, originals to the Trash (undoable) | copy, verify, delete originals that did not change meanwhile (not undoable) | **decided 2026-11-27:** Find's where there is a Trash; from a volume without a Trash, asked once ("Move / Copy Instead / Cancel"), then each original is deleted after its copy is verified and only if it did not change meanwhile (size + date of every file). No Undo. Done alpha.3 (T-SAFE-63..65) |
| S3 | Metadata write default | new version under a hidden name, read back and checked, then swapped; modes in Settings (default "fingerprint") | ExifTool -overwrite_original + cheap checks; verified mode opt-in (lab decision) | **decided 2026-11-28 (user): the fastest, cheapest way is the default** - in place where possible (only the metadata block is written), PhotoLab's byte check, no picture fingerprint, no flush; each can be turned back in Settings > Photography. Done alpha.12 |
| S4 | RAW rewritten with new metadata | previous version to the Trash as "NAME (before metadata edit).NEF" | (not built) | **decided 2026-11-27: no copy kept, ever** (user: "skip it always"). The new version is read back and checked, then the previous one is removed, RAWs like JPEGs. Done alpha.3 (T-PHOTO-28) |
| S5 | Where metadata goes | RAW sidecar (always kept up to date), XMP inside RAWs, IPTC in every picture; on by default | RAW + JPG + sidecar, setting for sidecar-only (lab decision) | **the same** in both (Settings 1-3 in Find = the lab decision); nothing to change |
| S6 | Conflicting values between set members | sidecar wins when newer than the file | newest MetadataDate/mtime wins, sidecar on ties, winner taken whole incl. empty fields (lab decision) | **decided 2026-11-27: the lab rule.** Done alpha.11: xmp:MetadataDate compared when both sides have one, else file dates; winner taken whole (T-PHOTO-50). Used everywhere: stars and colours shown, the inspector, and which set a write starts from (alpha.12) |
| S7 | Erasing a memory card after ingest | (none) | (PL1: erase option) | **decided 2026-11-28 (user):** offered, off by default; turning it on asks for confirmation. Only after a run where every shot was copied to every destination and checked, every metadata write worked, nothing was stopped and the card is still mounted; each file only if it is unchanged (size, date) and its copies exist; permanent (FileOperations.eraseIngested). Any problem: nothing erased, the reason in Ingest Status. Shots ingested before stay. Done alpha.23 (T-PHOTO-58, safety) |

## 6. How we work

Claude writes the code; the user tests builds on real Macs (10.13 Intel, Intel 11+, Apple
Silicon) and reports by retyping short reports. Every push runs CI; nothing is called done
until CI is green. Releases are small, each with a <= 5-minute test checklist in docs/CHANGES.md.

## 7. Lab network: sync and server mode (P20, P21)

- **Local databases on every Mac** (SQLite, in PhotoLab's own folder): thumbnail/preview cache
  index, metadata index, face database, later AI results. Never one SQLite file on a share
  written by several Macs (SMB locking is not reliable).
- **Changes are records in a log** on the Mac that made them: (origin Mac id, sequence number,
  hybrid logical clock, table, key, fields). Peers pull each other's new records every few
  seconds (and right away when told something changed); everything converges within a minute.
  Newest change wins per field (hybrid logical clock: wrong Mac clocks do not reorder changes).
- **Finding peers**: Bonjour (dns_sd / NetService, 10.13+; no Network.framework). Transport: TCP,
  POSIX sockets, length-prefixed JSON frames (docs/PROTOCOL.md). Every Mac says its protocol
  version; incompatible peers are listed, not used.
- **Pairing**: a lab code entered once per Mac; peers prove they know it (HMAC challenge) before
  anything is exchanged. Nothing answers on the network without it.
- **Server mode** (a switch on the Mac that hosts the drive): it watches the drive with local
  FSEvents and tells clients what changed; it makes thumbnails and previews and does metadata
  reads and writes locally when a client asks (through FileOperations, the same checked writer),
  and returns only the result. Clients map their share to the server's local path (volume UUID /
  share name) and ask it first; no answer within the timeout -> they do it themselves over the
  share, as today. A resource setting caps the server's work for others ("use everything", 50%,
  25%) and runs it below the person at the keyboard.
- **Serverless** = nobody has the switch on; peers still share caches and database changes.
- Shared networking pieces (discovery, pairing, framing) are one module, so Justin's archives
  server (P26) can use the same ones instead of a second network stack.

## 8. Faces (P22)

- **Engine in Swift**: onnxruntime's C API, loaded at run time; 1.8.1 for x86_64 (it runs on
  10.13, proven by the face tool), a newer one for arm64 (11+), both asked for the 1.8 API
  version. CPU only by default (the CoreML provider is the suspect for the garbled results the
  face tool had on Apple Silicon); CoreML becomes a setting only after it matches the CPU.
- **Models**: InsightFace buffalo_l (SCRFD detection, 106 2D and 68 3D landmarks, gender/age,
  ArcFace w600k_r50), never in the repo. The face tool's pipeline is the reference: the Swift
  engine must find the same faces and near-identical vectors (checked against Python output).
- **Thresholds**: the face tool's tuned values are the defaults (match < 0.64 cosine distance,
  detection score rules, 2D/3D eye check, eyes open > 0.262 / squint > 0.24). New: a margin over
  the second-best person. Anything changed only after measuring on the user's data.
- **Improvements over the face tool**: detect on a reduced picture, recognise from a
  full-resolution crop (small faces in group shots); every stored face keeps where it came from,
  who added / confirmed it and when (bad ones can be removed); no 30-face cap; unknown faces of a
  job grouped so a person is named once; plain comparison with Accelerate (no FAISS at this size).
- **Database**: the same tables at home and on the road. people (id, name, dates, deleted), faces
  (id, person id, vector, model, source, box, scores, added by / at, confirmed), changes (for sync
  and for merging back home). Road: SQLite file per Mac, synced between PhotoLabs on the subnet
  (section 7). Home: a SQL server table set the sysadmin creates from the SQL file the migration
  tool writes; merging a road file back home is a small Python tool at first.
- **Migration**: a one-time Python tool reads the face tool's `facerecognition` table (or a pickle
  / SQLite export) and writes a road file plus a SQL file for the new tables.
- **Features**: Identify from Screen (hotkey + menu bar; macOS's own area selection, Screen
  Recording permission on 10.15+), Identify from Camera (AVFoundation), faces and names on the
  preview, review of unknowns, Auto Tag (Persons Shown through the checked writer; reference
  folder of named faces), FaceGrabber, sorter, search for a person, database manager (rename,
  merge, delete, backup). The face tool's Swapper is not carried over.

## 9. Plugins (P23)

- A plugin is a separate program (a `.photolabplugin` bundle: Contents/MacOS/<program>,
  Contents/Resources/plugin.json + its resources) that a Mac adds or not, as the user needs
  (user, 2026-11-30). The disk image carries the plugins in its Plugins folder; Plugins > Add
  Plugin copies one into PhotoLab's own Plugins folder; Remove moves it to the Trash.
- PhotoLab starts the plugin and speaks JSON lines on its stdin/stdout (docs/PROTOCOL.md 2).
  The plugin shows its own window (no Dock icon); PhotoLab's windows stay usable.
- Plugins never change files: reading is theirs, every change (rename, metadata, embedding,
  Trash, permanent delete on a volume without a Trash) is a host request carried out by
  PhotoLab through FileOperations (rule 3). Permanent deletes are asked by PhotoLab itself.
- Compatibility: the protocol is versioned; a newer PhotoLab keeps answering every version in
  PluginProtocol.supported, so a plugin keeps working without being rebuilt for each PhotoLab.
- Every call has a timeout; a plugin that is missing, crashes or hangs never stops PhotoLab.
- UI: the Plugins icon at the bottom left of a window (a rounded box holding four boxes) opens a
  grid of the added plugins in the style of the Dock's stacks; the menu bar has a Plugins menu.
  Both have Add Plugin and Remove Plugin. Plugins have no right-click items (user).
- Plugins (Swift, built by CI with Sources/PluginKit): Turnover QC (alpha.53), File Router,
  BinderDrop. Python or other languages later, same protocol.

## Decision Log

- 2026-11-25 - Swift/AppKit app + optional Python helper ("brain"); no Qt; no embedded Python.
- 2026-11-25 - Universal build; x86_64 >= 10.13, arm64 >= 11.0; legacy/modern profiles; GitHub Actions CI.
- 2026-11-25 - Lab Macs are air-gapped: short path-free reports are the main channel.
- 2026-11-26 - Repo public (free CI); no lab paths, names or retyped data in the repo.
- 2026-11-27 - **Find 0.18.16 becomes the code base** (user + coworker), renamed PhotoLab (bundle id com.smp.photolab, own folders ~/Library/.../PhotoLab, nothing carried over from Find). CI only (modern Swift, universal). One codebase from now on. PhotoLab 2 0.9.2 archived on branch archive/pl2-0.9.2. Where safety rules differ, the user decides each (section 5).
- 2026-11-27 - Safety rules S1-S6 decided (section 5): Find's Trash-based rules where there is a Trash; on shares without one, permanent deletes only after a dialog that says so and only after the new copy is verified; no "(before metadata edit)" copies at all.
- 2026-11-27 - The repo has two collaborators (user + coworker). Claude rebases on origin/main before every push.
- 2026-11-27 - Find's hidden temporary names (.find-partial-, .find-rename-) kept for now: its recovery and self-checks depend on them.
- 2026-11-27 - Opening several files: one request per application (LSOpenFromURLSpec with the app path), so Photoshop gets a range of RAWs as one Camera Raw session (alpha.4).
- 2026-11-27 - A DNG and another RAW with the same base name never share metadata (user's rule): "DSC_1.xmp" belongs to the camera RAW (and its JPEG twin); the DNG reads/writes only inside itself or its own "DSC_1.DNG.xmp". Applies to reading, writing, copy/move companions and the XMP badge (alpha.5, T-PHOTO-47 safety).
- 2026-11-27 - **DNGs never have an XMP sidecar** (user's rule, replaces the alpha.5 entry above): a DNG's metadata is read from and written into the DNG only (XMP always, IPTC as set), whatever the sidecar settings; no fallback sidecar if that fails (the failure is reported). Base-name sidecars belong to the other pictures only (alpha.6, T-PHOTO-47 safety).
- 2026-11-28 - RAW details (ImageIO properties) are read from the file URL, never through the shared reader: ImageIO's RAW support reads the whole file through a data provider (34 MB/file measured). Shared reader for JPEG/TIFF/PSD/PNG/HEIC and all embedded previews.
- 2026-11-28 - Contact sheet cells are CALayers (alpha.7), as PhotoLab 2's: the view draws nothing while scrolling.
- 2026-11-28 - Sets are rows only in the LIST view (FileNode.members); the thumbnail views keep showing files (Find's twins setting there), so grid selection and photo tools are unchanged. selectedEntries() = all members; selectedRowEntries() = representatives (preview, inspector).
- 2026-11-28 - The app's name in every user-visible text is PhotoLab (menus, dialogs, logs, reports); the find FUNCTION keeps its words ("Find...", "Find and Replace", "Find Duplicates"). Internal identifiers (notification names, pasteboard types, "find.*" queue labels) stay as Find had them.
- 2026-11-28 - Space on a single folder in the list view opens a new window on it in Photography mode (PL2 behaviour).
- 2026-11-28 - Contact sheet window (alpha.10): a BrowserWindowController with isContactSheet - one pane, Photography mode only, tabs always shown, no sidebar/path bar/navigation, folders hidden; 80% of the screen centred the first time, its frame remembered (not part of window reopening). Space on a folder = current tab of the front contact sheet window; Shift-Space = new tab; Shift-Space on a file = its folder in a new tab with the file selected. Supersedes the alpha.9 "new ordinary window".
- 2026-11-28 - Cmd-F = filter (PhotoLab 2's: names containing the text, every level, thumbnails too, ends on leaving the folder); Cmd-Shift-F = Find (search).
- 2026-11-28 - Settings: long explanations become tooltips of their control (found automatically from the built views), shown again with the "?" toggle; a search field marks sections and outlines the first hit.
- 2026-11-28 - PhotoLab 1 styling dropped from the plan (user). A "Native (macOS)" theme uses the system colours and appearance.
- 2026-11-28 - Metadata writes in the background mark their pictures (MetaPending): a turning ring on the thumbnail and "writing..." in the list until the write is done; details are read in chunks of 4 and a 3 px bar shows the progress (PhotoLab 1).
- 2026-11-28 - /Volumes is always shown in / (whatever the hidden-files setting).
- 2026-11-28 - FTP: one kept-open control connection per server (own POSIX-socket client, Sources/Core/FTPSession.swift; no Network.framework for 10.13) for listings and commands, logged in again by itself up to 3 times per command (PhotoLab 1). Transfers stay on curl (own connections, progress); a refused data connection over the session falls back to curl. CI runs --ftptest against a local pyftpdlib server.
- 2026-11-28 - Edit Metadata (I) is PhotoLab 1's editor (MetaEditWindow, one window following the pane's selection); its writes go through the background writer like stars (ring, Undo, report). Find's editor stays behind Settings > Photography; Find's Metadata Template (Cmd-I) unchanged until P19.
- 2026-11-28 - Template tokens and field references in Swift (Sources/Core/MetaTemplate.swift), not in the brain: values are worked out per picture from the values just read, in the app. Prepend/Append join with one space. Presets are kept in the app's settings (no file).
- 2026-11-28 - Variables follow Photo Mechanic's names, short forms and change syntax ({x:index,count:lc|UC|PC:tr:a/b}); PhotoLab 1's extras kept. Camera / capture variables read the picture's EXIF with one ExifTool request, only when a value has a variable. Edit Metadata edits one picture (a multiple selection becomes its first picture); its Replace/Prepend/Append counts only for carried, pasted and template values. Location Shown (IPTC Extension) added as fields; Synchronize location info mirrors the three location blocks while typing.
- 2026-11-28 - Ingest in Swift, not in the brain (it is copying the user waits on). Nothing is written to the card: the "ingested before" list is in PhotoLab's folder (card volume UUID + path + size + date). Copies via FileOperations.copyVerified; folders via the new FileOperations.ensureFolders; metadata on the copies via writeMetadata. Remote destinations get no local staging hop (PL1 had one): Find's writer changes only the metadata block in place. Erasing the card is not offered.
- 2026-11-28 - **Archives** (user): Find Anything's indexes are read where they are (its data folder or added .saindex/.sqlite3 files), read-only, never copied, imported or converted; Find Anything keeps scanning. Shown through PhotoLab's own browsing as a virtual place (/.photolab-archives/<index>/<folder>) that does not exist on disk, so no PhotoLab command can touch a real file through it; files open from their real place only when the drive is connected. Not in the brain: it is browsing the user waits on (Swift, Archives queue). SQLite 3.54.1 bundled (Vendor/SQLite) because 10.13's SQLite cannot read FTS5 trigram tables; opened only with SQLITE_OPEN_READONLY (+ immutable fallback) and query_only - tools/check_mutations.sh refuses any write-capable SQLite open (E-GUARD-3). Find Anything's own UI is not ported (user: use PhotoLab's browsing).
- 2026-11-28 - Ingest runs as jobs (IngestManager): several cards at once, each on its own queue; cards started while others run form one session sharing the folder {seqn} (run number) and one shot counter (never a number twice; kept as it goes). Destination names are reserved across jobs under one lock. Ingest Status is a floating panel; finished ingests are kept in the app's settings until cleared. Auto-ingest on card mount uses the current settings or a chosen ingest preset. Card erase: S7.
- 2026-11-28 - Docking windows (user, alpha.24): a window dragged by its title bar and held over another window's top bar adds its panes (tabs, history, view mode) to that window; detected by polling the pointer while the button is down after windowWillMove (works with the system's server-side window dragging), 0.35 s hold before it arms. Archives numbers for Manage Indexes are counted on a separate utility queue and cached per index until its file changes.
- 2026-11-28 - **No Python brain** (user + Claude): app, lab network and face engine in Swift; Python only for plugins and one-time tools (sections 3, 7-9). Why: one runtime to package for 10.13 / Intel / Apple Silicon; server mode and sync need the work in-process; the face tool's DB format (pickles) no longer binds us because a one-time migration is accepted.
- 2026-11-28 - Lab network as section 7: local SQLite per Mac, change log + hybrid logical clocks, Bonjour, TCP + length-prefixed JSON, pairing by lab code, server mode with fallback and a resource cap. Archives stay Justin's (read-only Find Anything indexes, local per Mac); his archives server (P26) uses the same network module.
- 2026-11-28 - Faces as section 8: onnxruntime C API (1.8.1 x86_64 for 10.13, newer arm64), CPU by default, buffalo_l, the face tool as the numerical reference and its thresholds as defaults; new database with provenance, migrated once.
- 2026-11-29 - **Archives server mode** (user, alpha.25): one PhotoLab shares its Archives over the office network; the others search and browse through it (the work and the indexes stay on the sharing Mac, only result lists and requested thumbnails travel). HTTP/1.1 GET-only JSON on BSD sockets (no Network.framework on 10.13; IPv6+IPv4, port 51843), at most 8 requests at a time; clients use URLSession with short timeouts, always off the main thread (main-thread thumbnail asks get only cached ones). Found by Bonjour (_photolab-arch._tcp, TXT id so a Mac never lists itself) plus typed names for other subnets. Access: any PhotoLab on the network (user's choice), read-only. Only the sharing Mac's own visible indexes are served (no relaying other Macs' shares). Info.plist: NSLocalNetworkUsageDescription + NSBonjourServices (macOS 15+). This is P26 (Archives server mode, Justin's side). Section 7's shared network module (discovery, pairing, framing) does not exist yet; when it does, P26 moves onto it (Bonjour discovery and the request framing are kept small in ArchiveNet.swift / ArchiveSharing.swift for that). No pairing for now: the user chose 'any PhotoLab on the office network'.
- 2026-11-29 - **SQLite rule** (user + Justin): the Archives' databases (Find Anything's indexes) stay read-only; PhotoLab's own databases may be written, opened only through AppFiles.openOwnDatabase (inside PhotoLab's folders). tools/check_mutations.sh: E-GUARD-3 (Archive*.swift read-only), E-GUARD-4 (writable opens only in AppFiles). The face database is SQLite (faces.sqlite: records = the change log, people/faces = what they add up to); .plfaces (JSON lines of records) stays the exchange file for export, road databases and the migration tool. alpha.27's faces.plfaces is taken over once.
- 2026-11-29 - **Busy folders** (user, alpha.32): while a move or copy of ours works in a folder, panes hold back watcher reloads and Photography detail reads there and read it once at the end (BusyFolders); moved pictures keep their read details. Why: on a share those reads competed with the move (600 files: 30 s to 4 min).
- 2026-11-29 - **Faces window = the face tool's window** (user + office, alpha.34): three columns as ft_gui_2.py's FaceWindow (picture with Select Area / Fullscreen / Clear; faces; name, +, distance bar, closest people, Save Grabs), plus a filmstrip when several pictures are analysed. Pictures come from the selection of any pane (Identify Faces in Selected Pictures, right-click) - no file dialog. One picture at a time on the faces queue (FaceWorkList): a screen grab or a clicked waiting picture goes first; Stop and closing the window take the rest off. Analysed pictures are kept in memory for the last 6 only (thousands can be queued); thumbnails 128 px. Save Grabs go through FileOperations.copyVerified (never replacing).
- 2026-11-29 - **Photography sort** (user, alpha.35): Photography mode keeps its own sort (PhotoSort, Prefs.photoSort), apart from the list view's; default filename, natural order.
- 2026-11-30 - **Face tools as their own windows** (user, alpha.37; the office disliked the face tool's sheets): Database Manager kept exactly as the face tool's (user); the other tools laid out for the workflow. Named face databases ("Switch to this DB") are SQLite files in PhotoLab's Faces folder. Names follow all of the face tool's rules (filter_matches + check_2d_3d_eyes_match), which need 1k3d68. The mean face for the head pose (InsightFace's meanshape_68.pkl, MIT) is fetched in CI and turned into JSON by a reader that accepts numpy arrays only (tools/faceref/meanshape_json.py), then bundled. Colour order: PhotoLab feeds every model RGB (InsightFace's expectation); the face tool fed screen grabs RGB but files BGR (open_file_path RGB + swapRB) - noted, not copied.
- 2026-11-30 - **Goodbye Drill** (P24, alpha.37): starts from the face tool's Tag on Ingest (eyes <= 0.25, everyone or listed names, grey label). Marks with a colour class through the checked writer (Gray by default; not XMP:Label=Trash, which would fight P11's ColorClass master); nothing is moved or deleted. Keep watching polls the folder every 5 s (FSEvents miss other Macs' changes on a share) and reads a picture once its size is stable. New rules (looking away, sharpness, exposure) are off by default until measured on the lab's pictures.
- 2026-11-30 - **Goodbye Drill v2** (user, alpha.45): it eliminates obviously bad shots and never chooses good ones (the stills director makes the selects). It must work untrained; trainings make it better. Untrained "unusual for that person": robust z (median / MAD) of mouth geometry from the 68 landmarks, and distance from the person's CLIP centre, within the job (needs 8 frames of that person; people = names, else face vectors < 0.5 apart). The face recognition vector is NOT used for expression: ArcFace is trained to ignore it. Trainings = a few bad faces (geometry + CLIP + a thumbnail), saved as JSON in Goodbye/, optionally for one person; a face goes when it is more like the bad faces than like the person's own centre. Judged over the whole job, again as pictures arrive; marks are never taken back by the drill (Unmark is the user's).
- 2026-11-30 - **CLIP is part of PhotoLab** (user): OpenAI's ViT-B/32 image encoder exported to ONNX opset 13 (eager attention) so onnxruntime 1.8.1 runs it on 10.13; checked in CI against Hugging Face (tools/clip). One model for the drill and semantic search (P25).
- 2026-11-30 - **Export / Import PhotoLab Data** (user, alpha.45): a .photolabdata zip (ditto, by AppFiles in PhotoLab's temporary folder; copied out with copyVerified) of settings (UserDefaults domain minus this Mac's own keys - DataTransfer.excluded), Workspaces, face databases as .plfaces (merged on import), trainings, optional models. Import lists new / different items; the user keeps mine / takes imported / keeps both; replaced things are backed up first (Backups/Before import <date>/). Face database identity (faces.origin) never travels: two Macs must not share it.
- 2026-11-30 - **Department tools built in** (user, P27): Turnover QC and Archive Prep, File Router and BinderDrop are ported into PhotoLab in Swift (not plugins: they change files, and only PhotoLab's checked file layer may; no Python needed; 10.13). Their settings are SHARED with the apps: PhotoLab reads and saves the same files in the apps' Application Support folders (no move; a change in either shows in both). The repository holds only neutral defaults (the department's categories, server and org name stay in the user's settings files). Right-click Turnover QC / Route to Elvis / Route to Archive.
- 2026-11-30 - **Prepare for Archive** (P27, alpha.50): embedding a sidecar into its raw goes through FileOperations.embedSidecars - the new version written beside (journaled), every XMP value of the sidecar read back from it and the picture data compared, then swapped in - instead of the app's in-place ExifTool write. Sidecars/JPGs then go to the Trash; permanent delete only on a volume without one, after asking (S1).
- 2026-11-30 - **One picture view: Contact Sheet** (user, alpha.51): the plain thumbnail view is no longer offered (List and Contact Sheet only; Cmd-1/Cmd-2); "Photography Mode" is called "Contact Sheet" in every user-visible place; the PDF feature is "Make PDF" / "Make Contact Sheet PDF". Internal names (viewMode "photo", photoMode, BrowserPhoto) stay.
- 2026-11-30 - **IO discipline** (user, 1.0.0-alpha.52): Claude (and Justin's Claude) push back on requests that would cost needless IO and offer cheaper ways. Rules: (1) never write a value a file already has - the writer compares with the values it reads fresh just before (MetaPlan.unchanged; the screen can be stale on a shared drive); (2) after a change, re-read only what changed (PhotoFactsStore separate loads), never the folder; (3) cached thumbnails / previews follow a metadata rewrite (PreviewCache.restamp via FileOperations.metadataRewritten); (4) settings that only change the look redraw from memory; only the hidden-files setting re-lists folders.
- 2026-11-30 - **Faces on the preview** (1.0.0-alpha.53): analysed from the picture the preview already holds (never a file read of its own), once per path + size + date (400 remembered); the newest picture wins. **Review Unknown Faces**: unknown faces (score >= 0.6, not tiny) grouped by their vectors' centres (cosine distance < 0.45); naming stores the best 10 of a group (no cap otherwise; provenance kept per face).
- 2026-11-30 - **Plugins are separate programs** (user, alpha.53; supersedes "Department tools built in"): Turnover QC, File Router and BinderDrop are plugins - .photolabplugin bundles added per Mac from the disk image, started by PhotoLab and spoken to over the versioned JSON-lines protocol; they read files themselves and ask PhotoLab for every change (host.* requests, done through FileOperations; permanent deletes asked by PhotoLab). Their settings stay shared with the original apps. Adding copies the plugin into PhotoLab's own Plugins folder and clears the downloaded flag on that copy only (AppFiles.clearQuarantine), as the user's Open Anyway. No right-click items (user).\n- 2026-11-30 - **File Router plugin keeps the app's page** (alpha.55): the File Router app's own HTML page (index.html + ht-app.js) runs unchanged in the plugin's WKWebView; Swift replaces its Python side (engine, settings, Elvis client). Settings, zones and History stay in the app's files (written through PhotoLab: host.sharedText.write); the Elvis login stays in the Keychain, shared with the app (HomeTools' login read-only when it exists). Shortcut zones copy through PhotoLab's checked copy (host.files.copy) instead of ditto; Replace puts the old file in the Trash instead of overwriting it. The department's server address and categories are not in the repository: a Mac without settings starts with placeholders.
- 2026-11-30 - **BinderDrop plugin** (alpha.56): BinderDrop 1.4.3's own page (ui.html) runs unchanged in the plugin's WKWebView, served from the plugin (binderdrop://app/) with its /api/ calls answered by the Swift engine through a fetch bridge (no local web server). InDesign makes the pages (PDF, .indd, .idml) as before - the plugin only tells it where; every other change goes through PhotoLab: earlier versions into z_Previous Versions and back (host.files.moveTo), Links copies (host.files.copy), folders, and BinderDrop's settings.json / state.json (shared with the app). The InDesign job travels inside the script and its result comes back as the script's value, so no job files; thumbnails are made in memory. The plugin keeps watching with its window closed (PluginApp keepRunningWithoutWindows) but only while PhotoLab runs.
- 2026-11-30 - **Plugins and IO** (user + Justin, 1.0.0-alpha.57): plugin metadata writes go through BackgroundMetaWriter's queue (the one write queue - no locks for plugins to check); windows refresh only the pictures written (.photoLabFilesWritten, also posted by the face tools); plugin error output is logged on failure without names (W-PLUGIN-1); protocol 3: PhotoLab hands plugins what it already holds (run inputs folder + selection, host.selection, host.picture from its caches, host.meta.read through its own reader). Export PhotoLab Data carries plugins and their shared settings files. Plugins have their own windows (user).
- 2026-11-30 - **Faces and the Goodbye Drill stay in PhotoLab** (user asked; Claude's view): they need what PhotoLab holds - the preview's picture, the caches, the one write queue, the face database also used by sync and the preview - which a separate program would have to read again or be handed piece by piece. A slow Mac pays nothing: no model loads and nothing is analysed until a face tool or the preview's F is used. If wanted, a setting can hide the Faces menu on Macs that never use it.
- Earlier PhotoLab 2 decisions that still hold as intent (and are re-checked when the feature is ported): sets = PL1's GROUPABLE_EXTENSIONS; XMP:ColorClass master with xmp:Label in step; thumbnails 256 px from embedded previews; one preview mode (cheapest embedded >= ~1000 px, no RAW decode for the screen, Decode Full Image on request); preview reads wait for a selection-rest delay; tags read only for rows on screen.
