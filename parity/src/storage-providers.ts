// Gives a script one fresh storage, from the oracle or from a subject, and cleans up after it. A restarting provider
// replaces the storage after every commit, so that a script also tests what a reopen recovers.

import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { BACKGROUND_CONTEXT, type Storage } from "./oracle.ts";
import { openOracleStorage } from "./oracle-storage.ts";
import type { StorageConformanceProvider } from "./oracle-testing.ts";
import type { Backend, SubjectCommand } from "./parity-config.ts";
import { casesHandled } from "./prelude.ts";
import type { BackendSpec } from "./wire-protocol.ts";
import { SubjectProtocolError, WireStorage } from "./wire-storage.ts";

/** One open storage and the way to end it. */
export type StorageSession = {
	readonly storage: Storage;
	/** Close the storage and release what holds it. Called once. */
	end(): Promise<void>;
};

/** Opens a storage on one backend spec. Each call is a new open of the same directory or file. */
export type StorageOpener = () => Promise<StorageSession>;

/**
 * How a subject process ends: `close` sends a close request and expects exit code 0, and `kill` stops the process
 * with SIGKILL once it has answered every request, as a crash after an acknowledged commit does.
 */
export type SubjectEnding = "close" | "kill";

function specIn(backend: Exclude<Backend, "memory">, directory: string): BackendSpec {
	switch (backend) {
		case "jsonl":
			return { backend, directory: join(directory, "jsonl") };
		case "sqlite":
			return { backend, file: join(directory, "session.sqlite") };
		default:
			return casesHandled(backend);
	}
}

/**
 * Run `body` with a spec for a fresh, empty storage of one backend.
 *
 * @param backend - The backend to make a spec for.
 * @param body - Receives the spec. A persistent backend's files exist until it settles, so it can read them.
 * @returns What `body` returns.
 */
export async function withBackendSpec<T>(backend: Backend, body: (spec: BackendSpec) => Promise<T>): Promise<T> {
	if (backend === "memory") return body({ backend });
	const directory = await mkdtemp(join(tmpdir(), "meatpie-parity-"));
	try {
		return await body(specIn(backend, directory));
	} finally {
		await rm(directory, { recursive: true, force: true });
	}
}

/**
 * An opener for the oracle's own storage.
 *
 * @param spec - The backend to open.
 * @returns An opener whose sessions end by closing the storage.
 */
export function oracleOpener(spec: BackendSpec): StorageOpener {
	return async () => {
		const storage = await openOracleStorage(spec);
		return { storage, end: () => storage.close(BACKGROUND_CONTEXT) };
	};
}

/**
 * An opener that starts a subject process.
 *
 * @param subject - The process to start.
 * @param spec - The backend the subject opens.
 * @param ending - How each session ends.
 * @returns An opener. A session's `end` rejects with `SubjectProtocolError` when a closed subject exits with a
 *   failure.
 */
export function subjectOpener(
	subject: SubjectCommand,
	spec: BackendSpec,
	ending: SubjectEnding = "close",
): StorageOpener {
	return async () => {
		const storage = await WireStorage.open(subject, spec);
		const end = async (): Promise<void> => {
			if (ending === "kill") {
				await storage.kill();
				return;
			}
			let closeFailure: { readonly error: unknown } | undefined;
			try {
				// A second close answers as the first one does, so this holds after a script that closed the storage.
				await storage.close(BACKGROUND_CONTEXT);
			} catch (error) {
				closeFailure = { error };
			}
			const exit = await storage.dispose();
			if (closeFailure !== undefined) throw closeFailure.error;
			if (exit.code !== 0) {
				throw new SubjectProtocolError(
					`${subject.label} exited with code ${exit.code} and signal ${exit.signal} after its storage closed`,
					exit.stderr,
				);
			}
		};
		return { storage, end };
	};
}

/**
 * A provider that opens one storage for the whole script.
 *
 * @param opener - Opens the storage.
 * @returns A provider that ends the session after its callback. The callback's failure wins over the ending's.
 */
export function provide(opener: StorageOpener): StorageConformanceProvider {
	return async (use) => {
		const session = await opener();
		let failure: { readonly error: unknown } | undefined;
		try {
			await use(session.storage);
		} catch (error) {
			failure = { error };
		}
		try {
			await session.end();
		} catch (error) {
			failure ??= { error };
		}
		if (failure !== undefined) throw failure.error;
	};
}

/**
 * A provider that opens the oracle's own storage.
 *
 * @param spec - The backend to open.
 * @returns A provider that closes the storage after its callback.
 */
export function oracleProvider(spec: BackendSpec): StorageConformanceProvider {
	return provide(oracleOpener(spec));
}

/**
 * A provider that starts a subject process and opens its storage.
 *
 * @param subject - The process to start.
 * @param spec - The backend the subject opens.
 * @returns A provider that closes the storage and ends the process after its callback.
 */
export function subjectProvider(subject: SubjectCommand, spec: BackendSpec): StorageConformanceProvider {
	return provide(subjectOpener(subject, spec));
}

/**
 * A provider whose storage is ended and opened again after every commit.
 *
 * The openers take turns: the first one opens the storage, the second one reopens it after the first commit, and so
 * on in a cycle. With one opener, every commit is followed by a restart of the same implementation. With the oracle
 * and a subject, each implementation reads the files that the other one wrote. Upstream's "across reopen" suites use
 * the same schedule.
 *
 * @param openers - One or more openers of the same persistent backend spec.
 * @returns A provider. Once a reopen fails, every later call on its storage rejects with that failure.
 */
export function restartingProvider(openers: readonly [StorageOpener, ...StorageOpener[]]): StorageConformanceProvider {
	return async (use) => {
		let turn = 0;
		let session = await openers[0]();
		let closed = false;
		let reopenFailure: { readonly error: unknown } | undefined;

		const restart = async (): Promise<void> => {
			try {
				await session.end();
				turn += 1;
				session = await (openers[turn % openers.length] ?? openers[0])();
			} catch (error) {
				reopenFailure = { error };
				throw error;
			}
		};
		const commit: Storage["commit"] = async (batches, receive, context) => {
			if (closed) return session.storage.commit(batches, receive, context);
			try {
				return await session.storage.commit(batches, receive, context);
			} finally {
				await restart();
			}
		};
		const close: Storage["close"] = (context) => {
			closed = true;
			return session.storage.close(context);
		};
		const restarting = new Proxy(session.storage, {
			get(_first, property) {
				if (reopenFailure !== undefined) {
					const { error } = reopenFailure;
					return () => Promise.reject(error);
				}
				if (property === "commit") return commit;
				if (property === "close") return close;
				const current = session.storage;
				const member: unknown = Reflect.get(current, property, current);
				return typeof member === "function" ? member.bind(current) : member;
			},
		});

		let failure: { readonly error: unknown } | undefined;
		try {
			await use(restarting);
		} catch (error) {
			failure = { error };
		}
		if (reopenFailure === undefined) {
			try {
				await session.end();
			} catch (error) {
				failure ??= { error };
			}
		}
		if (failure !== undefined) throw failure.error;
	};
}
