import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { shutdownComputerUseSession } from "../vendor/pi-computer-use/src/bridge.ts";
import { callDaemonTool, listDaemonTools, requestDaemonJson } from "../src/client.ts";
import { startPokiDaemon, type PokiDaemonHandle } from "../src/daemon.ts";
import { closeDemoMailWindows, openDemoMailWindow, POKI_CLI_ROOT } from "../src/demo-mail-viewer.ts";
import { applyExecutionMode, createStandaloneContext } from "../src/host-context.ts";
import {
	areCellsEmpty,
	clearTargetCells,
	closeNumbersDocument,
	compareRowCellByCell,
	isNumbersDocumentOpen,
	readbackNumbersCells,
} from "../src/numbers.ts";
import { DEFAULT_NUMBERS_DOC_NAME, TRANSFER_LATEST_QUOTE_TOOL, type NumbersTarget } from "../src/types.ts";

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

test("daemon exposes only high-level task tools and rejects low-level UI tool calls", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-tools-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	let daemon: PokiDaemonHandle | undefined;
	try {
		daemon = await startPokiDaemon({ socketPath });
		const tools = await listDaemonTools(socketPath);
		const names = tools.map((t) => t.name);
		assert.deepEqual(names, [TRANSFER_LATEST_QUOTE_TOOL.name]);
		assert.equal(names.includes("find_roots"), false);
		assert.equal(names.includes("observe_ui"), false);
		assert.equal(names.includes("act_ui"), false);

		const rejected = await requestDaemonJson<{ ok: boolean; errorCode?: string }>(socketPath, "POST", "/tools/call", {
			name: "find_roots",
			arguments: {},
		});
		assert.equal(rejected.statusCode, 404);
		assert.equal(rejected.body.ok, false);
		assert.equal(rejected.body.errorCode, "unknown_tool");
	} finally {
		await daemon?.close();
		rmSync(tempDir, { recursive: true, force: true });
	}
});

test("closing target Numbers window mid-sequence reports incomplete and writes zero data to other open Numbers windows", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-winclosed-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const fixtureDocPath = path.join(POKI_CLI_ROOT, "fixtures", "quotes-demo.numbers");
	const targetDocPath = path.join(realpathSync(tempDir), DEFAULT_NUMBERS_DOC_NAME);
	const priorDir = path.join(realpathSync(tempDir), "prior");
	mkdirSync(priorDir);
	const decoyDocPath = path.join(priorDir, DEFAULT_NUMBERS_DOC_NAME);
	copyFileSync(fixtureDocPath, targetDocPath);
	copyFileSync(fixtureDocPath, decoyDocPath);

	const targetNumbers: NumbersTarget = { docName: DEFAULT_NUMBERS_DOC_NAME, docPath: targetDocPath, sheetIndex: 1, tableIndex: 1 };
	const decoyNumbers: NumbersTarget = { docName: DEFAULT_NUMBERS_DOC_NAME, docPath: decoyDocPath, sheetIndex: 1, tableIndex: 1 };

	const ctx = createStandaloneContext();
	applyExecutionMode("background");

	let daemon: PokiDaemonHandle | undefined;
	const openedEmailPids: number[] = [];

	try {
		daemon = await startPokiDaemon({ socketPath });
		await waitNumbersDocOpen(decoyDocPath, decoyNumbers);
		await waitNumbersDocOpen(targetDocPath, targetNumbers);

		assert.equal(clearTargetCells(decoyNumbers).ok, true);
		assert.equal(clearTargetCells(targetNumbers).ok, true);
		assert.equal(areCellsEmpty(readbackNumbersCells(decoyNumbers).cells), true);
		assert.equal(areCellsEmpty(readbackNumbersCells(targetNumbers).cells), true);

		const mail1 = await openDemoMailWindow(path.join(POKI_CLI_ROOT, "fixtures", "quote-01.eml"), ctx, {
			expectedTitleSubstr: "QT-9101",
		});
		openedEmailPids.push(mail1.pid);

		const run1 = await callDaemonTool(
			TRANSFER_LATEST_QUOTE_TOOL.name,
			{ mode: "background", numbersDocName: targetNumbers.docName, numbersDocPath: targetDocPath },
			socketPath,
		);
		assert.equal(run1.result.ok, true, run1.result.errorMessage ?? "Run 1 should succeed");
		assert.equal(run1.result.verification, "verified");
		assert.equal(
			compareRowCellByCell(readbackNumbersCells(targetNumbers).cells, {
				ref: "QT-9101",
				vendor: "Northstar Components",
				item: "Optical Lidar Module",
				amount: "4820.00",
			}).allExact,
			true,
		);
		assert.equal(areCellsEmpty(readbackNumbersCells(decoyNumbers).cells), true, "Decoy must stay empty after Run 1");
		await closeDemoMailWindows(ctx, [mail1.pid]);

		closeNumbersDocument(targetNumbers);
		assert.equal(isNumbersDocumentOpen(targetNumbers).open, false);
		assert.equal(isNumbersDocumentOpen(decoyNumbers).open, true);

		const mail2 = await openDemoMailWindow(path.join(POKI_CLI_ROOT, "fixtures", "quote-02.eml"), ctx, {
			expectedTitleSubstr: "QT-9102",
		});
		openedEmailPids.push(mail2.pid);

		const run2 = await callDaemonTool(
			TRANSFER_LATEST_QUOTE_TOOL.name,
			{ mode: "background", numbersDocName: targetNumbers.docName, numbersDocPath: targetDocPath },
			socketPath,
		);

		assert.equal(run2.result.ok, false, "Must NOT report success when target Numbers window is closed");
		assert.equal(run2.result.status, "incomplete");
		assert.equal(run2.result.verification, "unverified");
		assert.equal(run2.result.errorCode, "target_window_closed");
		assert.match(run2.result.errorMessage ?? "", /closed/i);

		const decoyAfter = readbackNumbersCells(decoyNumbers);
		assert.equal(decoyAfter.ok, true);
		assert.equal(
			areCellsEmpty(decoyAfter.cells),
			true,
			`Expected decoy window to remain untouched, got: ${JSON.stringify(decoyAfter.cells)}`,
		);
	} finally {
		await closeDemoMailWindows(ctx, openedEmailPids).catch(() => undefined);
		closeNumbersDocument(targetNumbers);
		closeNumbersDocument(decoyNumbers);
		await daemon?.close();
		await shutdownComputerUseSession().catch(() => undefined);
		rmSync(tempDir, { recursive: true, force: true });
	}
});
