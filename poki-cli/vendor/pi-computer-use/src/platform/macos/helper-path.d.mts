// Source: https://github.com/injaneity/pi-computer-use (main@67e9e2f77643f84605b738a3198048a88e92190e)
// License: MIT (Copyright (c) 2026 Zane Chee)

export interface MacosHelperPathOptions {
	env?: NodeJS.ProcessEnv;
	homeDir?: string;
	systemHelperAppPath?: string;
	fileExists?: (filePath: string) => boolean;
	directoryIsWritable?: (directoryPath: string) => boolean;
}

export function resolveMacosHelperAppPath(options?: MacosHelperPathOptions): string;
