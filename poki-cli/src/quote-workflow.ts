import { executeObserve } from "../vendor/pi-computer-use/src/bridge.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import { findDemoMailWindows } from "./demo-mail-viewer.ts";
import { writeAndVerifyQuoteDemoMode } from "./demo-writer.ts";
import { extractTextFromOutline, parseQuoteRow, type OutlineNodeLike } from "./email-parser.ts";
import { applyExecutionMode } from "./host-context.ts";
import {
	areCellsEmpty,
	compareRowCellByCell,
	getFrontmostApp,
	isNumbersDocumentOpen,
	writeAndReadbackQuoteAppleScript,
} from "./numbers.ts";
import type { StateFreshnessGuard } from "./state-guard.ts";
import {
	type BridgeObserveDetails,
	type ExecutionMode,
	type NumbersCells,
	type NumbersTarget,
	type QuoteRow,
	type RowComparison,
	type StepReport,
	type TransferErrorCode,
	type TransferQuoteRequest,
	type TransferQuoteResult,
} from "./types.ts";
import { validateTransferQuoteRequest } from "./validation.ts";

function buildFailureResult(args: {
	mode: ExecutionMode;
	errorCode: TransferErrorCode;
	errorMessage: string;
	quote: QuoteRow | null;
	cells: NumbersCells | null;
	comparison: RowComparison | null;
	steps: StepReport[];
	commandToFirstActionStartMs: number;
	commandToWriteStartMs: number | null;
	findEmailMs: number | null;
	observeEmailMs: number | null;
	verifyTargetWindowMs: number | null;
	writeAndVerifyMs: number | null;
	tTotal0: number;
	focusBefore: string;
}): TransferQuoteResult {
	const focusAfter = getFrontmostApp();
	return {
		ok: false,
		status: "incomplete",
		mode: args.mode,
		verification: "unverified",
		errorCode: args.errorCode,
		errorMessage: args.errorMessage,
		quote: args.quote,
		cells: args.cells,
		comparison: args.comparison,
		steps: args.steps,
		timings: {
			commandToFirstActionStartMs: args.commandToFirstActionStartMs,
			commandToWriteStartMs: args.commandToWriteStartMs,
			findEmailMs: args.findEmailMs,
			observeEmailMs: args.observeEmailMs,
			verifyTargetWindowMs: args.verifyTargetWindowMs,
			writeAndVerifyMs: args.writeAndVerifyMs,
			totalMs: +(performance.now() - args.tTotal0).toFixed(2),
		},
		focusBefore: args.focusBefore,
		focusAfter,
		focusPreserved: args.focusBefore === focusAfter,
		blindClickReplays: 0,
	};
}

