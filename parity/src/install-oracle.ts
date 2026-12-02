// Entrypoint: check the pinned oracle out into parity/.oracle/pi, install its packages, and link them so the driver
// resolves the pinned source. Run with plain Node before anything else exists: it imports only Node built-ins.

import { execFileSync } from "node:child_process";
import { existsSync, lstatSync, mkdirSync, symlinkSync } from "node:fs";
import { join } from "node:path";
import * as OraclePin from "./oracle-pin.ts";

const MODULES_LINK = join(OraclePin.PARITY_ROOT, "node_modules");
const MODULES_TARGET = join(".oracle", "pi", "node_modules");

function run(command: string, args: readonly string[]): void {
	execFileSync(command, args, { cwd: OraclePin.ORACLE_CHECKOUT, stdio: "inherit" });
}

function fail(error: Error): never {
	console.error(error.message);
	process.exit(1);
}

function linkModules(): void {
	const existing = lstatSync(MODULES_LINK, { throwIfNoEntry: false });
	if (existing === undefined) {
		symlinkSync(MODULES_TARGET, MODULES_LINK, "dir");
		return;
	}
	if (!existing.isSymbolicLink())
		fail(new Error(`${MODULES_LINK} exists and is not the link to the oracle's packages`));
}

function main(): void {
	const loaded = OraclePin.load();
	if (loaded._tag === "err") fail(loaded.error);
	const pin = loaded.value;

	if (!existsSync(join(OraclePin.ORACLE_CHECKOUT, ".git"))) {
		mkdirSync(OraclePin.ORACLE_CHECKOUT, { recursive: true });
		run("git", ["init", "--quiet"]);
	}
	const moved = OraclePin.checkoutRevision() !== pin.revision;
	if (moved) {
		run("git", ["fetch", "--quiet", "--depth", "1", pin.repository, pin.revision]);
		run("git", ["checkout", "--quiet", "--detach", "FETCH_HEAD"]);
	}
	if (moved || !existsSync(join(OraclePin.ORACLE_CHECKOUT, "node_modules"))) {
		// The storage code needs no package's install script, so none runs.
		run("npm", ["ci", "--ignore-scripts", "--no-audit", "--no-fund"]);
	}
	linkModules();

	const verified = OraclePin.verifyCheckout(pin);
	if (verified._tag === "err") fail(verified.error);
	console.log(`Oracle ready at ${OraclePin.ORACLE_CHECKOUT} (${pin.revision})`);
}

main();
