import path from "node:path";
import {
	DEFAULT_EMAIL_BUNDLE_ID,
	DEFAULT_NUMBERS_DOC_NAME,
	MAX_NUMBERS_INDEX,
	type ExecutionMode,
	type TransferQuoteRequest,
} from "./types.ts";

export type ValidationResult<T> = { ok: true; value: T } | { ok: false; errorMessage: string };

export interface ValidatedNumbersTarget {
	docPath?: string;
	docName: string;
	sheetIndex: number;
	tableIndex: number;
}

export interface ValidatedQuoteRow {
	ref: string;
	vendor: string;
	item: string;
	amount: string;
	numericAmount: number;
}

export interface ValidatedTransferQuoteRequest {
	numbersDocPath?: string;
	mode: ExecutionMode;
	emailBundleId: string;
	numbersDocName: string;
	numbersSheetIndex: number;
	numbersTableIndex: number;
	clientSentAtMs?: number;
}

const CONTROL_CHAR_RE = /[\u0000-\u001F\u007F]/;
const MAX_IDENTIFIER_LENGTH = 256;
const MAX_CELL_TEXT_LENGTH = 2_048;
const ALLOWED_TRANSFER_QUOTE_KEYS = new Set([
	"mode",
	"emailBundleId",
	"numbersDocName",
	"numbersDocPath",
	"numbersSheetIndex",
	"numbersTableIndex",
	"clientSentAtMs",
]);