export async function runTransferLatestQuote(
	req: TransferQuoteRequest,
	ctx: ExtensionContext,
	stateGuard: StateFreshnessGuard,
): Promise<TransferQuoteResult> {
	const tTotal0 = performance.now();
	const focusBefore = getFrontmostApp();
	const steps: StepReport[] = [];

	const validated = validateTransferQuoteRequest(req);
	if (!validated.ok) {
		return buildFailureResult({
			mode: "background",
			errorCode: "invalid_arguments",
			errorMessage: validated.errorMessage,
			quote: null,
			cells: null,
			comparison: null,
			steps,
			commandToFirstActionStartMs: +(performance.now() - tTotal0).toFixed(2),
			commandToWriteStartMs: null,
			findEmailMs: null,
			observeEmailMs: null,
			verifyTargetWindowMs: null,
			writeAndVerifyMs: null,
			tTotal0,
			focusBefore,
		});
	}

	const { mode, emailBundleId, numbersDocName, numbersSheetIndex, numbersTableIndex, clientSentAtMs } =
		validated.value;
	const numbersTarget: NumbersTarget = {
		docName: numbersDocName,
		docPath: validated.value.numbersDocPath,
		sheetIndex: numbersSheetIndex,
		tableIndex: numbersTableIndex,
	};

	applyExecutionMode("background");

	const commandToFirstActionStartMs =
		typeof clientSentAtMs === "number" && Number.isFinite(clientSentAtMs)
			? Math.max(0, +(Date.now() - clientSentAtMs).toFixed(2))
			: +(performance.now() - tTotal0).toFixed(2);

	const tFind0 = performance.now();
	const emailWins = await findDemoMailWindows(ctx, emailBundleId);
	const findEmailMs = +(performance.now() - tFind0).toFixed(2);
	const emailWin = emailWins[0];

	if (!emailWin?.windowRef) {
		const errorMessage = `Demo email window (${emailBundleId}) is closed or not found; stopped without writing.`;
		steps.push({
			step: "discover_email",
			verification: "unverified",
			durationMs: findEmailMs,
			detail: errorMessage,
			errorCode: "email_window_closed",
		});
		return buildFailureResult({
			mode,
			errorCode: "email_window_closed",
			errorMessage,
			quote: null,
			cells: null,
			comparison: null,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs: null,
			findEmailMs,
			observeEmailMs: null,
			verifyTargetWindowMs: null,
			writeAndVerifyMs: null,
			tTotal0,
			focusBefore,
		});
	}

	steps.push({
		step: "discover_email",
		verification: "verified",
		durationMs: findEmailMs,
		detail: `Found demo email window ${emailWin.windowRef} (${emailWin.windowTitle ?? "untitled"}).`,
	});

	const tObs0 = performance.now();
	let obsDetails: BridgeObserveDetails | undefined;
	try {
		const obsEmailRes = await executeObserve(
			"wf_obs_email",
			{ root: emailWin.windowRef, mode: "semantic" },
			undefined,
			undefined,
			ctx,
		);
		obsDetails = obsEmailRes.details as BridgeObserveDetails | undefined;
	} catch (error) {
		const observeEmailMs = +(performance.now() - tObs0).toFixed(2);
		const errorMessage = `Demo email window closed before semantic read: ${error instanceof Error ? error.message : String(error)}`;
		steps.push({
			step: "read_email_semantic",
			verification: "unverified",
			durationMs: observeEmailMs,
			detail: errorMessage,
			errorCode: "email_window_closed",
		});
		return buildFailureResult({
			mode,
			errorCode: "email_window_closed",
			errorMessage,
			quote: null,
			cells: null,
			comparison: null,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs: null,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs: null,
			writeAndVerifyMs: null,
			tTotal0,
			focusBefore,
		});
	}
	const observeEmailMs = +(performance.now() - tObs0).toFixed(2);
	const emailText = extractTextFromOutline(obsDetails?.outline?.root as OutlineNodeLike | undefined);
	const quote = parseQuoteRow(emailText);

	if (!quote) {
		const errorMessage = "Failed to extract all 4 quote fields (Reference, Vendor, Item, Quote Amount) from demo email.";
		steps.push({
			step: "read_email_semantic",
			verification: "unverified",
			durationMs: observeEmailMs,
			detail: errorMessage,
			errorCode: "email_parse_failed",
		});
		return buildFailureResult({
			mode,
			errorCode: "email_parse_failed",
			errorMessage,
			quote: null,
			cells: null,
			comparison: null,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs: null,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs: null,
			writeAndVerifyMs: null,
			tTotal0,
			focusBefore,
		});
	}

	steps.push({
		step: "read_email_semantic",
		verification: "verified",
		durationMs: observeEmailMs,
		detail: `Parsed quote ${quote.ref} (${quote.vendor}, ${quote.item}, USD ${quote.amount}).`,
	});

	const tTarget0 = performance.now();
	const targetOpen = isNumbersDocumentOpen(numbersTarget);
	const verifyTargetWindowMs = +(performance.now() - tTarget0).toFixed(2);

	if (!targetOpen.open) {
		const errorMessage = `Target Numbers window '${numbersTarget.docName}' is closed; stopped without writing to any other window.`;
		steps.push({
			step: "verify_target_window",
			verification: "unverified",
			durationMs: verifyTargetWindowMs,
			detail: errorMessage,
			errorCode: "target_window_closed",
		});
		return buildFailureResult({
			mode,
			errorCode: "target_window_closed",
			errorMessage,
			quote,
			cells: null,
			comparison: null,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs: null,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs,
			writeAndVerifyMs: null,
			tTotal0,
			focusBefore,
		});
	}

	steps.push({
		step: "verify_target_window",
		verification: "verified",
		durationMs: verifyTargetWindowMs,
		detail: `Verified target Numbers window '${numbersTarget.docName}' is open.`,
	});

	const commandToWriteStartMs = +(commandToFirstActionStartMs + (performance.now() - tTotal0)).toFixed(2);
	if (mode === "demo") {
		const demoRes = await writeAndVerifyQuoteDemoMode(quote, numbersTarget, ctx, stateGuard);
		if (!demoRes.ok) {
			const errorCode = demoRes.errorCode ?? "write_failed";
			const errorMessage = demoRes.errorMessage ?? "Demo mode write verification failed.";
			steps.push({
				step: "write_and_verify_numbers",
				verification: "unverified",
				durationMs: demoRes.ms,
				detail: errorMessage,
				errorCode,
			});
			return buildFailureResult({
				mode,
				errorCode,
				errorMessage,
				quote,
				cells: demoRes.cells,
				comparison: demoRes.comparison,
				steps,
				commandToFirstActionStartMs,
				commandToWriteStartMs,
				findEmailMs,
				observeEmailMs,
				verifyTargetWindowMs,
				writeAndVerifyMs: demoRes.ms,
				tTotal0,
				focusBefore,
			});
		}

		steps.push({
			step: "write_and_verify_numbers",
			verification: "verified",
			durationMs: demoRes.ms,
			detail: `Foreground demo click and typing verified across A2:D2 (cursorOverlay=${demoRes.cursorOverlayDispatched}, hidTyped=${demoRes.foregroundTyped}).`,
		});

		const focusAfter = getFrontmostApp();
		return {
			ok: true,
			status: "completed",
			mode,
			verification: "verified",
			errorCode: null,
			errorMessage: null,
			quote,
			cells: demoRes.cells,
			comparison: demoRes.comparison,
			steps,
			timings: {
				commandToFirstActionStartMs,
				commandToWriteStartMs,
				findEmailMs,
				observeEmailMs,
				verifyTargetWindowMs,
				writeAndVerifyMs: demoRes.ms,
				totalMs: +(performance.now() - tTotal0).toFixed(2),
			},
			focusBefore,
			focusAfter,
			focusPreserved: focusBefore === focusAfter,
			blindClickReplays: 0,
		};
	}

	const writeRes = writeAndReadbackQuoteAppleScript(quote, numbersTarget);
	if (!writeRes.ok || !writeRes.cells) {
		const errorCode = writeRes.errorCode ?? "write_failed";
		const errorMessage = writeRes.errorMessage ?? "Numbers AppleScript write failed.";
		steps.push({
			step: "write_and_verify_numbers",
			verification: "unverified",
			durationMs: writeRes.ms,
			detail: errorMessage,
			errorCode,
		});
		return buildFailureResult({
			mode,
			errorCode,
			errorMessage,
			quote,
			cells: writeRes.cells,
			comparison: null,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs,
			writeAndVerifyMs: writeRes.ms,
			tTotal0,
			focusBefore,
		});
	}

	const comparison = compareRowCellByCell(writeRes.cells, quote);
	if (!comparison.allExact) {
		const empty = areCellsEmpty(writeRes.cells);
		const errorCode: TransferErrorCode = empty ? "readback_empty" : "readback_mismatch";
		const errorMessage = empty
			? "Numbers target cells read back empty after AppleScript write."
			: `Numbers cells read back mismatched: ${JSON.stringify(writeRes.cells)}`;
		steps.push({
			step: "write_and_verify_numbers",
			verification: "unverified",
			durationMs: writeRes.ms,
			detail: errorMessage,
			errorCode,
		});
		return buildFailureResult({
			mode,
			errorCode,
			errorMessage,
			quote,
			cells: writeRes.cells,
			comparison,
			steps,
			commandToFirstActionStartMs,
			commandToWriteStartMs,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs,
			writeAndVerifyMs: writeRes.ms,
			tTotal0,
			focusBefore,
		});
	}

	steps.push({
		step: "write_and_verify_numbers",
		verification: "verified",
		durationMs: writeRes.ms,
		detail: "Combined AppleScript write and cell-by-cell readback verified for A2:D2.",
	});

	const focusAfter = getFrontmostApp();
	return {
		ok: true,
		status: "completed",
		mode,
		verification: "verified",
		errorCode: null,
		errorMessage: null,
		quote,
		cells: writeRes.cells,
		comparison,
		steps,
		timings: {
			commandToFirstActionStartMs,
			commandToWriteStartMs,
			findEmailMs,
			observeEmailMs,
			verifyTargetWindowMs,
			writeAndVerifyMs: writeRes.ms,
			totalMs: +(performance.now() - tTotal0).toFixed(2),
		},
		focusBefore,
		focusAfter,
		focusPreserved: focusBefore === focusAfter,
		blindClickReplays: 0,
	};
}
