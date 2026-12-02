# Parity driver

This directory compares meatpie's Zig storage with the storage of
[pi-durable](https://github.com/earendil-works/pi/tree/main/packages/durable) at one pinned commit. The pinned source
is the oracle. The Zig program under test is the subject.

- [`SCOPE.md`](SCOPE.md) is the scope record of the port: decisions, the pin, the coverage boundary and the feature
  audit.
- [`PROTOCOL.md`](PROTOCOL.md) says what a subject must do.

## Install

The driver needs Node 22.19 or later, npm and git. `flake.nix` puts Node 24 and npm in the dev shell.

```bash
cd parity
npm run oracle:install
```

This checks out the commit in `oracle.json` to `.oracle/pi`, installs its packages, and links `node_modules` to them.
The checkout takes about 870 MB and is gitignored. Do not edit it: every run fails when it differs from the pin.

## Run

```bash
# The driver's own check. The subject is the oracle behind the wire protocol, so every check must pass.
npm run self-check

# The Zig subject. The path is relative to the repository root.
PARITY_SUBJECT=zig-out/bin/storage-probe npm run parity

# More backends, one case, or a subject with arguments.
PARITY_SUBJECT=zig-out/bin/storage-probe PARITY_BACKENDS=memory,jsonl npm run parity
PARITY_SUBJECT=zig-out/bin/storage-probe npm run parity -- -t "reserves ID 1"
PARITY_SUBJECT='["zig-out/bin/storage-probe", "--verbose"]' npm run parity

npm run typecheck
npm run lint
```

`PARITY_BACKENDS` is a comma-separated list of `memory`, `jsonl` and `sqlite`. It defaults to `memory`.

## Checks

| Check | File | What must hold |
| --- | --- | --- |
| conformance | `src/conformance.test.ts` | The upstream storage suite, unchanged, passes on the subject. On a persistent backend it runs a second time with the subject restarted after every commit. |
| differential | `src/differential.test.ts` | For each script, the subject answers every call as the oracle does. |
| cross-open | `src/cross-open.test.ts` | On a persistent backend, the subject and the oracle recover the same state from each other's files. See below. |
| protocol coverage | `src/protocol-coverage.test.ts` | The scripts reach every method, write type, operation kind and failure code. Needs no subject. |
| harness | `src/harness.test.ts` | A wrong subject, a lost commit and a subject that does not run all turn the checks red. Needs no subject. |

A script is a fixed sequence of storage calls on a fresh storage. The scripts are the 32 cases of the upstream suite
and the 5 in `src/extra-scripts.ts`.

### Cross-open

The cross-open check runs only for the `jsonl` and `sqlite` backends. It ends the storage and opens it again after
every commit, and it follows each script with a walk that reads everything the storage holds. The transcript must
equal the oracle's own under the same schedule. Each script runs in four variants:

| Variant | Who opens the storage | What it shows |
| --- | --- | --- |
| subject restarts | The subject, closed and started again after every commit. | The subject recovers what it wrote. |
| subject is killed | The subject, stopped with SIGKILL after every commit it acknowledged. | An acknowledged commit survives a crash of the process. |
| subject then oracle | The subject and the oracle take turns, the subject first. | pi opens what meatpie wrote, and the reverse. |
| oracle then subject | The same, the oracle first. | The same, with the other implementation writing each commit. |

File bytes are not compared. The operator's contract is the same layout as pi, where bytes may differ.

`npm run self-check` takes about one minute, because the reference subject is a Node process that starts once for
every restart.

## Rulings

`rulings.json` lists the differences from the oracle that the operator accepted. A check with a ruling must fail, and
it is reported when it passes. Only the operator adds an entry:

```json
{
	"check": "differential",
	"backend": "memory",
	"case": "keeps a lone surrogate that a truncation or a caller produces",
	"decision": "disclosed-divergence",
	"reason": "Why the port differs on purpose.",
	"owner": "Who decided",
	"date": "2026-12-02"
}
```

- `check` is `conformance`, `conformance-restart`, `differential` or `cross-open`.
- `case` is the script name. For `cross-open` it is the variant, a colon and the script name, such as
  `subject restarts: reserves ID 1 for the immutable root conversation`.
- `decision` is `expected-failure` or `disclosed-divergence`.

A ruling removes its whole script from that check, including the calls that would have matched.

## Move the pin

The pin does not follow upstream. To move it, change `revision` in `oracle.json`, run `npm run oracle:install`, then
`npm run typecheck` and `npm run self-check`. A changed `Storage` interface fails the typecheck. A new upstream failure
message shows as `unclassified` and fails the protocol coverage check. Record the move in `SCOPE.md`.
