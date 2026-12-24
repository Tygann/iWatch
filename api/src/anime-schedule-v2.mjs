import { loadTrackWeek, timetableDiagnosticHeaders } from "./anime-schedule-timetable.mjs";

export const animeScheduleV2Path = "/internal/anime-schedule/v2/dub";
const day = 86_400_000;
const maxRawLookbackWeeks = 4;
const sourceDay = (timezone) => new Intl.DateTimeFormat("en-CA", {
  timeZone: timezone, year: "numeric", month: "2-digit", day: "2-digit",
});
const japanDay = sourceDay("Asia/Tokyo");
const chinaDay = sourceDay("Asia/Shanghai");

function originalCivilDay(row) {
  // Original premieres are reported in UTC over the wire, but episode dates in TMDB
  // are civil dates. Use the original market rather than the viewer’s timezone.
  const parts = (row.donghua ? chinaDay : japanDay).formatToParts(new Date(row.scheduledAt));
  return ["year", "month", "day"].map((kind) => parts.find((part) => part.type === kind).value).join("-");
}

function reply(status, payload, extra = {}) {
  return Response.json(payload, { status, headers: {
    "cache-control": "private, no-store", "x-content-type-options": "nosniff", ...extra,
  } });
}

export function isoWeekStart(year, week) {
  const jan4 = Date.UTC(year, 0, 4);
  return jan4 - ((new Date(jan4).getUTCDay() + 6) % 7) * day + (week - 1) * 7 * day;
}

export function isoWeek(date) {
  // The Thursday of a given UTC week determines its ISO week year.
  const now = Math.floor(date / day) * day;
  const thursday = now + (3 - (new Date(now).getUTCDay() + 6) % 7) * day;
  const year = new Date(thursday).getUTCFullYear();
  return { year, week: Math.floor((thursday - isoWeekStart(year, 1)) / (7 * day)) + 1 };
}

function index(rows, minimum, maximum) {
  const map = new Map();
  for (const row of rows) {
    const value = Date.parse(row.scheduledAt);
    if (value < minimum || value >= maximum || row.lastEpisode - row.firstEpisode > 49) continue;
    for (let episode = row.firstEpisode; episode <= row.lastEpisode; episode++) {
      const key = row.providerRoute + ":" + episode;
      if (map.has(key)) {
        const previous = map.get(key);
        if (!previous || previous.scheduledAt !== row.scheduledAt || previous.donghua !== (row.donghua === true)) map.set(key, null);
        continue;
      }
      map.set(key, { providerRoute: row.providerRoute, providerEpisode: episode, scheduledAt: row.scheduledAt, titles: row.titles ?? [], donghua: row.donghua === true });
    }
  }
  return map;
}

export function makeDubCoverage(dub, raw, start) {
  const end = start + 7 * day;
  const dubbed = index(dub, start, end);
  const originals = index(raw, start - maxRawLookbackWeeks * 7 * day, end);
  const entries = [], candidates = [];
  for (const [key, row] of dubbed) {
    if (!row) continue;
    // Independently verified association for the original iWatch pilot, not a slogan-based alias.
    if (key === "black-clover-2nd-season:10") {
      entries.push({ tmdbShowID: 73223, season: 2, episode: 10, scheduledAt: row.scheduledAt });
      continue;
    }
    const original = originals.get(key);
    if (!original || original.scheduledAt > row.scheduledAt) continue;
    const titles = [...new Set([...row.titles, ...original.titles])].slice(0, 8);
    if (!titles.length) continue;
    candidates.push({
      providerRoute: row.providerRoute,
      providerEpisode: row.providerEpisode,
      titles,
      originalAirDate: originalCivilDay(original),
      scheduledAt: row.scheduledAt,
    });
  }
  return { entries, candidates };
}

