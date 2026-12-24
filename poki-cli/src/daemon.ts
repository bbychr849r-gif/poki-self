import { existsSync, mkdirSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { shutdownComputerUseSession } from "../vendor/pi-computer-use/src/bridge.ts";
import { createStandaloneContext } from "./host-context.ts";
import { runTransferLatestQuote } from "./quote-workflow.ts";
import { StateFreshnessGuard } from "./state-guard.ts";
import {
	TRANSFER_LATEST_QUOTE_TOOL,
	type DaemonHealth,
	type HighLevelToolDescriptor,
} from "./types.ts";
import { validateTransferQuoteRequest } from "./validation.ts";
import { warmupDaemon } from "./warmup.ts";

export const DEFAULT_DAEMON_SOCKET_PATH = path.join(os.homedir(), ".cache", "poki-cli", "daemon.sock");

export function resolveDaemonSocketPath(explicit?: string): string {
	return path.resolve(explicit?.trim() || process.env.POKI_CLI_SOCKET_PATH?.trim() || DEFAULT_DAEMON_SOCKET_PATH);
}

export function pidFileForSocket(socketPath: string): string {
	return `${socketPath}.pid`;
}

async function isUnixSocketLive(socketPath: string): Promise<boolean> {
	if (!existsSync(socketPath)) return false;
	return await new Promise<boolean>((resolve) => {
		const sock = net.createConnection(socketPath);
		const timer = setTimeout(() => {
			sock.destroy();
			resolve(false);
		}, 400);
		sock.once("connect", () => {
			clearTimeout(timer);
			sock.end();
			resolve(true);
		});
		sock.once("error", () => {
			clearTimeout(timer);
			sock.destroy();
			resolve(false);
		});
	});
}

async function readJsonBody(req: http.IncomingMessage): Promise<Record<string, unknown>> {
	const chunks: Buffer[] = [];
	let totalBytes = 0;
	const maxBytes = 1024 * 1024;
	for await (const chunk of req) {
		const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
		totalBytes += buf.byteLength;
		if (totalBytes > maxBytes) {
			throw new Error("Request body exceeds 1 MiB limit.");
		}
		chunks.push(buf);
	}
	const raw = Buffer.concat(chunks).toString("utf8").trim();
	if (!raw) return {};
	const parsed = JSON.parse(raw);
	if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
		throw new Error("JSON request body must be an object.");
	}
	return parsed as Record<string, unknown>;
}

function sendJson(res: http.ServerResponse, statusCode: number, payload: unknown): void {
	const body = `${JSON.stringify(payload)}\n`;
	res.writeHead(statusCode, {
		"Content-Type": "application/json; charset=utf-8",
		"Content-Length": Buffer.byteLength(body),
	});
	res.end(body);
}

export interface PokiDaemonHandle {
	socketPath: string;
	health: DaemonHealth;
	close(): Promise<void>;
}

/**
 * Starts the persistent Poki CLI daemon on a local Unix socket.
 * Pre-warms Vision OCR, helper connection, and AppleScript before listening so
 * the first command after restart has no cold-start spike.
 */
export async function startPokiDaemon(options?: { socketPath?: string; cwd?: string }): Promise<PokiDaemonHandle> {
	const socketPath = resolveDaemonSocketPath(options?.socketPath);
	const pidPath = pidFileForSocket(socketPath);
	mkdirSync(path.dirname(socketPath), { recursive: true, mode: 0o700 });

	if (await isUnixSocketLive(socketPath)) {
		throw new Error(`Poki CLI daemon is already listening on ${socketPath}.`);
	}
	if (existsSync(socketPath)) {
		unlinkSync(socketPath);
	}

	const ctx = createStandaloneContext(options?.cwd ?? process.cwd());
	const stateGuard = new StateFreshnessGuard();
	const tools: HighLevelToolDescriptor[] = [TRANSFER_LATEST_QUOTE_TOOL];

	const warmupOutcome = await warmupDaemon(ctx);
	if (!warmupOutcome.warmup.ok) {
		throw new Error(warmupOutcome.warmup.error ?? "Daemon warmup failed (check macOS permissions).");
	}

	const startedAt = new Date().toISOString();
	const health: DaemonHealth = {
		ok: true,
		pid: process.pid,
		startedAt,
		socketPath,
		defaultMode: "background",
		helper: warmupOutcome.helper,
		warmup: warmupOutcome.warmup,
		tools,
	};

	let opTail: Promise<unknown> = Promise.resolve();
	const enqueueDesktopOp = <T>(work: () => Promise<T>): Promise<T> => {
		const next = opTail.catch(() => undefined).then(work);
		opTail = next.catch(() => undefined);
		return next;
	};

	let closing = false;
	const server = http.createServer(async (req, res) => {
		const url = req.url ?? "/";
		const method = req.method ?? "GET";

		try {
			if (method === "GET" && url === "/health") {
				sendJson(res, 200, health);
				return;
			}

			if (method === "GET" && url === "/tools") {
				sendJson(res, 200, { ok: true, tools });
				return;
			}

			if (method === "POST" && url === "/tools/call") {
				const body = await readJsonBody(req);
				const name = typeof body.name === "string" ? body.name.trim() : "";
				if (name !== TRANSFER_LATEST_QUOTE_TOOL.name) {
					sendJson(res, 404, {
						ok: false,
						errorCode: "unknown_tool",
						errorMessage: `Tool '${name}' is not exposed. Only high-level task tools are available: ${tools.map((t) => t.name).join(", ")}.`,
					});
					return;
				}
				const validated = validateTransferQuoteRequest(body.arguments);
				if (!validated.ok) {
					sendJson(res, 400, {
						ok: false,
						status: "incomplete",
						verification: "unverified",
						errorCode: "invalid_arguments",
						errorMessage: validated.errorMessage,
					});
					return;
				}
				const result = await enqueueDesktopOp(() => runTransferLatestQuote(validated.value, ctx, stateGuard));
				sendJson(res, result.ok ? 200 : 422, result);
				return;
			}

			if (method === "POST" && url === "/shutdown") {
				sendJson(res, 200, { ok: true, shuttingDown: true });
				setImmediate(() => {
					void close();
				});
				return;
			}

			sendJson(res, 404, { ok: false, errorMessage: `Unknown endpoint: ${method} ${url}` });
		} catch (error) {
			sendJson(res, 500, {
				ok: false,
				errorCode: "internal_error",
				errorMessage: error instanceof Error ? error.message : String(error),
			});
		}
	});

	const close = async (): Promise<void> => {
		if (closing) return;
		closing = true;
		await new Promise<void>((resolve) => {
			server.close(() => resolve());
		});
		stateGuard.clear();
		await shutdownComputerUseSession().catch(() => undefined);
		rmSync(socketPath, { force: true });
		rmSync(pidPath, { force: true });
	};

	await new Promise<void>((resolve, reject) => {
		server.once("error", reject);
		server.listen(socketPath, () => {
			server.off("error", reject);
			resolve();
		});
	});

	writeFileSync(pidPath, `${process.pid}\n`, { mode: 0o600 });

	return { socketPath, health, close };
}
