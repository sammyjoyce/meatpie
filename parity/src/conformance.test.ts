// Check 1 of 3: the upstream storage suite, unchanged, run on the subject through the wire adapter. On a persistent
// backend it runs a second time with the subject restarted after every commit, as upstream's "across reopen" suites do.

import { describe, expect, it } from "vitest";
import { registerStorageConformance, type StorageConformanceRunner } from "./oracle-testing.ts";
import * as ParityConfig from "./parity-config.ts";
import * as Rulings from "./rulings.ts";
import { upstreamScripts } from "./scripts.ts";
import { restartingProvider, subjectOpener, subjectProvider, withBackendSpec } from "./storage-providers.ts";

const config = ParityConfig.load();
const rulings = Rulings.load();

/** A runner whose cases with a ruling must fail. `it.fails` reports one that passes, so no ruling outlives its reason. */
function runnerFor(check: Rulings.Check, backend: ParityConfig.Backend): StorageConformanceRunner {
	return {
		describe,
		expect,
		it: (name, test, timeoutMs) => {
			const run = Rulings.find(rulings, check, backend, name) === undefined ? it : it.fails;
			return run(name, test, timeoutMs);
		},
	};
}

for (const backend of config.backends) {
	registerStorageConformance(
		runnerFor("conformance", backend),
		`conformance: ${config.subject.label} on ${backend}`,
		(use) => withBackendSpec(backend, (spec) => subjectProvider(config.subject, spec)(use)),
	);
	if (backend !== "memory") {
		registerStorageConformance(
			runnerFor("conformance-restart", backend),
			`conformance across restart: ${config.subject.label} on ${backend}`,
			(use) => withBackendSpec(backend, (spec) => restartingProvider([subjectOpener(config.subject, spec)])(use)),
		);
	}
}

it("conformance: every ruling names a case of the upstream suite", () => {
	const names = upstreamScripts().map((script) => script.name);
	const persistent = config.backends.filter((backend) => backend !== "memory");
	expect(Rulings.stale(rulings, "conformance", config.backends, names)).toEqual([]);
	expect(Rulings.stale(rulings, "conformance-restart", persistent, names)).toEqual([]);
});
