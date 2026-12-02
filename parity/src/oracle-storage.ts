// Opens one of the oracle's own storages for a backend spec.

import {
	BACKGROUND_CONTEXT,
	MemoryStorage,
	openNodeJsonlStorage,
	openNodeSqliteStorage,
	type Storage,
} from "./oracle.ts";
import { casesHandled } from "./prelude.ts";
import type { BackendSpec } from "./wire-protocol.ts";

/**
 * Open the oracle storage that a backend spec names.
 *
 * @param spec - The backend, with the directory or file of a persistent one.
 * @returns The oracle's storage, open and empty unless the directory or file already holds one.
 */
export async function openOracleStorage(spec: BackendSpec): Promise<Storage> {
	switch (spec.backend) {
		case "memory":
			return new MemoryStorage();
		case "jsonl":
			return openNodeJsonlStorage(spec.directory, BACKGROUND_CONTEXT);
		case "sqlite":
			return openNodeSqliteStorage(spec.file);
		default:
			return casesHandled(spec);
	}
}
