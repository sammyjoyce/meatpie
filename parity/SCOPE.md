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
| I/O | Non-blocking, with completion callbacks, for the file backend. The baskingspot libraries fill what `std.Io` lacks. | Hand-written state machines, and an event loop at the JSONL slice. |
| Commit in the first slice | It returns the seqs directly. Completion arrives with JSONL. | The commit signature changes at the JSONL slice. |
| Failures | Assert on a caller's mistake. Zig errors are for fatal failures only. | See the next row. |
| Failure answers for the driver | Revised after the scaffold review of 2026-12-02. Storage owns the rules. `Storage.checkBatch` judges one batch against the stored state and answers pi's refusal, in pi's order. The probe asks it before each commit and commits one batch at a time. For the read failures it asks `conversation` and `documentRecord`. It keeps no index. `commit` asserts the same rules. | The probe never sends a commit of several batches, so only the Zig tests reach that path. A copy's source is rebuilt twice, once by the check and once by the commit. |
| Calls after close | No closed state. `deinit` asserts that nothing is in flight. The probe answers `closed`. | One upstream case tests the probe. |
| Scan cursors | A typed cursor that only storage creates and that carries its order. | Whoever turns a cursor into bytes for a host parses it back and rejects bad input there. |
| String form | Strings stay JSON text with the escaping that JSON.stringify writes, required at commit. This gives pi's truncation results exactly. | A caller that escapes another way makes a caller's mistake. A count of UTF-16 units walks escapes of 1 to 6 bytes. |
| Document value | The caller supplies the buffer. | The caller sizes it from a capacity option. A buffer that is too small is a caller's mistake. |
| Reclamation | Compact when space runs out. | A commit can stall while live bytes move, and every stored offset changes. |
| Commit granularity | Several batches for each commit now, all or none when storage is full. | pi stores the batches before a refused one. Storage has no refusal, so this differs only for a full storage. |
| ID range | The operator's rule: the most performant choice that is closest to pi. Both candidates run at the same speed, so the rule gives a cap at 2^53 - 1. | A limit that comes from JavaScript. |
| Build mode | Decided later, before the first release. | Until then nobody knows which asserts protect stored data in a shipped build. |
| First slice | The operation applier, the full memory storage and the probe together. | The largest slice before the first green check. |
| Probe | An agent writes it, after the operator's storage signatures exist. | Hand-coded mode is suspended for that one program. The operator is not the first caller of the storage API. |
| First scaffold | Four contract files after the scaffold review of 2026-12-02: `src/json.zig`, `src/Replay.zig`, `src/ContentStore.zig` and `src/Storage.zig`, each with inline test stubs that state one claim. `ContentStore.zig` holds the bytes and reclaims what Storage releases. | The shape of storage is fixed before the scanner is written. |
| Build files | The operator ran `zig init`, then asked the agent to put `build.zig`, `src/root.zig` and `src/main.zig` in order. `build.zig` keeps the template's wiring with one change: the library module carries `-Doptimize`. | The operator did not write the build wiring. |
| The `meatpie` executable | It has no job yet. `src/main.zig` holds a `main` stub that panics. The probe gets its own file and build step. | `zig build` makes a binary that only panics. |
| Non-goals of the first slice | The SQLite backend. Use from more than one thread. | The layer above sends one call at a time. |

The operator did not make these non-goals: cancellation, systems other than Linux, and the IndexedDB, Chord store and
Cloudflare backends. They stay possible. JSONL and the log are outside the first slice by the slice decision.

Decided by the agent on 2026-12-02, after the scaffold review. The operator asked the agent to make these calls and can
reverse any of them:

| Topic | Decision | Accepted cost |
| --- | --- | --- |
| Batches after the first | `checkBatch` judges one batch against the stored state. A caller can judge only the first batch of a commit, so the probe commits one batch at a time. | The driver never sends a commit of several batches. Only the Zig tests reach that path. The alternative, a `checkBatch` over every batch, needs a second state model for batches that are not stored yet. |
| A copy of a source past a bound | `checkBatch` refuses it as `document_copy_rejected`, the same answer as for a source that cannot be rebuilt. `commit` keeps the one error `StorageFull`. | pi has no such bound and stores the copy, so the refusal names a reason that pi does not have. No script reaches it: the largest value in a script is 17,835 bytes. |
| Size of `Storage.zig` | One file for now: 1,209 lines, 575 of them tests. `checkBatch` stays in it, because rules C1 to C7 read the private indexes of the tables, and those fields do not exist yet. | The file grows with the bodies. Decide the split once the fields exist. Move the checks out if they read storage through a few lookups only. |
| Text of a copy's base | `Storage.init` allocates a buffer of `document_bytes_max` bytes for it. A replay over stored content ends before the next `ContentStore.reserve`, because a reserve moves the bytes that the replay reads. | One more buffer of `document_bytes_max` bytes. A commit cannot keep a rebuilt source across the reserve that makes room for its copy. |
| Handles during a replacement | Storage releases the handles of a replaced task or submission, and of a current-only document's base and the deltas after it, before it puts the replacement. The release comes after a reserve that succeeded, so nothing can fail after it. | Without this order, a store at its handle limit fails an assert on a replacement. |

