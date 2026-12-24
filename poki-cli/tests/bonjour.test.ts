import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { POKI_CLI_BONJOUR_DOMAIN, POKI_CLI_BONJOUR_SERVICE_TYPE } from "../src/bonjour.ts";
import { startPokiDaemon, type PokiDaemonHandle } from "../src/daemon.ts";
import { startPokiMcpHttpServer, type PokiMcpHttpServerHandle } from "../src/mcp-http-server.ts";

function runDnsSdUntilMatch(
	args: string[],
	predicate: (output: string) => boolean,
	timeoutMs = 5_000,
): Promise<{ matched: boolean; output: string }> {
	return new Promise((resolve, reject) => {
		const child = spawn("dns-sd", args, { stdio: ["ignore", "pipe", "pipe"] });
		let output = "";
		let done = false;

		const finish = (matched: boolean) => {
			if (done) return;
			done = true;
			clearTimeout(timer);
			try {
				child.kill("SIGTERM");
			} catch {}
			resolve({ matched, output });
		};

		const timer = setTimeout(() => finish(false), timeoutMs);
		child.stdout?.on("data", (chunk: Buffer) => {
			output += chunk.toString("utf8");
			if (predicate(output)) {
				finish(true);
			}
		});
		child.stderr?.on("data", (chunk: Buffer) => {
			output += chunk.toString("utf8");
		});
		child.once("error", (err) => {
			if (done) return;
			done = true;
			clearTimeout(timer);
			reject(err);
		});
		child.once("exit", () => {
			if (!done) finish(predicate(output));
		});
	});
}

test("HTTP MCP server advertises _poki-cli._tcp via Bonjour and resolves service name, port, and address with dns-sd", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-bonjour-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const authDir = path.join(tempDir, "auth");
	const serviceName = `Poki-CLI-Test-${process.pid}`;

	let daemon: PokiDaemonHandle | undefined;
	let httpServer: PokiMcpHttpServerHandle | undefined;

	try {
		daemon = await startPokiDaemon({ socketPath });
		httpServer = await startPokiMcpHttpServer({
			host: "0.0.0.0",
			port: 0,
			daemonSocketPath: socketPath,
			authDir,
			bonjour: true,
			serviceName,
		});

		assert.ok(httpServer.bonjour);
		assert.equal(httpServer.bonjour.serviceType, POKI_CLI_BONJOUR_SERVICE_TYPE);
		assert.notEqual(httpServer.bonjour.serviceType, "_poki._tcp");

		const browse = await runDnsSdUntilMatch(
			["-B", POKI_CLI_BONJOUR_SERVICE_TYPE, POKI_CLI_BONJOUR_DOMAIN],
			(out) => out.includes(serviceName),
			5_000,
		);
		assert.equal(browse.matched, true, `Expected dns-sd -B to find ${serviceName}. Output:\n${browse.output}`);

		const lookup = await runDnsSdUntilMatch(
			["-L", serviceName, POKI_CLI_BONJOUR_SERVICE_TYPE, POKI_CLI_BONJOUR_DOMAIN],
			(out) => out.includes(`:${httpServer!.port}`) && out.includes("path=/mcp"),
			5_000,
		);
		assert.equal(
			lookup.matched,
			true,
			`Expected dns-sd -L to resolve ${serviceName} on port ${httpServer.port}. Output:\n${lookup.output}`,
		);
		assert.match(lookup.output, /can be reached at\s+\S+\.local\.:\d+/i);

		const hostMatch = /can be reached at\s+([^\s:]+):\d+/i.exec(lookup.output);
		assert.ok(hostMatch?.[1], `Expected resolved hostname in dns-sd -L output:\n${lookup.output}`);

		const addrLookup = await runDnsSdUntilMatch(
			["-G", "v4", hostMatch[1]],
			(out) => /\b\d{1,3}(?:\.\d{1,3}){3}\b/.test(out),
			5_000,
		);
		assert.equal(
			addrLookup.matched,
			true,
			`Expected dns-sd -G v4 ${hostMatch[1]} to resolve an IPv4 address. Output:\n${addrLookup.output}`,
		);
	} finally {
		await httpServer?.close();
		await daemon?.close();
		rmSync(tempDir, { recursive: true, force: true });
	}
});
