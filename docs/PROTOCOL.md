# PhotoLab protocols (draft v1)

Two protocols. Both: UTF-8 JSON, one message per frame, versioned with a `protocol` number.
Adding a method or a field is backwards compatible; removing or changing one bumps `protocol`.
Every request has a timeout on the asking side, which carries on without the answer when it
expires. Error codes: `E-NET-n` (peer), `E-PLUGIN-n` (plugin).

## 1. Peer protocol (PhotoLab <-> PhotoLab, PLAN.md section 7)

- Discovery: Bonjour service `_photolab._tcp`, TXT record `v=<protocol>`, `id=<mac id>`,
  `server=0|1`, `name=<computer name>`.
- Transport: TCP (POSIX sockets). Frame = 4-byte big-endian length + JSON (max 16 MiB; bulk
  data such as a thumbnail follows its JSON header as a second frame of raw bytes).
- Handshake: `hello` {protocol, id, name, server, nonce} both ways; then `prove`
  {hmac(lab code, other side's nonce)}. Until both proofs check out, nothing else is answered.
  Peers with another `protocol` are listed in the status, not used.

| Method | Params | Result | Timeout |
|---|---|---|---|
| `hello` | protocol, id, name, server, nonce | the same, from the other side | 3 s |
| `prove` | hmac | ok | 3 s |
| `changes.since` | origin -> last sequence seen, for each origin | records (origin, seq, hlc, table, key, fields), more=true/false | 5 s |
| `changes.notify` | origin, seq | - (event: "pull me") | - |
| `server.paths` | - | the volumes it serves (uuid, share name, local root) | 3 s |
| `server.thumbnail` | path (server-local), size, stamp | header + JPEG bytes, or not-found | 10 s |
| `server.preview` | path, max pixels, stamp | header + JPEG bytes | 20 s |
| `server.meta.read` | paths | values per path | 10 s |
| `server.meta.write` | items (path, change), client id | per item: done / failed + reason | 60 s |
| `server.events` | since token | changed folders (from FSEvents) | 5 s |

Server-side writes go through FileOperations like local ones (CLAUDE.md rule 3).

### As built (1.0.0-alpha.58, protocol 1): Sources/Core/LabNet.swift

Simpler than the draft above, same pieces: one short TCP connection per request (port 51844, any
free port if taken), nothing kept open. Frames as above (4-byte length + JSON).

1. server -> client: `{"hello": {protocol, id, name, nonce}}`
2. client -> server: `{"hello": {...its own...}, "proof": HMAC(code, server nonce + "|" + client id),
   "method", "params"}` - a wrong proof gets `{"error": "code"}` and nothing else; another protocol
   gets `{"error": "protocol"}`.
3. server -> client: `{"proof": HMAC(code, client nonce + "|" + server id), "result"}` or
   `{"proof", "error": "unknown method"}`; the client trusts nothing without the proof.

HMAC is HMAC-SHA-256, hex. Bonjour TXT: `id`, `v` (protocol). The `id` is the Mac's face-record origin.
Server mode (alpha.64): a Mac serving a share answers `thumbs.have` for every listed picture that
exists in its folder with the same size and a date within 2 ms (SMB rounding), at the size bucket
asked (or the next bigger), and makes the thumbnails for `thumbs.get` from its own disk, at most
"work for others" pictures at a time, at low priority, within 6 s per answer (the rest are left out
and made by the asking Mac). Shares are matched by name without case.

`facts.get` (alpha.66): folder, items [[name, size, mtime]] (<= 200) -> facts [[item, {w, h, r, c, l,
cam, lens, iso, f, x, dt, md, rs}]] (keys only when known), serving (false: not a folder this Mac
serves). Same-file check as for thumbnails; one folder at a time for others; at most 8 s.
A Mac in server mode adds `srv=1` to its Bonjour TXT record.
alpha.79: `facts.get` with `memory: true` is answered by any Mac from the details it already holds in
memory (never read for the asker, not even from its own disk): facts [[item, {...}, sidecar]], sidecar =
the date of the sidecar the details were read with (-1: none). The asking Mac uses them only when its own
sidecar lookup gives the same date (within 2 ms) and the file's size and date match; otherwise it reads the
picture itself. Asked of every Mac at once (2 s) per 200 pictures; the host is then asked for the rest.

`clip.get` (alpha.69): folder, items [[name, size, mtime]] (<= 400), describe (true when asking a
host) -> vectors [[item, 512 float32 little-endian, base64]]. Answered from the Mac's description
store (stamps compared within 2 ms); a host in server mode with the CLIP model also describes
pictures of its own shares (same-file check, at most 9 s, capped like thumbnails).

`comm.send` (alpha.84, Comm): message {id, time, from, fromName, to ("" = All), toName, text (<= 4000
characters), items [{path, dir, share {host, share, rel}?}] (<= 200)} -> {ok}. Sent to each receiving Mac
(All = every Mac answering now), 5 s each. The receiver takes who sent it from the proven connection, not
from the message, and finds each item under its own mount through `share` (an item without `share` is on
the sender's own disk: shown, not opened). Text starting with `[...]` raises a message box on the
receiving Mac (PLAN.md decision log 2026-12-02, Comm). An older PhotoLab answers "unknown method": the
sender lists it as not reached.

`room.hello` / `room.bye` / `room.msg` (alpha.120, plugin rooms - Sources/App/PluginRooms.swift): a plugin
working on one file together with the same plugin on other Macs. `room` = the file's {host, share, rel}; each
Mac finds it under its own mount - or, alpha.121, in a folder it shares itself (`sharing -l` and Add Shared
Folder, known whenever the lab network is on; host = its computer name, share = the share's name). `room.hello` {room, since?} -> {here: since or null}: without `since` it only
asks whether that Mac has the file open (and since when); with it, it also says this Mac has (the receiver adds
it to the room and tells its plugin). Members say hello to each other every 5 s; one silent for 15 s or not
answering has left; every 30 s the other Macs are asked again (a room split by the network comes together).
`room.bye` {room}: left. `room.msg` {room, msg} -> {ok}: passed to the plugin as the notice `room.msg`, with who
sent it taken from the proven connection; refused (ok false) from a Mac not in the room. A Mac that joins a
room with members takes a `since` after theirs, whatever its clock says. An older PhotoLab answers "unknown
method": it is simply not in any room.

`shared.get` / `shared.notify` (alpha.165, lab shared lists - Core/LabShared.swift, App/LabSharedStore.swift): small lists
kept the same on every Mac (first `instabinder.captions`, InstaBinder's caption presets). `shared.get` {collection} ->
{records [{id, at (ms), by (Mac id), deleted, json}]} - every record, deletions too. `shared.notify` {collection} -> {}:
the receiver asks the sender `shared.get` and merges (newest `at` wins, ties by the larger `by`). Every Mac also asks
each answering Mac once a minute. Only the listed collections are answered or kept; at most 2000 records, 256 KB of JSON
each. An older PhotoLab answers "unknown method": nothing is merged.

`comm.clear` (alpha.95, Comm): no params -> {ok}. Typing `/clear` in Comm and sending it clears the history on
the sending Mac and sends this to every Mac answering; each clears its own Comm history (nothing else). An
older PhotoLab answers "unknown method" and keeps its history.

Since alpha.63 the client's hello also carries `port` (the port it listens on, 0 if none): a server
that does not know that Mac (another subnet, typed in only on the other side) asks it back at the
address the request came from. `ping` -> {} checks that a Mac answers (used when faces are not shared).

| Method | Params | Result |
|---|---|---|
| `changes.since` | have {origin: newest seq seen}, limit (1-2000) | records (face records, oldest first per origin), more |
| `changes.notify` | - | {} ; the receiver then asks `changes.since` |
| `files.changed` | files [{host, share, rel, old [size, mtime], new [size, mtime]}], folders [{host, share, rel}] | counts mapped |

| `thumbs.have` | folder {host, share, rel}, px, items [[name, size, mtime]] (<= 5000) | have [[item, px held]] - from the cache only; px held >= px asked |
| `thumbs.get` | folder, items [[name, size, mtime, px]] (<= 150) | thumbs [[item, JPEG base64]], at most 6 MB per answer |

`host` / `share` / `rel`: the server and share path the volume was mounted from (share may include
the folder it was mounted at) and the path below the mount; the receiver maps it to its own mount
(same server, else the only volume with that share). `rel` never contains `..`.

## 2. Plugin protocol (PhotoLab -> plugin process, PLAN.md section 9)

- PhotoLab starts the plugin program and talks on its stdin/stdout: one JSON object per line
  (`\n`-terminated, max 16 MiB). Pictures are passed as a path PhotoLab made (a preview or crop
  in PhotoLab's cache folder), never a share path the plugin would read over the network.
- Request `{"id": 7, "method": "...", "params": {...}}`; response `{"id": 7, "result": ...}` or
  `{"id": 7, "error": {"code": "E-PLUGIN-2", "message": "..."}}`; event (no id)
  `{"event": "progress", "params": {...}}`.

| Method | Params | Result | Timeout |
|---|---|---|---|
| `describe` | protocol | name, version, protocol, capabilities [{id, title, inputs, outputs}] | 10 s |
| `run` | capability, inputs | outputs (capability-defined) | per capability |
| `cancel` | id of the running request | ok | 2 s |
| `shutdown` | - | ok, then the plugin exits | 2 s |

Plugins never change files; outputs that mean a change (names for Persons Shown, a folder to
sort into) are carried out by PhotoLab.

### Protocol 2 (alpha.53): plugin bundles and host requests

A plugin is `<Name>.photolabplugin` (Contents/MacOS/<executable>, Contents/Resources/plugin.json
`{id, name, version, protocol, executable, icon, summary}`). `describe` params: protocol,
hostVersion, appearance ("dark" / "light" / "system"); `run` params: capability "window",
appearance, inputs. Messages go both ways: a line with `method` is a request (or, without `id`,
a notification), a line with `result` / `error` answers the sender's own `id`.

The plugin may ask PhotoLab (host requests; PhotoLab answers on the plugin's stdin):

| Method | Params | Result | Notes |
|---|---|---|---|
| `host.log` | level, text | - (notification) | ASCII, no file or folder names |
| `host.foldersChanged` | folders | - (notification) | panes read them again |
| `host.elvis.chooseFolder` | start (Elvis path), title, message | {path} or {cancelled} | alpha.160: PhotoLab's Elvis folder chooser (logs in first if needed) |
| `host.elvis.session` | - | loggedIn, username | alpha.167: plugins have no Elvis access of their own (no address, session or login) - every host.elvis.* request uses PhotoLab's login (asked for when needed, in memory only) |
| `host.elvis.login` | - | username | PhotoLab logs in if it isn't (the user is asked); error if they cancel |
| `host.elvis.search` | q (<= 1,500 characters), num (<= 1,000), start, fields (list or comma text; "all" only for <= 5), sort | hits [{id, metadata}], totalHits | read only; no addresses in the answer |
| `host.elvis.browse` | path | entries [{name, assetPath, directory, collection, ...}] | |
| `host.elvis.createFolder` / `createCollection` | path (an Elvis path; a collection's ends in .collection) | {} / id | never over another |
| `host.elvis.relate` | collection, assets (<= 1,000 ids) | added | "contains" relations; ones already there left alone |
| `host.elvis.upload` | path (a file on a drive), folder (Elvis), conflict (skip / keepBoth / replace), replaceID | id, assetPath, size | PhotoLab streams it; progress {call, bytes, total}; host.cancel stops it. keepBoth: Elvis's free name. replace: the asset of that name in that folder gets the file as a new version - only if confirmed (preflight) |
| `host.elvis.preflight` | title, items [{id, set {field: value}, name, file, folder}] | allowed [ids], refused [{id, why}], cancelled | each asset read fresh and checked (fields as defined and editable; a file field never on a tape asset; a rename only adds or removes a suffix; a Replace only of the same name and folder), then ONE confirmation with examples (now -> after). Afterwards update / rename / upload replace of exactly what was confirmed (or back to the value found) go through without asking; anything else is asked on its own |
| `host.elvis.update` | id, set {field: value} | now (the fields read back) | checked again by ElvisClient |
| `host.elvis.rename` | id, name | assetPath | in place, only a suffix; never over another asset; the folder's count compared before and after |
| `host.elvis.thumbnail` | id | data (base64 JPEG), type | |
| `host.elvis.canDownload` | id | ok, why, size | looks only (nothing fetched): not on tape, offered to this login |
| `host.elvis.download` | id, folder (a drive), name | path | PhotoLab's checked download: never from tape, size-checked, never over another file; progress {call, bytes}. host.files.download refuses the Elvis server |
| `host.busy` | what (omit when done) | - (notification) | alpha.157: PhotoLab won't update while a plugin is busy (and while any change request is unanswered) |
| `host.cancel` | call | - (notification) | stops a running request between files |
| `host.reveal` | path, open | ok | a PhotoLab window on its folder, the item selected; (alpha.60) open: true shows the folder's own contents |
| (notice to plugin) `appearance` | appearance, theme | - | (alpha.65) PhotoLab's theme changed. `theme` (also in describe/run): dark, background, sidebar, alternateRow, text, secondaryText, accent, selection, separator, warning, error (hex), fontFamily, fontSize |
| `host.pdf.combine` | sources, folder, name, replace | path, pages, note | (alpha.70) PhotoLab puts the PDFs together in that order as a new file (PDFKit; never over another file: "name 2"), read back and its page count checked. alpha.166: replace - the earlier file of that name goes to the Trash once the new one is in place (as host.files.writeNew) |
| `host.chooseFolder` | title, prompt, message, start | path, or cancelled | (alpha.60) PhotoLab's own folder chooser (never the system's panel) |
| `host.choose` | title, prompt, message, start, folders, files, types, multiple, saveName | paths ([] = cancelled) | (alpha.60) PhotoLab's own chooser: folders, files of `types`, or a save location (saveName: the name field; never an existing file - Keep Both gives a free name). Nothing is changed. PluginKit.choose works from the main thread |
| `host.exif.read` | files, args | records | reading arguments only (PluginProtocol.exifArgsAllowed) |
| `host.files.rename` | path, name | path | FileOperations.rename |
| `host.meta.write` | items [{path, set {field: value}}] | done, failed, notes, cancelled, summary | the checked writer; fields = MetaField names |
| `host.files.trash` | paths | done, failed [{path, why, noTrash}] | |
| `host.files.deletePermanently` | paths, reason | declined, done, failed | only where there is no Trash; PhotoLab asks the user |
| `host.files.embedSidecars` | pairs [{image, sidecar}] | embedded, failed, notes, cancelled | progress events {call, done, total} |
| `host.sharedText.append` | path, text | ok | only the files AppFiles.sharedTools names, in their folder |
| `host.sharedText.write` | path, text | ok | (alpha.55) the same files, replaced whole: temporary name, read back, renamed over |
| `host.files.makeFolders` | paths | ok | (alpha.55) made where missing; existing folders used as they are |
| `host.files.writeNew` | folder, name, data (base64), replace | path, note | (alpha.59) a new file through FileOperations.writeNewFile (temporary name, read back, put in place; never overwrites); replace: the older file of that name goes to the Trash once the new one is in place (no Trash: the new one keeps "name 2", said in note) |
| `host.files.moveTo` | path, folder, name | path | (alpha.56) into `folder` (made if missing) as `name`, or a free "name 2"; never overwrites (BinderDrop's earlier versions into "z_Previous Versions", and back on Undo) |
| `host.files.copy` | sources, into, conflict (keepBoth / skip / replace) | done [{from, to}], skipped, failed, notes, cancelled | (alpha.55) PhotoLab's checked copy; progress events {call, bytes, total, files, filesTotal}; Replace sends the old item to the Trash, and where there is none PhotoLab asks before replacing files permanently (never a folder) |

Paths must be absolute, outside PhotoLab's own folders and not in Archives. A newer PhotoLab
keeps answering every protocol version in PluginProtocol.supported.

### Protocol 3 (alpha.57): what PhotoLab hands a plugin

A plugin made for protocol 2 keeps working unchanged (PhotoLab speaks 2 and 3). The rule behind
protocol 3: **PhotoLab hands a plugin what it already holds** (the lab's shares are busy; a plugin
reading files itself repeats reads PhotoLab has made).

- `run` inputs: `{folder, selection}` - the front PhotoLab window's folder and its selected items
  (absolute paths, at most 5000; empty in FTP and Archives).
  alpha.118: plus `open` (absolute paths) when PhotoLab started or called the plugin because files it opens
  were double-clicked - in PhotoLab, or in Finder (PhotoLab owns the type). A manifest lists such extensions as
  `"opens": ["instabinder"]` (lower case, no dot); the first installed plugin that lists an extension gets it.
  Plugins that don't know `open` ignore it.

| Method | Params | Result | Notes |
|---|---|---|---|
| `host.selection` | - | folder, selection | the same, at the time of asking |
| `host.picture` | path, maxPixels (64-2048, default 1024) | jpeg (base64), width, height | PhotoLab's thumbnail / preview cache, else the embedded preview through its shared reader; a RAW is never decoded |
| `host.meta.read` | files (at most 5000) | records {path: {MetaField name: value, rating, colorClass}} | PhotoLab's own metadata reader (only the metadata blocks); the file's own values (a RAW's sidecar is a file of its own) |

Changes since protocol 2, for every version:

- `host.meta.write` and `host.files.embedSidecars` go through PhotoLab's one metadata queue, so a
  plugin's write and a window's write never touch the same picture at the same time; plugins need
  not check for locks. The pictures show PhotoLab's "writing" ring meanwhile.
- After them PhotoLab's windows read just the pictures written again; a plugin sends
  `host.foldersChanged` only after renames, moves, copies and removals.
- A plugin's error output is kept; if the plugin ends with an error, its last 20 lines go into
  PhotoLab's log as `W-PLUGIN-1` (ASCII, paths replaced by `<path>`).

### Protocol 4 (alpha.110): a plugin's working file, PhotoLab's variables

Plugins made for protocols 2 and 3 keep working unchanged (PhotoLab speaks 2, 3 and 4). InstaBinder is the
first protocol 4 plugin.

| Method | Params | Result | Notes |
|---|---|---|---|
| `host.files.writeState` | folder, name, data (base64) | path | the first save of a plugin's working file: a new file under a free name (FileOperations.writeNewFile, never over another file). Only names ending in `PluginProtocol.workingFileExtensions` (`.instabinder`) |
| `host.files.writeState` | path, data (base64) | path | later saves: that file replaced as a whole (FileOperations.writeWorkingFile: hidden temporary name beside it, read back and compared, swapped in; no Trash copy per save; either the old or the new file is there at every moment). Only an existing plain file with an allowed extension |
| `host.template.render` | items [{path, text, seq}] (<= 5000) | texts [String], same order | PhotoLab's variables (MetaTemplate: Photo Mechanic's names, fields, capture details), worked out per picture; metadata read only when a text has a variable that needs it. `seq`: {seqn} |
| `host.template.menu` | - | groups [{group, items [[title, variable]]}] | the Variables menu as PhotoLab's own windows show it |
| `host.room.join` | file | ok, reason? ("off": lab network off, "local": not on a share), me {id, name, since}, members [{id, name, since}] (this Mac included) | (alpha.120) this plugin has `file` open: PhotoLab finds the other Macs that have it open (room.hello). Notices then: `room.members` {file, members} when the list changes, `room.msg` {file, from {id, name}, msg} |
| `host.room.send` | file, to ("" = everyone in the room, else a Mac's id), msg (object) | delivered, failed | (alpha.120) a Mac that does not take it has left the room |
| `host.room.leave` | file | ok | (alpha.120) also when the plugin ends |
| `host.paths.lab` / `host.paths.local` | paths / items | items [{host, share, rel} or null] / paths ["" when not mounted here] | (alpha.120) paths as other Macs find them, and back |
| `host.watch` | files (absolute; [] stops) | ok, watching | (alpha.113) PhotoLab watches these files and sends the notice `files.changed` {files} (no id) when any of them changes or goes missing: FSEvents on their folders (changes made on this Mac, local disks and shares), PhotoLab's own writes and the lab network's notices, folders PhotoLab changed. Not seen: changes another Mac makes outside PhotoLab (the plugin checks itself on request). PluginKit hands notices it does not know to `onNotice` |

alpha.115: `host.picture` takes `preview: true` (with maxPixels > 1024): PhotoLab's saved screen-size preview of the file
if it has one, else a full read only when the file is on a local disk or at most 80 MB, else the usual thumbnail. PluginKit:
`PluginKit.levelFor` lets a plugin set its own windows' level (else PhotoLab's usual: above PhotoLab while it is in front);
a dark theme gives plugin windows macOS's dark appearance (darkAqua, 10.14+; vibrantDark before).

### Protocol 5 (alpha.132): finding files, Archives, downloads, ratings

Plugins made for protocols 2-4 keep working unchanged (PhotoLab speaks 2-5). The Approved plugin is the first protocol 5
plugin.

| Method | Params | Result | Notes |
|---|---|---|---|
| `host.files.find` | roots, contains (2+ characters, any case), types (extensions), skip (folders), skipNames (folder names, lower case), limit (<= 20000, default 5000) | items [{path, size, mtime, btime, dev, ino}], scanned, unavailable (roots), cancelled, limited | PhotoLab's own lister (getattrlistbulk: one request per folder, also on shares), off the main thread. Never followed: links, packages, hidden items, every user's Library folder, Archives. Progress {call, scanned, found}; host.cancel stops it |
| `host.archives.find` | text (3+ characters), types | items [{path ("" when its drive isn't connected here), index, name, size, mtime, connected}], status, indexes | Find Anything's indexes in PhotoLab's Archives (this Mac's), read-only |
| `host.files.download` | url (http/https), headers, folder, name, size? | path | PhotoLab downloads (the plugin's session cookie in headers), checks the size, then puts it into `folder` with its checked copy under a free version of `name` (never over another file). Progress {call, bytes, total}; host.cancel stops it. Settings > Lockdown counts it as a copy |
| `host.meta.write` | items [{path, set?, rating?}] | as before | `rating` 0-5 (0 removes it); `set` may be left out when only the rating is written |

alpha.132: PhotoLab's metadata writer also writes PDFs (XMP only: Special Instructions, rating, the other XMP fields).
ExifTool writes a PDF as an incremental update; PhotoLab checks that the original is an unchanged prefix of the new file
(PDFUpdateCheck) before the new version takes its place.

### alpha.165 additions (no new protocol number: plugins see "unknown method" from an older PhotoLab)

| Request | Params | Result | Notes |
|---|---|---|---|
| `host.template.render` | items [{path, text, seq, steps?}] | texts | `steps` (FindReplaceStep JSON: find, replace, regex, case): run in order on the text after its variables; Find and Replace with may hold variables, worked out for that picture (in a regex taken literally). InstaBinder's caption presets |
| `host.lab.shared.get` | collection | records [{id, at, by, deleted, json}], lab (on/off) | a lab shared list as this Mac holds it |
| `host.lab.shared.put` | collection, id, json (absent = delete) | ok, record | kept now and told to the other Macs at once |

Notice `lab.shared.changed` {collection}: another Mac's change was merged here (sent to every running plugin).