function isPlainRecord(value: unknown): value is Record<string, unknown> {
	return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

export function validateNumbersIndex(value: unknown, fieldName: string): ValidationResult<number> {
	if (value === undefined) {
		return { ok: true, value: 1 };
	}
	if (typeof value !== "number" || !Number.isInteger(value) || value < 1 || value > MAX_NUMBERS_INDEX) {
		return {
			ok: false,
			errorMessage: `Invalid ${fieldName}: expected an integer between 1 and ${MAX_NUMBERS_INDEX}.`,
		};
	}
	return { ok: true, value };
}

function validateSafeSingleLineString(
	value: unknown,
	fieldName: string,
	defaultValue?: string,
): ValidationResult<string> {
	if (value === undefined) {
		if (defaultValue !== undefined) {
			return { ok: true, value: defaultValue };
		}
		return { ok: false, errorMessage: `Missing required string argument '${fieldName}'.` };
	}
	if (typeof value !== "string") {
		return { ok: false, errorMessage: `Invalid ${fieldName}: expected a string.` };
	}
	if (CONTROL_CHAR_RE.test(value)) {
		return { ok: false, errorMessage: `Invalid ${fieldName}: control characters are not allowed.` };
	}
	const trimmed = value.trim();
	if (trimmed.length === 0 || trimmed.length > MAX_IDENTIFIER_LENGTH) {
		return {
			ok: false,
			errorMessage: `Invalid ${fieldName}: expected a non-empty string up to ${MAX_IDENTIFIER_LENGTH} characters.`,
		};
	}
	return { ok: true, value: trimmed };
}

function validateDocumentPath(value: unknown, docName: string): ValidationResult<string | undefined> {
	if (value === undefined) return { ok: true, value: undefined };
	if (typeof value !== "string" || CONTROL_CHAR_RE.test(value) || !path.isAbsolute(value) || path.basename(value) !== docName) {
		return { ok: false, errorMessage: "Expected an absolute workbook path matching the document name." };
	}
	return { ok: true, value };
}

export function validateNumbersTarget(raw: unknown): ValidationResult<ValidatedNumbersTarget> {
	if (!isPlainRecord(raw)) {
		return { ok: false, errorMessage: "Invalid Numbers target: expected an object." };
	}
	const docName = validateSafeSingleLineString(raw.docName, "docName");
	if (!docName.ok) return docName;
	const docPath = validateDocumentPath(raw.docPath, docName.value);
	if (!docPath.ok) return docPath;
	const sheetIndex = validateNumbersIndex(raw.sheetIndex, "sheetIndex");
	if (!sheetIndex.ok) return sheetIndex;
	const tableIndex = validateNumbersIndex(raw.tableIndex, "tableIndex");
	if (!tableIndex.ok) return tableIndex;
	return {
		ok: true,
		value: {
			docName: docName.value,
			docPath: docPath.value,
			sheetIndex: sheetIndex.value,
			tableIndex: tableIndex.value,
		},
	};
}

export function validateQuoteRow(raw: unknown): ValidationResult<ValidatedQuoteRow> {
	if (!isPlainRecord(raw)) {
		return { ok: false, errorMessage: "Invalid quote row: expected an object." };
	}
	const ref = raw.ref;
	if (typeof ref !== "string" || ref.includes("\0") || ref.length > MAX_CELL_TEXT_LENGTH) {
		return {
			ok: false,
			errorMessage: `Invalid quote.ref: expected a string without NUL bytes (max ${MAX_CELL_TEXT_LENGTH} chars).`,
		};
	}
	const vendor = raw.vendor;
	if (typeof vendor !== "string" || vendor.includes("\0") || vendor.length > MAX_CELL_TEXT_LENGTH) {
		return {
			ok: false,
			errorMessage: `Invalid quote.vendor: expected a string without NUL bytes (max ${MAX_CELL_TEXT_LENGTH} chars).`,
		};
	}
	const item = raw.item;
	if (typeof item !== "string" || item.includes("\0") || item.length > MAX_CELL_TEXT_LENGTH) {
		return {
			ok: false,
			errorMessage: `Invalid quote.item: expected a string without NUL bytes (max ${MAX_CELL_TEXT_LENGTH} chars).`,
		};
	}
	const amountRaw = raw.amount;
	if (typeof amountRaw !== "string" || amountRaw.includes("\0")) {
		return { ok: false, errorMessage: "Invalid quote.amount: expected a numeric string." };
	}
	const amount = amountRaw.trim();
	const numericAmount = Number(amount);
	if (amount.length === 0 || !Number.isFinite(numericAmount)) {
		return { ok: false, errorMessage: `Invalid numeric quote amount: ${amountRaw}` };
	}
	return {
		ok: true,
		value: {
			ref,
			vendor,
			item,
			amount,
			numericAmount,
		},
	};
}

export function validateTransferQuoteRequest(raw: unknown): ValidationResult<ValidatedTransferQuoteRequest> {
	let record: Record<string, unknown>;
	if (raw === undefined) {
		record = {};
	} else if (isPlainRecord(raw)) {
		record = raw;
	} else {
		return { ok: false, errorMessage: "Tool arguments must be a JSON object." };
	}
	for (const key of Object.keys(record)) {
		if (!ALLOWED_TRANSFER_QUOTE_KEYS.has(key)) {
			return { ok: false, errorMessage: `Unknown argument '${key}'.` };
		}
	}

	const rawMode = record.mode;
	let mode: ExecutionMode = "background";
	if (rawMode !== undefined) {
		if (rawMode !== "background" && rawMode !== "demo") {
			return { ok: false, errorMessage: "Invalid mode: expected 'background' or 'demo'." };
		}
		mode = rawMode;
	}

	const emailBundleId = validateSafeSingleLineString(record.emailBundleId, "emailBundleId", DEFAULT_EMAIL_BUNDLE_ID);
	if (!emailBundleId.ok) return emailBundleId;

	const numbersDocName = validateSafeSingleLineString(
		record.numbersDocName,
		"numbersDocName",
		DEFAULT_NUMBERS_DOC_NAME,
	);
	if (!numbersDocName.ok) return numbersDocName;
	const docPath = validateDocumentPath(record.numbersDocPath, numbersDocName.value);
	if (!docPath.ok) return docPath;

	const numbersSheetIndex = validateNumbersIndex(record.numbersSheetIndex, "numbersSheetIndex");
	if (!numbersSheetIndex.ok) return numbersSheetIndex;

	const numbersTableIndex = validateNumbersIndex(record.numbersTableIndex, "numbersTableIndex");
	if (!numbersTableIndex.ok) return numbersTableIndex;

	let clientSentAtMs: number | undefined;
	if (record.clientSentAtMs !== undefined) {
		if (
			typeof record.clientSentAtMs !== "number" ||
			!Number.isFinite(record.clientSentAtMs) ||
			record.clientSentAtMs < 0
		) {
			return { ok: false, errorMessage: "Invalid clientSentAtMs: expected a non-negative finite number." };
		}
		clientSentAtMs = record.clientSentAtMs;
	}

	const validated: ValidatedTransferQuoteRequest & TransferQuoteRequest = {
		mode,
		emailBundleId: emailBundleId.value,
		numbersDocName: numbersDocName.value,
		numbersDocPath: docPath.value,
		numbersSheetIndex: numbersSheetIndex.value,
		numbersTableIndex: numbersTableIndex.value,
		...(clientSentAtMs !== undefined ? { clientSentAtMs } : {}),
	};
	return { ok: true, value: validated };
}
