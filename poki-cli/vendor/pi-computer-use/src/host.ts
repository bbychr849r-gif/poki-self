// Standalone host types for vendored pi-computer-use runtime (MIT)
// Decouples pi-computer-use/src from the @earendil-works/pi-coding-agent host extension API.

import os from "node:os";
import path from "node:path";

export type ToolContentPart =
	| { type: "text"; text: string }
	| { type: "image"; data: string; mimeType: string };

export interface AgentToolResult<TDetails = unknown> {
	content: ToolContentPart[];
	details: TDetails;
}

export type AgentToolUpdateCallback<TDetails = unknown> = (partial: AgentToolResult<TDetails>) => void;

export interface ExtensionContext {
	cwd: string;
	hasUI: boolean;
	ui: {
		notify(message: string, level?: "info" | "warning" | "error"): void;
		select(prompt: string, options: string[], opts?: { signal?: AbortSignal }): Promise<string | undefined>;
	};
	sessionManager: {
		getBranch(): unknown[];
	};
}

export function getAgentDir(): string {
	return process.env.POKI_CLI_CONFIG_DIR?.trim() || path.join(os.homedir(), ".pi", "agent");
}
