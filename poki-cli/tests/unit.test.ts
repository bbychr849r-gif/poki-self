import assert from "node:assert/strict";
import test from "node:test";
import { computeOutlineFingerprint, extractTextFromOutline, parseQuoteRow } from "../src/email-parser.ts";
import { areCellsEmpty, compareRowCellByCell } from "../src/numbers.ts";
import { MAX_NUMBERS_INDEX } from "../src/types.ts";
import { validateNumbersTarget, validateTransferQuoteRequest } from "../src/validation.ts";

test("parseQuoteRow extracts all four fields from a demo quote email", () => {
	const outline = {
		role: "AXWindow",
		title: "Updated Quote QT-9101 - Northstar Components",
		children: [
			{ role: "AXStaticText", value: "From: Sales Desk <quotes-01@example.invalid>" },
			{
				role: "AXTextArea",
				value: [
					"Reference: QT-9101",
					"Vendor: Northstar Components",
					"Item: Optical Lidar Module",
					"Quote Amount: USD 4820.00",
				].join("\n"),
			},
		],
	};

	const text = extractTextFromOutline(outline);
	assert.deepEqual(parseQuoteRow(text), {
		ref: "QT-9101",
		vendor: "Northstar Components",
		item: "Optical Lidar Module",
		amount: "4820.00",
	});
});

test("parseQuoteRow returns null when any required field is missing", () => {
	const incomplete = "Reference: QT-9101\nVendor: Northstar Components\nItem: Optical Lidar Module\n";
	assert.equal(parseQuoteRow(incomplete), null);
});

test("compareRowCellByCell matches Numbers float normalization and rejects mismatches", () => {
	const expected = {
		ref: "QT-9101",
		vendor: "Northstar Components",
		item: "Optical Lidar Module",
		amount: "4820.00",
	};

	const normalizedMatch = compareRowCellByCell(
		{ A2: "QT-9101", B2: "Northstar Components", C2: "Optical Lidar Module", D2: "4820.0" },
		expected,
	);
	assert.equal(normalizedMatch.allExact, true);

	const mismatch = compareRowCellByCell(
		{ A2: "QT-9101", B2: "Wrong Vendor", C2: "Optical Lidar Module", D2: "4820.0" },
		expected,
	);
	assert.equal(mismatch.allExact, false);
	assert.equal(mismatch.B2.match, false);

	assert.equal(areCellsEmpty({ A2: null, B2: null, C2: null, D2: null }), true);
	assert.equal(areCellsEmpty({ A2: "QT-9101", B2: null, C2: null, D2: null }), false);
});

test("computeOutlineFingerprint changes when window title or visible text changes", () => {
	const base = {
		role: "AXWindow",
		children: [{ role: "AXTextArea", identifier: "mail.body", value: "Reference: QT-9101\nQuote Amount: USD 4820.00" }],
	};
	const edited = {
		role: "AXWindow",
		children: [{ role: "AXTextArea", identifier: "mail.body", value: "Reference: QT-9102\nQuote Amount: USD 3195.50" }],
	};

	const hashA = computeOutlineFingerprint(base, "Quote QT-9101");
	const hashASame = computeOutlineFingerprint(base, "Quote QT-9101");
	const hashBodyChanged = computeOutlineFingerprint(edited, "Quote QT-9101");
	const hashTitleChanged = computeOutlineFingerprint(base, "Quote QT-9102");

	assert.equal(hashA, hashASame);
	assert.notEqual(hashA, hashBodyChanged);
	assert.notEqual(hashA, hashTitleChanged);
});

test("transfer request and Numbers target validators enforce positive bounded indices and reject unsafe payloads", () => {
	const defaults = validateTransferQuoteRequest(undefined);
	assert.equal(defaults.ok, true);
	if (defaults.ok) {
		assert.equal(defaults.value.mode, "background");
		assert.equal(defaults.value.numbersSheetIndex, 1);
		assert.equal(defaults.value.numbersTableIndex, 1);
	}

	const upperBound = validateTransferQuoteRequest({
		mode: "demo",
		numbersDocName: 'Acme "North" \\ Quotes.numbers',
		numbersSheetIndex: MAX_NUMBERS_INDEX,
		numbersTableIndex: 1,
	});
	assert.equal(upperBound.ok, true);

	for (const badReq of [
		null,
		[],
		"bad",
		{ numbersSheetIndex: 0 },
		{ numbersSheetIndex: -1 },
		{ numbersSheetIndex: 1.5 },
		{ numbersSheetIndex: MAX_NUMBERS_INDEX + 1 },
		{ numbersTableIndex: "1" },
		{ numbersTableIndex: '1 of matchedDoc\nend tell\ndo shell script "id"' },
		{ mode: "shell" },
		{ numbersDocName: "quotes.numbers\nend tell" },
		{ unexpectedField: true },
	]) {
		assert.equal(validateTransferQuoteRequest(badReq).ok, false, JSON.stringify(badReq));
	}

	assert.equal(validateNumbersTarget({ docName: "quotes-demo.numbers", sheetIndex: 1, tableIndex: 2 }).ok, true);
	assert.equal(validateNumbersTarget({ docName: "quotes-demo.numbers", sheetIndex: 0 }).ok, false);
	assert.equal(validateNumbersTarget({ docName: "quotes-demo.numbers", tableIndex: MAX_NUMBERS_INDEX + 1 }).ok, false);
});
