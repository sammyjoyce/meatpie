// What a parity run compares: which subject process, and which storage backends. Read once from the environment.

import { isAbsolute, join, resolve } from "node:path";
import { PARITY_ROOT, REPOSITORY_ROOT } from "./oracle-pin.ts";
import { err, ok, type Result } from "./prelude.ts";

/** The storage backends a subject can be asked to open. */
export const BACKENDS = ["memory", "jsonl", "sqlite"] as const;
export type Backend = (typeof BACKENDS)[number];

/** A process that speaks the wire protocol on its stdin and stdout. */
export type SubjectCommand = {
	/** How reports name the subject. */
	readonly label: string;
	readonly executable: string;
	readonly args: readonly string[];
	/** Variables added to the driver's own environment for the subject. */
	readonly env: Readonly<Record<string, string>>;
};

/** One parity run's settings. */
export type ParityConfig = {
	readonly subject: SubjectCommand;
	readonly backends: readonly Backend[];
};

/** `PARITY_SUBJECT` or `PARITY_BACKENDS` is missing or cannot be read. */
export class InvalidParityConfig extends Error {
	readonly _tag = "InvalidParityConfig";
}

/**
 * The oracle's own storages behind the wire protocol.
 *
 * It is the subject of the self-check: a run against it proves the driver and the protocol, not a port.
 *
 * @param env - Variables for the reference process, such as a fault to inject.
 * @returns The command that starts the reference subject.
 */
export function referenceSubject(env: Readonly<Record<string, string>> = {}): SubjectCommand {
	return {
		label: "reference subject",
		executable: process.execPath,
		args: ["--conditions=source", join(PARITY_ROOT, "src", "oracle-probe.ts")],
		env,
	};
}

function fromRepositoryRoot(executable: string): string {
	// A bare name is looked up on PATH. A relative path is relative to the repository root, where `zig-out/` is.
	if (isAbsolute(executable) || !executable.includes("/")) return executable;
	return resolve(REPOSITORY_ROOT, executable);
}

function parseSubject(text: string | undefined): Result<SubjectCommand, InvalidParityConfig> {
	if (text === undefined || text.trim() === "") {
		return err(
			new InvalidParityConfig(
				'PARITY_SUBJECT is not set. Set it to the storage probe, for example "zig-out/bin/storage-probe", to a JSON array of arguments, or to "oracle" for the reference subject.',
			),
		);
	}
	const trimmed = text.trim();
	if (trimmed === "oracle") return ok(referenceSubject());
	if (!trimmed.startsWith("[")) {
		return ok({ label: trimmed, executable: fromRepositoryRoot(trimmed), args: [], env: {} });
	}
	let decoded: unknown;
	try {
		decoded = JSON.parse(trimmed);
	} catch {
		return err(new InvalidParityConfig(`PARITY_SUBJECT starts with "[" and is not a JSON array: ${trimmed}`));
	}
	if (!Array.isArray(decoded)) return err(new InvalidParityConfig(`PARITY_SUBJECT is not a JSON array: ${trimmed}`));
	const words: string[] = [];
	for (const word of decoded) {
		if (typeof word !== "string") return err(new InvalidParityConfig(`PARITY_SUBJECT must hold strings: ${trimmed}`));
		words.push(word);
	}
	const [executable, ...args] = words;
	if (executable === undefined) return err(new InvalidParityConfig("PARITY_SUBJECT is an empty array"));
	return ok({ label: words.join(" "), executable: fromRepositoryRoot(executable), args, env: {} });
}

function parseBackends(text: string | undefined): Result<readonly Backend[], InvalidParityConfig> {
	const backends: Backend[] = [];
	for (const name of (text ?? "memory").split(",")) {
		const backend = BACKENDS.find((known) => known === name.trim());
		if (backend === undefined) {
			return err(
				new InvalidParityConfig(
					`PARITY_BACKENDS names an unknown backend ${JSON.stringify(name)}. Known: ${BACKENDS.join(", ")}.`,
				),
			);
		}
		if (!backends.includes(backend)) backends.push(backend);
	}
	return ok(backends);
}

/**
 * Parse a run's settings.
 *
 * @param env - The process environment. `PARITY_SUBJECT` is required. `PARITY_BACKENDS` defaults to `memory`.
 * @returns The settings, or `InvalidParityConfig` naming the variable that is missing or unreadable.
 */
export function parse(env: Readonly<Record<string, string | undefined>>): Result<ParityConfig, InvalidParityConfig> {
	const subject = parseSubject(env.PARITY_SUBJECT);
	if (subject._tag === "err") return subject;
	const backends = parseBackends(env.PARITY_BACKENDS);
	if (backends._tag === "err") return backends;
	return ok({ subject: subject.value, backends: backends.value });
}

/**
 * Read a run's settings from the process environment.
 *
 * @returns The settings.
 * @throws `InvalidParityConfig` when a variable is missing or unreadable: a run cannot start without them.
 */
export function load(): ParityConfig {
	const parsed = parse(process.env);
	if (parsed._tag === "err") throw parsed.error;
	return parsed.value;
}
