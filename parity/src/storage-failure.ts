// Why a storage refused a commit or rejected a call, as a stable code with its fields.
//
// The oracle reports failures as English messages, and its own backends word some of them differently. A subject
// reports a code. This module turns each into the other, so that a transcript compares codes and the upstream suite,
// which matches message text, still reads the text it expects.

import { err, isJsonObject, ok, type Result } from "./prelude.ts";

/** The record tables that share the one global ID namespace. */
export const RECORD_TABLES = ["conversation", "entry", "task", "submission", "document"] as const;
export type RecordTable = (typeof RECORD_TABLES)[number];

/** The two ID orders of a scan. */
export const SCAN_DIRECTIONS = ["ascending", "descending"] as const;
export type ScanDirection = (typeof SCAN_DIRECTIONS)[number];

type IdFailureText = {
	/** The oracle memory backend's message for this failure. */
	readonly render: (id: number) => string;
	/** Matches every oracle backend's message for this failure, with the ID as group 1. */
	readonly pattern: RegExp;
};

/** Failures that name one record ID. */
const ID_FAILURES = {
	id_written_twice: {
		render: (id) => `ID ${id} is written more than once`,
		pattern: /^ID (\d+) is written more than once$/,
	},
	id_two_types: {
		render: (id) => `ID ${id} is written as two record types`,
		pattern: /^ID (\d+) is written as two record types$/,
	},
	document_content_twice: {
		render: (id) => `Document ${id} has more than one content command`,
		pattern: /^Document (\d+) has more than one content command$/,
	},
	document_retired_twice: {
		render: (id) => `Document ${id} is retired more than once`,
		pattern: /^Document (\d+) is retired more than once$/,
	},
	document_unknown: {
		render: (id) => `Unknown document: ${id}`,
		pattern: /^Unknown document: (\d+)$/,
	},
	document_exists: {
		render: (id) => `Document ${id} already exists`,
		pattern: /^Document (\d+) already exists$/,
	},
	document_retired: {
		render: (id) => `Document ${id} is retired`,
		pattern: /^Document (\d+) is retired$/,
	},
	document_delta_without_base: {
		render: (id) => `Document ${id} delta has no base`,
		pattern: /^Document (\d+) delta has no base$/,
	},
	document_version_needs_base: {
		render: (id) => `Document ${id} version transition requires a base`,
		pattern: /^Document (\d+) version transition requires a base$/,
	},
	// The memory backend wraps the reason as a cause; the SQLite backend words one reason in the message itself.
	document_copy_rejected: {
		render: (id) => `Document copy ${id} was rejected`,
		pattern: /^Document copy (\d+) (?:was rejected|source is changed in the copy batch)$/,
	},
	document_history_not_retained: {
		render: (id) => `Document ${id} does not retain historical content`,
		pattern: /^Document (\d+) does not retain historical content$/,
	},
	document_corrupt: {
		render: (id) => `Document ${id} is missing a required base`,
		pattern: /^Document (\d+) (?:is missing a required base|crosses a stored version boundary without a base)$/,
	},
	conversation_unknown: {
		render: (id) => `Unknown conversation: ${id}`,
		pattern: /^Unknown conversation: (\d+)$/,
	},
} as const satisfies Record<string, IdFailureText>;

type PlainFailureText = {
	/** The message the adapter gives the upstream suite. */
	readonly text: string;
	/** Matches every oracle backend's message for this failure. */
	readonly pattern: RegExp;
};

/** Failures that carry no field. */
const PLAIN_FAILURES = {
	document_address_occupied: {
		text: "Document address already has a current incarnation",
		pattern: /^Document address already has a current incarnation$/,
	},
	cursor_invalid: { text: "Invalid storage cursor", pattern: /^Invalid storage cursor$/ },
	order_invalid: { text: "Invalid scan order", pattern: /^Invalid scan order: / },
	id_space_exhausted: { text: "ID space is exhausted", pattern: /^ID space is exhausted$/ },
	read_only: { text: "JSONL storage is open read-only", pattern: /^JSONL storage is open read-only$/ },
	closed: { text: "Storage is closed", pattern: /^(?:(?:Memory|Jsonl|Sqlite)Storage|Storage) is closed$/ },
} as const satisfies Record<string, PlainFailureText>;

type IdCode = keyof typeof ID_FAILURES;
type PlainCode = keyof typeof PLAIN_FAILURES;

const ID_CODES = Object.keys(ID_FAILURES).filter(isIdCode);
const PLAIN_CODES = Object.keys(PLAIN_FAILURES).filter(isPlainCode);

const ID_TAKEN_PATTERN = /^ID (\d+) already belongs to (conversation|entry|task|submission|document)$/;
const CURSOR_ORDER_PATTERN =
	/^The cursor continues a (ascending|descending) scan; the query asks for (ascending|descending)$/;

/** One reason a storage refused a commit or rejected a call. */
export type StorageFailure =
	| { readonly code: IdCode; readonly id: number }
	| { readonly code: PlainCode }
	| { readonly code: "id_taken"; readonly id: number; readonly table: RecordTable }
	| { readonly code: "cursor_order_mismatch"; readonly cursor: ScanDirection; readonly requested: ScanDirection }
	/** A failure this module does not know. From the oracle it means the pin moved or a script left the contract. */
	| { readonly code: "unclassified"; readonly message: string };

