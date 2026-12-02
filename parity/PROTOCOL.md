# Subject wire protocol

A subject is a program that puts one storage behind this protocol. The driver starts it, sends requests on its stdin,
and reads responses from its stdout. `src/oracle-probe.ts` is the reference subject: it serves the oracle's own
storages. The Zig probe is the subject under test.

`src/wire-protocol.ts` is the typed form of this document. A test fails when a method or a failure code is missing
here.

## Process

- The driver starts one subject process for each open of a storage. The working directory is the repository root.
- The subject reads requests until stdin ends, then exits with code 0. Any other exit code fails the check.
- On a persistent backend, the cross-open check ends the process after every commit and starts a new one on the same
  directory or file. In one variant it does not send `close`: it waits for the answers to the requests it sent, then
  stops the process with SIGKILL. Everything the subject acknowledged must be there at the next `open`.
- stdout carries responses and nothing else. stderr is free. The driver shows the last 4,000 characters of it when the
  subject fails.
- A request the subject cannot read is a driver bug. Exit with a non-zero code and say why on stderr.

## Framing

- Text is UTF-8. A request is one JSON object on one line. A response is one JSON object on one line.
- A line ends at a line feed (byte `0x0A`) and nowhere else. U+2028 and U+2029 can appear unescaped inside a JSON
  string. Do not treat them as line ends.
- The subject answers each request before it reads the next one. Responses leave in request order, one per request.
- A response is `{"ok": value}` or `{"error": failure}`. An absent record is `{"ok": null}`.
- An optional member with no value is left out of a request. It is never `null`.
- A string can hold an escaped lone surrogate, such as `"\ud83d"`. The oracle stores it and returns it unchanged.

## Requests

IDs and seqs are JSON integers from 0 to 2^53 - 1. The oracle's types for `StorageWrite`, the queries, the records and
`Op` are in `.oracle/pi/packages/durable/src/types.ts` and `.oracle/pi/packages/chord/src/delta/index.ts`.

