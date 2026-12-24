import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { shutdownComputerUseSession } from "../vendor/pi-computer-use/src/bridge.ts";
import { requestDaemonJson } from "../src/client.ts";
import { startPokiDaemon, type PokiDaemonHandle } from "../src/daemon.ts";
import { closeDemoMailWindows, openDemoMailWindow, POKI_CLI_ROOT } from "../src/demo-mail-viewer.ts";
import { applyExecutionMode, createStandaloneContext } from "../src/host-context.ts";
import {
	clearTargetCells,
	closeNumbersDocument,
	compareRowCellByCell,
	isNumbersDocumentOpen,
	readbackNumbersCells,
	writeAndReadbackQuoteAppleScript,
} from "../src/numbers.ts";
import { TRANSFER_LATEST_QUOTE_TOOL, type NumbersTarget, type QuoteRow } from "../src/types.ts";

function shellQuoteSingle(value: string): string {
	return `'${value.replace(/'/g, "'\\''")}'`;
}

function buildSheetInjectionPayload(canaryPath: string): string {
	return [
		"1 of matchedDoc",
		"\tend tell",
		"end tell",
		`do shell script "printf injected > ${shellQuoteSingle(canaryPath)}"`,
		'return "<<<POKI_CELL>>>a<<<POKI_CELL>>>b<<<POKI_CELL>>>c"',
		'tell application id "com.apple.Numbers"',
		"\ttell table 1 of sheet 1",
	].join("\n");
}

function buildTableInjectionPayload(canaryPath: string): string {
	return [
		"1 of sheet 1 of matchedDoc",
		"\tend tell",
		"end tell",
		`do shell script "printf injected > ${shellQuoteSingle(canaryPath)}"`,
		'return "<<<POKI_CELL>>>a<<<POKI_CELL>>>b<<<POKI_CELL>>>c"',
		'tell application id "com.apple.Numbers"',
		"\ttell table 1",
	].join("\n");
}

async function waitNumbersDocOpen(docPath: string, target: NumbersTarget): Promise<void> {
	if (!isNumbersDocumentOpen(target).open) {
		execFileSync("open", ["-g", "-b", "com.apple.Numbers", docPath]);
	}
	const deadline = Date.now() + 8_000;
	while (Date.now() < deadline) {
		if (isNumbersDocumentOpen(target).open) return;
		await new Promise((r) => setTimeout(r, 150));
	}
	throw new Error(`Numbers document '${target.docName}' failed to open.`);
}

const INVALID_INDEX_CASES: Array<{ label: string; value: unknown }> = [
	{ label: "zero", value: 0 },
	{ label: "negative", value: -1 },
	{ label: "float", value: 1.5 },
	{ label: "NaN", value: Number.NaN },
	{ label: "Infinity", value: Number.POSITIVE_INFINITY },
	{ label: "above upper bound", value: 101 },
	{ label: "far above upper bound", value: 10_000 },
	{ label: "numeric string", value: "1" },
	{ label: "null", value: null },
	{ label: "boolean", value: true },
	{ label: "object", value: { index: 1 } },
	{ label: "array", value: [1] },
	{ label: "AppleScript injection string", value: '1 of matchedDoc\nend tell\ndo shell script "id"' },
];

