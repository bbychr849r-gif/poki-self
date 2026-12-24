import { spawn } from "node:child_process";
import { existsSync, mkdirSync, openSync, readFileSync, rmSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { pidFileForSocket, resolveDaemonSocketPath } from "./daemon.ts";
import type {
	DaemonHealth,
	HighLevelToolDescriptor,
	TransferQuoteRequest,
	TransferQuoteResult,
} from "./types.ts";

const CLI_ENTRY_PATH = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "cli.ts");

export interface HttpJsonResponse<T> {
	statusCode: number;
	body: T;
}

export async function requestDaemonJson<T>(
	socketPath: string,
	method: "GET" | "POST",
	endpoint: string,
	payload?: unknown,
	timeoutMs = 30_000,
): Promise<HttpJsonResponse<T>> {
	const resolved = resolveDaemonSocketPath(socketPath);
	const bodyText = payload !== undefined ? JSON.stringify(payload) : undefined;

	return await new Promise<HttpJsonResponse<T>>((resolve, reject) => {
		const req = http.request(
			{
				socketPath: resolved,
				path: endpoint,
				method,
				headers: bodyText
					? {
							"Content-Type": "application/json",
							"Content-Length": Buffer.byteLength(bodyText),
						}
					: undefined,
			},
			(res) => {
				const chunks: Buffer[] = [];
				res.on("data", (chunk) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
				res.on("end", () => {
					const raw = Buffer.concat(chunks).toString("utf8").trim();
					try {
						const parsed = raw ? (JSON.parse(raw) as T) : ({} as T);
						resolve({ statusCode: res.statusCode ?? 0, body: parsed });
					} catch (error) {
						reject(new Error(`Invalid JSON from daemon (${res.statusCode}): ${raw.slice(0, 200)} (${String(error)})`));
					}
				});
			},
		);

		req.setTimeout(timeoutMs, () => {
			req.destroy(new Error(`Daemon request ${method} ${endpoint} timed out after ${timeoutMs}ms.`));
		});
		req.on("error", reject);
		if (bodyText) req.write(bodyText);
		req.end();
	});
}

export async function getDaemonHealth(socketPath?: string): Promise<DaemonHealth> {
	const res = await requestDaemonJson<DaemonHealth>(resolveDaemonSocketPath(socketPath), "GET", "/health", undefined, 3_000);
	if (res.statusCode !== 200 || !res.body?.ok) {
		throw new Error(`Daemon health check failed (status ${res.statusCode}).`);
	}
	return res.body;
}

export async function listDaemonTools(socketPath?: string): Promise<HighLevelToolDescriptor[]> {
	const res = await requestDaemonJson<{ ok: boolean; tools: HighLevelToolDescriptor[] }>(
		resolveDaemonSocketPath(socketPath),
		"GET",
		"/tools",
		undefined,
		5_000,
	);
	if (res.statusCode !== 200 || !res.body?.ok) {
		throw new Error(`Failed to list tools (status ${res.statusCode}).`);
	}
	return res.body.tools;
}

export async function callDaemonTool(
	name: string,
	args: TransferQuoteRequest,
	socketPath?: string,
	timeoutMs = 45_000,
): Promise<{ statusCode: number; result: TransferQuoteResult }> {
	const res = await requestDaemonJson<TransferQuoteResult>(
		resolveDaemonSocketPath(socketPath),
		"POST",
		"/tools/call",
		{ name, arguments: { ...args, clientSentAtMs: args.clientSentAtMs ?? Date.now() } },
		timeoutMs,
	);
	return { statusCode: res.statusCode, result: res.body };
}

export async function stopDaemon(socketPath?: string): Promise<boolean> {
	const resolved = resolveDaemonSocketPath(socketPath);
	const pidPath = pidFileForSocket(resolved);

	let stopped = false;
	try {
		await requestDaemonJson(resolved, "POST", "/shutdown", {}, 3_000);
		stopped = true;
	} catch {
		// Socket may already be dead or unresponsive; fall back to PID file.
	}

	let pid: number | undefined;
	if (existsSync(pidPath)) {
		const raw = Number(readFileSync(pidPath, "utf8").trim());
		if (Number.isInteger(raw) && raw > 0) pid = raw;
	}

	const deadline = Date.now() + 4_000;
	while (Date.now() < deadline) {
		const socketGone = !existsSync(resolved);
		let processAlive = false;
		if (pid) {
			try {
				process.kill(pid, 0);
				processAlive = true;
			} catch {
				processAlive = false;
			}
		}
		if (socketGone && !processAlive) {
			return true;
		}
		await new Promise((r) => setTimeout(r, 50));
	}

	if (pid) {
		try {
			process.kill(pid, "SIGTERM");
			stopped = true;
		} catch {
			// Already gone.
		}
	}
	rmSync(resolved, { force: true });
	rmSync(pidPath, { force: true });
	return stopped;
}

export async function startDaemonDetached(options?: {
	socketPath?: string;
	startupTimeoutMs?: number;
}): Promise<DaemonHealth> {
	const resolved = resolveDaemonSocketPath(options?.socketPath);
	const timeoutMs = options?.startupTimeoutMs ?? 45_000;

	try {
		return await getDaemonHealth(resolved);
	} catch {
		// Not running yet; start a fresh daemon process.
	}

	const logPath = `${resolved}.log`;
	mkdirSync(path.dirname(resolved), { recursive: true, mode: 0o700 });
	const logFd = openSync(logPath, "a", 0o600);

	const child = spawn(process.execPath, [CLI_ENTRY_PATH, "daemon", "start", "--foreground", "--socket", resolved], {
		detached: true,
		stdio: ["ignore", logFd, logFd],
		env: process.env,
	});
	child.unref();

	let earlyExitCode: number | null = null;
	child.once("exit", (code) => {
		earlyExitCode = code ?? 1;
	});

	const deadline = Date.now() + timeoutMs;
	while (Date.now() < deadline) {
		if (earlyExitCode !== null) {
			const tail = existsSync(logPath) ? readFileSync(logPath, "utf8").slice(-1_200) : "";
			throw new Error(`Poki CLI daemon exited early (code ${earlyExitCode}). Log:\n${tail}`);
		}
		try {
			return await getDaemonHealth(resolved);
		} catch {
			await new Promise((r) => setTimeout(r, 120));
		}
	}

	throw new Error(`Poki CLI daemon did not become ready on ${resolved} within ${timeoutMs}ms.`);
}
