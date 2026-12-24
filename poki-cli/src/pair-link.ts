// Terminal QR code rendering uses uqr 0.1.3 (https://github.com/unjs/uqr),
// licensed under the MIT License (Copyright Project Nayuki; Copyright 2023 Anthony Fu).
// Full license text is retained in THIRD_PARTY_NOTICES.md and third_party/LICENSE.uqr.

import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { renderUnicodeCompact } from "uqr";
import { detectLanIpv4Address } from "./bonjour.ts";

export const POKI_PAIR_MAC_SCHEME = "poki";
export const POKI_PAIR_MAC_HOST = "pair-mac";
const DEFAULT_HTTP_PORT = 47210;
const SERVER_INFO_FILENAME = "server-info.json";
const MAX_MAC_NAME_LENGTH = 80;

export interface ActiveServerInfo {
	version: 1;
	instanceId: string;
	pid: number;
	host: string;
	advertisedHost: string;
	port: number;
	macName: string;
	startedAt: string;
}

export interface MacPairingLinkInput {
	baseUrl: string;
	code: string;
	macName?: string;
}

export interface PairingServerTargetOptions {
	authDir: string;
	url?: string;
	host?: string;
	port?: number;
	macName?: string;
}

export interface PairingServerTarget {
	baseUrl: string;
	macName: string;
}

function sanitizeDisplayName(raw: string | undefined): string {
	if (!raw) return "";
	return raw
		.replace(/[\x00-\x1f\x7f]+/g, " ")
		.replace(/\s+/g, " ")
		.trim()
		.slice(0, MAX_MAC_NAME_LENGTH);
}

export function detectMacDisplayName(): string {
	try {
		const computerName = execFileSync("scutil", ["--get", "ComputerName"], {
			encoding: "utf8",
			stdio: ["ignore", "pipe", "ignore"],
			timeout: 1_500,
		});
		const cleaned = sanitizeDisplayName(computerName);
		if (cleaned) return cleaned;
	} catch {}

	const hostFallback = sanitizeDisplayName(os.hostname().replace(/\.local$/i, ""));
	return hostFallback || "Mac";
}

export function normalizePairBaseUrl(rawUrl: string): string {
	const trimmed = rawUrl.trim();
	if (!trimmed) {
		throw new Error("Invalid Mac server URL: value must not be empty.");
	}
	if (/[\x00-\x1f\x7f\s]/.test(trimmed)) {
		throw new Error("Invalid Mac server URL: control characters and whitespace are not allowed.");
	}

	let parsed: URL;
	try {
		parsed = new URL(trimmed);
	} catch {
		throw new Error(`Invalid Mac server URL '${trimmed}'.`);
	}

	const protocol = parsed.protocol.toLowerCase();
	if (protocol !== "http:" && protocol !== "https:") {
		throw new Error(`Invalid Mac server URL '${trimmed}': only http and https are allowed.`);
	}
	if (!parsed.hostname) {
		throw new Error(`Invalid Mac server URL '${trimmed}': missing host.`);
	}
	if (parsed.username || parsed.password) {
		throw new Error("Invalid Mac server URL: embedded credentials are not allowed.");
	}
	if (parsed.search || parsed.hash) {
		throw new Error("Invalid Mac server URL: query parameters and fragments are not allowed.");
	}
	if (parsed.port) {
		const portNum = Number(parsed.port);
		if (!Number.isInteger(portNum) || portNum < 1 || portNum > 65535) {
			throw new Error(`Invalid Mac server URL '${trimmed}': port must be between 1 and 65535.`);
		}
	}

	let pathname = parsed.pathname;
	while (pathname.length > 1 && pathname.endsWith("/")) {
		pathname = pathname.slice(0, -1);
	}
	if (pathname === "/") {
		pathname = "";
	}
	return `${protocol}//${parsed.host}${pathname}`;
}

