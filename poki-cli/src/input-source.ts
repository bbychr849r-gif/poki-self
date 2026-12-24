import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, statSync } from "node:fs";
import path from "node:path";
import { POKI_CLI_ROOT } from "./demo-mail-viewer.ts";

const INPUT_SOURCE_SWIFT = path.join(POKI_CLI_ROOT, "input-source", "main.swift");
const INPUT_SOURCE_BIN = path.join(POKI_CLI_ROOT, ".build", "input-source");

export function ensureInputSourceHelperBuilt(): string {
	let needsBuild = !existsSync(INPUT_SOURCE_BIN);
	if (!needsBuild) {
		needsBuild = statSync(INPUT_SOURCE_SWIFT).mtimeMs > statSync(INPUT_SOURCE_BIN).mtimeMs;
	}
	if (needsBuild) {
		mkdirSync(path.dirname(INPUT_SOURCE_BIN), { recursive: true });
		execFileSync("swiftc", ["-O", INPUT_SOURCE_SWIFT, "-o", INPUT_SOURCE_BIN], { stdio: "pipe" });
	}
	return INPUT_SOURCE_BIN;
}

/**
 * Temporarily switches macOS keyboard input source to an ASCII-capable layout during
 * foreground physical keystroke delivery so active CJK IMEs (e.g. Pinyin) do not
 * hijack ASCII characters or swallow Tab/Return keys, then restores the prior layout.
 */
export async function withAsciiInputSource<T>(work: () => Promise<T>): Promise<T> {
	const bin = ensureInputSourceHelperBuilt();
	let previousId = "";
	let switched = false;
	try {
		const out = execFileSync(bin, ["select-ascii"], { encoding: "utf8", timeout: 3_000 }).trim();
		const [prev, selected] = out.split("\t");
		previousId = prev ?? "";
		switched = Boolean(previousId && selected && previousId !== selected);
	} catch {
		switched = false;
	}

	try {
		return await work();
	} finally {
		if (switched && previousId) {
			try {
				execFileSync(bin, ["select", previousId], { encoding: "utf8", timeout: 3_000 });
			} catch {
				// Best-effort restore of previous input source.
			}
		}
	}
}
