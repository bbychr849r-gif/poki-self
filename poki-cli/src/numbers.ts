import { execFileSync, spawnSync } from "node:child_process";
import type { NumbersCells, NumbersTarget, QuoteRow, RowComparison, TransferErrorCode } from "./types.ts";
import { validateNumbersTarget, validateQuoteRow } from "./validation.ts";

const CELL_DELIM = "<<<POKI_CELL>>>";
const TARGET_CLOSED_SENTINEL = "<<<POKI_TARGET_CLOSED>>>";
const OSASCRIPT_TIMEOUT_MS = 10_000;
const CLOSED_WINDOW_ERROR_RE = /Can.t get (document|window)|-1728|-1719|Application isn.t running/i;

const FIND_TARGET_DOCUMENT_BODY = `
	set matchedDoc to missing value
	repeat with d in documents
		if wantedPath is "" then
			set dName to name of d
			set matchesTarget to dName is exactName or dName is strippedName
		else
			set matchesTarget to false
			try
				set actualPath to POSIX path of (file of d)
				considering case, diacriticals, hyphens, punctuation and white space
					set matchesTarget to actualPath is wantedPath
				end considering
			end try
		end if
		if matchesTarget then
			if matchedDoc is not missing value then return "${TARGET_CLOSED_SENTINEL}"
			set matchedDoc to contents of d
		end if
	end repeat
	if matchedDoc is missing value then
		return "${TARGET_CLOSED_SENTINEL}"
	end if
	set matchedDocId to id of matchedDoc
	set hasWindow to false
	repeat with w in windows
		try
			if (id of document of w) is matchedDocId and (visible of w) is true then
				set matchedWindow to contents of w
				set hasWindow to true
				exit repeat
			end if
		end try
	end repeat
	if hasWindow is false then
		return "${TARGET_CLOSED_SENTINEL}"
	end if`;

const SCRIPT_IS_DOC_OPEN = `
on run argv
	set exactName to item 1 of argv
	set strippedName to item 2 of argv
	set wantedPath to item 3 of argv
	if application id "com.apple.Numbers" is not running then
		return "${TARGET_CLOSED_SENTINEL}"
	end if
	tell application id "com.apple.Numbers"
${FIND_TARGET_DOCUMENT_BODY}
		try
			set selectedId to (id of matchedWindow) as integer
			return "OPEN:" & selectedId
		on error
			return "OPEN"
		end try
	end tell
end run`;

const SCRIPT_WRITE_AND_READBACK = `
on parseDecimalNumber(rawText)
	set decSep to character 2 of (1.5 as text)
	if decSep is not "." then
		set AppleScript's text item delimiters to "."
		set parts to text items of rawText
		set AppleScript's text item delimiters to decSep
		set rawText to parts as text
		set AppleScript's text item delimiters to ""
	end if
	return rawText as number
end parseDecimalNumber

on run argv
	set exactName to item 1 of argv
	set strippedName to item 2 of argv
	set wantedPath to item 3 of argv
	set sheetIdx to (item 4 of argv) as integer
	set tableIdx to (item 5 of argv) as integer
	set valA to item 6 of argv
	set valB to item 7 of argv
	set valC to item 8 of argv
	set valD to my parseDecimalNumber(item 9 of argv)
	if application id "com.apple.Numbers" is not running then
		return "${TARGET_CLOSED_SENTINEL}"
	end if
	tell application id "com.apple.Numbers"
${FIND_TARGET_DOCUMENT_BODY}
		tell table tableIdx of sheet sheetIdx of matchedDoc
			set value of cell "A2" to valA
			set value of cell "B2" to valB
			set value of cell "C2" to valC
			set value of cell "D2" to valD
			set vA to value of cell "A2"
			set vB to value of cell "B2"
			set vC to value of cell "C2"
			set vD to value of cell "D2"
			return (vA as text) & "${CELL_DELIM}" & (vB as text) & "${CELL_DELIM}" & (vC as text) & "${CELL_DELIM}" & (vD as text)
		end tell
	end tell
end run`;

