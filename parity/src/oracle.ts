// The oracle's storage surface, as the parity driver uses it. This file and `oracle-testing.ts` are the only modules
// that import from the pinned checkout, so they list everything the driver takes from it.
//
// The record types and the root ID come from `types.ts` by path, because the package exports them from its root only.
// The root is not imported: it loads the whole agent harness, which needs a build of pi-ai that the installer does not
// make.

export { BACKGROUND_CONTEXT, type Context } from "@earendil-works/chord/context";
export type { Op } from "@earendil-works/chord/delta";
export type { JsonValue } from "@earendil-works/chord/json";
export { openNodeJsonlStorage } from "@earendil-works/pi-durable/storage/jsonl/node";
export { MemoryStorage } from "@earendil-works/pi-durable/storage/memory";
export { openNodeSqliteStorage } from "@earendil-works/pi-durable/storage/sqlite/node";
export type {
	CommitResult,
	ConversationId,
	ConversationQuery,
	ConversationRecord,
	Cursor,
	DocumentAddress,
	DocumentCreate,
	DocumentId,
	DocumentPoint,
	DocumentQuery,
	DocumentRecord,
	EntryId,
	EntryQuery,
	EntryRecord,
	Id,
	JsonObject,
	Page,
	Seq,
	Storage,
	StorageWrite,
	StoredDocument,
	SubmissionId,
	SubmissionQuery,
	SubmissionRecord,
	TaskId,
	TaskQuery,
	TaskRecord,
} from "../.oracle/pi/packages/durable/src/types.ts";
export { ROOT_CONVERSATION_ID } from "../.oracle/pi/packages/durable/src/types.ts";