test("numbers operations reject invalid, out-of-range, and injection indices before osascript", () => {
	const sampleQuote: QuoteRow = {
		ref: "QT-9101",
		vendor: "Northstar Components",
		item: "Optical Lidar Module",
		amount: "4820.00",
	};

	for (const { label, value } of INVALID_INDEX_CASES) {
		const badSheetTarget = {
			docName: "nonexistent-validation-check.numbers",
			sheetIndex: value as number,
			tableIndex: 1,
		};
		const badTableTarget = {
			docName: "nonexistent-validation-check.numbers",
			sheetIndex: 1,
			tableIndex: value as number,
		};

		for (const [kind, target] of [
			["sheetIndex", badSheetTarget],
			["tableIndex", badTableTarget],
		] as const) {
			const writeRes = writeAndReadbackQuoteAppleScript(sampleQuote, target);
			assert.equal(writeRes.ok, false, `write should reject ${kind} (${label})`);
			assert.equal(writeRes.errorCode, "invalid_arguments", `write errorCode for ${kind} (${label})`);
			assert.equal(writeRes.ms, 0, `write must reject ${kind} (${label}) before invoking osascript`);
			assert.ok(writeRes.errorMessage, `write errorMessage for ${kind} (${label})`);

			const readRes = readbackNumbersCells(target);
			assert.equal(readRes.ok, false, `readback should reject ${kind} (${label})`);
			assert.equal(readRes.errorCode, "invalid_arguments", `readback errorCode for ${kind} (${label})`);
			assert.equal(readRes.ms, 0, `readback must reject ${kind} (${label}) before invoking osascript`);

			const clearRes = clearTargetCells(target);
			assert.equal(clearRes.ok, false, `clear should reject ${kind} (${label})`);
			assert.equal(clearRes.errorCode, "invalid_arguments", `clear errorCode for ${kind} (${label})`);
			assert.equal(clearRes.ms, 0, `clear must reject ${kind} (${label}) before invoking osascript`);
		}
	}

	const controlCharTarget: NumbersTarget = { docName: 'bad.numbers"\nend tell', sheetIndex: 1, tableIndex: 1 };
	const openCheck = isNumbersDocumentOpen(controlCharTarget);
	assert.equal(openCheck.open, false);
	assert.equal(openCheck.ms, 0, "isNumbersDocumentOpen must reject control chars before osascript");
	assert.ok(openCheck.errorMessage);

	const closeCheck = closeNumbersDocument(controlCharTarget);
	assert.equal(closeCheck.ok, false);
	assert.equal(closeCheck.ms, 0, "closeNumbersDocument must reject control chars before osascript");
	assert.ok(closeCheck.stderr);
});

test("daemon rejects AppleScript injection payloads and invalid arguments at /tools/call with zero code execution", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-sec-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const docName = "sec-probe-quotes.numbers";
	const docPath = path.join(realpathSync(tempDir), docName);
	copyFileSync(path.join(POKI_CLI_ROOT, "fixtures", "quotes-demo.numbers"), docPath);

	const target: NumbersTarget = { docName, docPath, sheetIndex: 1, tableIndex: 1 };
	const sheetCanary = path.join(tempDir, "sheet-injection.canary");
	const tableCanary = path.join(tempDir, "table-injection.canary");
	const docCanary = path.join(tempDir, "doc-injection.canary");

	const ctx = createStandaloneContext();
	applyExecutionMode("background");

	let daemon: PokiDaemonHandle | undefined;
	let mailPid: number | undefined;

	try {
		daemon = await startPokiDaemon({ socketPath });
		await waitNumbersDocOpen(docPath, target);
		assert.equal(clearTargetCells(target).ok, true);

		const mail = await openDemoMailWindow(path.join(POKI_CLI_ROOT, "fixtures", "quote-01.eml"), ctx, {
			expectedTitleSubstr: "QT-9101",
		});
		mailPid = mail.pid;

		const sheetAttack = await requestDaemonJson<{ ok: boolean; errorCode?: string; errorMessage?: string }>(
			socketPath,
			"POST",
			"/tools/call",
			{
				name: TRANSFER_LATEST_QUOTE_TOOL.name,
				arguments: {
					mode: "background",
					numbersDocName: docName,
					numbersSheetIndex: buildSheetInjectionPayload(sheetCanary),
				},
			},
		);
		assert.equal(
			existsSync(sheetCanary),
			false,
			"AppleScript injection via numbersSheetIndex executed arbitrary shell command!",
		);
		assert.equal(sheetAttack.statusCode, 400);
		assert.equal(sheetAttack.body.ok, false);
		assert.equal(sheetAttack.body.errorCode, "invalid_arguments");

		const tableAttack = await requestDaemonJson<{ ok: boolean; errorCode?: string; errorMessage?: string }>(
			socketPath,
			"POST",
			"/tools/call",
			{
				name: TRANSFER_LATEST_QUOTE_TOOL.name,
				arguments: {
					mode: "background",
					numbersDocName: docName,
					numbersTableIndex: buildTableInjectionPayload(tableCanary),
				},
			},
		);
		assert.equal(
			existsSync(tableCanary),
			false,
			"AppleScript injection via numbersTableIndex executed arbitrary shell command!",
		);
		assert.equal(tableAttack.statusCode, 400);
		assert.equal(tableAttack.body.ok, false);
		assert.equal(tableAttack.body.errorCode, "invalid_arguments");

		const invalidDaemonPayloads: Array<{ label: string; arguments: unknown }> = [
			{ label: "sheetIndex 0", arguments: { numbersDocName: docName, numbersSheetIndex: 0 } },
			{ label: "sheetIndex -2", arguments: { numbersDocName: docName, numbersSheetIndex: -2 } },
			{ label: "sheetIndex float", arguments: { numbersDocName: docName, numbersSheetIndex: 1.5 } },
			{ label: "sheetIndex over max", arguments: { numbersDocName: docName, numbersSheetIndex: 101 } },
			{ label: "tableIndex string", arguments: { numbersDocName: docName, numbersTableIndex: "1" } },
			{ label: "tableIndex object", arguments: { numbersDocName: docName, numbersTableIndex: { a: 1 } } },
			{ label: "tableIndex null", arguments: { numbersDocName: docName, numbersTableIndex: null } },
			{ label: "non-object arguments", arguments: ["bad"] },
			{ label: "unknown property", arguments: { numbersDocName: docName, extraField: "x" } },
			{ label: "invalid mode", arguments: { numbersDocName: docName, mode: "arbitrary" } },
			{ label: "newline in docName", arguments: { numbersDocName: `${docName}\nend tell` } },
			{ label: "empty docName", arguments: { numbersDocName: "   " } },
		];

		for (const item of invalidDaemonPayloads) {
			const res = await requestDaemonJson<{ ok: boolean; errorCode?: string; errorMessage?: string }>(
				socketPath,
				"POST",
				"/tools/call",
				{
					name: TRANSFER_LATEST_QUOTE_TOOL.name,
					arguments: item.arguments,
				},
			);
			assert.equal(res.statusCode, 400, `daemon should return 400 for ${item.label}`);
			assert.equal(res.body.ok, false, `daemon ok should be false for ${item.label}`);
			assert.equal(res.body.errorCode, "invalid_arguments", `daemon errorCode for ${item.label}`);
		}

		for (const specialDocName of [
			`missing.numbers" & (do shell script "printf doc > ${shellQuoteSingle(docCanary)}") & "`,
			"-e",
			"--",
		]) {
			const res = await requestDaemonJson<{ ok: boolean; errorCode?: string }>(socketPath, "POST", "/tools/call", {
				name: TRANSFER_LATEST_QUOTE_TOOL.name,
				arguments: { mode: "background", numbersDocName: specialDocName },
			});
			assert.equal(existsSync(docCanary), false, `special docName '${specialDocName}' must not execute shell code`);
			assert.equal(res.body.ok, false);
		}
	} finally {
		if (mailPid !== undefined) {
			await closeDemoMailWindows(ctx, [mailPid]).catch(() => undefined);
		}
		closeNumbersDocument(target);
		await daemon?.close();
		await shutdownComputerUseSession().catch(() => undefined);
		rmSync(tempDir, { recursive: true, force: true });
	}
});

