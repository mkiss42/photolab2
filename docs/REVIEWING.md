# Reviewing PhotoLab (brief for an outside reviewer)

This file is for anyone reviewing PhotoLab's code from outside - a person or an AI model such as Gemini.
PhotoLab is written almost entirely by Claude (Anthropic's AI model). A second model that did not write the
code is a useful independent check. What helps most is a finding that is concrete, checkable and about
something that matters.

Read this file first, then `CLAUDE.md` (the working rules) and `docs/PLAN.md` sections 2, 3, 5 and the
Decision Log. They explain many choices that look odd without the context.

## What PhotoLab is

A native macOS photo browser and toolset for a post-production photo lab. Several people work at the same time
on busy, shared SMB network drives. The app never owns the files: other people and other apps (Photo Mechanic,
Bridge, Photoshop, Finder) change them at the same time. The pictures are clients' work and often can't be
shot again, so **losing or damaging a file is the worst possible bug**. A frozen app on a slow share is the
second worst.

## Deliberate choices - please don't report these as problems

- **macOS 10.13 support, AppKit only.** No SwiftUI, Combine, async/await, actors or Network.framework.
  Concurrency is GCD and OperationQueue. Old-fashioned code is often required, not neglect.
- **Only three files may change files on disk:** `Sources/Core/FileOperations.swift`,
  `Sources/Core/AppFiles.swift` and `Sources/Darwin/DarwinPlatform.swift`. `tools/check_mutations.sh` enforces
  this. Everything else asks them. (A file-changing call *outside* these three IS worth reporting.)
- **Permanent deletes exist in a few places on purpose**, always after a confirmation or a full check:
  shares that have no Trash (PLAN.md S1, S2) and erasing a memory card after a fully checked ingest that the
  user opted into (S7).
- **Metadata is written in place by default, without a full-picture fingerprint** (S3, the user chose speed),
  and **no backup copy of a RAW is kept** when its metadata is rewritten (S4). The new version is still read
  back and checked before the old one goes.
- **Builds are signed ad hoc for now** (BACKLOG: "Stable code signing" is planned).
- **Hidden temporary names** such as `.find-partial-` come from Find, the app PhotoLab grew from. Its recovery
  depends on them.
- **Plain-language log lines and notes in docs** are written that way on purpose. The lab Macs are offline,
  so people retype short reports by hand.
- **No real names, paths, server names or addresses anywhere** - the repo is public.

## Where to look (most important first)

1. **File safety**: `Sources/Core/FileOperations.swift`, `Sources/Core/OperationJournal.swift`,
   `Sources/Core/AppFiles.swift`, `Sources/Darwin/DarwinPlatform.swift`. Look for: a path where a file can be
   overwritten, lost or left half-written; a check done *after* the step it should guard; a race with another
   user changing the same file; a crash or a dropped network connection in the middle of an operation that is
   not recovered.
2. **Ingest and card erase**: `Sources/Core/Ingest.swift` (`eraseIngested` and what it relies on).
3. **Metadata writes**: `Sources/Core/MetadataEdit.swift`, `Sources/Darwin/ExifToolServer.swift`,
   `Sources/Core/PSDImageCheck.swift`, `Sources/Core/JPEGImageCheck.swift`. Can a write damage the picture data,
   or report success when it failed?
4. **Updater**: `Sources/App/Updater.swift`. It installs a new app from a shared folder. Can a bad or
   half-copied file be installed, or the old app lost?
5. **Network input** (security): `Sources/Core/LabNet.swift` (Mac-to-Mac protocol with a shared-code HMAC
   challenge, `docs/PROTOCOL.md`), `Sources/Core/ArchiveNet.swift` (a small HTTP server). Look for: parsing that
   trusts sizes or paths from the network, path traversal, a way around the pairing check, a peer able to make
   another Mac read or write outside what it should.
6. **Elvis** (the lab's WoodWing Elvis 6 DAM): `Sources/Core/ElvisClient.swift`, `Sources/Core/ElvisCatalog.swift`,
   `Sources/Core/ElvisPictures.swift`. PhotoLab must never delete or move anything in Elvis and never request an original
   (archived ones are on tape). Look for: a way to send a service other than the listed ones, a picture address that
   reaches an original or another server, a login loop, the login details written anywhere.
   Since alpha.141 (`Sources/Core/ElvisTransferPlan.swift`, `Sources/App/ElvisTransfer.swift`): uploads (create),
   new folders, new collections and adding to a collection (createRelation "contains"), and downloads of originals.
   Look for: a create that could land over an existing asset, a write that could carry a replace policy or reach
   another service, a download that could ask Elvis for an archived original (the state must be asked fresh, just
   before) or save a file of the wrong size, a downloaded file written anywhere but through FileOperations.
   Since alpha.150 (`Sources/Core/ArchiveService.swift`, `Sources/App/ElvisLTO.swift`): restores from tape through the
   lab's archive service. Look for: a restore asked for without the user's click, a big preview or download that
   could reach an archived asset, a hang or crash when the archive service is not there.
   Since alpha.167 (`Sources/Core/ElvisChanges.swift`, `Sources/App/ElvisPluginHost.swift`): changes (update: metadata
   fields, a file for File Router's Replace; move: an in-place suffix rename) and every plugin's Elvis work done by PhotoLab.
   Look for: a write that skips the fresh read or the field rules (a file field on a tape asset, Elvis's own fields, the
   archived flag), a rename into another folder or over another asset, a plugin change that runs without the user's
   confirmation (or with values other than those confirmed or found), a plugin that can still reach Elvis itself.
7. **Plugins**: `Sources/App/PluginHost.swift`, `Sources/Core/PluginProtocol.swift`. Plugins are separate
   programs; every change they want is a request PhotoLab checks. Can a plugin's request get past those checks?
8. **Freezes**: anything that touches a network volume on the main thread, or waits on another queue from it.

Style, naming, "modernise this", formatting and documentation wording are not useful here.

## How to report a finding

Open a GitHub issue on this repository - **one finding per issue**:

- **Title**: `[Review] <short description>`
- **Where**: file and line numbers, as a link to the exact commit
  (`https://github.com/mkiss42/photolab2/blob/<commit>/<path>#L10-L20`), so the line numbers stay right.
- **What's wrong**: one or two sentences.
- **How it goes wrong**: a concrete scenario (for example "the share disconnects after step X and before
  step Y; then ..."). If you can't describe one, say so - that is useful too.
- **Severity**: 1 = file lost or damaged; 2 = crash, freeze or security hole; 3 = wrong behaviour;
  4 = minor.
- **Confidence**: sure / likely / unsure. Saying "unsure" is fine and better than overstating.
- **Suggested fix**: optional, a few lines at most.

Please don't paste large blocks of code. Don't post anything from the lab itself (names, paths, files).

## What happens next

The people who build PhotoLab (and their Claude sessions) check each issue against the code. They reply on
the issue with the outcome: fixed (and in which version), not a bug (and why, usually a Decision Log entry),
or waiting for a decision. They then close it.
