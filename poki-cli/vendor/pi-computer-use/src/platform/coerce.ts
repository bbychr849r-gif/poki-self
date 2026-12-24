// Source: https://github.com/injaneity/pi-computer-use (main@67e9e2f77643f84605b738a3198048a88e92190e)
// License: MIT (Copyright (c) 2026 Zane Chee)

export function toBoolean(value: unknown): boolean {
	return value === true || value === "true" || value === 1;
}

export function toFiniteNumber(value: unknown, fallback: number): number {
	if (typeof value === "number" && Number.isFinite(value)) return value;
	if (typeof value === "string") {
		const parsed = Number(value);
		if (Number.isFinite(parsed)) return parsed;
	}
	return fallback;
}

export function toOptionalString(value: unknown): string | undefined {
	return typeof value === "string" && value.length > 0 ? value : undefined;
}
