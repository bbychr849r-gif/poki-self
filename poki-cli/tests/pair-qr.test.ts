import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { AuthStore } from "../src/auth-store.ts";
import { startPokiDaemon, type PokiDaemonHandle } from "../src/daemon.ts";
import { POKI_CLI_ROOT } from "../src/demo-mail-viewer.ts";
import { startPokiMcpHttpServer, type PokiMcpHttpServerHandle } from "../src/mcp-http-server.ts";

const CLI_PATH = path.join(POKI_CLI_ROOT, "src", "cli.ts");

function runCli(args: string[]): string {
	return execFileSync(process.execPath, [CLI_PATH, ...args], {
		cwd: POKI_CLI_ROOT,
		encoding: "utf8",
	});
}

function decodeTerminalQrWithCoreImage(qrText: string, workDir: string): string {
	const lines = qrText
		.split(/\r?\n/)
		.filter((line) => line.length > 0 && /^[\u2588\u2580\u2584 ]+$/.test(line));
	assert.ok(lines.length >= 10, `Expected compact Unicode QR rows, got ${lines.length}`);
	const width = lines[0]!.length;
	for (const line of lines) {
		assert.equal(line.length, width, "Every QR row must have uniform width");
	}

	const moduleRows: boolean[][] = [];
	for (const line of lines) {
		const topRow: boolean[] = [];
		const bottomRow: boolean[] = [];
		for (const ch of line) {
			if (ch === "\u2588") {
				topRow.push(false);
				bottomRow.push(false);
			} else if (ch === "\u2580") {
				topRow.push(false);
				bottomRow.push(true);
			} else if (ch === "\u2584") {
				topRow.push(true);
				bottomRow.push(false);
			} else {
				topRow.push(true);
				bottomRow.push(true);
			}
		}
		moduleRows.push(topRow, bottomRow);
	}
	if (moduleRows.length > width) {
		moduleRows.pop();
	}
	const height = moduleRows.length;
	const scale = 8;
	const pad = 4;
	const imgW = (width + pad * 2) * scale;
	const imgH = (height + pad * 2) * scale;
	const rowStride = Math.ceil((imgW * 3) / 4) * 4;
	const pixelBytes = rowStride * imgH;
	const bmp = Buffer.alloc(54 + pixelBytes);
	bmp.write("BM", 0, "ascii");
	bmp.writeUInt32LE(54 + pixelBytes, 2);
	bmp.writeUInt32LE(54, 10);
	bmp.writeUInt32LE(40, 14);
	bmp.writeInt32LE(imgW, 18);
	bmp.writeInt32LE(-imgH, 22);
	bmp.writeUInt16LE(1, 26);
	bmp.writeUInt16LE(24, 28);
	bmp.writeUInt32LE(pixelBytes, 34);
	bmp.fill(255, 54);

	for (let y = 0; y < height; y += 1) {
		const row = moduleRows[y]!;
		for (let x = 0; x < width; x += 1) {
			const color = row[x] ? 0 : 255;
			for (let dy = 0; dy < scale; dy += 1) {
				const py = (y + pad) * scale + dy;
				const base = 54 + py * rowStride + (x + pad) * scale * 3;
				bmp.fill(color, base, base + scale * 3);
			}
		}
	}

	const bmpPath = path.join(workDir, "qr-scan.bmp");
	writeFileSync(bmpPath, bmp);

	const decoded = execFileSync(
		"osascript",
		[
			"-l",
			"JavaScript",
			"-e",
			`
			ObjC.import("CoreImage");
			const url = $.NSURL.fileURLWithPath(${JSON.stringify(bmpPath)});
			const img = $.CIImage.imageWithContentsOfURL(url);
			const ctx = $.CIContext.contextWithOptions($({}));
			const detector = $.CIDetector.detectorOfTypeContextOptions(
				$.CIDetectorTypeQRCode,
				ctx,
				$({ CIDetectorAccuracy: $.CIDetectorAccuracyHigh })
			);
			const features = detector.featuresInImage(img);
			features.count > 0 ? ObjC.unwrap(features.objectAtIndex(0).messageString) : "";
			`,
		],
		{ encoding: "utf8" },
	).trim();

	assert.ok(decoded.length > 0, "Apple CoreImage QR detector failed to decode terminal QR output");
	return decoded;
}

