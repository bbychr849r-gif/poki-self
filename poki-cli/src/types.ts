export type ExecutionMode = "background" | "demo";

export type VerificationStatus = "verified" | "unverified";

export type TransferErrorCode =
	| "invalid_arguments"
	| "email_window_closed"
	| "email_parse_failed"
	| "target_window_closed"
	| "write_failed"
	| "readback_empty"
	| "readback_mismatch"
	| "state_stale"
	| "permissions_missing"
	| "helper_unavailable"
	| "internal_error";

export interface QuoteRow {
	ref: string;
	vendor: string;
	item: string;
	amount: string;
}

export interface NumbersCells {
	A2: string | null;
	B2: string | null;
	C2: string | null;
	D2: string | null;
}

export interface CellComparison {
	expected: string;
	actual: string | null;
	match: boolean;
}

export interface RowComparison {
	A2: CellComparison;
	B2: CellComparison;
	C2: CellComparison;
	D2: CellComparison;
	allExact: boolean;
}

export interface StepReport {
	step: string;
	verification: VerificationStatus;
	durationMs: number;
	detail: string;
	errorCode?: TransferErrorCode;
}

export interface TransferTimings {
	commandToFirstActionStartMs: number;
	commandToWriteStartMs: number | null;
	findEmailMs: number | null;
	observeEmailMs: number | null;
	verifyTargetWindowMs: number | null;
	writeAndVerifyMs: number | null;
	totalMs: number;
}

export interface NumbersTarget {
	docPath?: string;
	docName: string;
	sheetIndex?: number;
	tableIndex?: number;
}

export interface TransferQuoteRequest {
	/** Local daemon constraint. Never accepted from MCP clients. */
	numbersDocPath?: string;
	mode?: ExecutionMode;
	emailBundleId?: string;
	numbersDocName?: string;
	numbersSheetIndex?: number;
	numbersTableIndex?: number;
	clientSentAtMs?: number;
}

export interface TransferQuoteResult {
	ok: boolean;
	status: "completed" | "incomplete";
	mode: ExecutionMode;
	verification: VerificationStatus;
	errorCode: TransferErrorCode | null;
	errorMessage: string | null;
	quote: QuoteRow | null;
	cells: NumbersCells | null;
	comparison: RowComparison | null;
	steps: StepReport[];
	timings: TransferTimings;
	focusBefore: string;
	focusAfter: string;
	focusPreserved: boolean;
	blindClickReplays: number;
}

export interface HighLevelToolDescriptor {
	name: string;
	description: string;
	inputSchema: Record<string, unknown>;
}

export interface WarmupReport {
	ok: boolean;
	totalMs: number;
	helperCheckMs: number;
	visionOcrWarmupMs: number;
	applescriptWarmupMs: number;
	focusPreserved: boolean;
	error?: string;
}

export interface HelperStatus {
	protocolVersion: number;
	accessibility: boolean;
	screenRecording: boolean;
	cursorOverlaySupported: boolean;
	activityGlowSupported: boolean;
}

export interface DaemonHealth {
	ok: boolean;
	pid: number;
	startedAt: string;
	socketPath: string;
	defaultMode: ExecutionMode;
	helper: HelperStatus;
	warmup: WarmupReport;
	tools: HighLevelToolDescriptor[];
}

export interface BridgeWindowDetail {
	pid: number;
	windowRef: string;
	windowId?: number;
	windowTitle: string;
	app?: string;
	bundleId?: string;
}

export interface BridgeOutlineNode {
	ref?: string;
	role?: string;
	subrole?: string;
	title?: string;
	description?: string;
	value?: string;
	identifier?: string;
	text?: Array<{ string?: string; confidence?: number; rect?: { x: number; y: number; w: number; h: number } }>;
	children?: BridgeOutlineNode[];
}

export interface BridgeFindDetails {
	windows?: BridgeWindowDetail[];
}

export interface BridgeObserveDetails {
	capture?: { stateId?: string };
	target?: { windowTitle?: string };
	outline?: { root?: BridgeOutlineNode };
}

export interface BridgeActDetails {
	status?: string;
	capture?: { stateId?: string };
	target?: { windowTitle?: string };
	outline?: { root?: BridgeOutlineNode };
	error?: { code?: string; message?: string };
	execution?: {
		outcome?: string;
		error?: { code?: string; message?: string };
		verification?: { status?: string };
		steps?: Array<{ delivery?: string }>;
	};
}

export interface ObservedWindowResponse {
	ok: boolean;
	stateId?: string;
	resourceKey?: string;
	epoch?: number;
	windowRef?: string;
	windowTitle?: string;
	contentHash?: string;
	outlineRoot?: BridgeOutlineNode;
	errorCode?: TransferErrorCode;
	errorMessage?: string;
}

export interface CheckedActionRequest {
	stateId: string;
	actions: Array<Record<string, unknown>>;
	expect?: Record<string, unknown>;
	mode?: ExecutionMode;
}

export interface CheckedActionResponse {
	ok: boolean;
	stateId?: string;
	verification: VerificationStatus;
	clicksDispatched: number;
	details?: BridgeActDetails;
	errorCode: TransferErrorCode | null;
	errorMessage: string | null;
}

export const DEFAULT_EMAIL_BUNDLE_ID = "com.poki.demo-mail-viewer";
export const DEFAULT_NUMBERS_DOC_NAME = "quotes-demo.numbers";
export const MAX_NUMBERS_INDEX = 100;
export const TRANSFER_LATEST_QUOTE_TOOL: HighLevelToolDescriptor = {
	name: "transfer_latest_quote",
	description:
		"Read the latest quote from the demo email window via semantic accessibility tree, write it into the target Apple Numbers cells, and verify every cell via readback.",
	inputSchema: {
		type: "object",
		properties: {
			mode: {
				type: "string",
				enum: ["background", "demo"],
				description: "Execution mode: background (default, silent, no focus change) or demo (foreground clicks, typing, and cursor overlay).",
			},
			numbersDocName: {
				type: "string",
				description: "Exact target Apple Numbers document name (default: quotes-demo.numbers).",
			},
			numbersSheetIndex: {
				type: "integer",
				minimum: 1,
				maximum: MAX_NUMBERS_INDEX,
				description: `1-based Apple Numbers sheet index (1..${MAX_NUMBERS_INDEX}, default: 1).`,
			},
			numbersTableIndex: {
				type: "integer",
				minimum: 1,
				maximum: MAX_NUMBERS_INDEX,
				description: `1-based Apple Numbers table index (1..${MAX_NUMBERS_INDEX}, default: 1).`,
			},
		},
		additionalProperties: false,
	},
};