/** Every failure code, for coverage accounting. */
export const CODES: readonly StorageFailure["code"][] = [
	...ID_CODES,
	...PLAIN_CODES,
	"id_taken",
	"cursor_order_mismatch",
	"unclassified",
];

/** A value that claims to be a failure is not one this module knows. */
export class InvalidStorageFailure extends Error {
	readonly _tag = "InvalidStorageFailure";

	constructor(problem: string, input: unknown) {
		super(`Invalid storage failure: ${problem}: ${JSON.stringify(input)}`);
	}
}

/** A failure raised as an error, with the text the upstream suite matches. Its name stays `Error`, as the oracle's is. */
export class StorageFailureError extends Error {
	readonly failure: StorageFailure;

	constructor(failure: StorageFailure) {
		super(message(failure));
		this.failure = failure;
	}
}

function isIdCode(code: string): code is IdCode {
	return Object.hasOwn(ID_FAILURES, code);
}

function isPlainCode(code: string): code is PlainCode {
	return Object.hasOwn(PLAIN_FAILURES, code);
}

function readId(value: unknown): number | undefined {
	return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : undefined;
}

function readTable(value: unknown): RecordTable | undefined {
	return RECORD_TABLES.find((table) => table === value);
}

function readDirection(value: unknown): ScanDirection | undefined {
	return SCAN_DIRECTIONS.find((direction) => direction === value);
}

/**
 * Parse a failure from a subject's decoded JSON.
 *
 * @param input - The decoded `error` or `refused` value of a wire response.
 * @returns The failure, or `InvalidStorageFailure` when the code is unknown or a field is missing or mistyped.
 */
export function parse(input: unknown): Result<StorageFailure, InvalidStorageFailure> {
	if (!isJsonObject(input)) return err(new InvalidStorageFailure("expected a JSON object", input));
	const code = input.code;
	if (typeof code !== "string") return err(new InvalidStorageFailure('"code" must be a string', input));
	if (isPlainCode(code)) return ok({ code });
	if (isIdCode(code)) {
		const id = readId(input.id);
		if (id === undefined) return err(new InvalidStorageFailure('"id" must be a non-negative safe integer', input));
		return ok({ code, id });
	}
	if (code === "id_taken") {
		const id = readId(input.id);
		const table = readTable(input.table);
		if (id === undefined) return err(new InvalidStorageFailure('"id" must be a non-negative safe integer', input));
		if (table === undefined) return err(new InvalidStorageFailure('"table" must name a record table', input));
		return ok({ code, id, table });
	}
	if (code === "cursor_order_mismatch") {
		const cursor = readDirection(input.cursor);
		const requested = readDirection(input.requested);
		if (cursor === undefined || requested === undefined) {
			return err(new InvalidStorageFailure('"cursor" and "requested" must be scan orders', input));
		}
		return ok({ code, cursor, requested });
	}
	if (code === "unclassified") {
		if (typeof input.message !== "string") {
			return err(new InvalidStorageFailure('"message" must be a string', input));
		}
		return ok({ code, message: input.message });
	}
	return err(new InvalidStorageFailure("unknown code", input));
}

/**
 * Render a failure as the oracle memory backend words it.
 *
 * @param failure - The failure to render.
 * @returns The message text that the upstream suite matches.
 */
export function message(failure: StorageFailure): string {
	switch (failure.code) {
		case "id_taken":
			return `ID ${failure.id} already belongs to ${failure.table}`;
		case "cursor_order_mismatch":
			return `The cursor continues a ${failure.cursor} scan; the query asks for ${failure.requested}`;
		case "unclassified":
			return failure.message;
		default:
			if ("id" in failure) return ID_FAILURES[failure.code].render(failure.id);
			return PLAIN_FAILURES[failure.code].text;
	}
}

function classifyMessage(text: string): StorageFailure {
	const taken = ID_TAKEN_PATTERN.exec(text);
	const takenTable = readTable(taken?.[2]);
	if (taken !== null && takenTable !== undefined) return { code: "id_taken", id: Number(taken[1]), table: takenTable };
	for (const code of ID_CODES) {
		const match = ID_FAILURES[code].pattern.exec(text);
		if (match !== null) return { code, id: Number(match[1]) };
	}
	for (const code of PLAIN_CODES) {
		if (PLAIN_FAILURES[code].pattern.test(text)) return { code };
	}
	const order = CURSOR_ORDER_PATTERN.exec(text);
	const cursor = readDirection(order?.[1]);
	const requested = readDirection(order?.[2]);
	if (cursor !== undefined && requested !== undefined) return { code: "cursor_order_mismatch", cursor, requested };
	return { code: "unclassified", message: text };
}

/**
 * Name the failure behind a thrown value or a commit refusal.
 *
 * @param error - A `StorageFailureError` from a subject, or whatever an oracle storage threw or refused with.
 * @returns The failure. An oracle message that matches no known failure becomes `unclassified` with its text.
 */
export function classify(error: unknown): StorageFailure {
	if (error instanceof StorageFailureError) return error.failure;
	if (error instanceof Error) return classifyMessage(error.message);
	return classifyMessage(String(error));
}
