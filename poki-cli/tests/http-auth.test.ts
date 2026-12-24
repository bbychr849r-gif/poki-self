import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdtempSync, realpathSync, readFileSync, rmSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { shutdownComputerUseSession } from "../vendor/pi-computer-use/src/bridge.ts";
import { createAuditLogger, type AuditRecord } from "../src/audit-log.ts";
import { AuthStore } from "../src/auth-store.ts";
import { startPokiDaemon, type PokiDaemonHandle } from "../src/daemon.ts";
import { closeDemoMailWindows, openDemoMailWindow, POKI_CLI_ROOT } from "../src/demo-mail-viewer.ts";
import { applyExecutionMode, createStandaloneContext } from "../src/host-context.ts";
import { connectPokiMcpHttpClient, exchangePairingCodeOverHttp } from "../src/mcp-http-client.ts";
import { startPokiMcpHttpServer, type PokiMcpHttpServerHandle } from "../src/mcp-http-server.ts";
import {
	areCellsEmpty,
	clearTargetCells,
	closeNumbersDocument,
	compareRowCellByCell,
	getFrontmostApp,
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

async function rawMcpToolCall(mcpUrl: string, authHeader?: string): Promise<{ status: number; body: string }> {
	const headers: Record<string, string> = {
		"Content-Type": "application/json",
		Accept: "application/json, text/event-stream",
	};
	if (authHeader !== undefined) {
		headers.Authorization = authHeader;
	}
	const res = await fetch(mcpUrl, {
		method: "POST",
		headers,
		body: JSON.stringify({
			jsonrpc: "2.0",
			id: 1,
			method: "tools/call",
			params: {
				name: TRANSFER_LATEST_QUOTE_TOOL.name,
				arguments: { mode: "background", numbersDocName: DEFAULT_NUMBERS_DOC_NAME },
			},
		}),
	});
	return { status: res.status, body: await res.text() };
}

interface JsonRpcResponse {
	jsonrpc?: unknown;
	id?: unknown;
	result?: unknown;
	error?: {
		code?: unknown;
		message?: unknown;
	};
}

function parseMcpJsonRpcResponse(contentType: string | null, rawBody: string, expectedId?: number): JsonRpcResponse {
	if (contentType?.toLowerCase().includes("text/event-stream")) {
		const messages = rawBody
			.split(/\r?\n\r?\n/)
			.map((block) =>
				block
					.split(/\r?\n/)
					.filter((line) => line.startsWith("data:"))
					.map((line) => line.slice("data:".length).trimStart())
					.join("\n"),
			)
			.filter((payload) => payload.length > 0)
			.map((payload) => JSON.parse(payload) as JsonRpcResponse);
		assert.ok(messages.length > 0, `Expected SSE JSON-RPC message in MCP response, got: ${rawBody}`);
		const matched = expectedId === undefined ? messages[0] : messages.find((msg) => msg.id === expectedId);
		assert.ok(matched, `Expected SSE JSON-RPC response with id=${expectedId}, got: ${rawBody}`);
		return matched;
	}
	return JSON.parse(rawBody) as JsonRpcResponse;
}

test("auth store persists only secret hashes with 0600 permissions and rejects expired pairing codes", () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-auth-unit-"));
	const authDir = path.join(tempDir, "auth");
	let clockMs = 1_700_000_000_000;

	try {
		const store = new AuthStore({ authDir, now: () => clockMs });
		const created = store.createPairingCode({ label: "unit-phone", ttlSeconds: 60 });

		const dirMode = statSync(authDir).mode & 0o777;
		const codesMode = statSync(store.pairingCodesPath).mode & 0o777;
		assert.equal(dirMode, 0o700);
		assert.equal(codesMode, 0o600);

		const codesDiskText = readFileSync(store.pairingCodesPath, "utf8");
		assert.equal(codesDiskText.includes(created.code), false);
		assert.equal(codesDiskText.includes(created.code.replace(/-/g, "")), false);

		const exchanged = store.exchangePairingCode(created.code, "unit-phone");
		assert.equal(exchanged.ok, true);
		if (!exchanged.ok) return;

		const tokensMode = statSync(store.tokensPath).mode & 0o777;
		assert.equal(tokensMode, 0o600);
		const tokensDiskText = readFileSync(store.tokensPath, "utf8");
		assert.equal(tokensDiskText.includes(exchanged.token), false);
		assert.equal(tokensDiskText.includes(exchanged.token.split(".")[1]!), false);

		const expiring = store.createPairingCode({ label: "short-lived", ttlSeconds: 30 });
		clockMs += 31_000;
		const expiredRes = store.exchangePairingCode(expiring.code, "late-client");
		assert.deepEqual(expiredRes, { ok: false, reason: "expired_code" });
	} finally {
		rmSync(tempDir, { recursive: true, force: true });
	}
});

