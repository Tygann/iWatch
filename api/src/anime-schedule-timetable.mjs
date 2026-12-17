// Documented AnimeSchedule developer timetable; credentials remain in the Worker.
const source = "AnimeSchedule";
const attributionURL = "https://animeschedule.net/";
const maxResponseBytes = 2_000_000;

function failure(stage, message) {
  return Object.assign(new Error(message), { timetableStage: stage });
}

export function timetableDiagnosticHeaders(env, error) {
  if (env?.ANIMESCHEDULE_DIAGNOSTICS !== "1") return {};
  const stage = error?.timetableStage;
  if (typeof stage !== "string" || !/^(?:credential|fetch-(?:error|timeout|aborted|context|dns|tls|reset)|redirect|media-type|body-size|body-json|shape|http-[1-5][0-9]{2})$/.test(stage)) return {};
  return { "x-iwatch-dub-stage": stage };
}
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

function fetchFailureStage(error, signal) {
  if (signal.aborted && signal.reason?.name === "TimeoutError" || error?.name === "TimeoutError") return "fetch-timeout";
  if (signal.aborted || error?.name === "AbortError") return "fetch-aborted";
  // Only emit fixed labels. Native messages may contain an upstream URL.
  const message = typeof error?.message === "string" ? error.message : "";
  if (/illegal invocation|cross.*request|different request|no request context|outside.*request/i.test(message)) return "fetch-context";
  if (/getaddrinfo|(?:^|\W)dns(?:\W|$)|name resolution/i.test(message)) return "fetch-dns";
  if (/ssl|tls|certificate/i.test(message)) return "fetch-tls";
  if (/connection reset|connection lost|socket hang up|econnreset/i.test(message)) return "fetch-reset";
  return "fetch-error";
}

export async function loadTrackWeek({ year, week, track }, { env, fetchImpl = globalThis.fetch, includeTitles = false } = {}) {
  if (!Number.isInteger(year) || year < 2000 || year > 2099 ||
      !Number.isInteger(week) || week < 1 || week > 53) throw new Error("Invalid timetable week");
  if (env?.ANIMESCHEDULE_ENABLED !== "1" && env?.ANIMESCHEDULE_V2_ENABLED !== "1" && env?.ANIMESCHEDULE_BLACK_CLOVER_PILOT !== "1") throw new Error("Timetable adapter disabled");
  if (track !== "raw" && track !== "dub") throw new Error("Invalid timetable track");
  const token = env?.ANIMESCHEDULE_API_TOKEN;
  if (typeof token !== "string" || !token || !/^[!-~]+$/.test(token)) throw failure("credential", "Private timetable credential unavailable");
  const url = new URL(`https://animeschedule.net/api/v3/timetables/${track}`);
  url.search = new URLSearchParams({ year, week, tz: "UTC" });
  let result;
  const signal = AbortSignal.timeout(8000);
  try {
    result = await fetchImpl(url.href, {
      method: "GET", redirect: "manual", signal,
      headers: { Accept: "application/json", Authorization: `Bearer ${token}` },
    });
  } catch (error) {
    throw failure(fetchFailureStage(error, signal), "Anime timetable unavailable");
  }
  // Never follow a redirect with an app-scoped secret, even for same-origin targets.
  if (result.type === "opaqueredirect") throw failure("redirect", "Anime timetable unavailable");
  if (result.status === 429) throw failure("http-429", "Anime timetable rate limited");
  if (!result.ok) throw failure(`http-${result.status}`, "Anime timetable unavailable");
  const mediaType = (result.headers.get("content-type") ?? "").split(";", 1)[0].trim().toLowerCase();
  if (mediaType !== "application/json" && !/^application\/[a-z0-9.+-]+\+json$/.test(mediaType)) {
    throw failure("media-type", "Anime timetable response invalid");
  }
  const invalidBody = (stage) => failure(stage, "Anime timetable response invalid");
  const length = Number(result.headers.get("content-length") ?? 0);
  if (length > maxResponseBytes) throw invalidBody("body-size");
  if (!result.body) throw invalidBody("body-json");
  let bytes = 0, oversized = false;
  const limited = result.body.pipeThrough(new TransformStream({
    transform(chunk, controller) {
      bytes += chunk.byteLength;
      if (bytes > maxResponseBytes) {
        oversized = true;
        controller.error(invalidBody("body-size"));
      } else {
        controller.enqueue(chunk);
      }
    },
  }));
  let rows;
  try {
    // Keep provider-native Response.json semantics from the working pilot while
    // counting decoded body bytes before JSON parsing, including chunked responses.
    rows = await new Response(limited).json();
  } catch {
    throw invalidBody(oversized ? "body-size" : "body-json");
  }
  let entries;
  try {
    entries = normalize(rows, track, includeTitles);
  } catch {
    throw invalidBody("shape");
  }
  return { source, attributionURL, year, week, entries };
}

export function loadEnglishDubWeek(week, options) {
  return loadTrackWeek({ ...week, track: "dub" }, options);
}
