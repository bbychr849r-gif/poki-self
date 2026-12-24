import { AsyncLocalStorage } from "node:async_hooks";
import { randomBytes } from "node:crypto";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { createMcpHandler, McpServer } from "@modelcontextprotocol/server";
import { toNodeHandler, type NodeIncomingMessageLike } from "@modelcontextprotocol/node";
import { z } from "zod";
import { createAuditLogger, type AuditLogger } from "./audit-log.ts";
import { AuthStore, resolveAuthDir } from "./auth-store.ts";
import {
	defaultBonjourServiceName,
	detectLanIpv4Address,
	POKI_CLI_BONJOUR_SERVICE_TYPE,
	startBonjourAdvertisement,
	type BonjourHandle,
} from "./bonjour.ts";
import { callDaemonTool, listDaemonTools } from "./client.ts";
import { MacFiles, fileFailure } from "./mac-files.ts";
import { resolveDaemonSocketPath } from "./daemon.ts";
import { clearActiveServerInfo, detectMacDisplayName, writeActiveServerInfo } from "./pair-link.ts";
import { TRANSFER_LATEST_QUOTE_TOOL, type HighLevelToolDescriptor, type TransferQuoteRequest } from "./types.ts";

export const DEFAULT_MCP_HTTP_HOST = "0.0.0.0";
export const DEFAULT_MCP_HTTP_PORT = 47210;
export const MCP_ENDPOINT_PATH = "/mcp";
export const PAIR_EXCHANGE_ENDPOINT_PATH = "/pair/exchange";

const PAIR_RATE_LIMIT_WINDOW_MS = 60_000;
const PAIR_RATE_LIMIT_MAX_FAILURES = 10;

interface RequestTimingContext {
	httpReceivedAtMs: number;
	tokenId: string;
}

const requestTimingStorage = new AsyncLocalStorage<RequestTimingContext>();

const TRANSFER_QUOTE_INPUT_SCHEMA = z
	.object({
		mode: z.enum(["background", "demo"]).optional(),
		numbersDocName: z.string().min(1).max(256).optional(),
	})
	.strict();

export interface PokiMcpHttpServerOptions {
	allowDirs?: string[];
	maxFileBytes?: number;
	host?: string;
	port?: number;
	daemonSocketPath?: string;
	/** Restrict the benchmark server to the copy created by its local caller. */
	workbookPath?: string;
	authDir?: string;
	authStore?: AuthStore;
	bonjour?: boolean;
	serviceName?: string;
	macName?: string;
	auditLogger?: AuditLogger;
	logFilePath?: string;
}

export interface PokiMcpHttpServerHandle {
	host: string;
	port: number;
	macName: string;
	mcpPath: string;
	pairPath: string;
	daemonSocketPath: string;
	authDir: string;
	bonjour: BonjourHandle | null;
	close(): Promise<void>;
}

function sendJson(
	res: http.ServerResponse,
	statusCode: number,
	payload: unknown,
	extraHeaders?: Record<string, string>,
): void {
	const body = `${JSON.stringify(payload)}\n`;
	res.writeHead(statusCode, {
		"Content-Type": "application/json; charset=utf-8",
		"Content-Length": String(Buffer.byteLength(body)),
		"Cache-Control": "no-store",
		...extraHeaders,
	});
	res.end(body);
}

async function readSmallJsonObject(req: http.IncomingMessage, maxBytes = 8 * 1024): Promise<Record<string, unknown>> {
	const chunks: Buffer[] = [];
	let total = 0;
	for await (const chunk of req) {
		const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
		total += buf.byteLength;
		if (total > maxBytes) {
			throw new Error("Request body exceeds maximum size.");
		}
		chunks.push(buf);
	}
	const raw = Buffer.concat(chunks).toString("utf8").trim();
	if (!raw) return {};
	const parsed = JSON.parse(raw);
	if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
		throw new Error("Request body must be a JSON object.");
	}
	return parsed as Record<string, unknown>;
}

function remoteAddr(req: http.IncomingMessage): string {
	return req.socket.remoteAddress ?? "unknown";
}

