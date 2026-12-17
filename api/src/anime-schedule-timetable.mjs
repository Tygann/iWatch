// Documented AnimeSchedule developer timetable; credentials remain in the Worker.
const source = "AnimeSchedule";
const attributionURL = "https://animeschedule.net/";
const routePattern = /^[a-z0-9][a-z0-9-]{0,199}$/;
const timestamp = /^(20\d{2}-\d{2}-\d{2})T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?Z$/;

function episode(value) {
  return Number.isSafeInteger(value) && value >= 1 && value <= 100_000;
}

function normalize(rows, track, includeTitles) {
  if (!Array.isArray(rows) || rows.length > 2000) throw new Error("Anime timetable response invalid");
  const candidates = new Map();
  for (const row of rows) {
    if (row?.airType !== track || !["airing", "aired", "unaired"].includes(row.airingStatus) ||
        typeof row.route !== "string" || !routePattern.test(row.route) ||
        !episode(row.episodeNumber)) continue;
    const first = row.subtractedEpisodeNumber == null || row.subtractedEpisodeNumber === 0
      ? row.episodeNumber : row.subtractedEpisodeNumber;
    if (!episode(first) || first > row.episodeNumber) continue;
    const raw = row.episodeDate;
    if (typeof raw !== "string" || !timestamp.test(raw)) continue;
    const value = Date.parse(raw);
    if (!Number.isFinite(value)) continue;
    const scheduledAt = new Date(value).toISOString();
    if (scheduledAt.slice(0, 10) !== raw.slice(0, 10)) continue;
    const titles = includeTitles ? [...new Set([row.title, row.english, row.romaji, row.native].filter((value) =>
      typeof value === "string" && value.trim().length > 0 && value.length <= 200))] : [];
    const key = `${row.route}:${first}:${row.episodeNumber}`;
    if (candidates.has(key)) {
      if (candidates.get(key)?.scheduledAt !== scheduledAt) candidates.set(key, null);
      else if (includeTitles) candidates.get(key).titles = [...new Set([...candidates.get(key).titles, ...titles])].slice(0, 8);
    } else {
      candidates.set(key, { providerRoute: row.route, firstEpisode: first, lastEpisode: row.episodeNumber, scheduledAt, ...(includeTitles ? { titles, donghua: row.donghua === true } : {}) });
    }
  }
  return [...candidates.values()].filter(Boolean);
}

export async function loadTrackWeek({ year, week, track }, { env, fetchImpl = globalThis.fetch, includeTitles = false } = {}) {
  if (!Number.isInteger(year) || year < 2000 || year > 2099 ||
      !Number.isInteger(week) || week < 1 || week > 53) throw new Error("Invalid timetable week");
  if (env?.ANIMESCHEDULE_ENABLED !== "1" && env?.ANIMESCHEDULE_V2_ENABLED !== "1" && env?.ANIMESCHEDULE_BLACK_CLOVER_PILOT !== "1") throw new Error("Timetable adapter disabled");
  if (track !== "raw" && track !== "dub") throw new Error("Invalid timetable track");
  const token = env?.ANIMESCHEDULE_API_TOKEN;
  if (typeof token !== "string" || !token || !/^[!-~]+$/.test(token)) throw new Error("Private timetable credential unavailable");
  const url = new URL(`https://animeschedule.net/api/v3/timetables/${track}`);
  url.search = new URLSearchParams({ year, week, tz: "UTC" });
  let result;
  try {
    result = await fetchImpl(url, {
      method: "GET", redirect: "error", signal: AbortSignal.timeout(8000),
      headers: { Accept: "application/json", Authorization: `Bearer ${token}` },
    });
  } catch {
    throw new Error("Anime timetable unavailable");
  }
  if (result.status === 429) throw new Error("Anime timetable rate limited");
  if (!result.ok) throw new Error("Anime timetable unavailable");
  if (!/^application\/json(?:;|$)/i.test(result.headers.get("content-type") ?? "")) throw new Error("Anime timetable response invalid");
  let rows;
  try {
    // Bound the response before materializing it. The same cap applies when content-length is absent.
    const reader = result.body?.getReader();
    if (!reader) throw new Error("Empty response");
    const decoder = new TextDecoder("utf-8", { fatal: true });
    let raw = "", bytes = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > 2_000_000) { await reader.cancel(); throw new Error("Response too large"); }
      raw += decoder.decode(value, { stream: true });
    }
    rows = JSON.parse(raw + decoder.decode());
  } catch {
    throw new Error("Anime timetable response invalid");
  }
  return { source, attributionURL, year, week, entries: normalize(rows, track, includeTitles) };
}

export function loadEnglishDubWeek(week, options) {
  return loadTrackWeek({ ...week, track: "dub" }, options);
}
