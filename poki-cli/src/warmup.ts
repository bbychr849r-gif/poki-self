import path from "node:path";
import { ensureComputerUseSetup, executeObserve } from "../vendor/pi-computer-use/src/bridge.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import { macosHelper } from "../vendor/pi-computer-use/src/platform/macos/helper.ts";
import { closeDemoMailWindows, openDemoMailWindow, POKI_CLI_ROOT } from "./demo-mail-viewer.ts";
import { applyExecutionMode } from "./host-context.ts";
import { ensureInputSourceHelperBuilt } from "./input-source.ts";
import { getFrontmostApp, warmupAppleScript } from "./numbers.ts";
import type { HelperStatus, WarmupReport } from "./types.ts";

export interface DaemonWarmupOutcome {
	helper: HelperStatus;
	warmup: WarmupReport;
}

/**
 * Pre-warms the macOS helper connection, Vision OCR framework (VNRecognizeTextRequest),
 * and osascript runtime in background without touching any real user window or stealing focus.
 */
export async function warmupDaemon(ctx: ExtensionContext): Promise<DaemonWarmupOutcome> {
	const tTotal0 = performance.now();
	const frontBefore = getFrontmostApp();
	applyExecutionMode("background");

	const tHelper0 = performance.now();
	await ensureComputerUseSetup(ctx);
	const diag = macosHelper.diagnostics ?? (await macosHelper.diagnosticsCommand());
	const helperCheckMs = +(performance.now() - tHelper0).toFixed(2);

	const helper: HelperStatus = {
		protocolVersion: diag.protocolVersion,
		accessibility: Boolean(diag.accessibility),
		screenRecording: Boolean(diag.screenRecording),
		cursorOverlaySupported: diag.protocolVersion >= 6,
		activityGlowSupported: diag.protocolVersion >= 7,
	};

	const tVision0 = performance.now();
	const warmupEmlPath = path.join(POKI_CLI_ROOT, "fixtures", "warmup.eml");
	let warmupPid: number | undefined;
	try {
		const win = await openDemoMailWindow(warmupEmlPath, ctx, { expectedTitleSubstr: "Poki CLI OCR Warmup" });
		warmupPid = win.pid;
		// Force readText=always on the synthetic warmup window to initialize Vision OCR inside helper.
		// Captured image is discarded immediately in memory and never written to disk.
		await executeObserve("warmup_vision_ocr", { root: win.windowRef, mode: "visual" }, undefined, undefined, ctx);
	} finally {
		if (warmupPid !== undefined) {
			await closeDemoMailWindows(ctx, [warmupPid]);
		}
	}
	const visionOcrWarmupMs = +(performance.now() - tVision0).toFixed(2);

	const appleWarm = warmupAppleScript();
	ensureInputSourceHelperBuilt();
	const frontAfter = getFrontmostApp();

	return {
		helper,
		warmup: {
			ok: helper.accessibility && helper.screenRecording && appleWarm.ok,
			totalMs: +(performance.now() - tTotal0).toFixed(2),
			helperCheckMs,
			visionOcrWarmupMs,
			applescriptWarmupMs: appleWarm.ms,
			focusPreserved: frontBefore === frontAfter,
			error: appleWarm.ok ? undefined : appleWarm.stderr || "AppleScript warmup failed",
		},
	};
}