export function buildMacPairingLink(input: MacPairingLinkInput): string {
	const baseUrl = normalizePairBaseUrl(input.baseUrl);
	const code = input.code.trim();
	if (!code || /[\x00-\x1f\x7f\s]/.test(code)) {
		throw new Error("Invalid pairing code for Poki pairing link.");
	}
	const macName = sanitizeDisplayName(input.macName);
	// Use encodeURIComponent instead of URLSearchParams so spaces become %20 (iOS URLComponents does not decode '+' as space).
	const parts = [`url=${encodeURIComponent(baseUrl)}`, `code=${encodeURIComponent(code)}`];
	if (macName) {
		parts.push(`name=${encodeURIComponent(macName)}`);
	}
	return `${POKI_PAIR_MAC_SCHEME}://${POKI_PAIR_MAC_HOST}?${parts.join("&")}`;
}

export function renderPairingQrCode(link: string): string {
	return renderUnicodeCompact(link, { ecc: "M", border: 2 });
}

function isProcessAlive(pid: number): boolean {
	if (!Number.isInteger(pid) || pid <= 0) return false;
	try {
		process.kill(pid, 0);
		return true;
	} catch {
		return false;
	}
}

function serverInfoPath(authDir: string): string {
	return path.join(authDir, SERVER_INFO_FILENAME);
}

export function writeActiveServerInfo(authDir: string, info: ActiveServerInfo): void {
	mkdirSync(authDir, { recursive: true, mode: 0o700 });
	chmodSync(authDir, 0o700);
	const targetPath = serverInfoPath(authDir);
	const tmpPath = path.join(authDir, `.${SERVER_INFO_FILENAME}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`);
	writeFileSync(tmpPath, `${JSON.stringify(info, null, 2)}\n`, { encoding: "utf8", mode: 0o600 });
	chmodSync(tmpPath, 0o600);
	renameSync(tmpPath, targetPath);
	chmodSync(targetPath, 0o600);
}

export function readActiveServerInfo(authDir: string): ActiveServerInfo | null {
	const targetPath = serverInfoPath(authDir);
	if (!existsSync(targetPath)) return null;
	try {
		const raw = readFileSync(targetPath, "utf8").trim();
		if (!raw) return null;
		const parsed = JSON.parse(raw) as Partial<ActiveServerInfo>;
		if (
			parsed.version !== 1 ||
			typeof parsed.instanceId !== "string" ||
			typeof parsed.pid !== "number" ||
			typeof parsed.advertisedHost !== "string" ||
			typeof parsed.port !== "number" ||
			!Number.isInteger(parsed.port) ||
			parsed.port < 1 ||
			parsed.port > 65535
		) {
			return null;
		}
		if (!isProcessAlive(parsed.pid)) {
			return null;
		}
		return {
			version: 1,
			instanceId: parsed.instanceId,
			pid: parsed.pid,
			host: typeof parsed.host === "string" ? parsed.host : parsed.advertisedHost,
			advertisedHost: parsed.advertisedHost,
			port: parsed.port,
			macName: sanitizeDisplayName(parsed.macName) || detectMacDisplayName(),
			startedAt: typeof parsed.startedAt === "string" ? parsed.startedAt : "",
		};
	} catch {
		return null;
	}
}

export function clearActiveServerInfo(authDir: string, instanceId: string): void {
	const targetPath = serverInfoPath(authDir);
	if (!existsSync(targetPath)) return;
	try {
		const parsed = JSON.parse(readFileSync(targetPath, "utf8")) as Partial<ActiveServerInfo>;
		if (parsed.instanceId === instanceId) {
			rmSync(targetPath, { force: true });
		}
	} catch {}
}

export function resolvePairingServerTarget(options: PairingServerTargetOptions): PairingServerTarget {
	const active = readActiveServerInfo(options.authDir);
	const macName = sanitizeDisplayName(options.macName) || active?.macName || detectMacDisplayName();

	if (options.url !== undefined) {
		return {
			baseUrl: normalizePairBaseUrl(options.url),
			macName,
		};
	}

	const hostRaw = options.host?.trim() || active?.advertisedHost || detectLanIpv4Address();
	const port = options.port ?? active?.port ?? DEFAULT_HTTP_PORT;
	if (!Number.isInteger(port) || port < 1 || port > 65535) {
		throw new Error(`Invalid port '${port}': must be between 1 and 65535.`);
	}
	const formattedHost = hostRaw.includes(":") && !hostRaw.startsWith("[") ? `[${hostRaw}]` : hostRaw;
	return {
		baseUrl: normalizePairBaseUrl(`http://${formattedHost}:${port}`),
		macName,
	};
}
