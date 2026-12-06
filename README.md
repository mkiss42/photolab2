# PhotoLab

A native macOS photo-lab browser for a post-production photo lab that works on busy, network-mounted
SMB shares. It is an internal tool built for one lab's workflows, not a commercial product, and it is
still in alpha (see `VERSION`).

It is not catalog-based: it works directly on live file systems that many people change at the same
time. At its core is a fast file browser with a contact sheet and a culling preview, built to read as
little from the network as possible and never to freeze on a slow share. Around it sit the lab's tools.

## Who wrote it

**Almost all of the code in this repository was written by Claude**, Anthropic's AI model, working
through Claude Code. The people who use PhotoLab set the direction, decide how it should behave, and
test every build on real Macs. Claude writes, builds (through CI) and documents the code. The design
decisions and their reasons are recorded in [docs/PLAN.md](docs/PLAN.md).

## What it does

- **Browsing**: list and contact sheet views, tabs, panes split any way, drag-and-dock windows and panes,
  a combo window (tree + contact sheet + inspector), Finder tags, a menu bar icon.
- **Culling**: a preview with zoom and pan memory between shots, stars and colour classes
  (Photo Mechanic-compatible), RAW+JPEG sets handled as one.
- **Metadata**: an IPTC/XMP editor and stationery (templates with variables), verified writes through a
  bundled ExifTool.
- **Ingest** from cards or folders to several destinations, with checked copies.
- **File operations** through one checked layer: Trash rather than delete, never overwrite, verify before
  swapping, journal multi-step operations.
- **FTP** in a pane like any folder, with a read-only console.
- **Archives**: read-only browsing and search of Find Anything indexes, also shared between Macs.
- **Faces** (on-device, onnxruntime + InsightFace): identify, review and auto-tag.
- **AI culling** (Goodbye Drill) and **CLIP** search by description or similar pictures.
- **Lab network** (Bonjour, no server needed): shared thumbnails, picture details and face database,
  change notices, and an optional server mode on the Mac that hosts a drive.
- **Plugins**: separate programs behind a versioned protocol - Turnover QC, File Router, BinderDrop,
  Deliver and InstaBinder.

## Requirements

One universal app for macOS 10.13 (Intel) through current macOS (Apple Silicon). AppKit only; no
SwiftUI, Combine, async/await or Network.framework.

## Build

PhotoLab is built and self-tested by GitHub Actions on every push (the Actions tab); each run attaches
the app and a disk image. To build on a Mac:

- `./build-legacy.sh` - Xcode 26, universal, x86_64 >= 10.13 / arm64 >= 11.0 (the default today).
- `./build-modern.sh` - Xcode 26 or newer, >= 12.0, for when the oldest Macs are retired.

Output: `build/PhotoLab.app`, `build/PhotoLab.dmg`. If a build fails, see `build/build-log.txt`.

## Documentation

- [docs/PLAN.md](docs/PLAN.md) - what is being built, the requirements, and the Decision Log
- [docs/CHANGES.md](docs/CHANGES.md) - every release, with its test checklist
- [docs/BACKLOG.md](docs/BACKLOG.md) - ideas and open items
- [docs/PROTOCOL.md](docs/PROTOCOL.md) - the lab network and plugin protocols
- [docs/LAYOUT.md](docs/LAYOUT.md) - windows, panes, tabs and docking
- [docs/INSTABINDER.md](docs/INSTABINDER.md) - the InstaBinder plugin
- [CLAUDE.md](CLAUDE.md) - working rules for the Claude sessions that write the code
- [docs/REVIEWING.md](docs/REVIEWING.md) - for outside reviewers: what to look at and how to report it

## History

PhotoLab 1 was written in Python and PyQt5. PhotoLab 2 was a Swift + Python rewrite, archived at 0.9.2
on the branch `archive/pl2-0.9.2`. Since November 2026 the code base has been Find 0.18.16, a
coworker's Swift/AppKit file browser, renamed PhotoLab; the best of PhotoLab 1 and 2 is being ported
into it feature by feature.