test("POST /mcp rejects missing, wrong, and revoked Bearer tokens with zero desktop actions and zero token leaks in logs", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-http-auth-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const authDir = path.join(tempDir, "auth");
	const logPath = path.join(tempDir, "server-audit.jsonl");
	const fixtureDocPath = path.join(POKI_CLI_ROOT, "fixtures", "quotes-demo.numbers");
	const targetDocPath = path.join(realpathSync(tempDir), DEFAULT_NUMBERS_DOC_NAME);
	copyFileSync(fixtureDocPath, targetDocPath);

	const numbersTarget: NumbersTarget = { docName: DEFAULT_NUMBERS_DOC_NAME, docPath: targetDocPath, sheetIndex: 1, tableIndex: 1 };
	const ctx = createStandaloneContext();
	applyExecutionMode("background");

	const auditRecords: AuditRecord[] = [];
	const auditLogger = createAuditLogger({
		logFilePath: logPath,
		sink: (record) => auditRecords.push(record),
	});

	let daemon: PokiDaemonHandle | undefined;
	let httpServer: PokiMcpHttpServerHandle | undefined;
	const openedPids: number[] = [];

	try {
		daemon = await startPokiDaemon({ socketPath });
		httpServer = await startPokiMcpHttpServer({
			host: "127.0.0.1",
			port: 0,
			daemonSocketPath: socketPath,
			workbookPath: targetDocPath,
			authDir,
			bonjour: false,
			auditLogger,
		});

		const baseUrl = `http://127.0.0.1:${httpServer.port}`;
		const mcpUrl = `${baseUrl}${httpServer.mcpPath}`;

		await waitNumbersDocOpen(targetDocPath, numbersTarget);
		assert.equal(clearTargetCells(numbersTarget).ok, true);
		assert.equal(areCellsEmpty(readbackNumbersCells(numbersTarget).cells), true);

		const mail = await openDemoMailWindow(path.join(POKI_CLI_ROOT, "fixtures", "quote-01.eml"), ctx, {
			expectedTitleSubstr: "QT-9101",
		});
		openedPids.push(mail.pid);

		const cliStore = new AuthStore({ authDir });
		const code1 = cliStore.createPairingCode({ label: "active-client" });
		const pair1 = await exchangePairingCodeOverHttp(baseUrl, code1.code, "active-client");
		assert.equal(pair1.ok, true);
		assert.ok(pair1.token);

		const code2 = cliStore.createPairingCode({ label: "revoked-client" });
		const pair2 = await exchangePairingCodeOverHttp(baseUrl, code2.code, "revoked-client");
		assert.equal(pair2.ok, true);
		assert.ok(pair2.token && pair2.tokenId);

		const revokeRes = new AuthStore({ authDir }).revokeToken(pair2.tokenId);
		assert.equal(revokeRes.ok, true);

		const wrongToken = "poki_0123456789abcdef.WRONG_SECRET_VALUE_MUST_NEVER_APPEAR_IN_LOGS_123456";
		const frontBefore = getFrontmostApp();

		const noTokenRes = await rawMcpToolCall(mcpUrl, undefined);
		assert.equal(noTokenRes.status, 401, `Missing token must be rejected with 401, got ${noTokenRes.status}`);

		const wrongTokenRes = await rawMcpToolCall(mcpUrl, `Bearer ${wrongToken}`);
		assert.equal(wrongTokenRes.status, 401, `Wrong token must be rejected with 401, got ${wrongTokenRes.status}`);

		const revokedTokenRes = await rawMcpToolCall(mcpUrl, `Bearer ${pair2.token}`);
		assert.equal(
			revokedTokenRes.status,
			401,
			`Revoked token must be immediately rejected with 401, got ${revokedTokenRes.status}`,
		);

		const frontAfter = getFrontmostApp();
		assert.equal(frontAfter, frontBefore, "Frontmost app must not change on unauthorized requests");
		const cellsAfterUnauth = readbackNumbersCells(numbersTarget);
		assert.equal(cellsAfterUnauth.ok, true);
		assert.equal(
			areCellsEmpty(cellsAfterUnauth.cells),
			true,
			`Numbers cells must stay empty after unauthorized calls, got ${JSON.stringify(cellsAfterUnauth.cells)}`,
		);

		const logText = readFileSync(logPath, "utf8");
		const authRejections = auditRecords.filter((r) => r.event === "auth_rejected");
		assert.equal(authRejections.length, 3);
		assert.deepEqual(
			authRejections.map((r) => r.reason),
			["missing_header", "unknown_token", "revoked_token"],
		);
		assert.equal(logText.includes(wrongToken), false, "Audit log must not contain wrong Bearer token");
		assert.equal(logText.includes(pair2.token), false, "Audit log must not contain revoked Bearer token");
		assert.equal(logText.includes(pair1.token), false, "Audit log must not contain active Bearer token");
		assert.equal(logText.includes(code1.code), false, "Audit log must not contain pairing code 1");
		assert.equal(logText.includes(code2.code), false, "Audit log must not contain pairing code 2");

		const mcpClient = await connectPokiMcpHttpClient({ mcpUrl, token: pair1.token });
		try {
			const tools = await mcpClient.listTools();
			assert.deepEqual(
				tools.map((t) => t.name).sort(),
				["fetch_mac_file", "list_mac_files", TRANSFER_LATEST_QUOTE_TOOL.name],
			);

			const lowLevelRes = await fetch(mcpUrl, {
				method: "POST",
				headers: {
					"Content-Type": "application/json",
					Accept: "application/json, text/event-stream",
					Authorization: `Bearer ${pair1.token}`,
				},
				body: JSON.stringify({
					jsonrpc: "2.0",
					id: 99,
					method: "tools/call",
					params: { name: "find_roots", arguments: {} },
				}),
			});
			assert.equal(lowLevelRes.status, 200);
			const lowLevelText = await lowLevelRes.text();
			const lowLevelPayload = parseMcpJsonRpcResponse(lowLevelRes.headers.get("content-type"), lowLevelText, 99);
			assert.equal(lowLevelPayload.jsonrpc, "2.0");
			assert.equal(lowLevelPayload.id, 99);
			assert.equal(
				"result" in lowLevelPayload,
				false,
				`Expected JSON-RPC error without result, got: ${lowLevelText}`,
			);
			assert.equal(lowLevelPayload.error?.code, -32602);
			assert.equal(lowLevelPayload.error?.message, "Tool find_roots not found");

			const legacyInit = await fetch(mcpUrl, {
				method: "POST",
				headers: {
					"Content-Type": "application/json",
					Accept: "application/json, text/event-stream",
					Authorization: `Bearer ${pair1.token}`,
				},
				body: JSON.stringify({
					jsonrpc: "2.0",
					id: 1,
					method: "initialize",
					params: {
						protocolVersion: "2025-06-18",
						capabilities: {},
						clientInfo: { name: "Poki", version: "1.0.0" },
					},
				}),
			});
			assert.equal(legacyInit.status, 200);
			const legacyInitBody = await legacyInit.text();
			assert.match(legacyInitBody, /"protocolVersion":"2025-06-18"/);

			const call = await mcpClient.callTransferLatestQuote({
				mode: "background",
				numbersDocName: DEFAULT_NUMBERS_DOC_NAME,
			});
			assert.equal(call.isError, false);
			assert.equal(call.toolResult.ok, true);
			assert.equal(
				compareRowCellByCell(readbackNumbersCells(numbersTarget).cells, {
					ref: "QT-9101",
					vendor: "Northstar Components",
					item: "Optical Lidar Module",
					amount: "4820.00",
				}).allExact,
				true,
			);
		} finally {
			await mcpClient.close();
		}
	} finally {
		await closeDemoMailWindows(ctx, openedPids).catch(() => undefined);
		closeNumbersDocument(numbersTarget);
		await httpServer?.close();
		await daemon?.close();
		await shutdownComputerUseSession().catch(() => undefined);
		rmSync(tempDir, { recursive: true, force: true });
	}
});

