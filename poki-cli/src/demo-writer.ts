import { executeFind } from "../vendor/pi-computer-use/src/bridge.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import { applyExecutionMode } from "./host-context.ts";
import { withAsciiInputSource } from "./input-source.ts";
import {
	areCellsEmpty,
	compareRowCellByCell,
	isNumbersDocumentOpen,
	readbackNumbersCells,
} from "./numbers.ts";
import type { StateFreshnessGuard } from "./state-guard.ts";
import type {
	BridgeFindDetails,
	BridgeOutlineNode,
	NumbersCells,
	NumbersTarget,
	QuoteRow,
	RowComparison,
	TransferErrorCode,
} from "./types.ts";

function findOcrHeaderBox(outlineRoot: BridgeOutlineNode | undefined, needle: string): { x: number; y: number; w: number; h: number } | null {
	const lowered = needle.toLowerCase();
	let best: { rect: { x: number; y: number; w: number; h: number }; confidence: number } | null = null;
	const walk = (node: BridgeOutlineNode | undefined): void => {
		if (!node) return;
		if (Array.isArray(node.text)) {
			for (const entry of node.text) {
				const label = String(entry?.string ?? "").trim().toLowerCase();
				if (label.includes(lowered) && entry.rect) {
					const confidence = typeof entry.confidence === "number" ? entry.confidence : 0;
					if (!best || confidence > best.confidence) {
						best = { rect: entry.rect, confidence };
					}
				}
			}
		}
		for (const child of node.children ?? []) {
			walk(child);
		}
	};
	walk(outlineRoot);
	return best ? (best as { rect: { x: number; y: number; w: number; h: number } }).rect : null;
}

export interface DemoWriteResult {
	ok: boolean;
	ms: number;
	cells: NumbersCells | null;
	comparison: RowComparison | null;
	cursorOverlayDispatched: boolean;
	foregroundTyped: boolean;
	errorCode: TransferErrorCode | null;
	errorMessage: string | null;
}

export async function writeAndVerifyQuoteDemoMode(
	row: QuoteRow,
	target: NumbersTarget,
	ctx: ExtensionContext,
	stateGuard: StateFreshnessGuard,
): Promise<DemoWriteResult> {
	const t0 = performance.now();
	applyExecutionMode("demo");

	try {
		const findRes = await executeFind("demo_find_numbers", { bundleId: "com.apple.Numbers" }, undefined, undefined, ctx);
		const windows = (findRes.details as BridgeFindDetails | undefined)?.windows ?? [];
		const { windowId } = isNumbersDocumentOpen(target);
		const docWin = windowId === undefined ? undefined : windows.find((w) => w.windowId === windowId);

		if (!docWin?.windowRef) {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: null,
				comparison: null,
				cursorOverlayDispatched: false,
				foregroundTyped: false,
				errorCode: "target_window_closed",
				errorMessage: `Target Numbers window '${target.docName}' is closed; aborted demo click and typing.`,
			};
		}

		const obsRes = await stateGuard.observeWindow({ root: docWin.windowRef, mode: "visual" }, ctx);
		if (!obsRes.ok || !obsRes.stateId) {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: null,
				comparison: null,
				cursorOverlayDispatched: false,
				foregroundTyped: false,
				errorCode: obsRes.errorCode ?? "target_window_closed",
				errorMessage: obsRes.errorMessage ?? "Could not observe Numbers window.",
			};
		}

		const stateId = obsRes.stateId;
		const hdrRef = findOcrHeaderBox(obsRes.outlineRoot, "Reference");
		if (!hdrRef) {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: null,
				comparison: null,
				cursorOverlayDispatched: false,
				foregroundTyped: false,
				errorCode: "write_failed",
				errorMessage: "Could not locate 'Reference' table header in Numbers visual observation.",
			};
		}

		const cellA2X = Math.round(hdrRef.x + hdrRef.w * 0.5);
		const cellA2Y = Math.round(hdrRef.y + hdrRef.h + Math.max(14, Math.round(hdrRef.h * 1.1)));

		if (isNumbersDocumentOpen(target).windowId !== windowId) {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: null,
				comparison: null,
				cursorOverlayDispatched: false,
				foregroundTyped: false,
				errorCode: "target_window_closed",
				errorMessage: `Target Numbers window '${target.docName}' closed before foreground click.`,
			};
		}

		const actOutcome = await withAsciiInputSource(() =>
			stateGuard.executeCheckedAction(
				{
					stateId,
					mode: "demo",
					actions: [
						// Protocol v6 animates AgentCursor only on delivery=pid pointer actions.
						{ action: "moveMouse", x: cellA2X, y: cellA2Y },
						{ action: "click", x: cellA2X, y: cellA2Y, clickCount: 2 },
						{ action: "typeText", text: row.ref },
						{ action: "keypress", keys: ["Tab"] },
						{ action: "typeText", text: row.vendor },
						{ action: "keypress", keys: ["Tab"] },
						{ action: "typeText", text: row.item },
						{ action: "keypress", keys: ["Tab"] },
						{ action: "typeText", text: row.amount },
						{ action: "keypress", keys: ["Return"] },
					],
				},
				ctx,
			),
		);

		const actDetails = actOutcome.details;
		const actSteps = actDetails?.execution?.steps ?? [];
		const cursorOverlayDispatched = actSteps[0]?.delivery === "pid";
		const foregroundTyped = actSteps.slice(1).some((s) => s.delivery === "hid");

		if (actOutcome.errorCode === "target_window_closed" || actOutcome.errorCode === "state_stale") {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: null,
				comparison: null,
				cursorOverlayDispatched,
				foregroundTyped,
				errorCode: actOutcome.errorCode,
				errorMessage: actOutcome.errorMessage ?? `Target Numbers window '${target.docName}' changed or closed before foreground typing.`,
			};
		}

		const rb = readbackNumbersCells(target);
		if (!rb.ok) {
			return {
				ok: false,
				ms: +(performance.now() - t0).toFixed(2),
				cells: rb.cells,
				comparison: null,
				cursorOverlayDispatched,
				foregroundTyped,
				errorCode: rb.errorCode ?? "target_window_closed",
				errorMessage: rb.errorMessage ?? "Numbers readback failed after foreground typing.",
			};
		}

		const comparison = compareRowCellByCell(rb.cells, row);
		const ms = +(performance.now() - t0).toFixed(2);
		if (!comparison.allExact) {
			const empty = areCellsEmpty(rb.cells);
			return {
				ok: false,
				ms,
				cells: rb.cells,
				comparison,
				cursorOverlayDispatched,
				foregroundTyped,
				errorCode: empty ? "readback_empty" : "readback_mismatch",
				errorMessage: empty
					? "Numbers cells read back empty after foreground typing."
					: `Numbers cells did not match expected quote after foreground typing: ${JSON.stringify(rb.cells)}`,
			};
		}

		return {
			ok: true,
			ms,
			cells: rb.cells,
			comparison,
			cursorOverlayDispatched,
			foregroundTyped,
			errorCode: null,
			errorMessage: null,
		};
	} catch (error) {
		const message = error instanceof Error ? error.message : String(error);
		const isClosed = /no longer available|stale|target_closed/i.test(message);
		return {
			ok: false,
			ms: +(performance.now() - t0).toFixed(2),
			cells: null,
			comparison: null,
			cursorOverlayDispatched: false,
			foregroundTyped: false,
			errorCode: isClosed ? "target_window_closed" : "write_failed",
			errorMessage: message,
		};
	} finally {
		applyExecutionMode("background");
	}
}
