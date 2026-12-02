// A script is one fixed sequence of storage calls on one fresh storage. The checks run each script against the oracle
// and against the subject. The scripts are the upstream suite's cases plus this package's own (`extra-scripts.ts`).

import {
	createStorageConformance,
	type StorageConformanceAssertions,
	type StorageConformanceOptions,
} from "./oracle-testing.ts";

/** One named sequence of storage calls. */
export type ParityScript = {
	readonly name: string;
	/**
	 * Run the script once.
	 *
	 * @param options - `withStorage` supplies the storage. `assertions` judge the upstream cases' own expectations.
	 */
	run(options: StorageConformanceOptions): Promise<void>;
};

/**
 * Assertions that accept everything.
 *
 * A transcript run uses them so that a script runs to its end on a storage that answers differently, and the
 * transcript shows every difference instead of stopping at the first failed expectation.
 */
export const SILENT_ASSERTIONS: StorageConformanceAssertions = {
	ok() {},
	strictEqual() {},
	deepEqual() {},
	partialDeepEqual() {},
	greaterThan() {},
	async rejects(operation) {
		try {
			await operation;
		} catch {
			// The transcript records the failure.
		}
	},
};

/**
 * The upstream storage suite's cases, as scripts.
 *
 * @returns One script per case of the pinned suite, in its order.
 * @throws When a case disappears between listing and running, which only a broken pin can cause.
 */
export function upstreamScripts(): readonly ParityScript[] {
	const listed = createStorageConformance({ assertions: SILENT_ASSERTIONS, withStorage: async () => {} });
	return listed.map(({ name }) => ({
		name,
		async run(options) {
			const found = createStorageConformance(options).find((candidate) => candidate.name === name);
			if (found === undefined) throw new Error(`The upstream suite has no case named ${JSON.stringify(name)}`);
			await found.run();
		},
	}));
}