const SCRIPT_READBACK = `
on run argv
	set exactName to item 1 of argv
	set strippedName to item 2 of argv
	set wantedPath to item 3 of argv
	set sheetIdx to (item 4 of argv) as integer
	set tableIdx to (item 5 of argv) as integer
	if application id "com.apple.Numbers" is not running then
		return "${TARGET_CLOSED_SENTINEL}"
	end if
	tell application id "com.apple.Numbers"
${FIND_TARGET_DOCUMENT_BODY}
		tell table tableIdx of sheet sheetIdx of matchedDoc
			set vA to value of cell "A2"
			set vB to value of cell "B2"
			set vC to value of cell "C2"
			set vD to value of cell "D2"
			return (vA as text) & "${CELL_DELIM}" & (vB as text) & "${CELL_DELIM}" & (vC as text) & "${CELL_DELIM}" & (vD as text)
		end tell
	end tell
end run`;

const SCRIPT_CLEAR_CELLS = `
on run argv
	set exactName to item 1 of argv
	set strippedName to item 2 of argv
	set wantedPath to item 3 of argv
	set sheetIdx to (item 4 of argv) as integer
	set tableIdx to (item 5 of argv) as integer
	if application id "com.apple.Numbers" is not running then
		return "${TARGET_CLOSED_SENTINEL}"
	end if
	tell application id "com.apple.Numbers"
${FIND_TARGET_DOCUMENT_BODY}
		tell table tableIdx of sheet sheetIdx of matchedDoc
			set value of cell "A2" to ""
			set value of cell "B2" to ""
			set value of cell "C2" to ""
			set value of cell "D2" to ""
			set vA to value of cell "A2"
			set vB to value of cell "B2"
			set vC to value of cell "C2"
			set vD to value of cell "D2"
			return (vA as text) & "${CELL_DELIM}" & (vB as text) & "${CELL_DELIM}" & (vC as text) & "${CELL_DELIM}" & (vD as text)
		end tell
	end tell
end run`;

const SCRIPT_CLOSE_DOC = `
on run argv
	set exactName to item 1 of argv
	set strippedName to item 2 of argv
	set wantedPath to item 3 of argv
	if application id "com.apple.Numbers" is not running then
		return "NOT_RUNNING"
	end if
	tell application id "com.apple.Numbers"
${FIND_TARGET_DOCUMENT_BODY}
		close matchedDoc saving no
		return "CLOSED"
	end tell
end run`;

export interface NumbersOpResult {
	ok: boolean;
	ms: number;
	cells: NumbersCells | null;
	errorCode: TransferErrorCode | null;
	errorMessage: string | null;
}

export function getFrontmostApp(): string {
	return execFileSync("lsappinfo", ["front"], { encoding: "utf8" }).trim();
}

function normalizeCell(raw: string): string | null {
	const trimmed = raw.trim();
	if (trimmed === "" || trimmed === "missing value") return null;
	return trimmed;
}

function emptyCells(): NumbersCells {
	return { A2: null, B2: null, C2: null, D2: null };
}

function invalidArgsResult(errorMessage: string): NumbersOpResult {
	return {
		ok: false,
		ms: 0,
		cells: null,
		errorCode: "invalid_arguments",
		errorMessage,
	};
}

function resolveDocMatchers(docName: string): { exact: string; stripped: string } {
	const exact = docName.trim();
	const stripped = exact.endsWith(".numbers") ? exact.slice(0, -".numbers".length) : exact;
	return { exact, stripped };
}

function parseCellsOutput(stdout: string): { closed: boolean; cells: NumbersCells | null } {
	const trimmed = stdout.trim();
	if (trimmed === TARGET_CLOSED_SENTINEL) {
		return { closed: true, cells: null };
	}
	const parts = trimmed.split(CELL_DELIM);
	if (parts.length !== 4) {
		return { closed: false, cells: null };
	}
	return {
		closed: false,
		cells: {
			A2: normalizeCell(parts[0] ?? ""),
			B2: normalizeCell(parts[1] ?? ""),
			C2: normalizeCell(parts[2] ?? ""),
			D2: normalizeCell(parts[3] ?? ""),
		},
	};
}

function runAppleScript(
	script: string,
	args: string[] = [],
): { status: number | null; stdout: string; stderr: string; ms: number } {
	const t0 = performance.now();
	const res = spawnSync("osascript", ["-", ...args], {
		input: script,
		timeout: OSASCRIPT_TIMEOUT_MS,
		encoding: "utf8",
	});
	const ms = +(performance.now() - t0).toFixed(2);
	return {
		status: res.status,
		stdout: (res.stdout ?? "").trim(),
		stderr: (res.stderr ?? "").trim(),
		ms,
	};
}

