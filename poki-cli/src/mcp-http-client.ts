import { Client, StreamableHTTPClientTransport } from "@modelcontextprotocol/client";
import type { TransferQuoteRequest, TransferQuoteResult } from "./types.ts";

export interface HttpPairingResponse {
	statusCode: number;
	ok: boolean;
	token?: string;
	tokenId?: string;
	label?: string;
	createdAt?: string;
	mcpPath?: string;
	errorCode?: string;
	errorMessage?: string;
}

export async function exchangePairingCodeOverHttp(
	baseUrl: string,
	code: string,
	label?: string,
): Promise<HttpPairingResponse> {
	const url = new URL("/pair/exchange", baseUrl);
	const res = await fetch(url, {
		method: "POST",
		headers: {
			"Content-Type": "application/json",
		},
		body: JSON.stringify({ code, label }),
	});
	const body = (await res.json().catch(() => ({}))) as Partial<HttpPairingResponse>;
	return {
		statusCode: res.status,
		ok: Boolean(res.ok && body.ok),
		token: body.token,
		tokenId: body.tokenId,
		label: body.label,
		createdAt: body.createdAt,
		mcpPath: body.mcpPath,
		errorCode: body.errorCode,
		errorMessage: body.errorMessage,
	};
}

export interface PokiMcpClientToolCallOutcome {
	toolResult: TransferQuoteResult;
	isError: boolean;
	clientSentAtMs: number;
	httpReceivedAtMs: number | null;
	clientToFirstActionStartMs: number;
	clientTotalMs: number;
}

export interface PokiMcpHttpClient {
	listTools(): Promise<Array<{ name: string; description?: string }>>;
	callTransferLatestQuote(args: Omit<TransferQuoteRequest, "clientSentAtMs">): Promise<PokiMcpClientToolCallOutcome>;
	close(): Promise<void>;
}

export async function connectPokiMcpHttpClient(options: {
	mcpUrl: string;
	token: string;
	clientName?: string;
	clientVersion?: string;
}): Promise<PokiMcpHttpClient> {
	const client = new Client({
		name: options.clientName ?? "poki-cli-mcp-client",
		version: options.clientVersion ?? "0.1.0",
	});
	const transport = new StreamableHTTPClientTransport(new URL(options.mcpUrl), {
		authProvider: {
			token: async () => options.token,
		},
	});
	await client.connect(transport);

	return {
		async listTools() {
			const result = await client.listTools();
			return result.tools.map((tool) => ({
				name: tool.name,
				description: tool.description,
			}));
		},

		async callTransferLatestQuote(args) {
			const clientSentAtMs = Date.now();
			const t0 = performance.now();
			const response = await client.callTool({
				name: "transfer_latest_quote",
				arguments: args as Record<string, unknown>,
			});
			const clientTotalMs = +(performance.now() - t0).toFixed(2);

			const content = Array.isArray(response.content) ? response.content : [];
			const firstTextBlock = content.find(
				(block): block is { type: "text"; text: string } =>
					typeof block === "object" &&
					block !== null &&
					"type" in block &&
					block.type === "text" &&
					"text" in block &&
					typeof block.text === "string",
			);
			if (!firstTextBlock) {
				throw new Error("MCP tool response did not contain a JSON text payload.");
			}

			const toolResult = JSON.parse(firstTextBlock.text) as TransferQuoteResult;
			const meta =
				response._meta && typeof response._meta === "object"
					? (response._meta as Record<string, unknown>)
					: undefined;
			const httpReceivedAtMs =
				typeof meta?.httpReceivedAtMs === "number" && Number.isFinite(meta.httpReceivedAtMs)
					? meta.httpReceivedAtMs
					: null;
			const networkToServerMs =
				httpReceivedAtMs !== null ? Math.max(0, +(httpReceivedAtMs - clientSentAtMs).toFixed(2)) : 0;
			const clientToFirstActionStartMs = +(
				networkToServerMs + toolResult.timings.commandToFirstActionStartMs
			).toFixed(2);

			return {
				toolResult,
				isError: Boolean(response.isError),
				clientSentAtMs,
				httpReceivedAtMs,
				clientToFirstActionStartMs,
				clientTotalMs,
			};
		},

		async close() {
			await client.close();
		},
	};
}
