// The oracle pin: which revision of pi is ground truth, where it is checked out, and whether the checkout still
// matches. `oracle.json` is the only place that names the revision.

import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { err, isJsonObject, ok, type Result } from "./prelude.ts";

/** The `parity/` directory. */
export const PARITY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");

/** The meatpie repository root. */
export const REPOSITORY_ROOT = resolve(PARITY_ROOT, "..");

/** Where the installer checks the oracle out. Gitignored, and never edited. */
export const ORACLE_CHECKOUT = join(PARITY_ROOT, ".oracle", "pi");

const PIN_FILE = join(PARITY_ROOT, "oracle.json");
const REVISION_PATTERN = /^[0-9a-f]{40}$/;

/** One exact revision of the original implementation. */
export type OraclePin = {
	/** Git URL of the repository that holds the original. */
	readonly repository: string;
	/** Full 40-character commit hash. A branch or tag name is not a pin. */
	readonly revision: string;
};

/** `oracle.json` is missing, is not JSON, or does not name a repository and a full commit hash. */
export class InvalidOraclePin extends Error {
	readonly _tag = "InvalidOraclePin";

	constructor(problem: string) {
		super(`${PIN_FILE} is not a valid oracle pin: ${problem}`);
	}
}

/** The checkout is missing, is at another revision, or has local edits. */
export class OracleCheckoutMismatch extends Error {
	readonly _tag = "OracleCheckoutMismatch";

	constructor(problem: string) {
		super(
			`The oracle checkout at ${ORACLE_CHECKOUT} does not match the pin: ${problem}. Run "npm run oracle:install" in parity/.`,
		);
	}
}

/**
 * Parse a pin from decoded JSON.
 *
 * @param input - The decoded content of `oracle.json`.
 * @returns The pin, or `InvalidOraclePin` when a field is missing or the revision is not a full commit hash.
 */
export function parse(input: unknown): Result<OraclePin, InvalidOraclePin> {
	if (!isJsonObject(input)) return err(new InvalidOraclePin("expected a JSON object"));
	const { repository, revision } = input;
	if (typeof repository !== "string" || repository === "") {
		return err(new InvalidOraclePin('"repository" must be a non-empty string'));
	}
	if (typeof revision !== "string" || !REVISION_PATTERN.test(revision)) {
		return err(new InvalidOraclePin('"revision" must be a full 40-character commit hash'));
	}
	return ok({ repository, revision });
}

/**
 * Read and parse `oracle.json`.
 *
 * @returns The pin, or `InvalidOraclePin` when the file cannot be read or parsed.
 */
export function load(): Result<OraclePin, InvalidOraclePin> {
	let decoded: unknown;
	try {
		decoded = JSON.parse(readFileSync(PIN_FILE, "utf8"));
	} catch (cause) {
		return err(new InvalidOraclePin(cause instanceof Error ? cause.message : String(cause)));
	}
	return parse(decoded);
}

function git(args: readonly string[]): string | undefined {
	try {
		return execFileSync("git", ["-C", ORACLE_CHECKOUT, ...args], {
			encoding: "utf8",
			stdio: ["ignore", "pipe", "ignore"],
		});
	} catch {
		return undefined;
	}
}

/**
 * The commit the checkout is at.
 *
 * @returns The full commit hash, or `undefined` when there is no checkout yet.
 */
export function checkoutRevision(): string | undefined {
	if (!existsSync(join(ORACLE_CHECKOUT, ".git"))) return undefined;
	return git(["rev-parse", "HEAD"])?.trim();
}

/**
 * Check that the checkout is exactly the pinned revision with no local edits.
 *
 * @param pin - The pin the checkout must match.
 * @returns The pin, or `OracleCheckoutMismatch` naming what differs.
 */
export function verifyCheckout(pin: OraclePin): Result<OraclePin, OracleCheckoutMismatch> {
	const revision = checkoutRevision();
	if (revision === undefined) return err(new OracleCheckoutMismatch("there is no checkout"));
	if (revision !== pin.revision) {
		return err(new OracleCheckoutMismatch(`it is at ${revision}, and the pin is ${pin.revision}`));
	}
	const status = git(["status", "--porcelain"]);
	if (status === undefined) return err(new OracleCheckoutMismatch("git status failed"));
	if (status.trim() !== "") return err(new OracleCheckoutMismatch("the working tree has local edits"));
	if (!existsSync(join(PARITY_ROOT, "node_modules"))) {
		return err(new OracleCheckoutMismatch("parity/node_modules is not linked to the oracle's packages"));
	}
	return ok(pin);
}