export function warmupAppleScript(): { ok: boolean; ms: number; stderr: string } {
	const res = runAppleScript('return "ok"');
	return { ok: res.status === 0 && res.stdout === "ok", ms: res.ms, stderr: res.stderr };
}

export function isNumbersDocumentOpen(target: NumbersTarget): { open: boolean; windowId?: number; ms: number; errorMessage: string | null } {
	const validated = validateNumbersTarget(target);
	if (!validated.ok) {
		return { open: false, ms: 0, errorMessage: validated.errorMessage };
	}
	const { exact, stripped } = resolveDocMatchers(validated.value.docName);
	const res = runAppleScript(SCRIPT_IS_DOC_OPEN, [exact, stripped, validated.value.docPath ?? ""]);
	if (res.status !== 0) {
		return { open: false, ms: res.ms, errorMessage: res.stderr || "osascript check failed" };
	}
	const windowId = /^OPEN:([1-9][0-9]*)$/.exec(res.stdout)?.[1];
	const open = res.stdout === "OPEN" || windowId !== undefined;
	return {
		open,
		windowId: windowId ? Number(windowId) : undefined,
		ms: res.ms,
		errorMessage: open ? null : `Target Numbers window '${validated.value.docName}' is closed.`,
	};
}

export function writeAndReadbackQuoteAppleScript(row: QuoteRow, target: NumbersTarget): NumbersOpResult {
	const validatedTarget = validateNumbersTarget(target);
	if (!validatedTarget.ok) {
		return invalidArgsResult(validatedTarget.errorMessage);
	}
	const validatedRow = validateQuoteRow(row);
	if (!validatedRow.ok) {
		return invalidArgsResult(validatedRow.errorMessage);
	}

	const { docName, docPath, sheetIndex, tableIndex } = validatedTarget.value;
	const { exact, stripped } = resolveDocMatchers(docName);
	const res = runAppleScript(SCRIPT_WRITE_AND_READBACK, [
		exact,
		stripped,
		docPath ?? "",
		String(sheetIndex),
		String(tableIndex),
		validatedRow.value.ref,
		validatedRow.value.vendor,
		validatedRow.value.item,
		String(validatedRow.value.numericAmount),
	]);
	if (res.status !== 0) {
		const closedHint = CLOSED_WINDOW_ERROR_RE.test(res.stderr);
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: closedHint ? "target_window_closed" : "write_failed",
			errorMessage: closedHint
				? `Target Numbers window '${docName}' closed during write.`
				: res.stderr || "Numbers AppleScript write failed.",
		};
	}

	const parsed = parseCellsOutput(res.stdout);
	if (parsed.closed) {
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: "target_window_closed",
			errorMessage: `Target Numbers window '${docName}' is closed; aborted without writing to any other window.`,
		};
	}
	if (!parsed.cells) {
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: "write_failed",
			errorMessage: `Unexpected AppleScript readback format: ${res.stdout}`,
		};
	}
	return {
		ok: true,
		ms: res.ms,
		cells: parsed.cells,
		errorCode: null,
		errorMessage: null,
	};
}

export function readbackNumbersCells(target: NumbersTarget): NumbersOpResult {
	const validatedTarget = validateNumbersTarget(target);
	if (!validatedTarget.ok) {
		return invalidArgsResult(validatedTarget.errorMessage);
	}
	const { docName, docPath, sheetIndex, tableIndex } = validatedTarget.value;
	const { exact, stripped } = resolveDocMatchers(docName);
	const res = runAppleScript(SCRIPT_READBACK, [exact, stripped, docPath ?? "", String(sheetIndex), String(tableIndex)]);
	if (res.status !== 0) {
		const closedHint = CLOSED_WINDOW_ERROR_RE.test(res.stderr);
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: closedHint ? "target_window_closed" : "write_failed",
			errorMessage: closedHint
				? `Target Numbers window '${docName}' is closed.`
				: res.stderr || "Numbers AppleScript readback failed.",
		};
	}

	const parsed = parseCellsOutput(res.stdout);
	if (parsed.closed) {
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: "target_window_closed",
			errorMessage: `Target Numbers window '${docName}' is closed.`,
		};
	}
	return {
		ok: parsed.cells !== null,
		ms: res.ms,
		cells: parsed.cells ?? emptyCells(),
		errorCode: parsed.cells ? null : "write_failed",
		errorMessage: parsed.cells ? null : `Unexpected readback format: ${res.stdout}`,
	};
}