export async function handleAnimeScheduleV2(request, env, fetchImpl,
      cache = globalThis.caches?.default, now = Date.now()) {
  if (env.ANIMESCHEDULE_V2_ENABLED !== "1") return reply(404, { error: "not_found" });
  if (request.method !== "GET") return reply(405, { error: "method_not_allowed" }, { allow: "GET" });
  if (request.url.length > 2048) return reply(400, { error: "invalid_request" });
  const q = new URL(request.url).searchParams;
  const year = Number(q.get("year")), week = Number(q.get("week"));
  const start = isoWeekStart(year, week);
  const canonical = isoWeek(start);
  const current = isoWeek(now);
  const currentStart = isoWeekStart(current.year, current.week);
  if (q.size !== 2 || !/^20[0-9]{2}$/.test(q.get("year") ?? "") ||
      !/^(?:[1-9]|[1-4][0-9]|5[0-3])$/.test(q.get("week") ?? "") ||
      canonical.year !== year || canonical.week !== week ||
      start < currentStart - 3 * 7 * day || start > currentStart + 2 * 7 * day) {
    return reply(400, { error: "invalid_week" });
  }
  if (!request.headers.get("CF-Connecting-IP") || !env.ANIMESCHEDULE_API_TOKEN) return reply(503, { error: "unavailable" });
  try {
    const client = await env.DUB_CLIENT_LIMIT.limit({ key: "dub-v2:" + request.headers.get("CF-Connecting-IP") });
    if (!client.success) return reply(429, { error: "rate_limited" }, { "retry-after": "60" });
  } catch {
    return reply(503, { error: "unavailable" });
  }

  const local = (kind, yy, ww) => new URL("/internal/cache/anime-schedule-v2/" + kind + "?" +
    new URLSearchParams({ year: yy, week: ww }), request.url).href;
  async function read(key) {
    try {
      const cached = await cache?.match(key);
      return cached?.status === 200 ? await cached.json() : null;
    } catch {
      return null;
    }
  }
  async function save(key, data, maxAge) {
    try {
      await cache?.put(key, Response.json(data, { headers: { "cache-control": "public, max-age=" + maxAge } }));
    } catch {
      // A Cloudflare cache failure doesn't change the authorization or limiter requirements.
    }
  }
  async function load(track, yy, ww) {
    const key = local(track, yy, ww);
    const cached = await read(key);
    if (cached) return cached;
    const allowed = await env.DUB_UPSTREAM_LIMIT.limit({ key: "anime-schedule-v2-upstream" });
    if (!allowed.success) throw new Error("Anime timetable rate limited");
    const data = await loadTrackWeek({ track, year: yy, week: ww }, { env, fetchImpl, includeTitles: true });
    await save(key, data, track === "dub" ? 300 : 900);
    return data;
  }

  try {
    const key = local("resolved", year, week);
    const cached = await read(key);
    if (cached) return reply(200, cached);
    const dub = await load("dub", year, week);
    // The timetable reports separate raw and dub rows, not provider-wide release history.
    // Only invite matching when the corresponding original's schedule supplies a date.
    const rawWeeks = dub.entries.length ? await Promise.allSettled(
      Array.from({ length: maxRawLookbackWeeks + 1 }, (_, weeks) => {
        const offset = isoWeek(start - weeks * 7 * day);
        return load("raw", offset.year, offset.week);
      })
    ) : [];
    const rawIncomplete = rawWeeks.some((f) => f.status === "rejected");
    const raw = rawIncomplete ? [] : rawWeeks.flatMap((f) => f.value.entries);
    // With an incomplete window, a conflicting original could have been missed.
    const data = { source: dub.source, attributionURL: dub.attributionURL, year, week,
      ...makeDubCoverage(dub.entries, raw, start) };
    if (!rawIncomplete) await save(key, data, 300);
    const failedRaw = rawWeeks.find((f) => f.status === "rejected");
    return reply(200, data, timetableDiagnosticHeaders(env, failedRaw?.reason));
  } catch (error) {
    const diagnostics = timetableDiagnosticHeaders(env, error);
    if (error?.message === "Anime timetable rate limited") return reply(429, { error: "rate_limited" }, { "retry-after": "60", ...diagnostics });
    return reply(502, { error: "upstream_error" }, diagnostics);
  }
}
