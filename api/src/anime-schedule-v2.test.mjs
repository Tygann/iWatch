import assert from "node:assert/strict";
import { test } from "node:test";
import { isoWeek, isoWeekStart, makeDubCoverage } from "./anime-schedule-v2.mjs";
import { createHandler } from "./index.mjs";

const host = "https://iwatch-api.tylerkeegan.com";
const url = host + "/internal/anime-schedule/v2/dub?year=2026&week=51";
const now = Date.parse("2026-12-17T01:00:00Z");
const req = (u = url, method = "GET") => new Request(u, { method, headers: { "CF-Connecting-IP": "192.0.2.1" } });
const start = isoWeekStart(2026, 51);
const fixture = "fake-token-never-returned";
const scheduledAt = "2026-12-19T15:00:00.000Z";
const rawDate = "2026-12-05T09:15:00.000Z";
const row = (route, number, date, titles = [route]) =>
  ({ providerRoute: route, firstEpisode: number, lastEpisode: number, scheduledAt: date, titles });

test("ISO week boundary is based on UTC, not the calendar year of Monday", () => {
  assert.equal(new Date(isoWeekStart(2026, 1)).toISOString(), "2025-12-29T00:00:00.000Z");
  assert.deepEqual(isoWeek(Date.parse("2027-01-01T00:00:00Z")), { year: 2026, week: 53 });
});

test("coverage uses verified exact id mapping or requires same route and episode in original timetable", () => {
  const dubA = row("alpha-2nd-season", 4, scheduledAt, ["Alpha Season 2", "Alpha"]);
  const dubB = row("beta-cour-2", 17, scheduledAt, ["Beta Cour 2"]);
  const wrong = row("some-other-alpha", 4, rawDate, ["Alpha"]);
  const dubs = [dubA, dubB, row("black-clover-2nd-season", 10, scheduledAt)];
  const raw = [wrong, row("alpha-2nd-season", 4, rawDate, ["Alpha"]), row("beta-cour-2", 17, rawDate)];
  const result = makeDubCoverage(dubs, raw, start);
  assert.deepEqual(result.entries, [{ tmdbShowID: 73223, season: 2, episode: 10, scheduledAt }]);
  assert.deepEqual(result.candidates.map(({ providerRoute, providerEpisode, originalAirDate }) =>
    [providerRoute, providerEpisode, originalAirDate]), [
    ["alpha-2nd-season", 4, "2026-12-05"], ["beta-cour-2", 17, "2026-12-05"],
  ]);
  assert.equal(makeDubCoverage([dubA], [wrong], start).candidates.length, 0);
  assert.equal(makeDubCoverage([dubA], [row("alpha-2nd-season", 3, rawDate)], start).candidates.length, 0);
});

test("conflicting times, dates outside checked weeks, and dub before original are not returned", () => {
  const dub = row("alpha", 4, scheduledAt);
  const raw = row("alpha", 4, rawDate);
  assert.equal(makeDubCoverage([dub, row("alpha", 4, "2026-12-19T16:00:00.000Z")], [raw], start).candidates.length, 0);
  assert.equal(makeDubCoverage([dub], [raw, row("alpha", 4, "2026-12-06T00:00:00.000Z")], start).candidates.length, 0);
  assert.equal(makeDubCoverage([dub], [row("alpha", 4, "2026-09-06T00:00:00.000Z")], start).candidates.length, 0);
  assert.equal(makeDubCoverage([dub], [row("alpha", 4, "2026-12-20T00:00:00.000Z")], start).candidates.length, 0);
});

test("original episode identity uses a source-market civil day near midnight", () => {
  const originalAt = "2026-12-05T15:30:00.000Z"; // Dec 6 in Tokyo, Dec 5 in Shanghai.
  const dubs = [row("japan", 1, scheduledAt), row("china", 1, scheduledAt)];
  const originals = [row("japan", 1, originalAt), { ...row("china", 1, originalAt), donghua: true }];
  const result = makeDubCoverage(dubs, originals, start);
  assert.deepEqual(result.candidates.map((r) => r.originalAirDate), ["2026-12-06", "2026-12-05"]);
});

test("a batch airing expands episode ordinals only inside the explicit provider range", () => {
  const dub = { ...row("alpha", 3, scheduledAt), firstEpisode: 2 };
  const raw = { ...row("alpha", 4, rawDate), firstEpisode: 1 };
  const result = makeDubCoverage([dub], [raw], start);
  assert.deepEqual(result.candidates.map((r) => r.providerEpisode), [2, 3]);
});

