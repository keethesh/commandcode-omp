// Command Code (Go plan) through the local commandcode-proxy
// (https://github.com/MAXeaglet/commandcode-proxy, run by launchd, updated by `git pull`).
//
// Keys: `/login command-code` (or `omp login command-code`) once per key. Every key is
// stored as a separate credential; OMP rotates to a sibling when one runs out of credits.
// The proxy forwards whatever bearer OMP sends, so it keeps no keys itself.
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";


const PROXY = "http://127.0.0.1:3050"; // `port` in ~/commandcode-proxy/config.json

export default function commandCode(pi: ExtensionAPI) {
	pi.registerProvider("command-code", {
		baseUrl: `${PROXY}/v1`,
		api: "openai-completions",
		oauth: {
			name: "Command Code (local proxy)",
			async login(callbacks) {
				callbacks.onAuth({
					url: "https://commandcode.ai/studio",
					instructions: "Copy an API key. Run /login command-code again to add more keys.",
				});
				const key = (
					await callbacks.onPrompt({ message: "Command Code API key", placeholder: "user_...", secret: true })
				).trim();
				if (!/^user_[\w-]+$/.test(key)) throw new Error("Command Code keys look like user_...");
				// Catch a mistyped/revoked key at login instead of on the first model call.
				// Only a definitive 401/403 rejects; an offline or blocked check still stores the key.
				let response: Response;
				try {
					response = await fetch("https://api.commandcode.ai/v1/whoami", {
						headers: { Authorization: `Bearer ${key}`, Accept: "application/json" },
						signal: AbortSignal.timeout(8000),
					});
				} catch (error) {
					pi.logger.warn("command-code key check skipped", { error: String(error) });
					return key;
				}
				if (response.status === 401 || response.status === 403) {
					throw new Error(`Command Code rejected this key (HTTP ${response.status}).`);
				}
				if (!response.ok) {
					pi.logger.warn("command-code key check inconclusive", { status: response.status });
				}
				return key;
			},
		},
	});
}