**Open.** The scaffold of 2026-12-02 had to choose where the design is silent. Each choice is marked `ASSUMPTION`
in the source (21 marks after the review and decisions of 2026-12-02). The ones that change behavior:

- **Whitespace.** `json.validate` rejects whitespace between tokens. pi's files hold one JSON object on each line, so
  a line feed in bytes that storage writes unchanged would break a line.
- **Errors beyond `StorageFull`.** `IdSpaceExhausted`, `DocumentCorrupt` and `DocumentTooLarge` are Zig errors. The
  last two exist because a commit does not replay a delta, so a bad or oversized result shows only at a read.
- **Commit result.** One seq, the seq of batch 0. Batch `i` has that seq plus `i`.
- **A failed commit ends borrows**, because reclamation can move bytes before the commit finds that it does not fit.
- **A repeated key** in an object is accepted, and the last one counts, as in JSON.parse.
- **Types.** One ID type for each table, five capacities in `Options`, and a nesting limit of 64.
- **Replay scratch.** `Storage.init` allocates the scratch memory of one rebuild, sized by
  `Options.replay_scratch_bytes_max`. A value whose working form does not fit fails its read with `DocumentTooLarge`.
- **Content handles.** A `ContentStore` handle reads the same bytes after a move, so the tables never learn that bytes
  moved. The store holds `record_count_max + revision_count_max` handles.
- **A failed reserve** leaves no reservation in `ContentStore`.

Also open: which build mode ships, what the `meatpie` executable does, and the pain that the port removes.

The probe does not reach the multi-batch commit path. It asks `checkBatch` and commits one batch at a time, which gives
pi's answer, because pi stores the batches before the first refused one. The tests in `src/Storage.zig` cover a commit of
several batches.

What the 37 scripts need from a fixed-capacity storage, measured on the oracle: a record of 17,922 bytes, 7 writes in
a batch, 3 batches in a commit, a page of 16 records, JSON nested 44 deep, a path of 4 segments, 51 stored records and
41,274 stored bytes in one script, 50 revisions of one document, a document value of 17,835 bytes, and the ID
2^53 - 1. No script leaves more than 474 dead bytes, so no check sees reclamation.

Facts about the baskingspot libraries, read from their source:

- `utf` v0.2.4: `utf.length.utf16FromUtf8` counts the UTF-16 units of UTF-8 text on any input. `utf.validate.utf8`
  rejects an encoded surrogate. No function gives the byte position of the Nth UTF-16 unit.
- `uring` v0.4.0: Linux only. `Loop(Tag)` is generic over a 64-bit tag at compile time. It wraps `openat`, `read`,
  `write`, `writev`, `fsync`, `renameat`, `unlinkat`, `mkdirat`, `statx`, `close` and `cancel`. It has no wrapper for
  `ftruncate`, and io_uring has no operation that lists a directory. pi's JSONL backend needs both only when it opens a
  directory.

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

**Proposed** for the first slice, as scaffolded. Dependencies point one way:

```text
std  <-  src/json.zig  <-  src/Replay.zig  <-  src/Storage.zig  <-  src/root.zig  <-  src/main.zig, the probe
std  <-  src/ContentStore.zig  <-  src/Storage.zig
```

- `json.zig`: the canonical form of JSON text, and readers that copy nothing.
- `Replay.zig`: pi's seven document operations on that text, as one rebuild of one document value. It is a file of
  its own because the type holds state. Its error set is `Replay.Error`.
- `ContentStore.zig`: the bytes of record text and document content in fixed capacity, with reclamation. A handle
  reads the same bytes after the bytes move. Storage decides what no read can reach and releases it.
- `Storage.zig`: the memory storage with fixed capacity, and `checkBatch`, which answers pi's refusal for a batch.
- `root.zig`: the root of the library module `meatpie`. It exports `json` and `Storage`, and it names every library
  file so that the test step reaches their tests. A new library file needs a line there.
- `main.zig`: the `meatpie` executable. It uses the library through the module only.

The log under storage (a compile-time parameter) and a commit that completes later arrive with the JSONL slice.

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
  and nothing tests loss of power, the `fsync` order, the read-only open or reclamation under a crash.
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
| JSONL backend: file layout, commit protocol, recovery, reclamation | `storage/jsonl/storage.ts` | missing |
| JSONL options: `fsync`, read-only open | `storage/jsonl/storage.ts` | missing |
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
