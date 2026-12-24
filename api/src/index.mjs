import { animeSchedulePath, handleAnimeSchedule } from "./anime-schedule.mjs";
import { animeScheduleV2Path, handleAnimeScheduleV2 } from "./anime-schedule-v2.mjs";

const HOST = "iwatch-api.tylerkeegan.com";
const PREFIX = "/tmdb/3";
const UPSTREAM = "https://api.themoviedb.org";
const responseHeaders = { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-content-type-options": "nosniff" };
const errors = {
  400: "invalid_request", 404: "not_found", 405: "method_not_allowed",
  429: "rate_limited", 502: "upstream_error", 503: "unavailable"
};
function reject(status, extra = {}) {
  return new Response(JSON.stringify({ error: errors[status] }), { status, headers: { ...responseHeaders, ...extra } });
}
const id = /^[1-9][0-9]{0,9}$/;
const region = /^[A-Z]{2}$/;
const page = /^(?:[1-9]|[1-9][0-9]|[1-4][0-9]{2}|500)$/;
const movieAppend = "credits,videos,watch/providers,release_dates";
const showAppend = "credits,videos,watch/providers,content_ratings";
const exact = (s) => (v) => s === v;
const optionalAppend = (q, allowed) => q.size === 0 || (q.size === 1 && q.get("append_to_response") === allowed);
const positive = "[1-9][0-9]{0,9}";
const season = "(?:0|" + positive + ")";
const episodePath = new RegExp("^/tv/" + positive + "/season/" + season + "/episode/" + positive + "$");
const seasonPath = new RegExp("^/tv/" + positive + "/season/" + season + "$");
const detailPath = new RegExp("^/(movie|tv|person)/" + positive + "$");
function exactly(q, rules) {
  return q.size === Object.keys(rules).length &&
    Object.entries(rules).every(([key, check]) => q.has(key) && check(q.get(key)));
}
function dateValue(v) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(v)) return null;
  const value = Date.parse(v + "T00:00:00.000Z");
  return Number.isFinite(value) && new Date(value).toISOString().slice(0, 10) === v ? value : null;
}
function providerDiscover(path, q) {
  const provider = {
    include_adult: exact("false"),
    watch_region: (v) => region.test(v),
    with_watch_monetization_types: (v) => /^(flatrate\|free\|ads|rent|buy)$/.test(v),
    with_watch_providers: (v) => id.test(v),
  };
  const dateKey = path === "/discover/movie" ? "primary_release_date" : "first_air_date";
  if (q.get("sort_by") === "popularity.desc") {
    return exactly(q, {
      ...provider, sort_by: exact("popularity.desc"),
      ...(q.has("page") ? { page: (v) => page.test(v) } : {}),
    });
  }
  const regionalMovie = path === "/discover/movie" && q.has("region");
  const rangeKey = regionalMovie ? "release_date" : dateKey;
  const gte = rangeKey + ".gte";
  const lte = rangeKey + ".lte";
  if (!exactly(q, {
    ...provider, sort_by: exact(dateKey + ".desc"),
    ...(regionalMovie ? {
      region: (v) => region.test(v) && v === q.get("watch_region"),
      with_release_type: exact("2|3|4|5|6"),
    } : {}),
    [gte]: (v) => dateValue(v) !== null,
    [lte]: (v) => dateValue(v) !== null,
  })) return false;
  const duration = dateValue(q.get(lte)) - dateValue(q.get(gte));
  return duration >= 0 && duration <= 29 * 86_400_000;
}
function rules(path, q) {
  if (path === "/search/multi") return exactly(q, {
    query: (v) => v.trim().length > 0 && v.length <= 180 && !/[\u0000-\u001f\u007f]/u.test(v),
    page: (v) => page.test(v),
    include_adult: exact("false"),
  });
  if (/^\/movie\/(now_playing|upcoming)$/.test(path)) {
    return q.size === 0 || exactly(q, { region: (v) => region.test(v) });
  }
  if (/^\/trending\/(movie|tv|all)\/(day|week)$/.test(path) ||
      /^\/(movie\/(popular|top_rated)|tv\/(popular|top_rated|on_the_air))$/.test(path) ||
      seasonPath.test(path)) return q.size === 0;
  if (/^\/collection\/[1-9][0-9]{0,9}$/.test(path)) return q.size === 0;
  if (/^\/movie\/[1-9][0-9]{0,9}\/recommendations$/.test(path)) return q.size === 0;
  if (episodePath.test(path)) return optionalAppend(q, "credits,images,videos,external_ids");
  const kind = path.match(detailPath)?.[1];
  if (kind === "movie") return optionalAppend(q, movieAppend) || optionalAppend(q, "release_dates");
  if (kind) return optionalAppend(q, { tv: showAppend, person: "combined_credits,external_ids" }[kind]);
  if (/^\/watch\/providers\/(movie|tv)$/.test(path)) return exactly(q, { watch_region: (v) => region.test(v) });
  if (path === "/discover/movie" || path === "/discover/tv") return providerDiscover(path, q);
  return null;
}
function forwardResponse(response) {
  if (response.status === 404) return reject(404);
  if (response.status === 429) return reject(429, { "retry-after": "60" });
  const type = response.headers.get("content-type") ?? "";
  if (response.status !== 200 || !/^application\/json(?:;|$)/i.test(type)) return reject(502);
  return new Response(response.body, { status: 200, headers: responseHeaders });
}
async function withinLimits(env, ip) {
  try {
    const [client, edge] = await Promise.all([
      env.CLIENT_LIMIT.limit({ key: ip }), env.EDGE_LIMIT.limit({ key: "tmdb-metadata" })
    ]);
    return client.success && edge.success;
  } catch {
    return null; // A missing binding must not leave an unrestricted proxy.
  }
}
export function createHandler(upstreamFetch = fetch, animeScheduleCache, now = Date.now) {
  return async (request, env) => {
    const url = new URL(request.url);
    if (url.protocol !== "https:" || url.hostname !== HOST) return reject(404);
    if (url.pathname === animeScheduleV2Path) return handleAnimeScheduleV2(request, env, upstreamFetch, animeScheduleCache, now());
    if (url.pathname === animeSchedulePath) return handleAnimeSchedule(request, env, upstreamFetch, animeScheduleCache);
    if (request.method !== "GET") return reject(405, { allow: "GET" });
    if (request.url.length > 2048) return reject(400);
    if (url.pathname === "/health" && !url.search) {
      const configured = Boolean(env.TMDB_API_KEY && env.CLIENT_LIMIT && env.EDGE_LIMIT);
      return new Response(JSON.stringify({ status: configured ? "ok" : "not_configured" }), {
        status: configured ? 200 : 503, headers: responseHeaders
      });
    }
    if (!url.pathname.startsWith(PREFIX + "/")) return reject(404);
    const path = url.pathname.slice(PREFIX.length);
    const input = new Map();
    for (const [key, value] of url.searchParams) {
      if (input.has(key)) return reject(400);
      input.set(key, value);
    }
    const valid = rules(path, input);
    if (valid === null) return reject(404);
    if (!valid) return reject(400);
    const ip = request.headers.get("CF-Connecting-IP");
    const key = env.TMDB_API_KEY;
    if (!ip || !key) return reject(503);
    const allowed = await withinLimits(env, ip);
    if (allowed === null) return reject(503);
    if (!allowed) return reject(429, { "retry-after": "60" });
    const out = new URL("/3" + path, UPSTREAM);
    for (const [k, v] of input) out.searchParams.set(k, v);
    // Keep the existing client contract and strict allowlist. Only enrich the
    // already-approved movie detail request with optional community keywords.
    // Old app versions ignore the added response field; no extra API call.
    if (path.match(detailPath)?.[1] === "movie" && input.get("append_to_response") === movieAppend) {
      out.searchParams.set("append_to_response", movieAppend + ",keywords");
    }
    out.searchParams.set("api_key", key);
    try {
      return forwardResponse(await upstreamFetch(out, {
        method: "GET", redirect: "manual", headers: { accept: "application/json" },
        signal: AbortSignal.timeout(8000),
      }));
    } catch {
      return reject(502); // Never expose upstream URL, error body, or credential.
    }
  };
}
export default { fetch: createHandler() };
