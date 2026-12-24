import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, truncateSync, utimesSync, writeFileSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import { AuthStore } from "../src/auth-store.ts";
import { exchangePairingCodeOverHttp } from "../src/mcp-http-client.ts";

test("paired file access through the serve command", async (t) => {
	const home = mkdtempSync("/tmp/poki-files-");
	const socket = path.join(home, "quote.sock");
	const authDir = path.join(home, "auth");
	const log = path.join(home, "audit.jsonl");
	const daemon = http.createServer((req, res) => {
		assert.equal(req.url, "/tools");
		res.writeHead(200, { "Content-Type": "application/json" });
		res.end(JSON.stringify({ ok: true, tools: [] }));
	});
	daemon.listen(socket);
	await once(daemon, "listening");
	try {
		for (const dir of ["Desktop", "Downloads", "Projects", "Work", "Private"]) {
			mkdirSync(path.join(home, dir));
		}
		const preview = path.join(home, "Downloads", "Report.png");
		const pdf = path.join(home, "Desktop", "report.pdf");
		writeFileSync(preview, Buffer.from([0, 255, 1]));
		writeFileSync(pdf, "abc");
		utimesSync(pdf, 1000, 1000);
		utimesSync(preview, 2000, 2000);
		writeFileSync(path.join(home, "Projects", "sample.txt"), "project");
		writeFileSync(path.join(home, "Work", "sample.bin"), "work");
		writeFileSync(path.join(home, "Private", "report.txt"), "private");
		writeFileSync(path.join(home, "Desktop", ".hidden"), "hidden");
		symlinkSync(path.join(home, "Private", "report.txt"), path.join(home, "Desktop", "outside.txt"));
		const large = path.join(home, "Desktop", "large.bin");
		writeFileSync(large, "");
		truncateSync(large, 25 * 1024 * 1024 + 1);

		const cli = fileURLToPath(new URL("../src/cli.ts", import.meta.url));
		const service = spawn(process.execPath, [cli, "serve", "--socket", socket, "--auth-dir", authDir,
			"--no-auto-daemon", "--no-bonjour", "--host", "127.0.0.1", "--port", "0", "--log-file", log,
			"--allow-dir", path.join(home, "Projects"), "--allow-dir", path.join(home, "Work")],
			{ env: { ...process.env, HOME: home }, stdio: ["ignore", "pipe", "pipe"] });
		const exited = once(service, "exit");
		try {
			let output = "";
			for await (const chunk of service.stdout) {
				output += chunk.toString();
				if (output.trimEnd().endsWith("}")) break;
			}
			const { mcpUrl } = JSON.parse(output) as { mcpUrl: string };
			const code = new AuthStore({ authDir }).createPairingCode({ label: "File tests" }).code;
			const paired = await exchangePairingCodeOverHttp(new URL(mcpUrl).origin, code, "File tests");
			assert.ok(paired.token);
			const token = paired.token;
			const client = new Client({ name: "file-tests", version: "1" });
			await client.connect(new StreamableHTTPClientTransport(new URL(mcpUrl), { authProvider: { token: async () => token } }));
			try {
				async function call(name: string, args: Record<string, unknown>, expectError = false) {
					const result = await client.callTool({ name, arguments: args });
					assert.equal(Boolean(result.isError), expectError);
					assert.ok(Array.isArray(result.content));
					const [block] = result.content;
					assert.ok(block && block.type === "text");
					return JSON.parse(block.text);
				}

				await t.test("lists authorized files by modification time and filters by directory and name", async () => {
					const result = await call("list_mac_files", { query: "REPORT", limit: 2 });
					assert.deepEqual(result.files, [
						{ fileId: "downloads/Report.png", name: "Report.png", size: 3, mimeType: "image/png", category: "image", modifiedAt: new Date(2000000).toISOString() },
						{ fileId: "desktop/report.pdf", name: "report.pdf", size: 3, mimeType: "application/pdf", category: "document", modifiedAt: new Date(1000000).toISOString() },
					]);
					const limited = await call("list_mac_files", { query: "report", limit: 1 });
					assert.deepEqual(limited.files, result.files.slice(0, 1));
					const desktop = await call("list_mac_files", { directory: "desktop" });
					assert.deepEqual(desktop.files, result.files.slice(1));
				});
				await t.test("reads the listed document with its original bytes and digest", async () => {
					const { files } = await call("list_mac_files", { directory: "desktop", query: "pdf" });
					const file = await call("fetch_mac_file", { fileId: files[0].fileId });
					assert.equal(file.name, "report.pdf");
					assert.equal(file.size, 3);
					assert.equal(file.mimeType, "application/pdf");
					assert.equal(file.contentBase64, "YWJj");
					assert.equal(file.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
				});
				await t.test("repeated allow-dir flags authorize both additional directories", async () => {
					for (const [directory, value] of [["custom-1", "project"], ["custom-2", "work"]]) {
						const { files } = await call("list_mac_files", { directory });
						assert.equal(files.length, 1);
						const file = await call("fetch_mac_file", { fileId: files[0].fileId });
						assert.equal(Buffer.from(file.contentBase64, "base64").toString(), value);
					}
				});
				await t.test("refuses files outside the allowed roots, hidden entries and oversized files", async () => {
					for (const [fileId, errorCode] of [
						["private/report.txt", "access_denied"], ["desktop/../Private/report.txt", "access_denied"],
						["desktop/outside.txt", "access_denied"], ["desktop/.hidden", "access_denied"],
						["desktop/large.bin", "file_too_large"], ["desktop/missing.pdf", "file_not_found"],
					]) {
						const failure = await call("fetch_mac_file", { fileId }, true);
						assert.equal(failure.errorCode, errorCode, fileId);
						assert.equal(failure.contentBase64, undefined);
					}
				});
				await t.test("requires a bearer token for file calls", async () => {
					for (const [name, args] of [["list_mac_files", {}], ["fetch_mac_file", { fileId: "desktop/report.pdf" }]]) {
						const res = await fetch(mcpUrl, { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
							body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }) });
						assert.equal(res.status, 401);
						assert.equal((await res.json()).error.code, -32001);
					}
				});
				await t.test("audits completed and refused file calls without logging file contents", async () => {
					await call("fetch_mac_file", { fileId: "desktop/report.pdf" });
					await call("fetch_mac_file", { fileId: "desktop/.hidden" }, true);
					const audit = readFileSync(log, "utf8");
					const records = audit.trim().split("\n").map((line) => JSON.parse(line));
					for (const ok of [true, false]) {
						assert.ok(records.some((r) => r.event === "mcp_tool_called" && r.tool === "fetch_mac_file" && r.ok === ok));
					}
					assert.ok(!audit.includes("YWJj") && !audit.includes(token));
				});
			} finally {
				await client.close();
			}
		} finally {
			service.kill();
			await exited;
		}
	} finally {
		await new Promise<void>((resolve) => daemon.close(() => resolve()));
		rmSync(home, { recursive: true, force: true });
	}
});
