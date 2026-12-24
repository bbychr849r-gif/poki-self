import {
	executeAct,
	executeFind,
	executeObserve,
	getSavedStateMeta,
	invalidateResourceEpoch,
	nativeWindowRequest,
	type UiAction,
} from "../vendor/pi-computer-use/src/bridge.ts";
import type { ExtensionContext } from "../vendor/pi-computer-use/src/host.ts";
import { macosBackend } from "../vendor/pi-computer-use/src/platform/macos/backend.ts";
import { computeOutlineFingerprint, type OutlineNodeLike } from "./email-parser.ts";
import { applyExecutionMode } from "./host-context.ts";
import type {
	BridgeActDetails,
	BridgeFindDetails,
	BridgeObserveDetails,
	CheckedActionRequest,
	CheckedActionResponse,
	ObservedWindowResponse,
} from "./types.ts";

interface TrackedObservation {
	stateId: string;
	resourceKey: string;
	epoch: number;
	pid: number;
	windowId: number;
	windowRef?: string;
	nativeWindowRef?: string;
	windowTitle: string;
	contentHash: string;
}

const MAX_TRACKED_OBSERVATIONS = 128;

export class StateFreshnessGuard {
	private readonly observations = new Map<string, TrackedObservation>();

	clear(): void {
		this.observations.clear();
	}

	async observeWindow(
		params: { bundleId?: string; app?: string; text?: string; root?: string; mode?: "semantic" | "visual" | "fused" },
		ctx: ExtensionContext,
	): Promise<ObservedWindowResponse> {
		applyExecutionMode("background");
		let rootRef = params.root;
		if (!rootRef) {
			const found = await executeFind(
				"guard_find",
				{ bundleId: params.bundleId, app: params.app, text: params.text },
				undefined,
				undefined,
				ctx,
			);
			const win = (found.details as BridgeFindDetails | undefined)?.windows?.[0];
			if (!win?.windowRef) {
				return {
					ok: false,
					errorCode: "target_window_closed",
					errorMessage: "No matching window was found to observe.",
				};
			}
			rootRef = String(win.windowRef);
		}

		let details: BridgeObserveDetails | undefined;
		try {
			const observed = await executeObserve(
				"guard_obs",
				{ root: rootRef, mode: params.mode ?? "semantic" },
				undefined,
				undefined,
				ctx,
			);
			details = observed.details as BridgeObserveDetails | undefined;
		} catch (error) {
			return {
				ok: false,
				errorCode: "target_window_closed",
				errorMessage: error instanceof Error ? error.message : String(error),
			};
		}

		const stateId = String(details?.capture?.stateId ?? "");
		const meta = getSavedStateMeta(stateId);
		if (!stateId || !meta || !meta.target) {
			return {
				ok: false,
				errorCode: "internal_error",
				errorMessage: "Observation did not produce a trackable desktop state.",
			};
		}

		const outlineRoot = details?.outline?.root;
		const windowTitle = String(details?.target?.windowTitle ?? meta.target.windowTitle ?? "");
		const contentHash = computeOutlineFingerprint(outlineRoot, windowTitle);

		this.recordObservation({
			stateId,
			resourceKey: meta.resourceKey,
			epoch: meta.epoch,
			pid: meta.target.pid,
			windowId: meta.target.windowId,
			windowRef: meta.target.windowRef,
			nativeWindowRef: meta.target.nativeWindowRef,
			windowTitle,
			contentHash,
		});

		return {
			ok: true,
			stateId,
			resourceKey: meta.resourceKey,
			epoch: meta.epoch,
			windowRef: meta.target.windowRef,
			windowTitle,
			contentHash,
			outlineRoot,
		};
	}

