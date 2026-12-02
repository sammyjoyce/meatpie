// Rulings: the intentional differences between the subject and the oracle that a human accepted. A check with a
// ruling must fail. A check that fails with no ruling, or passes with one, is reported.
//
// `rulings.json` holds them. Only the operator adds an entry. The driver and agents never do.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { PARITY_ROOT } from "./oracle-pin.ts";
import { BACKENDS, type Backend } from "./parity-config.ts";
import { err, isJsonObject, ok, type Result } from "./prelude.ts";

const RULINGS_FILE = join(PARITY_ROOT, "rulings.json");
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;

/** The checks a ruling can apply to. */
export const CHECKS = ["conformance", "conformance-restart", "differential", "cross-open"] as const;
export type Check = (typeof CHECKS)[number];

/** What the operator decided about one difference. */
export const DECISIONS = ["expected-failure", "disclosed-divergence"] as const;
export type Decision = (typeof DECISIONS)[number];

/** One accepted difference. */
export type Ruling = {
	readonly check: Check;
	readonly backend: Backend;
	/** The exact name of the case or script. */
	readonly case: string;
	readonly decision: Decision;
	readonly reason: string;
	/** The person who decided. */
	readonly owner: string;
	/** The day of the decision, as `YYYY-MM-DD`. */
	readonly date: string;
};

/** `rulings.json` cannot be read, or an entry misses a field. */
export class InvalidRulings extends Error {
	readonly _tag = "InvalidRulings";

	constructor(problem: string) {
		super(`${RULINGS_FILE} is not a valid list of rulings: ${problem}`);
	}
}

function nonEmpty(value: unknown): string | undefined {
	return typeof value === "string" && value.trim() !== "" ? value : undefined;
}

function parseRuling(input: unknown, index: number): Result<Ruling, InvalidRulings> {
	if (!isJsonObject(input)) return err(new InvalidRulings(`entry ${index} is not a JSON object`));
	const check = CHECKS.find((known) => known === input.check);
	const backend = BACKENDS.find((known) => known === input.backend);
	const decision = DECISIONS.find((known) => known === input.decision);
	const name = nonEmpty(input.case);
	const reason = nonEmpty(input.reason);
	const owner = nonEmpty(input.owner);
	const date = nonEmpty(input.date);
	if (check === undefined)
		return err(new InvalidRulings(`entry ${index}: "check" must be one of ${CHECKS.join(", ")}`));
	if (backend === undefined) {
		return err(new InvalidRulings(`entry ${index}: "backend" must be one of ${BACKENDS.join(", ")}`));
	}
	if (decision === undefined) {
		return err(new InvalidRulings(`entry ${index}: "decision" must be one of ${DECISIONS.join(", ")}`));
	}
	if (name === undefined) return err(new InvalidRulings(`entry ${index}: "case" must name a case`));
	if (reason === undefined) return err(new InvalidRulings(`entry ${index}: "reason" must say why`));
	if (owner === undefined) return err(new InvalidRulings(`entry ${index}: "owner" must name who decided`));
	if (date === undefined || !DATE_PATTERN.test(date)) {
		return err(new InvalidRulings(`entry ${index}: "date" must be YYYY-MM-DD`));
	}
	return ok({ check, backend, case: name, decision, reason, owner, date });
}

/**
 * Parse the decoded content of `rulings.json`.
 *
 * @param input - A JSON array of rulings.
 * @returns The rulings, or `InvalidRulings` naming the first entry that misses a field.
 */
export function parse(input: unknown): Result<readonly Ruling[], InvalidRulings> {
	if (!Array.isArray(input)) return err(new InvalidRulings("expected a JSON array"));
	const rulings: Ruling[] = [];
	for (const [index, entry] of input.entries()) {
		const ruling = parseRuling(entry, index);
		if (ruling._tag === "err") return ruling;
		rulings.push(ruling.value);
	}
	return ok(rulings);
}

/**
 * Read `rulings.json`.
 *
 * @returns The rulings.
 * @throws `InvalidRulings` when the file cannot be read or parsed: a run must not guess which differences are accepted.
 */
export function load(): readonly Ruling[] {
	let decoded: unknown;
	try {
		decoded = JSON.parse(readFileSync(RULINGS_FILE, "utf8"));
	} catch (cause) {
		throw new InvalidRulings(cause instanceof Error ? cause.message : String(cause));
	}
	const parsed = parse(decoded);
	if (parsed._tag === "err") throw parsed.error;
	return parsed.value;
}

/**
 * Find the ruling for one case of one check on one backend.
 *
 * @param rulings - Every ruling.
 * @param check - The check that runs the case.
 * @param backend - The backend the case runs on.
 * @param name - The exact case name.
 * @returns The ruling, or `undefined` when the case must pass.
 */
export function find(rulings: readonly Ruling[], check: Check, backend: Backend, name: string): Ruling | undefined {
	return rulings.find((ruling) => ruling.check === check && ruling.backend === backend && ruling.case === name);
}

/**
 * List the rulings of one check that name no case it runs.
 *
 * @param rulings - Every ruling.
 * @param check - The check.
 * @param backends - The backends this run covers. Rulings for other backends are not judged.
 * @param names - Every case name the check runs.
 * @returns The stale rulings. A ruling for a case that no longer exists accepts nothing and must be removed.
 */
export function stale(
	rulings: readonly Ruling[],
	check: Check,
	backends: readonly Backend[],
	names: readonly string[],
): readonly Ruling[] {
	return rulings.filter(
		(ruling) => ruling.check === check && backends.includes(ruling.backend) && !names.includes(ruling.case),
	);
}