function requestPathname(rawUrl: string | undefined): string {
	if (!rawUrl) return "/";
	try {
		return new URL(rawUrl, "http://localhost").pathname;
	} catch {
		return "/";
	}
}

class SlidingWindowFailureLimiter {
	private readonly failuresByIp = new Map<string, number[]>();
	private readonly windowMs: number;
	private readonly maxFailures: number;

	constructor(windowMs: number, maxFailures: number) {
		this.windowMs = windowMs;
		this.maxFailures = maxFailures;
	}

	isLimited(ip: string, nowMs: number): boolean {
		const timestamps = this.prune(ip, nowMs);
		return timestamps.length >= this.maxFailures;
	}

	recordFailure(ip: string, nowMs: number): void {
		const timestamps = this.prune(ip, nowMs);
		timestamps.push(nowMs);
		this.failuresByIp.set(ip, timestamps);
	}

	private prune(ip: string, nowMs: number): number[] {
		const cutoff = nowMs - this.windowMs;
		const existing = this.failuresByIp.get(ip);
		if (!existing) return [];
		const active = existing.filter((ts) => ts > cutoff);
		if (active.length === 0) {
			this.failuresByIp.delete(ip);
		} else if (active.length !== existing.length) {
			this.failuresByIp.set(ip, active);
		}
		return active;
	}
}