export function clearTargetCells(target: NumbersTarget): NumbersOpResult {
	const validatedTarget = validateNumbersTarget(target);
	if (!validatedTarget.ok) {
		return invalidArgsResult(validatedTarget.errorMessage);
	}
	const { docName, docPath, sheetIndex, tableIndex } = validatedTarget.value;
	const { exact, stripped } = resolveDocMatchers(docName);
	const res = runAppleScript(SCRIPT_CLEAR_CELLS, [exact, stripped, docPath ?? "", String(sheetIndex), String(tableIndex)]);
	if (res.status !== 0) {
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: "target_window_closed",
			errorMessage: res.stderr || `Failed to clear target Numbers document '${docName}'.`,
		};
	}
	const parsed = parseCellsOutput(res.stdout);
	if (parsed.closed || !parsed.cells) {
		return {
			ok: false,
			ms: res.ms,
			cells: null,
			errorCode: "target_window_closed",
			errorMessage: `Target Numbers window '${docName}' is closed.`,
		};
	}
	return {
		ok: areCellsEmpty(parsed.cells),
		ms: res.ms,
		cells: parsed.cells,
		errorCode: areCellsEmpty(parsed.cells) ? null : "write_failed",
		errorMessage: areCellsEmpty(parsed.cells) ? null : "Target cells were not empty after clear.",
	};
}

export function closeNumbersDocument(target: NumbersTarget): { ok: boolean; ms: number; stderr: string } {
	const validatedTarget = validateNumbersTarget(target);
	if (!validatedTarget.ok) {
		return { ok: false, ms: 0, stderr: validatedTarget.errorMessage };
	}
	const { exact, stripped } = resolveDocMatchers(validatedTarget.value.docName);
	const res = runAppleScript(SCRIPT_CLOSE_DOC, [exact, stripped, validatedTarget.value.docPath ?? ""]);
	return { ok: res.status === 0 && res.stdout === "CLOSED", ms: res.ms, stderr: res.stderr };
}

export function areCellsEmpty(cells: NumbersCells | null): boolean {
	return Boolean(cells && cells.A2 === null && cells.B2 === null && cells.C2 === null && cells.D2 === null);
}

export function compareRowCellByCell(cells: NumbersCells | null, expected: QuoteRow): RowComparison {
	const actual = cells ?? emptyCells();
	const matchA2 = actual.A2 === expected.ref;
	const matchB2 = actual.B2 === expected.vendor;
	const matchC2 = actual.C2 === expected.item;
	const actualNum = actual.D2 !== null ? Number(actual.D2.replace(/,/g, "")) : Number.NaN;
	const expectedNum = Number(expected.amount);
	const matchD2 =
		actual.D2 !== null &&
		(actual.D2 === expected.amount || (Number.isFinite(actualNum) && Math.abs(actualNum - expectedNum) < 1e-6));

	return {
		A2: { expected: expected.ref, actual: actual.A2, match: matchA2 },
		B2: { expected: expected.vendor, actual: actual.B2, match: matchB2 },
		C2: { expected: expected.item, actual: actual.C2, match: matchC2 },
		D2: { expected: expected.amount, actual: actual.D2, match: matchD2 },
		allExact: Boolean(cells && matchA2 && matchB2 && matchC2 && matchD2),
	};
}

export function computeLatencyStats(samples: number[]): {
	n: number;
	minMs: number | null;
	medianMs: number | null;
	p95Ms: number | null;
	maxMs: number | null;
	meanMs: number | null;
} {
	if (samples.length === 0) {
		return { n: 0, minMs: null, medianMs: null, p95Ms: null, maxMs: null, meanMs: null };
	}
	const sorted = [...samples].sort((a, b) => a - b);
	const n = sorted.length;
	const mid = Math.floor(n / 2);
	const median = n % 2 === 1 ? sorted[mid] : +((sorted[mid - 1] + sorted[mid]) / 2).toFixed(2);
	const p95Idx = Math.min(n - 1, Math.ceil(0.95 * n) - 1);
	const mean = +(sorted.reduce((acc, v) => acc + v, 0) / n).toFixed(2);
	return {
		n,
		minMs: sorted[0],
		medianMs: median,
		p95Ms: sorted[p95Idx],
		maxMs: sorted[n - 1],
		meanMs: mean,
	};
}