test("special characters and AppleScript-like strings in quote fields write via argv without execution", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-argv-"));
	const docName = "sec-argv-quotes.numbers";
	const docPath = path.join(realpathSync(tempDir), docName);
	copyFileSync(path.join(POKI_CLI_ROOT, "fixtures", "quotes-demo.numbers"), docPath);

	const target: NumbersTarget = { docName, docPath, sheetIndex: 1, tableIndex: 1 };
	const fieldCanary = path.join(tempDir, "field-injection.canary");
	const trickyQuote: QuoteRow = {
		ref: 'QT-9999 "alpha" \\ -e',
		vendor: `Acme "North" \\ Co; do shell script "printf field > ${shellQuoteSingle(fieldCanary)}"`,
		item: 'Sensor -- end tell "quoted"',
		amount: "4820.50",
	};

	try {
		await waitNumbersDocOpen(docPath, target);
		assert.equal(clearTargetCells(target).ok, true);

		const writeRes = writeAndReadbackQuoteAppleScript(trickyQuote, target);
		assert.equal(existsSync(fieldCanary), false, "Quote field payload must never execute AppleScript!");
		assert.equal(writeRes.ok, true, writeRes.errorMessage ?? "write should succeed for tricky literal strings");

		const readRes = readbackNumbersCells(target);
		assert.equal(readRes.ok, true, readRes.errorMessage ?? "readback should succeed");
		assert.equal(compareRowCellByCell(readRes.cells, trickyQuote).allExact, true, JSON.stringify(readRes.cells));
	} finally {
		closeNumbersDocument(target);
		rmSync(tempDir, { recursive: true, force: true });
	}
});