export async function startPokiMcpHttpServer(
	options?: PokiMcpHttpServerOptions,
): Promise<PokiMcpHttpServerHandle> {
	const files = new MacFiles(options?.allowDirs, options?.maxFileBytes);
	const host = options?.host?.trim() || DEFAULT_MCP_HTTP_HOST;
	const requestedPort = options?.port ?? DEFAULT_MCP_HTTP_PORT;
	const macName = options?.macName?.trim() || detectMacDisplayName();
	const instanceId = randomBytes(8).toString("hex");
	const daemonSocketPath = resolveDaemonSocketPath(options?.daemonSocketPath);
	const authStore = options?.authStore ?? new AuthStore({ authDir: resolveAuthDir(options?.authDir) });
	const audit =
		options?.auditLogger ??
		createAuditLogger({
			logFilePath: options?.logFilePath,
		});
	const pairRateLimiter = new SlidingWindowFailureLimiter(PAIR_RATE_LIMIT_WINDOW_MS, PAIR_RATE_LIMIT_MAX_FAILURES);

	let cachedTools: HighLevelToolDescriptor[] = await listDaemonTools(daemonSocketPath);

	const getHighLevelTools = async (): Promise<HighLevelToolDescriptor[]> => {
		if (cachedTools.length === 0) {
			cachedTools = await listDaemonTools(daemonSocketPath);
		}
		return cachedTools;
	};

	const mcpHandler = createMcpHandler(async () => {
		const server = new McpServer(
			{
				name: "poki-cli",
				version: "0.1.0",
			},
			{
				capabilities: {
					tools: {},
				},
			},
		);

		async function fileCall(tool: string, read: () => Promise<{ ok: boolean }>) {
			const start = performance.now();
			const result = await read().catch(fileFailure);
			audit.log({ event: "mcp_tool_called", tokenId: requestTimingStorage.getStore()!.tokenId,
				tool, ok: result.ok, durationMs: performance.now() - start });
			return { content: [{ type: "text" as const, text: JSON.stringify(result) }], isError: !result.ok };
		}

		server.registerTool("list_mac_files", {
			description: "Find files in the paired Mac's shared folders, newest first. Use the returned fileId to fetch a file.",
			inputSchema: z.object({
				query: z.string().max(256).optional(),
				directory: z.string().min(1).max(64).optional().describe("desktop, downloads, or custom-N in command-line order"),
				limit: z.number().int().min(1).max(100).optional(),
			}).strict(),
		}, (args) => fileCall("list_mac_files", () => files.list(args)));
		server.registerTool("fetch_mac_file", {
			description: "Read a shared file by its fileId and return its bytes as base64 with a SHA-256 digest.",
			inputSchema: z.object({ fileId: z.string().min(1).max(4096) }).strict(),
		}, ({ fileId }) => fileCall("fetch_mac_file", () => files.fetch(fileId)));

		const tools = await getHighLevelTools();
		for (const descriptor of tools) {
			if (descriptor.name !== TRANSFER_LATEST_QUOTE_TOOL.name) continue;
			server.registerTool(
				descriptor.name,
				{
					description: descriptor.description,
					inputSchema: TRANSFER_QUOTE_INPUT_SCHEMA,
				},
				async (input) => {
					const timingCtx = requestTimingStorage.getStore();
					const httpReceivedAtMs = timingCtx?.httpReceivedAtMs ?? Date.now();
					const tokenId = timingCtx?.tokenId ?? "unknown";
					const t0 = performance.now();
					const requestArgs: TransferQuoteRequest = {
						mode: input.mode,
						numbersDocName: input.numbersDocName,
						numbersDocPath: options?.workbookPath,
						clientSentAtMs: httpReceivedAtMs,
					};
					const { result } = await callDaemonTool(descriptor.name, requestArgs, daemonSocketPath);
					const durationMs = +(performance.now() - t0).toFixed(2);
					audit.log({
						event: "mcp_tool_called",
						tokenId,
						tool: descriptor.name,
						ok: result.ok,
						durationMs,
					});
					return {
						content: [{ type: "text", text: JSON.stringify(result) }],
						isError: !result.ok,
						_meta: {
							httpReceivedAtMs,
							serverRespondedAtMs: Date.now(),
						},
					};
				},
			);
		}

		return server;
	});

	const nodeMcpHandler = toNodeHandler(mcpHandler);

	const server = http.createServer(async (req, res) => {
		const httpReceivedAtMs = Date.now();
		const pathname = requestPathname(req.url);
		const method = req.method ?? "GET";
		const clientIp = remoteAddr(req);

		if (pathname === PAIR_EXCHANGE_ENDPOINT_PATH && method === "POST") {
			if (req.headers.origin !== undefined) {
				audit.log({
					event: "origin_rejected",
					method,
					path: pathname,
					remoteAddress: clientIp,
				});
				sendJson(res, 403, {
					ok: false,
					errorCode: "origin_not_allowed",
					errorMessage: "Cross-origin browser requests are not allowed on the pairing endpoint.",
				});
				return;
			}

			if (pairRateLimiter.isLimited(clientIp, httpReceivedAtMs)) {
				audit.log({
					event: "pair_rejected",
					remoteAddress: clientIp,
					reason: "rate_limited",
				});
				sendJson(
					res,
					429,
					{
						ok: false,
						errorCode: "rate_limited",
						errorMessage: "Too many failed pairing attempts. Try again later.",
					},
					{ "Retry-After": String(Math.ceil(PAIR_RATE_LIMIT_WINDOW_MS / 1000)) },
				);
				return;
			}

			let body: Record<string, unknown>;
			try {
				body = await readSmallJsonObject(req);
			} catch {
				pairRateLimiter.recordFailure(clientIp, httpReceivedAtMs);
				audit.log({
					event: "pair_rejected",
					remoteAddress: clientIp,
					reason: "invalid_body",
				});
				sendJson(res, 400, {
					ok: false,
					errorCode: "invalid_body",
					errorMessage: "Request body must be a valid JSON object.",
				});
				return;
			}

			const code = typeof body.code === "string" ? body.code : "";
			const label = typeof body.label === "string" ? body.label : undefined;
			const outcome = authStore.exchangePairingCode(code, label);
			if (!outcome.ok) {
				pairRateLimiter.recordFailure(clientIp, httpReceivedAtMs);
				audit.log({
					event: "pair_rejected",
					remoteAddress: clientIp,
					reason: outcome.reason,
				});
				sendJson(res, outcome.reason === "missing_code" ? 400 : 401, {
					ok: false,
					errorCode: outcome.reason,
					errorMessage: "Pairing code rejected.",
				});
				return;
			}

			audit.log({
				event: "pair_succeeded",
				remoteAddress: clientIp,
				tokenId: outcome.tokenId,
				label: outcome.label,
			});
			sendJson(res, 200, {
				ok: true,
				token: outcome.token,
				tokenId: outcome.tokenId,
				label: outcome.label,
				macName,
				createdAt: outcome.createdAt,
				mcpPath: MCP_ENDPOINT_PATH,
			});
			return;
		}

		if (pathname === MCP_ENDPOINT_PATH) {
			const decision = authStore.verifyBearerHeader(req.headers.authorization);
			if (!decision.ok) {
				audit.log({
					event: "auth_rejected",
					method,
					path: pathname,
					remoteAddress: clientIp,
					reason: decision.reason,
					...(decision.tokenId ? { tokenId: decision.tokenId } : {}),
				});
				sendJson(
					res,
					401,
					{
						jsonrpc: "2.0",
						error: {
							code: -32001,
							message: "Unauthorized",
						},
						id: null,
					},
					{
						"WWW-Authenticate": 'Bearer realm="poki-cli", error="invalid_token"',
					},
				);
				return;
			}

			if (req.headers.origin !== undefined) {
				audit.log({
					event: "origin_rejected",
					method,
					path: pathname,
					remoteAddress: clientIp,
				});
				sendJson(res, 403, {
					jsonrpc: "2.0",
					error: {
						code: -32000,
						message: "Forbidden origin",
					},
					id: null,
				});
				return;
			}

			const authedReq = req as NodeIncomingMessageLike;
			authedReq.auth = {
				token: decision.tokenId,
				clientId: decision.tokenId,
				scopes: ["mcp"],
			};

			await requestTimingStorage.run({ httpReceivedAtMs, tokenId: decision.tokenId }, async () => {
				await nodeMcpHandler(authedReq, res);
			});
			return;
		}

		sendJson(res, 404, {
			ok: false,
			errorCode: "not_found",
			errorMessage: `Unknown endpoint: ${method} ${pathname}`,
		});
	});

	await new Promise<void>((resolve, reject) => {
		server.once("error", reject);
		server.listen(requestedPort, host, () => {
			server.off("error", reject);
			resolve();
		});
	});

	const addr = server.address() as AddressInfo;
	const boundPort = addr.port;
	const advertisedHost = host === "0.0.0.0" || host === "::" ? detectLanIpv4Address() : host;
	const enableBonjour = options?.bonjour ?? true;
	let bonjour: BonjourHandle | null = null;
	if (enableBonjour) {
		try {
			bonjour = await startBonjourAdvertisement({
				serviceName: options?.serviceName ?? defaultBonjourServiceName(),
				serviceType: POKI_CLI_BONJOUR_SERVICE_TYPE,
				port: boundPort,
				mcpPath: MCP_ENDPOINT_PATH,
			});
		} catch (error) {
			await mcpHandler.close().catch(() => undefined);
			await new Promise<void>((resolve) => server.close(() => resolve()));
			throw error;
		}
	}

	writeActiveServerInfo(authStore.authDir, {
		version: 1,
		instanceId,
		pid: process.pid,
		host,
		advertisedHost,
		port: boundPort,
		macName,
		startedAt: new Date().toISOString(),
	});

	audit.log({
		event: "server_started",
		host,
		port: boundPort,
		mcpPath: MCP_ENDPOINT_PATH,
		bonjourServiceType: bonjour?.serviceType ?? null,
		bonjourServiceName: bonjour?.serviceName ?? null,
	});

	let closed = false;
	return {
		host,
		port: boundPort,
		macName,
		mcpPath: MCP_ENDPOINT_PATH,
		pairPath: PAIR_EXCHANGE_ENDPOINT_PATH,
		daemonSocketPath,
		authDir: authStore.authDir,
		bonjour,
		async close(): Promise<void> {
			if (closed) return;
			closed = true;
			clearActiveServerInfo(authStore.authDir, instanceId);
			await bonjour?.stop().catch(() => undefined);
			await mcpHandler.close().catch(() => undefined);
			await new Promise<void>((resolve) => {
				server.close(() => resolve());
				server.closeAllConnections();
			});
			audit.log({ event: "server_stopped", port: boundPort });
		},
	};
}
