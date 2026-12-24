import { createHash } from "node:crypto";
import type { QuoteRow } from "./types.ts";

export interface OutlineNodeLike {
	role?: string;
	subrole?: string;
	title?: string;
	description?: string;
	value?: string;
	identifier?: string;
	children?: OutlineNodeLike[];
}

export function extractTextFromOutline(root: OutlineNodeLike | undefined): string {
	const chunks: string[] = [];
	const walk = (node: OutlineNodeLike | undefined): void => {
		if (!node) return;
		for (const field of [node.title, node.description, node.value]) {
			if (typeof field === "string" && field.trim().length > 0) {
				chunks.push(field);
			}
		}
		for (const child of node.children ?? []) {
			walk(child);
		}
	};
	walk(root);
	return chunks.join("\n");
}

export function parseQuoteRow(text: string): QuoteRow | null {
	const ref = text.match(/Reference:\s*(QT-\d+)/)?.[1]?.trim();
	const vendor = text.match(/Vendor:\s*([^\r\n]+)/)?.[1]?.trim();
	const item = text.match(/Item:\s*([^\r\n]+)/)?.[1]?.trim();
	const amount = text.match(/Quote Amount:\s*USD\s*([0-9]+(?:\.[0-9]+)?)/)?.[1]?.trim();
	if (!ref || !vendor || !item || !amount) {
		return null;
	}
	return { ref, vendor, item, amount };
}

export function computeOutlineFingerprint(root: OutlineNodeLike | undefined, windowTitle: string): string {
	const tokens: string[] = [`title:${windowTitle.trim()}`];
	const walk = (node: OutlineNodeLike | undefined): void => {
		if (!node) return;
		tokens.push(
			[
				node.role ?? "",
				node.subrole ?? "",
				node.identifier ?? "",
				node.title ?? "",
				node.description ?? "",
				node.value ?? "",
			].join("|"),
		);
		for (const child of node.children ?? []) {
			walk(child);
		}
	};
	walk(root);
	return createHash("sha256").update(tokens.join("\n")).digest("hex");
}
