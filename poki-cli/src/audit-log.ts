import { appendFileSync, mkdirSync } from "node:fs";
import path from "node:path";

export type AuditEvent =
	| {
			event: "server_started";
			host: string;
			port: number;
			mcpPath: string;
			bonjourServiceType: string | null;
			bonjourServiceName: string | null;
	  }
	| {
			event: "server_stopped";
			port: number;
	  }
	| {
			event: "auth_rejected";
			method: string;
			path: string;
			remoteAddress: string;
			reason: "missing_header" | "malformed_header" | "unknown_token" | "revoked_token" | "invalid_secret";
			tokenId?: string;
	  }
	| {
			event: "origin_rejected";
			method: string;
			path: string;
			remoteAddress: string;
	  }
	| {
			event: "pair_rejected";
			remoteAddress: string;
			reason: "missing_code" | "invalid_code" | "expired_code" | "code_already_used" | "rate_limited" | "invalid_body";
	  }
	| {
			event: "pair_succeeded";
			remoteAddress: string;
			tokenId: string;
			label: string;
	  }
	| {
			event: "mcp_tool_called";
			tokenId: string;
			tool: string;
			ok: boolean;
			durationMs: number;
	  };

export type AuditRecord = AuditEvent & { ts: string };

export interface AuditLogger {
	log(event: AuditEvent): void;
}

export function createAuditLogger(options?: {
	logFilePath?: string;
	sink?: (record: AuditRecord) => void;
	writeToStderr?: boolean;
}): AuditLogger {
	const logFilePath = options?.logFilePath ? path.resolve(options.logFilePath) : undefined;
	if (logFilePath) {
		mkdirSync(path.dirname(logFilePath), { recursive: true, mode: 0o700 });
	}

	return {
		log(event: AuditEvent): void {
			const record: AuditRecord = {
				ts: new Date().toISOString(),
				...event,
			};
			const line = `${JSON.stringify(record)}\n`;
			if (logFilePath) {
				appendFileSync(logFilePath, line, { encoding: "utf8", mode: 0o600 });
			}
			if (options?.writeToStderr) {
				process.stderr.write(line);
			}
			options?.sink?.(record);
		},
	};
}
