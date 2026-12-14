# Backlog

Every idea goes here first, tagged with where it belongs. Order of work:
1. **Parity**: every PhotoLab 1 feature, transposed (Swift or brain) — tracked in `docs/PARITY.md`.
2. **Best of both**: what Find does better, folded in.
3. **New**: the user's further expansions.

An idea that changes architecture (data model, cache keys, protocol, window model) is scheduled
early even if its feature comes late, so nothing has to be rebuilt.

## Open

- **TODO (for the PhotoLab owner's side, next release): time left on Elvis transfers** (user 2026-12-12). Left here
  for the PhotoLab owner's Claude, which is working on Elvis now, to put in its next release; the Find author's side
  is not doing it. PhotoLab's own Elvis transfers (`Sources/App/ElvisTransfer.swift`: the transfer rows' status line,
  `refresh()`) show "N of M", bytes and the pace, but no estimate. Add "about X left" to uploads and downloads:
  - Measured from this transfer: bytes still to send / average speed so far, plus the files still to go x
    `pauseMs` when a pause between files is set. When `bytesPerSecond` is set, the speed counted is at most that
    limit (a limit raised or lowered mid-run with the gear button counts at once: recompute from the new values,
    don't wait for a new average). Downloads have no pace: just the measured speed.
  - Nothing shown until the first file (or first few MB) is done, and not for a single small file; round like File
    Router does ("about 42 min left", "about 1 h 10 min left"); finished/stopped rows show none.
  - File Router already does this for its own routes (`FRPaceClock` / `FRPace.estimate` in
    `Sources/Plugins/FileRouter/FREngine.swift`, alpha.157) - same wording; the logic can move to Core if both use it.
  - **Remember the speed settings** (user 2026-12-12, same release): the gear button's pause and Mbps limit are
    today for one upload only (alpha.146: "no limit at first"). Add an option in that dialog, e.g. a checkbox
    "Use these for the next uploads too" (off by default): when on, the values are saved (Settings, per Mac) and
    every new Elvis upload starts with them, shown on its row as now; when off, new uploads start with no limit as
    today. The same dialog changes or clears them (0 = no limit), and unticking stops applying them.
  - A check in `--elvistest` for the arithmetic (pause and limit both counted, limit changed mid-run).
  - CHANGES entry with test steps: an upload with a pause and a Mbps limit shows a time that follows the gear
    settings when they change; with "Use these for the next uploads too" ticked, the next upload starts with the
    same pause and limit, and with it unticked it starts with none.

- **TODO: one version number** (user 2026-12-06). The build writes `App.version` from `VERSION` itself, so a release
  bumps one file (today both, checked by E-BUILD-14; forgotten twice). Next release that touches the build.

- **TODO: Agent access (P30, not started - waiting on answers from MK)** (user 2026-12-05). PhotoLab usable by
  an AI agent: browse, metadata, previews/thumbnails, faces, CLIP, Archives, and with permission changes
  (metadata, tags, colour classes, rename, copy/move, Trash), File Router, making an InstaBinder binder, the
  in-repo plugins. Must work with any agent, not only the lab's.

  **The lab's setup (as MK described it, no names here - public repo):** Open WebUI serving a smallish Qwen
  model (multimodal, fits on one GPU) on a Windows PC outside the lab subnet but reachable from it. MK is a
  user there, not an admin. Today the agent works by SSH / SMB into MK's Mac with MK's credentials. It keeps
  writing CRLF line endings and rediscovering they're wrong on a Mac.

  **Agreed with MK so far:**
  - No chat window in PhotoLab (unless plan C below is needed); the agent's own UI stays.
  - Settings > Agent: Allow agent access (off by default); three levels - **Don't make changes / Ask before
    each change / Make changes without asking**; a separate red **"Allow the agent to delete without
    asking"** (off: Trash and deletes always ask on screen, whatever the level); access token; port; who may
    connect (this Mac only / the network, optionally a list of addresses); **Copy Setup** (connection details
    + a skill text to paste into the agent; the skill text also says Mac text files use LF, not CRLF).
  - Access switched off: the server still answers, every tool returns "PhotoLab's agent access is turned off
    on this Mac", so the agent can say so instead of failing oddly.
  - Two releases: (1) Settings > Agent + read-only tools, (2) changes + plugins. Every change through
    FileOperations as usual; "Ask" = a PhotoLab dialog on the Mac (Allow / Deny, with a timeout -> denied).

  **Plan (Claude, 2026-12-05):** one tool table in Swift, two front doors on one small HTTP server (POSIX
  sockets like ArchiveNet; no Network.framework): **MCP Streamable HTTP** at /mcp (the standard: Open WebUI
  0.6.31+ natively, Claude, LM Studio, others) and **OpenAPI** (/openapi.json + one POST route per tool) for
  Open WebUI's user-added "Direct Tool Servers", which are OpenAPI only. Bearer token on both. Pictures go
  back as small JPEGs (thumbnail / screen preview from the caches, never a RAW decode). Decision Log entry
  when built. Main thread never waits on the agent; every tool call has a time limit.
  Open WebUI facts checked 2026-12-05: MCP servers can only be added by an admin (Admin Settings >
  Integrations, type "MCP (Streamable HTTP)"); users can add their own tool servers only if an admin grants
  "Direct Tool Servers", and those are OpenAPI only. Depending on the version and kind of connection, the
  call comes from the Open WebUI server or from the user's browser - re-check the docs when building.
  Plan C, if no admin help is possible: a small chat panel in PhotoLab that talks to the model through Open
  WebUI's OpenAI-style API with MK's API key and runs the tools itself (needs API keys allowed for MK's account).

  **What Claude needs from MK before building:**
  1. Which way the admin will go: (a) adds one MCP (Streamable HTTP) connection to PhotoLab per Mac,
     (b) gives MK the "Direct Tool Servers" permission, or (c) neither -> plan C (then: is an API key
     available under Open WebUI Settings > Account?).
  2. Open WebUI's version (Settings > About).
  3. Can the Windows PC open a connection to the Mac on a port PhotoLab picks (e.g. 8765)? It reaches SSH/SMB
     today, but a firewall may allow only those. With (b), the browser may make the call instead - then the
     Mac reaching itself is enough.
  4. Does Open WebUI pass pictures returned by a tool on to the model (so Qwen can "see" thumbnails), or only
     text? A quick test once release 1 exists answers it.
  5. Which Macs should allow it (only MK's, or any Mac where someone turns it on).

- **TODO: Stable code signing (self-signed certificate)** (user 2026-12-03; not started - parked on
  purpose). *Why:* every build is signed ad hoc (`codesign --sign -`), so to macOS each new build is a new
  app: the Keychain asks again for the saved server passwords, and the privacy prompts (Desktop folder,
  network volumes, Apple Events, Local Network, Camera; App Management for the updater) come back after
  every update. No MDM in the lab, so no profile can pre-approve them. One certificate of our own, used
  for every build, gives PhotoLab a stable identity (bundle id + that certificate): answers given once stay
  across updates. No Apple account, no notarization, works on 10.13. It also lets the Updater accept only
  builds signed by our certificate (today anyone who can write the update folder could push a build).
  Cost: one last round of prompts on each Mac after the first signed build.

  **What the user or Justin does (once, about 10 minutes, on any Mac):**
  1. Open **Keychain Access** (Applications > Utilities). Menu **Keychain Access > Certificate Assistant >
     Create a Certificate...**
  2. Name: `PhotoLab Code Signing`. Identity Type: **Self Signed Root**. Certificate Type: **Code Signing**.
     Tick **Let me override defaults**, Continue.
  3. Serial number: leave. Validity Period (days): **7300** (20 years). Continue through the remaining pages
     leaving the defaults (email can be left empty or anything), Keychain: **login**. Create, Done.
  4. In Keychain Access, category **My Certificates**: right-click `PhotoLab Code Signing` > **Export...**,
     format **Personal Information Exchange (.p12)**, save as `PhotoLabCodeSigning.p12`, give it a strong
     password (macOS may ask for the Mac's login password to allow the export).
  5. Terminal: `base64 -i ~/Desktop/PhotoLabCodeSigning.p12 | pbcopy` (path to where you saved it) - the
     file is now on the clipboard as text.
  6. github.com > the repository > **Settings > Secrets and variables > Actions > New repository secret**:
     name `PL_SIGN_P12`, value: paste. Another one: name `PL_SIGN_P12_PASSWORD`, value: the password.
     (Secrets are encrypted; they never appear in the public repo or in logs; pull requests from forks
     don't get them.)
  7. Keep the .p12 and its password somewhere safe outside the Mac (both of you). Losing it means a new
     certificate: one more round of prompts on every Mac. Never commit it. Delete the copy on the Desktop.
  8. Tell Claude "the signing secrets are in".

  **What Claude then does (one release):** CI makes a temporary keychain, imports the .p12, signs the
  app, the Contact Sheet helper, every nested binary and every plugin with `PhotoLab Code Signing`
  instead of `-` (fallback to ad hoc with a build warning when the secrets are missing, e.g. forks), and
  checks `codesign -d -r-` shows the certificate in the designated requirement. The Updater then also
  requires the new app's signature to satisfy the running app's designated requirement
  (`codesign --verify -R=...`), and refuses others. The test checklist covers: one "Always Allow" per
  saved server (or Settings > Network > Repair Keychain Access), the privacy prompts once, then none after
  the next update. A first install from the disk image still needs right-click > Open (not notarized);
  updates installed by PhotoLab don't.

- **Ratings/labels**: XMP:ColorClass is the master; xmp:Label is kept in step (Photo Mechanic
  first, Bridge/Lightroom compatible). Preview + sheet keys (PL1: Cmd+digit stars, digit colours,
  modifiers configurable).

- **Metadata under thumbnails** (selectable fields, stars, colour labels): lazy, tiles on screen
  first, then the whole folder in the background, with a progress indicator like PhotoLab 1's.

- **Styling like PhotoLab 1** (colours, density, tile look) when we get to styles.
- **Activity monitor** (nice to have; only if it stays cheap): a window with what PhotoLab is
  doing now (listing, thumbnails, copies, tag checks, brain), counters, and a read-only tail of
  the last log lines; plus a small activity light at the bottom right of every window (idle /
  disk or share read / poll / change event received / writing). Cheap design: the light reads
  the existing Activity label and counters twice a second; nothing new runs in the file paths.

- **Split panes like Find** (two or more file panes in one window, side by side / stacked).
- **Combo window**: folder tree left, contact sheet middle, metadata inspector + tools right.
  To be discussed when we get there (Phase 2/4).

- **Setting: items dropped on the app icon open in the tree or in the contact sheet** (Phase 2).
- **Text paths dropped on the app icon:** macOS only delivers files/folders to a Dock icon;
  a typed/pasted path works through Go > Go to Folder (Cmd-Shift-G). Revisit with Services.

- **Folder merge on copy** (copy engine, later): copying a folder onto one with the same name
  could offer "Merge" (add missing files, keep both on file clashes). 0.3.0 offers Keep Both / Skip.

| # | Idea | From | Kind | Phase |
|---|---|---|---|---|
| 1 | Spinner while a folder loads: big one in the list (enter), small one in status (re-read), "Loading..." row under an expanding folder | user 2026-11-25 | parity+ | done 0.1.3 + 0.1.4 |
| 2 | Expandable list (disclosure triangles, PhotoLab 1 tree behaviour) | user 2026-11-25 | parity | done 0.1.4 |
| 3 | One SMB folder lists empty - was a mix-up, not a bug; the readdir re-check stays as a safety net | user 2026-11-25 | bug | closed |
| 4 | Full parity checklist from PhotoLab 1 source (`docs/PARITY.md`) | user 2026-11-25 | process | with 0.1.4 |
| 5 | Metadata written into RAWs as well as sidecars and JPEGs; every field kept identical across raw+jpg+xmp. Setting: "sidecar only" for RAWs. Default: write everything | user 2026-11-25 | new (changes safety rule) | 2 (design), 4 |
| 6 | Tools / plugins in the brain (Python): e.g. "Goodbye Drill" marks bad facial expressions with a colour label (colour from settings). Port the user's existing Python tools later | user 2026-11-25 | new (affects protocol) | 3 groundwork, 5 tools |
| 7 | Sidebar hidden by default; app remembers the state of the last browser window closed and restores it on relaunch | user 2026-11-25 | UI | done 0.1.5 |
| 8 | Sidebar default width 160 px, width remembered, snaps to 160 while dragging (split view delegate) | user 2026-11-25 | UI | done 0.1.5 |
| 9 | Sidebar toggle button + Cmd-Option-S | user 2026-11-25 | UI | done 0.1.5 |
| 10 | Setting: path (crumb) bar on top or bottom - needs the Settings window | user 2026-11-25 | UI | done 0.1.5 |
| 11 | Name column always takes all free width, other columns fixed; user-resized widths kept for that window until it closes, new windows start with defaults | user 2026-11-25 | UI | done 0.1.5 |
| 12 | Path bar reaches / (Macintosh HD > Volumes > ...) | user 2026-11-25 | UI | done 0.1.5 |
| 13 | Path bar below moves only the path; nav buttons stay on top | user 2026-11-25 | UI | done 0.1.6 |
| 14 | Spinner in the centre when entering a folder (overlay fix) | user 2026-11-25 | bug | done 0.1.6 |
| 15 | Cmd-Option-S sidebar toggle did not work | user 2026-11-25 | bug | done 0.1.6 |
| 16 | Sidebar button as an icon | user 2026-11-25 | UI | done 0.1.6 |
| 17 | "/" shown as Computer; computer icon only in the path bar | user 2026-11-25 | UI | done 0.1.6 |
| 18 | Cmd-Option-C copies selected paths; path bar right-click: Copy Path / Copy Full Path | user 2026-11-25 | UI | done 0.1.6 |

## Open after alpha.109 (note for the other side, 2026-12-04)

- alpha.109's CI run (build 47411931537) was still running when the session ended: check it is green
  before handing it over; fix if red.
- Desktop (GlobalMode): spring-loaded folders (hovering over a folder while dragging opens it) and Finder
  tags are not done yet.
- Rotated thumbnail shown squeezed into its old shape: cause not found in the code; alpha.109 only guards
  (picture layer .resizeAspect, frame from the CGImage's pixels, cell cache cleared on turn). If the user
  still sees it, ask for the file type and whether it was a RAW+JPEG set.
- Desktop icon drag lag: alpha.103 moved arranging to layers; if the user still reports a delay, the log
  line "GLOBAL drag ... began in N ms" says where it is.
- Big drags (200+ files) carry one pasteboard item with the file-names list (alpha.103): the user confirmed
  PhotoLab-to-PhotoLab; confirm Finder takes all files too.

## BinderDrop (user, 2026-12-04)

- Editing tab: the thumbnails area should grow with the window (no maximum size) and use all the room
  of an enlarged window.
- Live Binder layout:
  - Merge the Pages and Editing tabs into one view.
  - Settings is no longer a tab: it becomes its own button at the top right, between Start/Pause and Quit.
  - The drop zone becomes a smaller rectangular box above the binder (builds) dropdown.
  - Next to the drop zone: a simple, compact log of the pages dropped, so the activity can be seen while it
    is processing, with running entries for pages still in progress.
- Bug: a page added by hand in InDesign (while the binder was opened there for editing) shows up in the
  Editing tab's thumbnails, but it can't be put into a 3-up or 4-up page with others. Find why (likely the
  page has no BinderDrop record/photo behind it, so Make 4-up / 3-up refuses it) and make it work.

## Deliver (user, 2026-12-07)

- Decided: no fast DNG-to-JPG path. The user prefers batch saves from Adobe Camera Raw (Photoshop) as Deliver
  does now; DNG Converter can't write JPGs and its preview trick has too many conditions. Nothing to build.
