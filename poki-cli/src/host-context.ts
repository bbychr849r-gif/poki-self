import { setComputerUseRuntimeOverrides } from "../vendor/pi-computer-use/src/config.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import type { ExecutionMode } from "./types.ts";

export function createStandaloneContext(cwd = process.cwd()): ExtensionContext {
	return {
		cwd,
		hasUI: false,
		ui: {
			notify: () => {},
			select: async () => "Cancel",
		},
		sessionManager: {
			getBranch: () => [],
		},
	};
}

export function applyExecutionMode(mode: ExecutionMode): void {
	if (mode === "demo") {
		setComputerUseRuntimeOverrides({
			browser_use: false,
			headless: false,
			cursor_overlay: true,
			activity_glow: false,
		});
		return;
	}
	setComputerUseRuntimeOverrides({
		browser_use: false,
		headless: true,
		cursor_overlay: false,
		activity_glow: false,
	});
}
