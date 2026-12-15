/**
 * Command Code quota for /usage and `omp usage`.
 *
 * The built-in fetcher (pi-ai/src/usage/commandcode.ts) is registered under
 * the id "commandcode" while auth rows are stored under "command-code", so
 * providerFor() never finds it, probes never start, and every account reads
 * "no data". This registers a fetcher under the real provider id, adds the
 * monthly billing window the web dashboard shows, and always queries the real
 * API host (the provider baseUrl points at a local inference proxy without
 * account routes).
 */
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import type {
	UsageFetchContext,
	UsageFetchParams,
	UsageLimit,
	UsageReport,
	UsageScope,
	UsageStatus,
} from "@oh-my-pi/pi-ai";

const PROVIDER = "command-code";
const ORIGIN = "https://api.commandcode.ai";
const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;

export default function (pi: ExtensionAPI) {
	const z = pi.zod;

	const windowSchema = z
		.object({
			used: z.number(),
			cap: z.number().nullable().optional(),
			resetAt: z.number().nullable().optional(),
			exceeded: z.boolean().nullable().optional(),
		})
		.partial();
	const whoamiSchema = z.object({
		// Both fields arrive as `null` (not omitted) for personal accounts.
		user: z.object({ id: z.string().min(1), email: z.string().optional() }).nullable().optional(),
		org: z.object({ id: z.string().min(1) }).nullable().optional(),
	});
	const creditsSchema = z.object({
		credits: z.object({
			monthlyCredits: z.number().nullable().optional(),
			purchasedCredits: z.number().nullable().optional(),
			freeCredits: z.number().nullable().optional(),
		}),
		windowLimits: z
			.object({ fiveHour: windowSchema.nullable().optional(), weekly: windowSchema.nullable().optional() })
			.nullable()
			.optional(),
	});
	const summarySchema = z.object({ totalMonthlyCredits: z.number().nullable().optional() });
	const subscriptionSchema = z.object({ currentPeriodEnd: z.string().nullable().optional() });

	/** GET an account route; returns the unwrapped body or null on any failure. */
	async function getJson(path: string, params: UsageFetchParams, ctx: UsageFetchContext): Promise<unknown> {
		try {
			const response = await ctx.fetch(`${ORIGIN}${path}`, {
				headers: {
					Authorization: `Bearer ${String(params.credential.apiKey ?? "")}`,
					Accept: "application/json",
				},
				signal: params.signal,
			});
			if (!response.ok) {
				ctx.logger?.warn("command-code usage fetch failed", { path, status: response.status });
				return null;
			}
			const json: unknown = await response.json();
			if (typeof json !== "object" || json === null) return null;
			const body = json as Record<string, unknown>;
			if ("data" in body && typeof body.data === "object" && body.data !== null) {
				return body.data;
			}
			return body;
		} catch (error) {
			ctx.logger?.warn("command-code usage fetch error", { path, error: String(error) });
			return null;
		}
	}

	function statusOf(fraction: number | undefined, exceeded: boolean | null | undefined): UsageStatus {
		if (exceeded || (fraction !== undefined && fraction >= 1)) return "exhausted";
		if (fraction !== undefined && fraction >= 0.85) return "warning";
		return fraction === undefined ? "unknown" : "ok";
	}

	async function fetchCommandCodeUsage(
		params: UsageFetchParams,
		ctx: UsageFetchContext,
	): Promise<UsageReport | null> {
		if (params.provider !== PROVIDER) return null;
		if (params.credential.type !== "api_key" || !params.credential.apiKey) return null;

		const whoamiParsed = whoamiSchema.safeParse(await getJson("/v1/whoami", params, ctx));
		if (!whoamiParsed.success) {
			ctx.logger?.warn("cc-usage whoami schema", { error: JSON.stringify(whoamiParsed) });
			return null;
		}
		const userId = whoamiParsed.data.user?.id;
		if (!userId) return null;
		const orgId = whoamiParsed.data.org?.id;
		const email = whoamiParsed.data.user?.email;

		const creditsPath = `/v1/billing/credits${orgId ? `?orgId=${encodeURIComponent(orgId)}` : ""}`;
		const creditsParsed = creditsSchema.safeParse(await getJson(creditsPath, params, ctx));
		if (!creditsParsed.success) {
			ctx.logger?.warn("cc-usage credits schema", { error: JSON.stringify(creditsParsed) });
			return null;
		}
		const { credits, windowLimits } = creditsParsed.data;

		const scope: UsageScope = { provider: PROVIDER, accountId: userId, ...(orgId ? { orgId } : {}), shared: true };
		const limits: UsageLimit[] = [];

		const windows = [
			{ raw: windowLimits?.fiveHour, id: "5h", label: "5-hour limit", windowLabel: "5-hour", durationMs: 5 * HOUR_MS },
			{ raw: windowLimits?.weekly, id: "7d", label: "Weekly limit", windowLabel: "Weekly", durationMs: 7 * DAY_MS },
		] as const;
		for (const window of windows) {
			const used = window.raw?.used;
			if (used === undefined) continue;
			const cap = window.raw?.cap ?? undefined;
			const usedFraction = cap !== undefined && cap > 0 ? used / cap : undefined;
			const resetsAt = window.raw?.resetAt ?? undefined;
			limits.push({
				id: `${PROVIDER}:${window.id}`,
				label: window.label,
				scope: { ...scope, windowId: window.id },
				window: {
					id: window.id,
					label: window.windowLabel,
					durationMs: window.durationMs,
					...(resetsAt !== undefined ? { resetsAt } : {}),
				},
				amount: {
					used,
					...(cap !== undefined ? { limit: cap } : {}),
					...(usedFraction !== undefined ? { usedFraction } : {}),
					unit: "credits",
				},
				status: statusOf(usedFraction, window.raw?.exceeded),
			});
		}

		// Monthly window: consumed this billing period vs remaining allowance,
		// reset at the subscription period end — mirrors the web dashboard.
		const monthlyRemaining = credits.monthlyCredits ?? undefined;
		const hasWindowedPlan = limits.some(limit => limit.id === `${PROVIDER}:5h`);
		if (hasWindowedPlan && monthlyRemaining !== undefined) {
			const summaryParsed = summarySchema.safeParse(await getJson("/v1/usage/summary", params, ctx));
			const subscriptionParsed = subscriptionSchema.safeParse(
				await getJson("/v1/billing/subscriptions", params, ctx),
			);
			const monthlyUsed = summaryParsed.success ? summaryParsed.data.totalMonthlyCredits : undefined;
			const periodEndMs = subscriptionParsed.success
				? Date.parse(subscriptionParsed.data.currentPeriodEnd ?? "")
				: Number.NaN;
			if (typeof monthlyUsed === "number") {
				const cap = monthlyUsed + monthlyRemaining;
				const usedFraction = cap > 0 ? monthlyUsed / cap : undefined;
				limits.push({
					id: `${PROVIDER}:monthly`,
					label: "Monthly limit",
					scope: { ...scope, windowId: "monthly" },
					window: {
						id: "monthly",
						label: "Monthly",
						durationMs: 30 * DAY_MS,
						...(Number.isFinite(periodEndMs) ? { resetsAt: periodEndMs } : {}),
					},
					amount: { used: monthlyUsed, limit: cap, ...(usedFraction !== undefined ? { usedFraction } : {}), unit: "credits" },
					status: statusOf(usedFraction, false),
				});
			}
		}

		const balance = (credits.monthlyCredits ?? 0) + (credits.purchasedCredits ?? 0) + (credits.freeCredits ?? 0);
		limits.push({
			id: `${PROVIDER}:balance`,
			label: "Credit balance",
			scope: { ...scope, windowId: "balance" },
			amount: { remaining: balance, unit: "credits" },
		});

		return {
			provider: PROVIDER,
			fetchedAt: Date.now(),
			limits,
			metadata: { accountId: userId, ...(email ? { email } : {}), ...(orgId ? { orgId } : {}) },
			raw: { whoami: whoamiParsed.data, credits: creditsParsed.data },
		};
	}

	pi.registerProvider(PROVIDER, {
		usage: {
			id: PROVIDER,
			fetchUsage: fetchCommandCodeUsage,
			supports: params => params.provider === PROVIDER && params.credential.type === "api_key",
			validatesCredentials: true,
		},
	});
	pi.logger.info("command-code usage provider registered", { provider: PROVIDER });
}
