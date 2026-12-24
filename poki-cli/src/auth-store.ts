import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import {
	chmodSync,
	closeSync,
	existsSync,
	mkdirSync,
	openSync,
	readFileSync,
	renameSync,
	rmSync,
	statSync,
	writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";

export const DEFAULT_AUTH_DIR = path.join(os.homedir(), ".config", "poki-cli", "auth");
export const DEFAULT_PAIRING_CODE_TTL_SECONDS = 300;

const PAIRING_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
const PAIRING_CODE_LENGTH = 12;
const TOKEN_PREFIX = "poki_";
const TOKEN_ID_RE = /^[0-9a-f]{16}$/;
const TOKEN_SECRET_RE = /^[A-Za-z0-9_-]{32,128}$/;

export interface StoredTokenRecord {
	id: string;
	label: string;
	saltHex: string;
	secretHashHex: string;
	createdAt: string;
	revokedAt: string | null;
}

export interface StoredPairingCodeRecord {
	id: string;
	label: string;
	saltHex: string;
	codeHashHex: string;
	createdAt: string;
	expiresAt: string;
	usedAt: string | null;
}

export interface TokenSummary {
	id: string;
	label: string;
	status: "active" | "revoked";
	createdAt: string;
	revokedAt: string | null;
}

export interface CreatedPairingCode {
	id: string;
	code: string;
	label: string;
	createdAt: string;
	expiresAt: string;
}

export type BearerAuthDecision =
	| { ok: true; tokenId: string; label: string }
	| {
			ok: false;
			reason: "missing_header" | "malformed_header" | "unknown_token" | "revoked_token" | "invalid_secret";
			tokenId?: string;
	  };

export type PairingExchangeResult =
	| { ok: true; token: string; tokenId: string; label: string; createdAt: string }
	| { ok: false; reason: "missing_code" | "invalid_code" | "expired_code" | "code_already_used" };

interface TokenFilePayload {
	version: 1;
	tokens: StoredTokenRecord[];
}

interface PairingCodeFilePayload {
	version: 1;
	codes: StoredPairingCodeRecord[];
}

interface CachedTokenState {
	signature: string;
	tokens: StoredTokenRecord[];
}

export function resolveAuthDir(explicit?: string): string {
	return path.resolve(explicit?.trim() || process.env.POKI_CLI_AUTH_DIR?.trim() || DEFAULT_AUTH_DIR);
}

export function normalizePairingCode(raw: string): string {
	return raw.replace(/[\s-]+/g, "").toUpperCase();
}

export function formatPairingCode(normalized: string): string {
	const groups: string[] = [];
	for (let i = 0; i < normalized.length; i += 4) {
		groups.push(normalized.slice(i, i + 4));
	}
	return groups.join("-");
}

function generatePairingCodeString(): string {
	const chars: string[] = [];
	while (chars.length < PAIRING_CODE_LENGTH) {
		const buf = randomBytes(PAIRING_CODE_LENGTH * 2);
		for (const byte of buf) {
			if (byte < 224) {
				chars.push(PAIRING_ALPHABET[byte % PAIRING_ALPHABET.length]!);
				if (chars.length === PAIRING_CODE_LENGTH) break;
			}
		}
	}
	return formatPairingCode(chars.join(""));
}

function hashSecret(saltHex: string, value: string): string {
	return createHash("sha256").update(`${saltHex}:${value}`, "utf8").digest("hex");
}

function constantTimeHexEqual(expectedHex: string, actualHex: string): boolean {
	const a = Buffer.from(expectedHex, "hex");
	const b = Buffer.from(actualHex, "hex");
	if (a.length === 0 || a.length !== b.length) return false;
	return timingSafeEqual(a, b);
}

function parseBearerToken(headerValue: string | string[] | undefined):
	| { ok: true; tokenId: string; rawToken: string }
	| { ok: false; reason: "missing_header" | "malformed_header" } {
	if (headerValue === undefined) {
		return { ok: false, reason: "missing_header" };
	}
	const rawHeader = Array.isArray(headerValue) ? headerValue[0] : headerValue;
	if (!rawHeader || !rawHeader.trim()) {
		return { ok: false, reason: "missing_header" };
	}
	const match = /^Bearer\s+(\S+)$/i.exec(rawHeader.trim());
	if (!match) {
		return { ok: false, reason: "malformed_header" };
	}
	const rawToken = match[1]!;
	if (!rawToken.startsWith(TOKEN_PREFIX)) {
		return { ok: false, reason: "malformed_header" };
	}
	const body = rawToken.slice(TOKEN_PREFIX.length);
	const dotIdx = body.indexOf(".");
	if (dotIdx <= 0) {
		return { ok: false, reason: "malformed_header" };
	}
	const tokenId = body.slice(0, dotIdx);
	const secret = body.slice(dotIdx + 1);
	if (!TOKEN_ID_RE.test(tokenId) || !TOKEN_SECRET_RE.test(secret)) {
		return { ok: false, reason: "malformed_header" };
	}
	return { ok: true, tokenId, rawToken };
}

function ensurePrivateDir(dirPath: string): void {
	mkdirSync(dirPath, { recursive: true, mode: 0o700 });
	chmodSync(dirPath, 0o700);
}

function writePrivateJsonAtomic(filePath: string, payload: unknown): void {
	const dir = path.dirname(filePath);
	ensurePrivateDir(dir);
	const tmpPath = path.join(dir, `.${path.basename(filePath)}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`);
	const serialized = `${JSON.stringify(payload, null, 2)}\n`;
	writeFileSync(tmpPath, serialized, { encoding: "utf8", mode: 0o600 });
	chmodSync(tmpPath, 0o600);
	renameSync(tmpPath, filePath);
	chmodSync(filePath, 0o600);
}

function isProcessAlive(pid: number): boolean {
	try {
		process.kill(pid, 0);
		return true;
	} catch {
		return false;
	}
}

function readLockPid(lockPath: string): number | null {
	try {
		const raw = Number(readFileSync(lockPath, "utf8").trim());
		return Number.isInteger(raw) && raw > 0 ? raw : null;
	} catch {
		return null;
	}
}

function withFileLock<T>(lockPath: string, work: () => T): T {
	ensurePrivateDir(path.dirname(lockPath));
	const deadline = Date.now() + 5_000;
	let fd: number | null = null;
	const waitBuf = new Int32Array(new SharedArrayBuffer(4));

	while (fd === null) {
		try {
			fd = openSync(lockPath, "wx", 0o600);
			writeFileSync(fd, `${process.pid}\n`, "utf8");
		} catch (error) {
			const code = (error as NodeJS.ErrnoException).code;
			if (code !== "EEXIST") throw error;

			try {
				const st = statSync(lockPath);
				const holderPid = readLockPid(lockPath);
				const staleByAge = Date.now() - st.mtimeMs > 10_000;
				const staleByPid = holderPid !== null && !isProcessAlive(holderPid);
				if (staleByAge || staleByPid) {
					rmSync(lockPath, { force: true });
					continue;
				}
			} catch {
				continue;
			}

			if (Date.now() >= deadline) {
				throw new Error(`Timed out waiting for auth store lock at ${lockPath}.`);
			}
			Atomics.wait(waitBuf, 0, 0, 10);
		}
	}

	try {
		return work();
	} finally {
		closeSync(fd);
		rmSync(lockPath, { force: true });
	}
}

export class AuthStore {
	readonly authDir: string;
	readonly tokensPath: string;
	readonly pairingCodesPath: string;
	private readonly lockPath: string;
	private readonly now: () => number;
	private cachedTokens: CachedTokenState | null = null;

	constructor(options?: { authDir?: string; now?: () => number }) {
		this.authDir = resolveAuthDir(options?.authDir);
		this.tokensPath = path.join(this.authDir, "tokens.json");
		this.pairingCodesPath = path.join(this.authDir, "pairing-codes.json");
		this.lockPath = path.join(this.authDir, "auth.lock");
		this.now = options?.now ?? (() => Date.now());
	}

	private readTokensUncached(): StoredTokenRecord[] {
		if (!existsSync(this.tokensPath)) return [];
		const raw = readFileSync(this.tokensPath, "utf8").trim();
		if (!raw) return [];
		const parsed = JSON.parse(raw) as Partial<TokenFilePayload>;
		if (parsed.version !== 1 || !Array.isArray(parsed.tokens)) {
			throw new Error(`Corrupt token store at ${this.tokensPath}.`);
		}
		return parsed.tokens;
	}

	private readTokensFresh(): StoredTokenRecord[] {
		if (!existsSync(this.tokensPath)) {
			this.cachedTokens = null;
			return [];
		}
		const st = statSync(this.tokensPath, { bigint: true });
		const signature = `${st.ino}:${st.mtimeNs}:${st.size}`;
		if (this.cachedTokens && this.cachedTokens.signature === signature) {
			return this.cachedTokens.tokens;
		}
		const tokens = this.readTokensUncached();
		this.cachedTokens = { signature, tokens };
		return tokens;
	}

	private readPairingCodesUncached(): StoredPairingCodeRecord[] {
		if (!existsSync(this.pairingCodesPath)) return [];
		const raw = readFileSync(this.pairingCodesPath, "utf8").trim();
		if (!raw) return [];
		const parsed = JSON.parse(raw) as Partial<PairingCodeFilePayload>;
		if (parsed.version !== 1 || !Array.isArray(parsed.codes)) {
			throw new Error(`Corrupt pairing code store at ${this.pairingCodesPath}.`);
		}
		return parsed.codes;
	}

	private writeTokensLocked(tokens: StoredTokenRecord[]): void {
		writePrivateJsonAtomic(this.tokensPath, { version: 1, tokens } satisfies TokenFilePayload);
		this.cachedTokens = null;
	}

	private writePairingCodesLocked(codes: StoredPairingCodeRecord[]): void {
		writePrivateJsonAtomic(this.pairingCodesPath, { version: 1, codes } satisfies PairingCodeFilePayload);
	}

	createPairingCode(options?: { label?: string; ttlSeconds?: number }): CreatedPairingCode {
		const ttlSeconds = Math.max(10, Math.min(3600, Math.floor(options?.ttlSeconds ?? DEFAULT_PAIRING_CODE_TTL_SECONDS)));
		const label = options?.label?.trim() || "paired-device";

		return withFileLock(this.lockPath, () => {
			const nowMs = this.now();
			const createdAt = new Date(nowMs).toISOString();
			const expiresAt = new Date(nowMs + ttlSeconds * 1000).toISOString();
			const code = generatePairingCodeString();
			const normalized = normalizePairingCode(code);
			const saltHex = randomBytes(16).toString("hex");
			const id = randomBytes(8).toString("hex");
			const record: StoredPairingCodeRecord = {
				id,
				label,
				saltHex,
				codeHashHex: hashSecret(saltHex, normalized),
				createdAt,
				expiresAt,
				usedAt: null,
			};

			const retentionCutoffMs = nowMs - 24 * 60 * 60 * 1000;
			const existing = this.readPairingCodesUncached().filter(
				(entry) => Date.parse(entry.expiresAt) > retentionCutoffMs,
			);
			existing.push(record);
			this.writePairingCodesLocked(existing);

			return { id, code, label, createdAt, expiresAt };
		});
	}

	exchangePairingCode(rawCode: string, clientLabel?: string): PairingExchangeResult {
		const normalized = normalizePairingCode(rawCode ?? "");
		if (!normalized) {
			return { ok: false, reason: "missing_code" };
		}

		return withFileLock(this.lockPath, () => {
			const nowMs = this.now();
			const codes = this.readPairingCodesUncached();
			let matched: StoredPairingCodeRecord | undefined;

			for (const candidate of codes) {
				const expectedHash = hashSecret(candidate.saltHex, normalized);
				if (constantTimeHexEqual(candidate.codeHashHex, expectedHash)) {
					matched = candidate;
					break;
				}
			}

			if (!matched) {
				return { ok: false, reason: "invalid_code" };
			}
			if (matched.usedAt !== null) {
				return { ok: false, reason: "code_already_used" };
			}
			if (nowMs >= Date.parse(matched.expiresAt)) {
				return { ok: false, reason: "expired_code" };
			}

			const nowIso = new Date(nowMs).toISOString();
			matched.usedAt = nowIso;
			this.writePairingCodesLocked(codes);

			const tokenId = randomBytes(8).toString("hex");
			const secret = randomBytes(32).toString("base64url");
			const rawToken = `${TOKEN_PREFIX}${tokenId}.${secret}`;
			const saltHex = randomBytes(16).toString("hex");
			const finalLabel = clientLabel?.trim() || matched.label;

			const tokens = this.readTokensUncached();
			tokens.push({
				id: tokenId,
				label: finalLabel,
				saltHex,
				secretHashHex: hashSecret(saltHex, rawToken),
				createdAt: nowIso,
				revokedAt: null,
			});
			this.writeTokensLocked(tokens);

			return {
				ok: true,
				token: rawToken,
				tokenId,
				label: finalLabel,
				createdAt: nowIso,
			};
		});
	}

	verifyBearerHeader(headerValue: string | string[] | undefined): BearerAuthDecision {
		const parsed = parseBearerToken(headerValue);
		if (!parsed.ok) {
			return parsed;
		}
		const tokens = this.readTokensFresh();
		const record = tokens.find((entry) => entry.id === parsed.tokenId);
		if (!record) {
			return { ok: false, reason: "unknown_token" };
		}
		const computedHash = hashSecret(record.saltHex, parsed.rawToken);
		if (!constantTimeHexEqual(record.secretHashHex, computedHash)) {
			return { ok: false, reason: "invalid_secret", tokenId: record.id };
		}
		if (record.revokedAt !== null) {
			return { ok: false, reason: "revoked_token", tokenId: record.id };
		}
		return { ok: true, tokenId: record.id, label: record.label };
	}

	listTokens(): TokenSummary[] {
		return this.readTokensFresh().map((entry) => ({
			id: entry.id,
			label: entry.label,
			status: entry.revokedAt === null ? "active" : "revoked",
			createdAt: entry.createdAt,
			revokedAt: entry.revokedAt,
		}));
	}

	revokeToken(tokenId: string): { ok: boolean; alreadyRevoked: boolean } {
		const target = tokenId.trim();
		if (!target) return { ok: false, alreadyRevoked: false };

		return withFileLock(this.lockPath, () => {
			const tokens = this.readTokensUncached();
			const record = tokens.find((entry) => entry.id === target);
			if (!record) {
				return { ok: false, alreadyRevoked: false };
			}
			if (record.revokedAt !== null) {
				return { ok: true, alreadyRevoked: true };
			}
			record.revokedAt = new Date(this.now()).toISOString();
			this.writeTokensLocked(tokens);
			return { ok: true, alreadyRevoked: false };
		});
	}

	revokeAllTokens(): number {
		return withFileLock(this.lockPath, () => {
			const tokens = this.readTokensUncached();
			const nowIso = new Date(this.now()).toISOString();
			let count = 0;
			for (const entry of tokens) {
				if (entry.revokedAt === null) {
					entry.revokedAt = nowIso;
					count += 1;
				}
			}
			if (count > 0) {
				this.writeTokensLocked(tokens);
			}
			return count;
		});
	}
}
