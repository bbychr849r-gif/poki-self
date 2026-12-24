import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { shutdownComputerUseSession } from "../vendor/pi-computer-use/src/bridge.ts";
import { closeDemoMailWindows, findDemoMailWindows, openDemoMailWindow } from "../src/demo-mail-viewer.ts";
import { applyExecutionMode, createStandaloneContext } from "../src/host-context.ts";
import { StateFreshnessGuard } from "../src/state-guard.ts";
import type { BridgeOutlineNode } from "../src/types.ts";

function findCloseButtonRef(outlineRoot: BridgeOutlineNode | undefined): string | undefined {
	const stack: Array<BridgeOutlineNode | undefined> = [outlineRoot];
	while (stack.length > 0) {
		const node = stack.pop();
		if (!node) continue;
		if (node.subrole === "AXCloseButton" && typeof node.ref === "string") {
			return node.ref;
		}
		for (const child of node.children ?? []) stack.push(child);
	}
	return undefined;
}

function makeEml(ref: string, vendor: string, amount: string): string {
	return [
		"From: Sales Desk <stale-test@example.invalid>",
		"To: Demo Buyer <buyer@example.invalid>",
		`Subject: Quote ${ref} - ${vendor}`,
		"Date: Wed, 25 Nov 2026 10:00:00 +0000",
		"MIME-Version: 1.0",
		"Content-Type: text/plain; charset=UTF-8",
		"",
		`Reference: ${ref}`,
		`Vendor: ${vendor}`,
		"Item: Precision Optical Sensor",
		`Quote Amount: USD ${amount}`,
		"",
	].join("\n");
}

async function isWindowAlive(pid: number, ctx: ReturnType<typeof createStandaloneContext>): Promise<boolean> {
	const wins = await findDemoMailWindows(ctx);
	return wins.some((w) => w.pid === pid);
}

test("stale stateId after external window content change is rejected with zero clicks on screen", async () => {
	const ctx = createStandaloneContext();
	const guard = new StateFreshnessGuard();
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-stale-"));
	const emlPath = path.join(tempDir, "live-quote.eml");
	writeFileSync(emlPath, makeEml("QT-9901", "Alpha Labs", "1200.00"), "utf8");

	applyExecutionMode("background");
	let pid: number | undefined;
	try {
		const win = await openDemoMailWindow(emlPath, ctx, { expectedTitleSubstr: "QT-9901" });
		pid = win.pid;

		const observed = await guard.observeWindow({ root: win.windowRef, mode: "semantic" }, ctx);
		assert.equal(observed.ok, true, observed.errorMessage);
		assert.ok(observed.stateId, "expected stateId from observeWindow");
		const closeBtnRef = findCloseButtonRef(observed.outlineRoot);
		assert.ok(closeBtnRef, "expected AXCloseButton ref on DemoMailViewer window");

		writeFileSync(emlPath, makeEml("QT-9902", "Beta Robotics", "8450.00"), "utf8");
		process.kill(pid, "SIGUSR1");

		let titleUpdated = false;
		const deadline = Date.now() + 3_000;
		while (Date.now() < deadline) {
			const wins = await findDemoMailWindows(ctx);
			const match = wins.find((w) => w.pid === pid);
			if (match?.windowTitle?.includes("QT-9902")) {
				titleUpdated = true;
				break;
			}
			await new Promise((r) => setTimeout(r, 60));
		}
		assert.equal(titleUpdated, true, "DemoMailViewer did not reload updated email content");

		const actRes = await guard.executeCheckedAction(
			{
				stateId: observed.stateId,
				mode: "background",
				actions: [{ action: "press", ref: closeBtnRef }],
			},
			ctx,
		);

		assert.equal(actRes.ok, false);
		assert.equal(actRes.errorCode, "state_stale");
		assert.match(actRes.errorMessage ?? "", /State is stale/i);
		assert.equal(actRes.clicksDispatched, 0);
		assert.equal(await isWindowAlive(pid, ctx), true, "Window was closed: stale click leaked through!");
	} finally {
		if (pid !== undefined) {
			await closeDemoMailWindows(ctx, [pid]);
		}
		rmSync(tempDir, { recursive: true, force: true });
		await shutdownComputerUseSession().catch(() => undefined);
	}
});

test("stale stateId after a prior checked action is rejected by epoch check with zero clicks", async () => {
	const ctx = createStandaloneContext();
	const guard = new StateFreshnessGuard();
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-epoch-"));
	const emlPath = path.join(tempDir, "epoch-quote.eml");
	writeFileSync(emlPath, makeEml("QT-9910", "Gamma Optics", "3300.00"), "utf8");

	applyExecutionMode("background");
	let pid: number | undefined;
	try {
		const win = await openDemoMailWindow(emlPath, ctx, { expectedTitleSubstr: "QT-9910" });
		pid = win.pid;

		const obs1 = await guard.observeWindow({ root: win.windowRef, mode: "semantic" }, ctx);
		assert.equal(obs1.ok, true);
		assert.ok(obs1.stateId);
		const closeBtnRef = findCloseButtonRef(obs1.outlineRoot);
		assert.ok(closeBtnRef);

		const firstAct = await guard.executeCheckedAction(
			{
				stateId: obs1.stateId,
				mode: "background",
				actions: [{ action: "press", ref: closeBtnRef }],
			},
			ctx,
		);
		assert.ok(firstAct.errorCode !== "state_stale", "First action on fresh state must not be rejected as stale");

		const replay = await guard.executeCheckedAction(
			{
				stateId: obs1.stateId,
				mode: "background",
				actions: [{ action: "press", ref: closeBtnRef }],
			},
			ctx,
		);
		assert.equal(replay.ok, false);
		assert.equal(replay.errorCode, "state_stale");
		assert.match(replay.errorMessage ?? "", /State is stale/i);
		assert.equal(replay.clicksDispatched, 0);
	} finally {
		if (pid !== undefined) {
			await closeDemoMailWindows(ctx, [pid]);
		}
		rmSync(tempDir, { recursive: true, force: true });
		await shutdownComputerUseSession().catch(() => undefined);
	}
});
