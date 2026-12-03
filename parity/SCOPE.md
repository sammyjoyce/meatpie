# Port scope record

This record governs the port of [pi-durable](https://github.com/earendil-works/pi/tree/main/packages/durable) to Zig
in meatpie. The operator is Sam Joyce. Only the operator decides scope, cuts and accepted differences. An entry marked
**Open** or **Proposed** is not a decision.

## Decision

Decided by the operator on 2026-12-02:

- The goal is a Zig runtime inspired by pi-durable. It is not a line-by-line port.
- The port covers the whole package in the end. It starts with storage and grows piece by piece.
- The reference is pi at Git commit `3fc56bc45b66005fad703a09fc75ebd7283a2bbd`, not the npm release 1.7.0.
- The operator writes the Zig by hand. Agents write the comparison driver in this directory, scaffold contracts, and
  review.
- The design roughly follows pi-durable, changed where idiomatic Zig asks for it. Storage is a module.

**Open:** the pain that the port removes. The operator has not stated it.

A consequence follows from the goal. An oracle fights every intentional change, and "inspired by" means such changes
are expected. **Proposed:** the oracle binds only storage, where the contract does not depend on the language. Each
intentional difference there gets a ruling in `rulings.json`. The layers above storage (session, tasks, scheduler,
harness, tools) take closures in their API and get no differential check. Their reference is `docs/spec.md` at the
pin.

## Storage design decisions

Decided by the operator on 2026-12-02, each with the cost the operator accepted:

| Topic | Decision | Accepted cost |
| --- | --- | --- |
| JSONL files | The same layout as pi. Bytes may differ. | File bytes are not compared. The cross-open check tests that each implementation opens the other's files. |
| Record representation | Whole records as checked JSON bytes. A tree exists only while a document value is rebuilt. | The operator writes the scanner that checks JSON and finds the index fields. Nothing checks record shapes at compile time. |
| Read lifetime | A result is borrowed from storage and is valid until the next commit. | A result held across a commit can point at freed or reused memory. No check sees this. |
| Memory bounds | Fixed capacities from init options, allocated once. | "Storage full" is a failure pi does not have. A pi directory larger than the capacity cannot be opened. |
| Where state lives | Every backend keeps all state in memory. What varies is a small log under storage. | Memory grows with history up to the capacity. A backend that reads from disk would change every read call. |
| Dispatch | The varying part is a compile-time parameter. | The storage type and whatever holds it become generic. No run-time choice without a wrapper. |
| I/O | Non-blocking, with completion callbacks, for the file backend. The baskingspot libraries fill what `std.Io` lacks. Revised on 2026-12-02 by JSONL choice 3. A commit's file work is non-blocking, and an open with its recovery blocks. | Hand-written state machines, and an event loop at the JSONL slice. An open stalls its thread. |
| Commit in the first slice | Superseded on 2026-12-02 by the upfront JSONL scaffold. `commit` takes a completion and a callback for every log. The memory log calls back before `commit` returns. | The memory slice already has the signature of the JSONL slice, so no signature changes later. |
| Failures | Assert on a caller's mistake. Zig errors are for fatal failures only. | See the next row. |
| Failure answers for the driver | Revised again on 2026-12-02 by JSONL choice 5. Storage owns the rules. `commit` judges each batch against the state that the batches before it left, and ends with the outcome `refused` and pi's refusal, in pi's order. `checkBatch` is private. The probe sends each commit as the driver sends it. For the read failures it asks `conversation` and `documentRecord`. It keeps no index. | The probe cannot ask about a batch without committing it. A refusal costs the work of the batches before it, as in pi. |
| Calls after close | No closed state. `deinit` asserts that nothing is in flight. The probe answers `closed`. | One upstream case tests the probe. |
| Scan cursors | A typed cursor that only storage creates and that carries its order. | Whoever turns a cursor into bytes for a host parses it back and rejects bad input there. |
| String form | Strings stay JSON text with the escaping that JSON.stringify writes, required at commit. This gives pi's truncation results exactly. | A caller that escapes another way makes a caller's mistake. A count of UTF-16 units walks escapes of 1 to 6 bytes. |
| Document value | The caller supplies the buffer. | The caller sizes it from a capacity option. A buffer that is too small is a caller's mistake. |
| Reclamation | Compact when space runs out. | A commit can stall while live bytes move, and every stored offset changes. |
| Commit granularity | Revised on 2026-12-02 by JSONL choice 2. Several batches for each commit. A refusal, a full storage or a failed write ends the commit. The batches before a refusal or a full storage stay stored, as in pi. | The earlier all-or-none rule for a full storage is gone. A caller that gets `storage_full` holds a stored prefix. pi's Session fails either way. |
| ID range | The operator's rule: the most performant choice that is closest to pi. Both candidates run at the same speed, so the rule gives a cap at 2^53 - 1. | A limit that comes from JavaScript. |
| Build mode | Decided later, before the first release. | Until then nobody knows which asserts protect stored data in a shipped build. |
| First slice | The operation applier, the full memory storage and the probe together. | The largest slice before the first green check. |
| Probe | An agent writes it, after the operator's storage signatures exist. | Hand-written mode is suspended for that one program. The operator is not the first caller of the storage API. |
| First scaffold | Four contract files after the scaffold review of 2026-12-02: `src/json.zig`, `src/Replay.zig`, `src/ContentStore.zig` and `src/Storage.zig`, each with inline test stubs that state one claim. `ContentStore.zig` holds the bytes and reclaims what Storage releases. The JSONL scaffold renamed `Storage.zig` to `storage.zig` and added five files ("JSONL slice decisions" below). | The shape of storage is fixed before the scanner is written. |
| Build files | The operator ran `zig init`, then asked the agent to put `build.zig`, `src/root.zig` and `src/main.zig` in order. `build.zig` keeps the template's wiring with one change: the library module carries `-Doptimize`. The JSONL scaffold also gives the library the module `uring`. | The operator did not write the build wiring. |
| The `meatpie` executable | It has no job yet. `src/main.zig` holds a `main` stub that panics. The probe gets its own file and build step. | `zig build` makes a binary that only panics. |
| Non-goals of the first slice | The SQLite backend. Use from more than one thread. | The layer above sends one call at a time. |

The operator did not make these non-goals: cancellation, systems other than Linux, and the IndexedDB, Chord store and
Cloudflare backends. They stay possible. JSONL and the log are outside the first slice by the slice decision.

### JSONL slice decisions

Decided by the operator on 2026-12-02. He chose to scaffold the whole JSONL slice before any body exists, in
hand-coded architect mode, with a second pass on the architecture. Two design candidates and a cross-judge led to one
synthesis. The operator answered "go", which accepts the synthesis and its five default choices:

| Topic | Decision | Accepted cost |
| --- | --- | --- |
| Upfront scaffold | Contracts and claim tests for the whole slice, in `src/storage.zig`, `src/jsonl.zig`, `src/jsonl_log.zig`, `src/io.zig`, `src/SimIo.zig` and `src/LinuxIo.zig`, before the memory storage has a body. | The shape is fixed before any body tests it. A contract that a body proves wrong changes several files. |
| Memory first | `commit` applies its batches to memory, gives the log a copy of their lines, and calls back once the log holds them. Reads answer from memory while a publish runs. pi applies memory before its first `await` too. | A read during a publish can see a batch that a crash then loses. pi's Session never makes such a read, because a job never touches a key that an unpublished commit wrote (spec section 4, group commit). |
| Log contract | A log has `stage`, which copies one commit's lines and cannot fail, and `publish`, which makes them last and calls back. Storage bounds a commit by `commit_writes_max` and `commit_bytes_max`. | Two more capacities. A commit past them ends at `storage_full`, a failure that pi does not have. |
| Failed I/O | Any failed write, flush or open during a commit ends it with `io_failed`. Then only `deinit` is legal. pi poisons its storage the same way. | The caller cannot retry. It reopens. |
| Recovery | An open reads every file, checks them by pi's rules (`jsonl.Plan`) before it applies anything, and applies through `storage.Recovery`. A writable open changes no file until recovery succeeds. | Recovery holds a directory's bytes in memory, bounded by `recovery_file_bytes_max`, `recovery_files_max` and `recovery_plan_bytes_max`. |
| Choice 1: power mode | `power_loss` keeps pi's order of writes and flushes, plus one flush of `main.jsonl` before the callback. | One more flush for each commit in power mode. In return a callback means the marker is on disk, which pi does not promise. |
| Choice 2: full storage partway | pi's stored prefix. See "Commit granularity" above. | See "Commit granularity" above. |
| Choice 3: blocking open | An open and its recovery use blocking calls. A commit does not. io_uring cannot list a directory, and `uring` has no `ftruncate`. | An open stalls its thread. The other choice was a helper thread. |
| Choice 4: reclamation on disk | Sidecars of finished tasks are removed only at a writable open. pi also removes them after each commit. | Sidecars grow on disk until the next writable open. |
| Choice 5: `checkBatch` | It leaves the public API. `commit` answers refusals. See "Failure answers for the driver" above. | See "Failure answers for the driver" above. |

### Agent decisions

Decided by the agent on 2026-12-02, after the scaffold review and during the JSONL scaffold. The operator asked the
agent to make these calls and can reverse any of them:

| Topic | Decision | Accepted cost |
| --- | --- | --- |
| A copy of a source past a bound | `commit` ends with `storage_full` at a copy whose source value passes `document_bytes_max`. This replaces the refusal `document_copy_rejected` of the scaffold review. | pi stores that copy. A capacity failure is the cost already accepted for fixed capacities, and a refusal would name a rule that pi does not have. No script reaches it: the largest value in a script is 17,835 bytes. |
| Size of `storage.zig` | One file for now: 1,646 lines, 731 of them tests. The private checks of a batch stay in it, because rules C1 to C7 read the private indexes of the tables, and those fields do not exist yet. | The file grows with the bodies. Decide the split once the fields exist. Move the checks out if they read storage through a few lookups only. |
| Text of a copy's base | `init` allocates a buffer of `document_bytes_max` bytes for it. A replay over stored content ends before the next `ContentStore.reserve`, because a reserve moves the bytes that the replay reads. | One more buffer of `document_bytes_max` bytes. A commit cannot keep a rebuilt source across the reserve that makes room for its copy. |
| Handles during a replacement | `ContentStore.reserve` takes the handles that a replacement releases: those of a replaced task or submission, and of a current-only document's base and the deltas after it. They count as free, they end when the reserve succeeds, and they stay live when it fails. This replaces "release after a reserve that succeeded". | A third parameter on `reserve`. In return a full store takes a replacement of equal size, as pi does. |
| `Self` in generic types | A type that a function returns names itself `Self`, through `const Self = @This();`. ziglint Z022 requires it, and a struct literal cannot use the name of the constant that holds it. | A second exception to "only a file-as-struct keeps `@This()`" in AGENTS.md. |
| `jsonl_log.zig` | The synthesis named the file `JsonlLog.zig`. It holds a generic function and an enum, not one struct, so Zig's naming rule gives `jsonl_log.zig`. | The name differs from the synthesis. |
| Recovery callbacks | `storage.Recovery` is a context pointer and two function pointers. | Type erasure at one seam. A log type that named the storage type would make the two generic types depend on each other. |
| Nesting limit | `json.validate` takes `depth_max` from its caller, at most `json.depth_option_max` (72). A JSONL line allows `json.depth_max + 3`, for its envelope. | Every caller of `validate` passes a limit. |
| Depth in pi's files | A value in a pi file nested deeper than `json.depth_max` (64) is `StorageFull`, a capacity, not `Corrupt`. | A pi directory with deeper values does not open. pi has no limit. The scripts need 44. |
| Hand-edited lines | A line that only a hand edit makes is `Corrupt`. Such a line has whitespace between tokens, a byte-order mark, or `1.0` or a negative number where pi wants a safe integer. A sidecar name whose ID passes 2^53 - 1 is the same. | pi opens such a directory and this port does not. pi's writer never makes one. |
| `uring` dependency | `zig fetch --save` added `uring` v0.4.0 for LinuxIo's data plane. AGENTS.md allows a baskingspot library when `std` lacks what it does, and `std.Io` has no io_uring loop with completions that the caller owns. | Linux only. `LinuxIo.zig` imports it once its fields need it, because ziglint rejects an unused import (Z013). |
| SimIo | A simulated file system for tests. Each file and name has what a process sees and what lasts. A seed orders completions. It models a process crash and a power loss with lost or torn appends. It has no tree of directories. | The creation of a directory below the root is not modeled. |
| Repair under `power_loss` | A writable open flushes every kept sidecar, `main.jsonl` and the directory before it cuts or removes anything. | Stronger than pi, and an open does more flushes. |
| A broken ring | `LinuxIo.tick` answers `IoFailed` when the ring itself breaks, and the process ends. | No way to recover a broken ring without a restart. |
| Memory log callback | `MemoryLog.publish` calls back before it returns, so a commit on memory reports before `commit` returns. | A caller must accept its callback during `commit`. |

### Open choices and measured facts

**Open.** The scaffold of 2026-12-02 had to choose where the design is silent. Each choice is marked `ASSUMPTION`
in the source (26 marks after the JSONL scaffold of 2026-12-02). The ones that change behavior:

- **Whitespace.** `json.validate` rejects whitespace between tokens. pi's files hold one JSON object on each line, so
  a line feed in bytes that storage writes unchanged would break a line.
- **Errors beyond `StorageFull`.** `IdSpaceExhausted`, `DocumentCorrupt` and `DocumentTooLarge` are Zig errors. The
  last two exist because a commit does not replay a delta, so a bad or oversized result shows only at a read.
- **A failed commit ends borrows**, because reclamation can move bytes before the commit finds that it does not fit.
- **A repeated key** in an object is accepted, and the last one counts, as in JSON.parse.
- **Types.** One ID type for each table, seven capacities in `Options`, and a nesting limit of 64 with 8 more levels
  for a caller's envelope.
- **Replay scratch.** `Storage.init` allocates the scratch memory of one rebuild, sized by
  `Options.replay_scratch_bytes_max`. A value whose working form does not fit fails its read with `DocumentTooLarge`.
- **Content handles.** A `ContentStore` handle reads the same bytes after a move, so the tables never learn that bytes
  moved. The store holds `record_count_max + revision_count_max` handles.
- **A failed reserve** leaves no reservation in `ContentStore`.
- **Hand-edited JSONL lines** are `Corrupt` ("Agent decisions" above).
- **One I/O error.** `Io` reports `IoFailed` for every failure, so a full disk and a broken one look the same.
- **A close error** does not undo a write that completed, and a write that must last is flushed before its close.
- **A broken ring** ends the process.
- **A record without an index field** is accepted at recovery, because pi may accept one. pi's writer never writes one.

Also open: which build mode ships, what the `meatpie` executable does, and the pain that the port removes.

The probe sends each commit as the driver sends it. `commit` answers a refusal itself and keeps the batches before it,
which is pi's answer. The tests in `src/storage.zig` cover a commit of several batches.

The probe reads requests with `json.zig`. `std.json` and `json5` both answer `SyntaxError` for an escaped lone
surrogate such as `"\ud83d"`, and one script sends one (PROTOCOL.md, "Framing"). Measured on 2026-12-02 with Zig
0.17.1.

What the 37 scripts need from a fixed-capacity storage, measured on the oracle: a record of 17,922 bytes, 7 writes in
a batch, 3 batches in a commit, a page of 16 records, JSON nested 44 deep, a path of 4 segments, 51 stored records and
41,274 stored bytes in one script, 50 revisions of one document, a document value of 17,835 bytes, and the ID
2^53 - 1. No script leaves more than 474 dead bytes, so no check sees reclamation.

## Contract to preserve

For storage only:

1. **Proposed:** behavior. For each script, the Zig storage answers every call as the oracle does: results, failure
   codes, record IDs and commit seqs. The `conformance` and `differential` checks test this.
2. **Decided:** JSONL files have pi's layout, and each implementation opens what the other wrote. The `cross-open`
   check tests this. File bytes may differ.

Not part of the contract: the Zig API's shape, internal structure, failure message text, cursor content, the order of
object keys, number formatting, and file bytes.

## Stays in the original language

**Open.** Nothing is decided.

## Cuts

None decided. **Proposed** candidates, each for the operator to accept or reject with a date and a reason:

- The IndexedDB backend. It runs only in a browser.
- The Chord store backend. It needs Chord's store.
- The Cloudflare Durable Object adapter.
- The SQLite backend. It needs a C library, and the dev shell has none.

## Module graph

**Proposed** for the memory and JSONL slices, as scaffolded. Dependencies point one way:

```text
std  <-  json.zig  <-  Replay.zig  <-  storage.zig  <-  jsonl.zig  <-  jsonl_log.zig  <-  root.zig  <-  main.zig, the probe
std  <-  ContentStore.zig  <-  storage.zig
std  <-  io.zig  <-  SimIo.zig, LinuxIo.zig, jsonl_log.zig
uring  <-  LinuxIo.zig
```

Every file is under `src/`. `storage.zig` and `LinuxIo.zig` do not import their dependencies yet. ziglint rejects an
unused import, so each import arrives with the field that uses it.

- `json.zig`: the canonical form of JSON text, and readers that copy nothing.
- `Replay.zig`: pi's seven document operations on that text, as one rebuild of one document value. It is a file of
  its own because the type holds state. Its error set is `Replay.Error`.
- `ContentStore.zig`: the bytes of record text and document content in fixed capacity, with reclamation. A handle
  reads the same bytes after the bytes move. Storage decides what no read can reach and releases it.
- `storage.zig`: the storage with fixed capacity, generic over its log, and `MemoryLog`. `commit` judges each batch
  and answers pi's refusal.
- `jsonl.zig`: pi's JSONL format as pure functions over bytes. It names files, writes and reads lines, and plans what
  an open recovers and repairs.
- `jsonl_log.zig`: `JsonlLogType(Io)`, the log that keeps pi's JSONL directory.
- `io.zig`: the `Io` contract that a JSONL log asks for, and its shared types.
- `SimIo.zig`: the `Io` contract on a simulated file system, with crash and power loss, for tests.
- `LinuxIo.zig`: the `Io` contract on Linux, with io_uring for the data plane.
- `root.zig`: the root of the library module `meatpie`. It exports `json`, `storage`, `io`, `JsonlLogType`, `Access`,
  `LinuxIo`, `SimIo`, `JsonlStorage` and `MemoryStorage`, and it names every library file so that the test step
  reaches their tests. A new library file needs a line there. `LinuxIo.zig` is named on Linux only.
- `main.zig`: the `meatpie` executable. It uses the library through the module only.

## Library assessment

Assessed by the agent on 2026-12-02, at the operator's request. It adds no library. The operator decides each one.

The agent fetched stdx v0.7.0, testingx v0.6.0 and json5 v0.2.0 into a scratch project outside the repository, and
ran tests of the parts named below on Zig 0.17.1. Each of the three builds. For every other library, the agent
searched the oracle's packages for the work that the library does. A claim about an API comes from the library's
source or from a test.

For storage, `uring` stays the only dependency. No other library is needed now.

| Library | Finding | Verdict |
| --- | --- | --- |
| `uring` v0.4.0 | LinuxIo's data plane. Facts below. | Added ("Agent decisions"). |
| `stdx` containers | Each fixed-capacity type takes its capacity at compile time. Every capacity of this port comes from `Options` at run time. std's containers, sized once in `init` and filled with the `AssumeCapacity` calls, keep the rule that only `init` allocates. | No. |
| `stdx.btree` | Combined integer keys and a scan from a key work. It iterates forward only, and every scan of this port also runs in descending order. It creates and frees nodes as it grows (`src/btree/map.zig`, lines 768 and 775), so only an allocator over pools that `init` reserves would keep the allocation rule. pi keeps sorted arrays of IDs and finds places by binary search (`memory.ts`, `insertSorted`). | Not now. Port pi's sorted arrays, and measure before a tree. |
| `stdx.fmt.atoiWith` | On `u53` with `.leading_zeros = .reject` and `.plus_sign = .reject`, it gives the grammar of the ID in a sidecar name (`jsonl.classifyName`). Its `error.Overflow` is `sidecar_id_unsafe`. Tested. | Optional. It saves a short loop at two call sites. |
| `stdx.utf8` | `validUpTo` rejects the bytes of an encoded surrogate. Tested. | Optional. `std.unicode` makes the same check. |
| `utf` v0.2.4 | Facts below. A `t` operation counts the UTF-16 units of escaped JSON text, where `\n` and `\ud83d` are one unit each (Replay.zig). `utf` counts the units of raw UTF-8. | No. Replay.zig counts its own units. |
| testingx's runner | A panic stops its whole run ("Panics" in its guide). The built-in runner reports each crash and goes on, which the stub tests need. | Not while tests stop at stubs. |
| testingx's fixtures | A txtar archive becomes data at compile time. A plain section always ends with a line feed and a torn file does not, so a torn file goes in base64. SimIo would need a way to load a directory from bytes. | Later, for cross-open fixtures, beside the built-in runner. |
| testingx's benchmarks, `tracy`, `fastmem` | The feature audit lists storage benchmarks as missing. Performance work has not started. | Performance phase. |
| `json5` v0.2.0 | The table below. It also builds a `std.json.Value` tree, writes text back in another form (`"\u00e9"` comes back as `"é"`), and allows 256 levels of nesting. No oracle source mentions JSON5. | No. |
| `cli` | The probe takes its settings in an `open` request. The executable has no job. | No. |

json5 against pi's rules, tested on 2026-12-02:

| Input | json5 | pi's `JSON.parse` |
| --- | --- | --- |
| A raw U+2028 in a string, as JSON.stringify writes it | Refuses | Reads |
| An escaped lone surrogate, which the wire protocol keeps | Refuses | Reads |
| An unquoted key | Reads | Refuses |
| A comment | Reads | Refuses |
| A trailing comma | Reads | Refuses |
| `NaN` | Reads | Refuses |

Above storage, `durable` depends on `pi-ai`, `chord`, `pi-codemode`, `pi-images`, `pi-schema`, `pi-telemetry`, `photon`
and `diff`. The other libraries matter only if the port grows past storage:

| Library | Where pi does that work | Verdict |
| --- | --- | --- |
| `http`, `tls` | pi-ai calls model providers. 59 source files in the oracle's packages call `fetch(`, and chord uses `EventSource` in 7. | The first need above storage. `tls` needs openssl in `flake.nix`. |
| `websocket` | pi-ai in 6 files, the harness's handshake timeout, and chord's sync in 28 files. | With `http`. |
| `compress` | zstd request bodies for the Codex provider in pi-ai, and gzip in `chord/src/sync/batch.ts`. | With `http`. |
| `sigv4` | pi-ai's Bedrock provider. | Only if that provider is ported. |
| `metrics` | pi-telemetry has counters, up-down counters and histograms. Whether its export matches Prometheus text is not checked. | Open. |
| `image` | `durable` depends on pi-images and photon. | Blocked. v0.1.0 supports Zig 0.16 only. |
| `toml` | coding-agent and env only. coding-agent also reads YAML, and baskingspot has no YAML library. | Not this port. |
| `protobuf`, `grpc` | One theme file in coding-agent, and a retry helper that names gRPC. | No. |
| `pg`, `bencode`, `aho-corasick` | Nowhere in the oracle. | No. |
| `html` | Not searched. | It does not build on Zig 0.17. |

Facts about the baskingspot libraries, read from their source:

- `utf` v0.2.4: `utf.length.utf16FromUtf8` counts the UTF-16 units of UTF-8 text on any input. `utf.validate.utf8`
  rejects an encoded surrogate. No function gives the byte position of the Nth UTF-16 unit.
- `uring` v0.4.0: Linux only. `Loop(Tag)` is generic over a 64-bit tag at compile time. It wraps `openat`, `read`,
  `write`, `writev`, `fsync`, `renameat`, `unlinkat`, `mkdirat`, `statx`, `close` and `cancel`. It has no wrapper for
  `ftruncate`, and io_uring has no operation that lists a directory. pi's JSONL backend needs both only when it opens a
  directory.

## First slice scaffold

Tests are inline, at the bottom of the file that they cover. The operator ruled out separate `_test.zig` files, and
moved the applier from `src/delta.zig` to `src/Replay.zig`.

| Date | Command | Result |
| --- | --- | --- |
| 2026-12-02 | `zig fmt --check build.zig src/` | Clean. |
| 2026-12-02 | `ziglint build.zig src/` | One finding: Z030 on the `deinit` stub. It goes away when the body exists. |
| 2026-12-02 | `check_scaffold.py --mode impl` on the contract part of the three library files, on `build.zig` and on `src/main.zig` | Passed. One warning: `main.zig` has no subgoal, because the executable has no job. |
| 2026-12-02 | `zig build` and `zig build --cache-poison=disallowed` | Both pass. The binary is `zig-out/bin/meatpie`. |
| 2026-12-02 | `zig build test --summary all` | Red, as intended: 40 tests, 1 passed and 39 stopped at a stub (12 in `json.zig`, 14 in `Replay.zig`, 13 in `Storage.zig`). |
| 2026-12-02 | `zig build test -Doptimize=ReleaseSafe` and `ReleaseFast`, with `--verbose` | The mode reaches the library's test binary. With the `zig init` template it did not: those tests ran in Debug. |
| 2026-12-02 | Every check above, after the review, on a copy without the operator's unfinished `std.debug.assert(` in `json.Elements.next` | `zig fmt` clean. `ziglint` gives Z030 on the two `deinit` stubs only. Both builds pass. 49 tests, 1 passed and 48 stopped at a stub. `refAllDecls` on every type passes. `check_scaffold.py --mode impl` passes on the contract part of the four library files. |
| 2026-12-02 | `zig build` on the tree itself | Failed at `src/json.zig:101`, the operator's unfinished line, and nowhere else. At the operator's request the line became a `TODO(you)` comment. Every check above then passed on the tree itself. |

| 2026-12-02 | JSONL scaffold: `zig fmt --check build.zig src/` | Clean. |
| 2026-12-02 | JSONL scaffold: `ziglint build.zig src/` | Four findings, each Z030 on a `deinit` stub outside a generic type: `ContentStore`, `MemoryLog`, `SimIo` and `LinuxIo`. They go away when the bodies exist. |
| 2026-12-02 | JSONL scaffold: the `**` grep from AGENTS.md | No match in the project's source. Every match is under the untracked `evals/`. |
| 2026-12-02 | JSONL scaffold: `zig build` and `zig build --cache-poison=disallowed` | Both pass, with `uring` fetched. |
| 2026-12-02 | JSONL scaffold: `zig build test --summary all` | Red, as intended: 86 tests, 1 passed and 85 stopped at a stub (13 in `json.zig`, 15 in `Replay.zig`, 5 in `ContentStore.zig`, 22 in `storage.zig`, 14 in `jsonl.zig`, 9 in `jsonl_log.zig`, 5 in `SimIo.zig`, 2 in `LinuxIo.zig`). The test that passes is the `test` block of `root.zig`. |
| 2026-12-02 | JSONL scaffold: `check_scaffold.py --mode impl` on the contract part of seven library files and on `build.zig` | Passed with no warning. |
| 2026-12-02 | JSONL scaffold: the claim script | Each of the 85 tests has a `// Claim:` line, calls `fixtures.unasserted`, and returns `error.TodoWriteAssertions`. |

The scaffold validator rejects `try` lines, so it ran on the part of each library file above its tests. It does not
read Zig tests, so the claim of each test was checked by a script. `src/root.zig` has no function body, so the
validator does not apply to it.

## Oracle pin

| Item | Value |
| --- | --- |
| Repository | `https://github.com/earendil-works/pi.git` |
| Revision | `3fc56bc45b66005fad703a09fc75ebd7283a2bbd` |
| Package | `packages/durable` |
| Path | `parity/.oracle/pi`, gitignored |
| Source of truth | `parity/oracle.json` |
| Read-only | Every run fails when the checkout is at another commit or has local edits (`src/verify-oracle.ts`). |

The pin does not move by itself. A move is a named catch-up: `README.md` gives the steps.

At the pin, the storage subpaths load from source. The package root does not: it imports pi-ai, which needs a build
that the installer does not make. A later phase that drives the harness must add that build.

## Verifier

```bash
cd parity
npm run oracle:install
npm run typecheck && npm run lint && npm run self-check
PARITY_SUBJECT=zig-out/bin/storage-probe npm run parity
```

| Date | Pin | Command | Result |
| --- | --- | --- | --- |
| 2026-12-02 | `3fc56bc` | `npm run self-check` | 587 passed in 55 seconds: the reference subject on memory, JSONL and SQLite. |
| 2026-12-02 | `3fc56bc` | `npm run typecheck`, `lint` and `self-check` in a clean `nix develop` shell | All passed with Node 24.22.3, before the cross-open check existed: 259 passed. |
| 2026-12-02 | `3fc56bc` | `npm run oracle:install` in a fresh copy | Checkout and packages in 12 seconds. |
| 2026-12-02 | `3fc56bc` | `PARITY_SUBJECT=zig-out/bin/storage-probe npm run parity` | 69 failed, 20 passed. Expected: no Zig probe exists. |

The self-check measured these facts about the oracle:

- The 37 scripts make 584 storage calls. 37 of them expect a failure answer: 23 refused batches, 9 rejected reads, 3
  calls after close and 2 exhausted mints. Those 37 calls are in 18 scripts.
- 21 of the 32 upstream cases use no documents. They hold 282 of the 584 calls.
- The oracle's memory, JSONL and SQLite backends give the same transcript for every script.
- Under the cross-open schedule, the 37 scripts and their state walks make 2,085 calls and 234 restarts for each
  variant and backend.
- A reopened oracle mints an ID again when nothing stored it.

## Coverage boundary

A green run is not parity. The battery runs 37 scripts: the 32 cases of the upstream storage suite and 5 scripts for
what that suite leaves out (four document operations, eight refusals, absent records, hard JSON values). On a
persistent backend, the cross-open check also restarts the storage after every commit and reads back everything it
holds.

The battery cannot see these:

- **Aliasing and lifetimes.** The wire copies every value, so the upstream cases that check detached values pass for
  any subject. Zig tests must cover a caller that changes or frees its data after a commit, and a reader that changes
  or keeps a result.
- **Key order, number text and file bytes.** Transcripts compare parsed JSON with sorted keys.
- **Cursor content and failure message text.** Both are replaced before comparison.
- **Calls outside the contract.** No script sends a malformed cursor, an unknown scan order, a limit below 1, or an
  operation that cannot apply.
- **Close.** A probe can answer `closed` by itself, so the Zig storage's own behavior after `deinit` is not tested.
- **Cancellation.** No request carries the oracle's `Context`. The optional `publishing` hook is not called.
- **A crash inside a commit.** The driver stops a subject only after it acknowledged a commit. Nothing tears a write,
  and nothing tests loss of power, the `fsync` order, the read-only open or reclamation under a crash. The Zig tests
  in `jsonl_log.zig` and `SimIo.zig` cover these against the simulated file system only.
- **Overlapping commits.** Requests arrive one at a time, so a second commit never starts before the first one ends.
- **SQLite files.** Their content is not compared.
- **Bounds and speed.** Scripts are small.
- **Everything above storage.**

## Feature audit

Status is `matches`, `partial`, `missing` or `in-flight`. An `in-flight` row is locked by whoever works on it. The
audit covers storage only. The layers above it are not audited yet. The `in-flight` rows are the first slice: the
operator implements them from the scaffold.

| Component | Oracle source | Status |
| --- | --- | --- |
| Document operations: `r`, `s`, `d`, `a`, `t`, `p`, `m` | `chord/src/delta/index.ts` | in-flight |
| JSON values: parse, copy, write | `chord/src/json.ts` | in-flight |
| Record ID minting and the global ID namespace | `storage/memory.ts` | in-flight |
| Commit: batch checks, atomic batches, seqs, stop at the first refusal | `storage/memory.ts` | in-flight |
| Conversations: records, owner indexes, scans | `storage/memory.ts` | in-flight |
| Entries: scans through fork ancestry, head markers, commit seq | `storage/memory.ts` | in-flight |
| Tasks: replacement, status index, scan filters | `storage/memory.ts` | in-flight |
| Submissions: replacement, request index, status index | `storage/memory.ts` | in-flight |
| Documents: incarnations, addresses, lifetimes, history modes, copies | `storage/memory.ts` | in-flight |
| Scan cursors and scan order | `storage/scan.ts` | in-flight |
| Memory backend | `storage/memory.ts` | in-flight |
| JSONL backend: file layout, commit protocol, recovery, reclamation | `storage/jsonl/storage.ts` | in-flight |
| JSONL options: `fsync`, read-only open | `storage/jsonl/storage.ts` | in-flight |
| SQLite backend: schema, migrations, table prefix | `storage/sqlite/` | missing |
| IndexedDB backend | `storage/indexeddb.ts` | missing |
| Chord store backend | `storage/store/` | missing |
| Cloudflare Durable Object adapter | `storage/sqlite/cloudflare.ts` | missing |
| Cancellation of a read | `types.ts` (`Storage`) | missing |
| Storage benchmarks | `testing/storage-benchmark.ts` | missing |
| Zig probe for the wire protocol | `parity/PROTOCOL.md` | missing |

## Rulings

None. `rulings.json` is empty. The upstream suite forces three early decisions:

- It matches failures by English text. The driver maps codes to that text, so the port needs codes only.
- It expects calls after `close` to fail with `closed`.
- It expects the ID space to end at 2^53 - 1, and one script keeps a lone surrogate in a string.

## Lanes

Not staffed. The operator implements every lane by hand, so the planner, implementer, reviewer and verifier loop of the
rewrite skill does not apply as written. **Open:** which agent roles the operator wants beside the driver.

## Checklist

- [ ] The rewrite is justified in writing. The goal is recorded. The pain is open.
- [ ] Contract, cuts, module graph and oracle pin are recorded. The pin is. The file contract is decided, the module
      graph is proposed, and no cut is decided.
- [x] The oracle runs. Differential checks run and are allowed to be red.
- [x] The feature audit exists for storage. The first slice is `in-flight`, and no cut is decided.
- [ ] Each lane has a worktree, a branch and a verifier command.
- [ ] The reviewer is a different model family. The verifier uses a fresh environment.
- [ ] The lane report and persisted state include the base SHA.
- [ ] The tip builds after every merge.
- [x] Drift is a named catch-up, not a floating oracle.
- [x] Performance work has not started.
- [ ] The completion audit re-ran the matrix, kept the harness and listed open rulings.
