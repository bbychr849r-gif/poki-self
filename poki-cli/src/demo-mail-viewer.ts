import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, statSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { executeFind } from "../vendor/pi-computer-use/src/bridge.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import { DEFAULT_EMAIL_BUNDLE_ID, type BridgeFindDetails, type BridgeWindowDetail } from "./types.ts";

export const POKI_CLI_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const DEMO_MAIL_SOURCE_DIR = path.join(POKI_CLI_ROOT, "demo-mail-viewer");
export const DEMO_MAIL_APP_PATH = path.join(POKI_CLI_ROOT, ".build", "DemoMailViewer.app");
export const DEMO_MAIL_EXEC_PATH = path.join(DEMO_MAIL_APP_PATH, "Contents", "MacOS", "DemoMailViewer");
export const DEMO_MAIL_PLIST_PATH = path.join(DEMO_MAIL_APP_PATH, "Contents", "Info.plist");

export function ensureDemoMailViewerBuilt(): string {
	const swiftSource = path.join(DEMO_MAIL_SOURCE_DIR, "main.swift");
	const plistSource = path.join(DEMO_MAIL_SOURCE_DIR, "Info.plist");

	let needsBuild = !existsSync(DEMO_MAIL_EXEC_PATH) || !existsSync(DEMO_MAIL_PLIST_PATH);
	if (!needsBuild) {
		const binMtime = statSync(DEMO_MAIL_EXEC_PATH).mtimeMs;
		const srcMtime = Math.max(statSync(swiftSource).mtimeMs, statSync(plistSource).mtimeMs);
		needsBuild = srcMtime > binMtime;
	}

	if (needsBuild) {
		mkdirSync(path.dirname(DEMO_MAIL_EXEC_PATH), { recursive: true });
		copyFileSync(plistSource, DEMO_MAIL_PLIST_PATH);
		execFileSync("swiftc", ["-O", swiftSource, "-o", DEMO_MAIL_EXEC_PATH], {
			stdio: "pipe",
		});
	}
	return DEMO_MAIL_APP_PATH;
}

export interface OpenedDemoMailWindow {
	pid: number;
	windowRef: string;
	windowId?: number;
	windowTitle: string;
	openMs: number;
}

/**
 * Finds DemoMailViewer windows via pi-computer-use find_roots.
 * Falls back to app-name matching when macOS NSWorkspace temporarily lags behind
 * CGWindowList on freshly launched ad-hoc bundles (where bridge.swift omits bundleId).
 */
export async function findDemoMailWindows(
	ctx: ExtensionContext,
	bundleId = DEFAULT_EMAIL_BUNDLE_ID,
): Promise<BridgeWindowDetail[]> {
	const byBundle = await executeFind("dmv_find_bundle", { bundleId }, undefined, undefined, ctx);
	const bundleWins = (byBundle.details as BridgeFindDetails | undefined)?.windows ?? [];
	if (bundleWins.length > 0 || bundleId !== DEFAULT_EMAIL_BUNDLE_ID) {
		return bundleWins;
	}

	const byApp = await executeFind("dmv_find_app", { text: "Demo" }, undefined, undefined, ctx);
	const allDemoWins = (byApp.details as BridgeFindDetails | undefined)?.windows ?? [];
	return allDemoWins.filter(
		(w) =>
			w.bundleId === DEFAULT_EMAIL_BUNDLE_ID ||
			w.app === "Demo Mail" ||
			w.app === "DemoMailViewer",
	);
}

export async function openDemoMailWindow(
	emlAbsPath: string,
	ctx: ExtensionContext,
	options?: { expectedTitleSubstr?: string; timeoutMs?: number },
): Promise<OpenedDemoMailWindow> {
	const appPath = ensureDemoMailViewerBuilt();
	const timeoutMs = options?.timeoutMs ?? 8_000;

	const beforeWins = await findDemoMailWindows(ctx);
	const beforePids = new Set<number>(
		beforeWins.map((w) => w.pid).filter((pid): pid is number => typeof pid === "number"),
	);

	const t0 = performance.now();
	execFileSync("open", ["-g", "-n", appPath, "--args", emlAbsPath]);

	const deadline = Date.now() + timeoutMs;
	while (Date.now() < deadline) {
		await new Promise((resolve) => setTimeout(resolve, 60));
		const windows = await findDemoMailWindows(ctx);
		const match = windows.find((w) =>
			!beforePids.has(w.pid) && (!options?.expectedTitleSubstr || w.windowTitle.includes(options.expectedTitleSubstr)),
		);
		if (match) {
			return {
				pid: match.pid,
				windowRef: match.windowRef,
				windowId: match.windowId,
				windowTitle: match.windowTitle,
				openMs: +(performance.now() - t0).toFixed(2),
			};
		}
	}

	throw new Error(`DemoMailViewer window did not appear within ${timeoutMs}ms for ${emlAbsPath}.`);
}

export async function closeDemoMailWindows(ctx: ExtensionContext, pids?: number[]): Promise<void> {
	const targets = new Set<number>(pids ?? []);
	if (!pids) {
		const wins = await findDemoMailWindows(ctx).catch(() => []);
		for (const w of wins) {
			if (typeof w.pid === "number" && w.pid > 0) targets.add(w.pid);
		}
	}
	for (const pid of targets) {
		try {
			process.kill(pid, "SIGTERM");
		} catch {
			// Process already exited.
		}
	}
	if (targets.size > 0) {
		const deadline = Date.now() + 1_500;
		while (Date.now() < deadline) {
			let anyAlive = false;
			for (const pid of targets) {
				try {
					process.kill(pid, 0);
					anyAlive = true;
				} catch {
					// Exited.
				}
			}
			if (!anyAlive) break;
			await new Promise((resolve) => setTimeout(resolve, 40));
		}
	}
}
