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
| `host.cancel` | call | - (notification) | stops a running request between files |
| `host.reveal` | path | ok | a PhotoLab window on its folder, the item selected |
| `host.exif.read` | files, args | records | reading arguments only (PluginProtocol.exifArgsAllowed) |
| `host.files.rename` | path, name | path | FileOperations.rename |
| `host.meta.write` | items [{path, set {field: value}}] | done, failed, notes, cancelled, summary | the checked writer; fields = MetaField names |
| `host.files.trash` | paths | done, failed [{path, why, noTrash}] | |
| `host.files.deletePermanently` | paths, reason | declined, done, failed | only where there is no Trash; PhotoLab asks the user |
| `host.files.embedSidecars` | pairs [{image, sidecar}] | embedded, failed, notes, cancelled | progress events {call, done, total} |
| `host.sharedText.append` | path, text | ok | only the files AppFiles.sharedTools names, in their folder |
| `host.sharedText.write` | path, text | ok | (alpha.55) the same files, replaced whole: temporary name, read back, renamed over |
| `host.files.makeFolders` | paths | ok | (alpha.55) made where missing; existing folders used as they are |
| `host.files.moveTo` | path, folder, name | path | (alpha.56) into `folder` (made if missing) as `name`, or a free "name 2"; never overwrites (BinderDrop's earlier versions into "z_Previous Versions", and back on Undo) |
| `host.files.copy` | sources, into, conflict (keepBoth / skip / replace) | done [{from, to}], skipped, failed, notes, cancelled | (alpha.55) PhotoLab's checked copy; progress events {call, bytes, total, files, filesTotal}; Replace sends the old item to the Trash, and where there is none PhotoLab asks before replacing files permanently (never a folder) |

Paths must be absolute, outside PhotoLab's own folders and not in Archives. A newer PhotoLab
keeps answering every protocol version in PluginProtocol.supported.