test("one-time pairing code reuse and wrong pairing code are rejected over HTTP without minting tokens", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-http-pair-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const authDir = path.join(tempDir, "auth");
	const logPath = path.join(tempDir, "pair-audit.jsonl");

	const auditRecords: AuditRecord[] = [];
	const auditLogger = createAuditLogger({
		logFilePath: logPath,
		sink: (record) => auditRecords.push(record),
	});

	let daemon: PokiDaemonHandle | undefined;
	let httpServer: PokiMcpHttpServerHandle | undefined;

	try {
		daemon = await startPokiDaemon({ socketPath });
		httpServer = await startPokiMcpHttpServer({
			host: "127.0.0.1",
			port: 0,
			daemonSocketPath: socketPath,
			authDir,
			bonjour: false,
			auditLogger,
		});

		const baseUrl = `http://127.0.0.1:${httpServer.port}`;
		const store = new AuthStore({ authDir });
		const created = store.createPairingCode({ label: "first-client" });

		const first = await exchangePairingCodeOverHttp(baseUrl, created.code, "first-client");
		assert.equal(first.statusCode, 200);
		assert.equal(first.ok, true);
		assert.ok(first.token);
		assert.equal(store.listTokens().length, 1);

		const reuse = await exchangePairingCodeOverHttp(baseUrl, created.code, "second-client");
		assert.equal(reuse.statusCode, 401);
		assert.equal(reuse.ok, false);
		assert.equal(reuse.token, undefined);
		assert.equal(reuse.errorCode, "code_already_used");

		const wrongCode = "ZZZZ-YYYY-XXXX";
		const wrong = await exchangePairingCodeOverHttp(baseUrl, wrongCode, "attacker-client");
		assert.equal(wrong.statusCode, 401);
		assert.equal(wrong.ok, false);
		assert.equal(wrong.token, undefined);
		assert.equal(wrong.errorCode, "invalid_code");

		const crossOrigin = await fetch(`${baseUrl}/pair/exchange`, {
			method: "POST",
			headers: {
				"Content-Type": "application/json",
				Origin: "https://untrusted.example",
			},
			body: JSON.stringify({ code: wrongCode }),
		});
		assert.equal(crossOrigin.status, 403);

		assert.equal(store.listTokens().length, 1, "Rejected pairing attempts must not mint any additional tokens");

		const logText = readFileSync(logPath, "utf8");
		assert.equal(logText.includes(created.code), false);
		assert.equal(logText.includes(wrongCode), false);
		assert.equal(logText.includes(first.token), false);
		assert.deepEqual(
			auditRecords.filter((r) => r.event === "pair_rejected").map((r) => r.reason),
			["code_already_used", "invalid_code"],
		);
	} finally {
		await httpServer?.close();
		await daemon?.close();
		rmSync(tempDir, { recursive: true, force: true });
	}
});