test("pair create renders a scannable poki://pair-mac QR code and link that pairs once with macName", async () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-pair-qr-"));
	const socketPath = path.join(tempDir, "daemon.sock");
	const authDir = path.join(tempDir, "auth");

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
			macName: "Studio Demo Mac",
		});

		const terminalOutput = runCli(["pair", "create", "--auth-dir", authDir, "--label", "Demo iPhone"]);
		const linkMatch = terminalOutput.match(/poki:\/\/pair-mac\?[^\s]+/);
		assert.ok(linkMatch, `Expected poki://pair-mac link in terminal output:\n${terminalOutput}`);
		const printedLink = linkMatch[0];

		const decodedLink = decodeTerminalQrWithCoreImage(terminalOutput, tempDir);
		assert.equal(decodedLink, printedLink);
		assert.equal(
			decodedLink.includes("+"),
			false,
			`Mac name must be percent-encoded with %20 rather than '+' for iOS URLComponents: ${decodedLink}`,
		);

		const parsed = new URL(decodedLink);
		assert.equal(parsed.protocol, "poki:");
		assert.equal(parsed.hostname, "pair-mac");
		assert.equal(parsed.searchParams.get("url"), `http://127.0.0.1:${httpServer.port}`);
		assert.equal(parsed.searchParams.get("name"), "Studio Demo Mac");
		const code = parsed.searchParams.get("code");
		assert.ok(code && /^[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$/.test(code), `Unexpected code: ${code}`);

		const baseUrl = parsed.searchParams.get("url")!;
		const firstRes = await fetch(`${baseUrl}/pair/exchange`, {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify({ code, label: "iPhone" }),
		});
		assert.equal(firstRes.status, 200);
		const firstJson = (await firstRes.json()) as Record<string, unknown>;
		assert.equal(firstJson.ok, true);
		assert.equal(firstJson.macName, "Studio Demo Mac");
		assert.equal(typeof firstJson.token, "string");

		const secondRes = await fetch(`${baseUrl}/pair/exchange`, {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify({ code, label: "Second iPhone" }),
		});
		assert.equal(secondRes.status, 401);
		const secondJson = (await secondRes.json()) as Record<string, unknown>;
		assert.equal(secondJson.ok, false);
		assert.equal(secondJson.errorCode, "code_already_used");
		assert.equal(new AuthStore({ authDir }).listTokens().length, 1);

		const jsonOutput = runCli([
			"pair",
			"create",
			"--auth-dir",
			authDir,
			"--url",
			"http://192.168.1.55:47210/",
			"--name",
			"Office Mac",
			"--json",
		]);
		const payload = JSON.parse(jsonOutput) as Record<string, unknown>;
		assert.equal(payload.baseUrl, "http://192.168.1.55:47210");
		assert.equal(payload.macName, "Office Mac");
		assert.equal(typeof payload.link, "string");
		assert.equal(typeof payload.qr, "string");
		assert.equal(decodeTerminalQrWithCoreImage(String(payload.qr), tempDir), payload.link);
	} finally {
		await httpServer?.close();
		await daemon?.close();
		rmSync(tempDir, { recursive: true, force: true });
	}
});

test("pair create rejects invalid explicit --url overrides without issuing a link", () => {
	const tempDir = mkdtempSync(path.join(os.tmpdir(), "poki-cli-pair-badurl-"));
	const authDir = path.join(tempDir, "auth");

	try {
		for (const badUrl of [
			"ftp://192.168.1.10:47210",
			"http://user:pass@192.168.1.10:47210",
			"http://192.168.1.10:47210?extra=1",
			"http://192.168.1.10:0",
			"not-a-url",
		]) {
			assert.throws(
				() => runCli(["pair", "create", "--auth-dir", authDir, "--url", badUrl]),
				/Invalid/i,
				`Expected pair create to reject --url ${badUrl}`,
			);
		}
	} finally {
		rmSync(tempDir, { recursive: true, force: true });
	}
});
