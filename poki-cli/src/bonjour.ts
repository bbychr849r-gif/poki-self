import { spawn, type ChildProcess } from "node:child_process";
import os from "node:os";

export const POKI_CLI_BONJOUR_SERVICE_TYPE = "_poki-cli._tcp";
export const POKI_CLI_BONJOUR_DOMAIN = "local";

export interface BonjourAdvertisementOptions {
	serviceName?: string;
	serviceType?: string;
	domain?: string;
	port: number;
	mcpPath?: string;
	startupTimeoutMs?: number;
}

export interface BonjourHandle {
	serviceName: string;
	serviceType: string;
	domain: string;
	port: number;
	txtRecords: string[];
	stop(): Promise<void>;
}

export function defaultBonjourServiceName(): string {
	const rawHost = os.hostname().replace(/\.local$/i, "").replace(/[^A-Za-z0-9-]+/g, "-").replace(/^-+|-+$/g, "");
	const suffix = rawHost || "mac";
	return `Poki-CLI-${suffix}`.slice(0, 60);
}

export function detectLanIpv4Address(): string {
	const interfaces = os.networkInterfaces();
	const preferred: string[] = [];
	const fallback: string[] = [];

	for (const [name, addrs] of Object.entries(interfaces)) {
		if (!addrs || name.startsWith("utun") || name.startsWith("awdl") || name.startsWith("llw")) {
			continue;
		}
		for (const addr of addrs) {
			if (addr.family !== "IPv4" || addr.internal) continue;
			if (addr.address.startsWith("169.254.")) continue;
			if (name.startsWith("en")) {
				preferred.push(addr.address);
			} else {
				fallback.push(addr.address);
			}
		}
	}

	return preferred[0] ?? fallback[0] ?? "127.0.0.1";
}

function stopChildGracefully(child: ChildProcess): Promise<void> {
	if (child.exitCode !== null || child.killed) {
		return Promise.resolve();
	}
	return new Promise<void>((resolve) => {
		let settled = false;
		const finish = () => {
			if (settled) return;
			settled = true;
			clearTimeout(killTimer);
			resolve();
		};
		const killTimer = setTimeout(() => {
			try {
				child.kill("SIGKILL");
			} catch {}
			finish();
		}, 1_000);
		child.once("exit", finish);
		try {
			child.kill("SIGTERM");
		} catch {
			finish();
		}
	});
}

/**
 * Advertises the Poki CLI Streamable HTTP MCP endpoint over LAN Bonjour via
 * macOS's native mDNSResponder (`dns-sd -R`), using an independent service type
 * (`_poki-cli._tcp`) that never collides with Poki's phone link (`_poki._tcp`).
 */
export async function startBonjourAdvertisement(options: BonjourAdvertisementOptions): Promise<BonjourHandle> {
	const serviceName = options.serviceName?.trim() || defaultBonjourServiceName();
	const serviceType = options.serviceType?.trim() || POKI_CLI_BONJOUR_SERVICE_TYPE;
	const domain = options.domain?.trim() || POKI_CLI_BONJOUR_DOMAIN;
	const mcpPath = options.mcpPath ?? "/mcp";
	const txtRecords = [`path=${mcpPath}`, "proto=mcp-streamable-http", "v=1"];
	const timeoutMs = options.startupTimeoutMs ?? 5_000;

	const child = spawn("dns-sd", ["-R", serviceName, serviceType, domain, String(options.port), ...txtRecords], {
		stdio: ["ignore", "pipe", "pipe"],
	});

	await new Promise<void>((resolve, reject) => {
		let stdoutBuf = "";
		let stderrBuf = "";
		let settled = false;

		const done = (err?: Error) => {
			if (settled) return;
			settled = true;
			clearTimeout(timer);
			child.stdout?.off("data", onStdout);
			child.stderr?.off("data", onStderr);
			child.off("error", onError);
			child.off("exit", onExit);
			if (err) reject(err);
			else resolve();
		};

		const onStdout = (chunk: Buffer) => {
			stdoutBuf += chunk.toString("utf8");
			if (stdoutBuf.includes("registered and active")) {
				done();
			}
		};
		const onStderr = (chunk: Buffer) => {
			stderrBuf += chunk.toString("utf8");
		};
		const onError = (error: Error) => {
			done(new Error(`Failed to spawn dns-sd for Bonjour advertisement: ${error.message}`));
		};
		const onExit = (code: number | null, signal: NodeJS.Signals | null) => {
			done(
				new Error(
					`dns-sd exited before registration completed (code=${code}, signal=${signal}). Output: ${(stdoutBuf + stderrBuf).trim()}`,
				),
			);
		};
		const timer = setTimeout(() => {
			void stopChildGracefully(child);
			done(new Error(`Timed out waiting for Bonjour registration (${serviceName}.${serviceType}.${domain}).`));
		}, timeoutMs);

		child.stdout?.on("data", onStdout);
		child.stderr?.on("data", onStderr);
		child.once("error", onError);
		child.once("exit", onExit);
	});

	let stopped = false;
	return {
		serviceName,
		serviceType,
		domain,
		port: options.port,
		txtRecords,
		async stop(): Promise<void> {
			if (stopped) return;
			stopped = true;
			await stopChildGracefully(child);
		},
	};
}
