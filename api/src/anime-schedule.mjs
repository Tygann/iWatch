import { loadEnglishDubWeek, timetableDiagnosticHeaders } from "./anime-schedule-timetable.mjs";

export const animeSchedulePath = "/internal/anime-schedule/v1/dub";

function reply(status, payload, extra = {}) {
  return Response.json(payload, { status, headers: {
    "cache-control": "private, no-store", "x-content-type-options": "nosniff", ...extra,
  } });
}

export async function handleAnimeSchedule(request, env, fetchImpl, cache = globalThis.caches?.default) {
  const pilot = env.ANIMESCHEDULE_ENABLED !== "1" && env.ANIMESCHEDULE_BLACK_CLOVER_PILOT === "1" &&
    Date.now() < Date.parse("2026-12-20T00:00:00Z");
  if (env.ANIMESCHEDULE_ENABLED !== "1" && !pilot) return reply(404, { error: "not_found" });
  if (request.method !== "GET") return reply(405, { error: "method_not_allowed" }, { allow: "GET" });
  if (request.url.length > 2048) return reply(400, { error: "invalid_request" });
  const unavailable = () => reply(503, { error: "unavailable" });
  if (!env.ANIMESCHEDULE_API_TOKEN) return unavailable();
  const q = new URL(request.url).searchParams;
  const year = q.get("year") ?? "";
  const week = q.get("week") ?? "";
  if ([...q].length !== 2 || !/^20[0-9]{2}$/.test(year) || !/^(?:[1-9]|[1-4][0-9]|5[0-3])$/.test(week)) {
    return reply(400, { error: "invalid_request" });
  }
  if (pilot && (year !== "2026" || week !== "51")) return reply(404, { error: "not_found" });
  const ip = request.headers.get("CF-Connecting-IP");
  if (!ip) return unavailable();
  try {
    const limited = await env.CLIENT_LIMIT.limit({ key: "anime-schedule:" + ip });
    if (!limited.success) return reply(429, { error: "rate_limited" }, { "retry-after": "60" });
  } catch {
    return unavailable();
  }
  // Canonical, versioned key. No IP, credentials, or caller headers.
  const key = new URL(request.url);
  key.search = new URLSearchParams(pilot ? { year, week, cache: "pilot" } : { year, week });
  try {
    const cached = await cache?.match(key.href);
    if (cached?.status === 200) return reply(200, await cached.json());
  } catch {
    // Cache failures do not bypass the provider limiter.
  }
  try {
    const aggregate = await env.EDGE_LIMIT.limit({ key: "anime-schedule" });
    if (!aggregate.success) return reply(429, { error: "rate_limited" }, { "retry-after": "60" });
  } catch {
    return unavailable();
  }
  try {
    const data = await loadEnglishDubWeek({ year: Number(year), week: Number(week) }, { env, fetchImpl });
    if (pilot) data.entries = data.entries.filter((row) => row.providerRoute === "black-clover-2nd-season" &&
      row.firstEpisode <= 10 && row.lastEpisode >= 10).map((row) => ({ ...row, firstEpisode: 10, lastEpisode: 10 }));
    try {
      await cache?.put(key.href, Response.json(data, { headers: { "cache-control": "public, max-age=300" } }));
    } catch {
      // Serve successful provider data even when the optional edge cache fails.
    }
    return reply(200, data);
  } catch (error) {
    const diagnostics = timetableDiagnosticHeaders(env, error);
    if (error?.message === "Anime timetable rate limited") return reply(429, { error: "rate_limited" }, { "retry-after": "60", ...diagnostics });
    return reply(502, { error: "upstream_error" }, diagnostics);
  }
}