| `method` | Other members | `ok` value |
| --- | --- | --- |
| `open` | `backend`: `"memory"`, or `"jsonl"` with `directory`, or `"sqlite"` with `file`. Paths are absolute. | `null` |
| `commit` | `batches`: an array of batches. A batch is an array of `StorageWrite`. | See [Commit](#commit). |
| `mintId` | none | The new ID. |
| `conversation` | `id` | `ConversationRecord` or `null` |
| `scanConversations` | `query`, `limit`, optional `cursor` | A page. |
| `entry` | `id`, optional `conversationId` | `{"entry": EntryRecord, "commitSeq": seq}` or `null` |
| `findLatestHeadMarker` | `conversationId`, optional `atOrBeforeEntryId` | `EntryRecord` with `head`, or `null` |
| `scanEntries` | `query`, `limit`, optional `cursor` | A page. |
| `task` | `id` | `TaskRecord` or `null` |
| `scanTasks` | `query`, `limit`, optional `cursor` | A page. |
| `submission` | `id` | `SubmissionRecord` or `null` |
| `scanSubmissions` | `query`, `limit`, optional `cursor` | A page. |
| `submissionByRequest` | `conversationId`, `requestId` | `SubmissionRecord` or `null` |
| `findDocument` | `address`, `at` | `DocumentRecord` or `null` |
| `document` | `id`, `at` | `{"record", "version", "value", "deltasSinceBase"}` or `null` |
| `scanDocuments` | `query`, `limit`, optional `cursor` | A page. |
| `close` | none | `null` |

- `open` is the first request, and it comes once for each process.
- `open` on a directory or file that already holds a storage recovers it. pi may have written it. A subject that cannot
  read the files exits with a non-zero code and says why on stderr.
- After a reopen, `mintId` answers above every stored ID. An ID that was minted and never stored can be minted again.
  The oracle behaves this way.
- `entry` without `conversationId` looks the entry up by its global ID. With `conversationId`, it returns the entry
  only when that conversation's ancestry shows it.
- `at` is `"current"` or a seq.
- A page is `{"items": [...]}`, with `"next": cursor` when more items follow. A cursor is a JSON object that the
  subject owns. The driver sends it back unchanged and compares only which cursor a call carries, not its content.
- After `close`, every request but `close` answers the failure `closed`. A second `close` answers `{"ok": null}`.

### Commit

The `ok` value of `commit` is `{"seqs": [seq, ...]}`, with `"refused": failure` when a batch was refused.

- `seqs` holds the seq of each stored batch, in batch order.
- The subject stops at the first batch it refuses. The batches before it are stored. That batch and the ones after it
  are not, and `refused` says why.
- A `commit` that reaches a closed storage answers `{"error": {"code": "closed"}}`, not a refusal.

The oracle's `commit` reports each stored batch through a callback. The driver's adapter makes those calls from
`seqs`, so a subject needs no callback.

## Failures

A failure is `{"code": ...}` with the members that its row lists. The driver turns a code into the English message
that the upstream suite matches, so a subject carries no message text.

| `code` | Members | Where | Meaning |
| --- | --- | --- | --- |
| `id_taken` | `id`, `table` | refusal | The ID belongs to a record that this write cannot replace. `table` is that record's table: `conversation`, `entry`, `task`, `submission` or `document`. |
| `id_written_twice` | `id` | refusal | One batch writes an ID a second time, and the second write is a conversation, an entry or a document. |
| `id_two_types` | `id` | refusal | One batch writes an ID a second time as another record type, and the second write is a task or a submission. Two writes of one task, or of one submission, in a batch are allowed. |
| `document_content_twice` | `id` | refusal | One batch gives a document more than one creation or change. |
| `document_retired_twice` | `id` | refusal | One batch retires a document twice. |
| `document_unknown` | `id` | refusal | A change or a retirement names a document that does not exist. |
| `document_exists` | `id` | refusal | A creation names a document that exists. The oracle answers `id_taken` first. |
| `document_retired` | `id` | refusal | A change or a retirement names a retired document. |
| `document_delta_without_base` | `id` | refusal | A delta targets a document that holds no content. |
| `document_version_needs_base` | `id` | refusal | A delta carries another version than the stored content. |
| `document_address_occupied` | none | refusal | The batch would leave two current documents at one kind, scope and key. |
| `document_copy_rejected` | `id` | refusal | A copy's source is missing, is changed by the same batch, or does not match the new record. `id` is the new document. |
| `document_history_not_retained` | `id` | read | A read asks a document that keeps only current content for a past seq. |
| `document_corrupt` | `id` | read | Stored content cannot be rebuilt. No valid sequence of commits produces this. |
| `conversation_unknown` | `id` | read | A read names a conversation that does not exist. |
| `cursor_invalid` | none | read | A cursor is malformed. |
| `cursor_order_mismatch` | `cursor`, `requested` | read | A scan asks for one order with a cursor that continues the other. Both members are `ascending` or `descending`. |
| `order_invalid` | none | read | A scan order is neither `ascending` nor `descending`. |
| `id_space_exhausted` | none | `mintId` | The next ID would pass 2^53 - 1. |
| `read_only` | none | `commit` | The storage is open read-only. The protocol has no read-only `open` yet. |
| `closed` | none | any | The request reached a closed storage. |
| `unclassified` | `message` | any | A failure that has no code yet. The oracle never produces it under the scripts, so a subject that sends it fails the comparison. |

A refusal is the `refused` member of a `commit` response. Every other failure is the `error` member of a response.

A failed read does not close the storage. The next request is answered as usual.

## What the driver does not send

- No request carries the oracle's cancellation `Context`. Cancellation is not tested.
- No request asks for a read-only or `fsync` open of the JSONL backend.
- The driver never stops a subject in the middle of a commit. It tests no torn write and no loss of power.
- The driver never sends a malformed cursor, an unknown scan order, or an operation that cannot apply to the stored
  value. The oracle treats those as caller bugs, and what a subject does with them is not compared.
