# Backlog

Every idea goes here first, tagged with where it belongs. Order of work:
1. **Parity**: every PhotoLab 1 feature, transposed (Swift or brain) — tracked in `docs/PARITY.md`.
2. **Best of both**: what Find does better, folded in.
3. **New**: the user's further expansions.

An idea that changes architecture (data model, cache keys, protocol, window model) is scheduled
early even if its feature comes late, so nothing has to be rebuilt.

## Open

- **Next release: tab commands in an FTP tab** (user 2026-12-05, found after alpha.118; ship with the next
  release, not on its own). While an FTP tab is in front, Next Tab / Previous Tab (Cmd-Shift-] / [), New Tab
  (Cmd-T) and Close Tab (Cmd-W) are disabled: `BrowserPane.ftpCommands` (FTPPane.swift) doesn't list
  `nextTab:`, `previousTab:`, `newTabCommand:`, `closeTabCommand:`. Add them (clicking a tab already works).
  Checklist line: in an FTP tab, Cmd-Shift-] goes to the next tab, Cmd-T opens a tab, Cmd-W closes the FTP tab.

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