const ok = { limit: async () => ({ success: true }) };
const env = { ANIMESCHEDULE_V2_ENABLED: "1", ANIMESCHEDULE_ENABLED: "0", ANIMESCHEDULE_API_TOKEN: fixture,
  DUB_CLIENT_LIMIT: ok, DUB_UPSTREAM_LIMIT: ok, CLIENT_LIMIT: ok, EDGE_LIMIT: ok, TMDB_API_KEY: "fake-tmdb" };
const toProvider = (r, track) => ({
  route: r.providerRoute, episodeNumber: r.lastEpisode, subtractedEpisodeNumber: r.firstEpisode,
  episodeDate: r.scheduledAt, title: r.titles[0], airType: track, airingStatus: "aired",
});

test("deployed router shape forwards only documented UTC provider routes, caches and keeps legacy/TMDB independent", async () => {
  const calls = [];
  const cached = new Map();
  const cache = { match: async (key) => cached.get(key)?.clone(), put: async (key, data) => cached.set(key, data.clone()) };
  const handler = createHandler(async (input, options) => {
    const u = new URL(input);
    calls.push(u);
    if (u.hostname === "api.themoviedb.org") {
      assert.equal(u.searchParams.get("api_key"), "fake-tmdb");
      assert.equal(options.headers.Authorization, undefined);
      return Response.json({ results: [] });
    }
    assert.equal(u.host, "animeschedule.net");
    assert.equal(u.searchParams.get("tz"), "UTC");
    assert.equal(options.headers.Authorization, "Bearer " + fixture);
    assert.equal(options.redirect, "manual");
    const track = u.pathname.split("/").pop();
    const week = u.searchParams.get("week");
    assert.match(u.pathname, /^\/api\/v3\/timetables\/(raw|dub)$/);
    if (track === "dub") return Response.json([toProvider(row("alpha-2nd-season", 4, scheduledAt, ["Alpha Season 2"]), "dub")]);
    if (week === "49") return Response.json([toProvider(row("alpha-2nd-season", 4, rawDate, ["Alpha Season 2"]), "raw")]);
    return Response.json([]);
  }, cache, () => now);
  assert.equal((await handler(req(), { ...env, ANIMESCHEDULE_V2_ENABLED: "0" })).status, 404);
  assert.equal((await handler(req(url + "&junk=1"), env)).status, 400);
  assert.equal((await handler(req(url.replace("week=51","week=13")), env)).status, 400);
  assert.equal((await handler(req(url, "POST"), env)).status, 405);
  assert.equal((await handler(req(url.replace("/v2/", "/v1/")), env)).status, 404);
  const response = await handler(req(), env);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "private, no-store");
  const body = await response.json();
  assert.equal(body.attributionURL, "https://animeschedule.net/");
  assert.equal(body.candidates[0].originalAirDate, "2026-12-05");
  assert.ok(!JSON.stringify(body).includes(fixture));
  assert.equal(calls.length, 6);
  assert.deepEqual(await (await handler(req(), env)).json(), body);
  assert.equal(calls.length, 6);
  assert.equal((await handler(req(host + "/tmdb/3/tv/73223"), env)).status, 200);
  assert.equal(calls.length, 7);
});

test("provider lookup fails closed on limit/overload without offering guessed dates", async () => {
  const handler = createHandler(async () => { throw new Error("must not fetch"); }, undefined, () => now);
  assert.equal((await handler(req(), { ...env, DUB_CLIENT_LIMIT: undefined })).status, 503);
  const busy = { limit: async () => ({ success: false }) };
  assert.equal((await handler(req(), { ...env, DUB_UPSTREAM_LIMIT: busy })).status, 429);
});

test("a missing original week cannot create guesses from the remainder", async () => {
  const handler = createHandler(async (input) => {
    const u = new URL(input);
    if (u.pathname.endsWith("/dub")) return Response.json([toProvider(row("alpha", 4, scheduledAt), "dub")]);
    if (u.searchParams.get("week") === "48") return new Response(null, { status: 429 });
    return Response.json([toProvider(row("alpha", 4, rawDate), "raw")]);
  }, undefined, () => now);
  const result = await handler(req(), env);
  assert.equal(result.status, 200);
  assert.deepEqual((await result.json()).candidates, []);
});


test("optional diagnostics expose only known stage, not upstream body, URL, or keys", async () => {
  const handler = createHandler(async () => new Response("private fixture never in relay body", { status: 403 }), undefined, () => now);
  const hidden = await handler(req(), env);
  assert.equal(hidden.status, 502);
  assert.equal(hidden.headers.get("x-iwatch-dub-stage"), null);
  const visible = await handler(req(), { ...env, ANIMESCHEDULE_DIAGNOSTICS: "1" });
  assert.equal(visible.status, 502);
  assert.equal(visible.headers.get("x-iwatch-dub-stage"), "http-403");
  assert.deepEqual(await visible.json(), { error: "upstream_error" });
});
