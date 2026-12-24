import { createHash } from "node:crypto";
import { constants, lstatSync, realpathSync, type Stats } from "node:fs";
import { open, readdir, stat } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";

const mimeTypes = new Map(Object.entries({
	png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", webp: "image/webp",
	heic: "image/heic", heif: "image/heif", avif: "image/avif", tiff: "image/tiff", svg: "image/svg+xml",
	pdf: "application/pdf", txt: "text/plain", md: "text/markdown", csv: "text/csv", rtf: "application/rtf",
	doc: "application/msword", docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
	xls: "application/vnd.ms-excel", xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
	ppt: "application/vnd.ms-powerpoint", pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
	pages: "application/vnd.apple.pages", numbers: "application/vnd.apple.numbers", key: "application/vnd.apple.keynote",
	mp4: "video/mp4", mov: "video/quicktime", mp3: "audio/mpeg", zip: "application/zip",
}));

const failureMessages = {
	access_denied: "This path is not shared.",
	file_not_found: "The file could not be found.",
	file_too_large: "The file exceeds the transfer limit.",
	file_changed: "The file changed during the transfer. Try again.",
	read_failed: "The file could not be read.",
};

class FileError extends Error {
	readonly code: keyof typeof failureMessages;

	constructor(code: keyof typeof failureMessages) {
		super(failureMessages[code]);
		this.code = code;
	}
}

export function fileFailure(error: unknown) {
	const code = error instanceof FileError ? error.code : systemError(error);
	return { ok: false, errorCode: code, errorMessage: failureMessages[code] };
}

function systemError(error: unknown): keyof typeof failureMessages {
	switch ((error as NodeJS.ErrnoException)?.code) {
		case "ENOENT": case "ENOTDIR": return "file_not_found";
		case "EACCES": case "EPERM": case "ELOOP": return "access_denied";
		default: return "read_failed";
	}
}

function metadata(fileId: string, info: Stats) {
	const name = path.basename(fileId);
	const mimeType = mimeTypes.get(path.extname(name).slice(1).toLowerCase()) ?? "application/octet-stream";
	const category = mimeType.startsWith("image/") ? "image"
		: mimeType.startsWith("text/") || /^application\/(pdf|rtf|msword|vnd\.)/.test(mimeType) ? "document" : "other";
	return { fileId, name, size: info.size, mimeType, category, modifiedAt: info.mtime.toISOString() };
}

function checkedPath(root: string, relative: string) {
	const candidate = path.join(root, relative);
	const actual = realpathSync.native(candidate);
	if (actual !== candidate) throw new FileError("access_denied");
	return actual;
}

export class MacFiles {
	private readonly roots = new Map<string, string>();
	private readonly maxBytes: number;

	constructor(extraDirs: string[] = [], maxBytes = 25 * 1024 * 1024) {
		if (!Number.isSafeInteger(maxBytes) || maxBytes < 1 || maxBytes > 128 * 1024 * 1024) {
			throw new Error("The file size limit must be between 1 and 134217728 bytes.");
		}
		this.maxBytes = maxBytes;
		const home = realpathSync.native(homedir());
		this.roots.set("desktop", path.join(home, "Desktop"));
		this.roots.set("downloads", path.join(home, "Downloads"));
		for (const [index, dir] of extraDirs.entries()) {
			if (!dir || dir.split(path.sep).some((part) => part.startsWith(".") && part !== ".")) {
				throw new Error("A shared directory must have a visible path without parent segments.");
			}
			const requested = path.resolve(dir);
			const root = realpathSync.native(requested);
			if (root === path.parse(root).root || root.split(path.sep).some((part) => part.startsWith(".")) ||
				!lstatSync(requested).isDirectory()) {
				throw new Error("Choose a visible directory to share.");
			}
			this.roots.set(`custom-${index + 1}`, root);
		}
	}

	async list({ directory, query = "", limit = 50 }: { directory?: string; query?: string; limit?: number }) {
		if (directory !== undefined && !this.roots.has(directory)) throw new FileError("access_denied");
		const files: ReturnType<typeof metadata>[] = [];
		const search = query.toLowerCase();
		const newestFirst = (a: typeof files[number], b: typeof files[number]) =>
			b.modifiedAt.localeCompare(a.modifiedAt) || a.fileId.localeCompare(b.fileId);
		for (const [id, root] of this.roots) {
			if (directory !== undefined && directory !== id) continue;
			const pending = [""];
			while (pending.length) {
				const relativeDir = pending.pop()!;
				try {
					const folder = checkedPath(root, relativeDir);
					for (const entry of await readdir(folder, { withFileTypes: true })) {
						if (entry.name.startsWith(".")) continue;
						const relative = path.join(relativeDir, entry.name);
						if (entry.isDirectory()) {
							pending.push(relative);
						} else if (entry.isFile() && entry.name.toLowerCase().includes(search)) {
							try {
								const info = await stat(checkedPath(root, relative));
								if (!info.isFile() || info.size > this.maxBytes) continue;
								files.push(metadata(`${id}/${relative}`, info));
								if (files.length >= limit * 2) files.sort(newestFirst).splice(limit);
							} catch (error) {
								if (fileFailure(error).errorCode === "read_failed") throw error;
							}
						}
					}
				} catch (error) {
					const code = fileFailure(error).errorCode;
					if (code === "file_not_found" || (code === "access_denied" && (relativeDir || !directory))) continue;
					throw error;
				}
			}
		}
		return { ok: true, files: files.sort(newestFirst).slice(0, limit) };
	}

	async fetch(fileId: string) {
		const [id, ...parts] = fileId.split("/");
		const root = this.roots.get(id);
		if (!root || !parts.length || parts.some((part) => !part || part.startsWith(".") || part.includes("\0"))) {
			throw new FileError("access_denied");
		}
		const relative = parts.join("/");
		const actual = checkedPath(root, relative);
		if (!(await stat(actual)).isFile()) throw new FileError("access_denied");
		const file = await open(actual, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
		try {
			const info = await file.stat();
			const current = await stat(checkedPath(root, relative));
			if (!info.isFile() || current.dev !== info.dev || current.ino !== info.ino) throw new FileError("access_denied");
			if (info.size > this.maxBytes) throw new FileError("file_too_large");
			const bytes = Buffer.alloc(info.size);
			let offset = 0;
			while (offset < bytes.length) {
				const { bytesRead } = await file.read(bytes, offset, bytes.length - offset, offset);
				if (!bytesRead) throw new FileError("file_changed");
				offset += bytesRead;
			}
			const after = await file.stat();
			if (info.size !== after.size || info.mtimeMs !== after.mtimeMs) throw new FileError("file_changed");
			return { ok: true, ...metadata(fileId, info), sha256: createHash("sha256").update(bytes).digest("hex"),
				contentBase64: bytes.toString("base64") };
		} finally {
			await file.close();
		}
	}
}