	async executeCheckedAction(req: CheckedActionRequest, ctx: ExtensionContext): Promise<CheckedActionResponse> {
		const mode = req.mode ?? "background";
		applyExecutionMode(mode);

		try {
			const meta = getSavedStateMeta(req.stateId);
			const tracked = this.observations.get(req.stateId);
			if (!meta || !meta.target) {
				return {
					ok: false,
					verification: "unverified",
					clicksDispatched: 0,
					errorCode: "state_stale",
					errorMessage: `State is stale or unknown ('${req.stateId}'); no click was dispatched.`,
				};
			}

			if (meta.epoch !== meta.currentEpoch) {
				return {
					ok: false,
					verification: "unverified",
					clicksDispatched: 0,
					errorCode: "state_stale",
					errorMessage: `State is stale for ${meta.resourceKey}: expected epoch ${meta.epoch}, current epoch ${meta.currentEpoch}; no click was dispatched.`,
				};
			}

			const roots = await macosBackend.listRoots({ pid: meta.target.pid });
			const liveRoot = roots.find(
				(r) =>
					(meta.target!.windowId > 0 && r.windowId === meta.target!.windowId) ||
					(meta.target!.nativeWindowRef && (r.windowRef === meta.target!.nativeWindowRef || r.rootRef === meta.target!.nativeWindowRef)),
			);
			if (!liveRoot) {
				invalidateResourceEpoch(meta.resourceKey);
				return {
					ok: false,
					verification: "unverified",
					clicksDispatched: 0,
					errorCode: "target_window_closed",
					errorMessage: `Target window '${meta.target.windowTitle}' is closed; no click was dispatched.`,
				};
			}

			if (tracked) {
				const liveLook = await macosBackend.observe({
					target: nativeWindowRequest(meta.target),
					readText: "never",
					includeImage: false,
				});
				const liveHash = computeOutlineFingerprint(
					liveLook.parsedOutline?.root as OutlineNodeLike | undefined,
					liveRoot.title || meta.target.windowTitle,
				);
				if (liveHash !== tracked.contentHash) {
					invalidateResourceEpoch(meta.resourceKey);
					return {
						ok: false,
						verification: "unverified",
						clicksDispatched: 0,
						errorCode: "state_stale",
						errorMessage: "State is stale: window content changed after observation; no click was dispatched.",
					};
				}
			}

			const res = await executeAct(
				"guard_act",
				{
					stateId: req.stateId,
					actions: req.actions as unknown as UiAction[],
					expect: req.expect as unknown as Parameters<typeof executeAct>[1]["expect"],
				},
				undefined,
				undefined,
				ctx,
			);

			const details = res.details as BridgeActDetails | undefined;
			if (details?.status === "target_closed") {
				return {
					ok: false,
					verification: "unverified",
					clicksDispatched: countPointerActions(req.actions),
					errorCode: "target_window_closed",
					errorMessage: details?.error?.message ?? "Target window closed during action.",
				};
			}

			const nextStateId = typeof details?.capture?.stateId === "string" ? details.capture.stateId : undefined;
			const nextMeta = nextStateId ? getSavedStateMeta(nextStateId) : undefined;
			if (nextStateId && nextMeta?.target) {
				const nextHash = computeOutlineFingerprint(
					details?.outline?.root as OutlineNodeLike | undefined,
					String(details?.target?.windowTitle ?? nextMeta.target.windowTitle ?? ""),
				);
				this.recordObservation({
					stateId: nextStateId,
					resourceKey: nextMeta.resourceKey,
					epoch: nextMeta.epoch,
					pid: nextMeta.target.pid,
					windowId: nextMeta.target.windowId,
					windowRef: nextMeta.target.windowRef,
					nativeWindowRef: nextMeta.target.nativeWindowRef,
					windowTitle: String(details?.target?.windowTitle ?? nextMeta.target.windowTitle ?? ""),
					contentHash: nextHash,
				});
			}

			const execution = details?.execution;
			const outcome = execution?.outcome;
			const verificationStatus = execution?.verification?.status;
			const verified = outcome === "worked" && verificationStatus !== "failed";
			return {
				ok: verified,
				stateId: nextStateId,
				verification: verified ? "verified" : "unverified",
				clicksDispatched: countPointerActions(req.actions),
				details,
				errorCode: verified ? null : "write_failed",
				errorMessage: verified
					? null
					: execution?.error?.message ?? `Action completed with outcome '${String(outcome ?? "unknown")}'.`,
			};
		} catch (error) {
			const message = error instanceof Error ? error.message : String(error);
			const isStale = /State is stale|Stale state|evicted/i.test(message);
			return {
				ok: false,
				verification: "unverified",
				clicksDispatched: 0,
				errorCode: isStale ? "state_stale" : "internal_error",
				errorMessage: isStale ? `State is stale: ${message}` : message,
			};
		} finally {
			applyExecutionMode("background");
		}
	}

	private recordObservation(entry: TrackedObservation): void {
		this.observations.delete(entry.stateId);
		this.observations.set(entry.stateId, entry);
		while (this.observations.size > MAX_TRACKED_OBSERVATIONS) {
			const oldest = this.observations.keys().next().value as string | undefined;
			if (!oldest) break;
			this.observations.delete(oldest);
		}
	}
}

function countPointerActions(actions: Array<Record<string, unknown>>): number {
	return actions.filter((a) => a.action === "click" || a.action === "press" || a.action === "drag").length;
}
