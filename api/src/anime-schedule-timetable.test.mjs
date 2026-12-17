import test from "node:test";
import assert from "node:assert/strict";
import { loadEnglishDubWeek } from "./anime-schedule-timetable.mjs";

const week = { year: 2026, week: 51 };
const env = { ANIMESCHEDULE_ENABLED: "1", ANIMESCHEDULE_API_TOKEN: "synthetic-fixture" };
const row = { route: "synthetic-cour-two", airType: "dub", episodeNumber: 14,
  subtractedEpisodeNumber: 13, episodeDate: "2026-12-19T16:00:00Z", airingStatus: "unaired" };

test("fixed documented UTC dub route and raw provider numbering, never playback claims", async () => {
  const result = await loadEnglishDubWeek(week, { env, fetchImpl: async (url, opts) => {
    assert.equal(url, "https://animeschedule.net/api/v3/timetables/dub?year=2026&week=51&tz=UTC");
    assert.equal(opts.method, "GET");
    assert.equal(opts.redirect, "manual");
    assert.equal(opts.headers.Authorization, "Bearer synthetic-fixture");
    return Response.json([row, row, { ...row, airType: "sub" }, { ...row, airingStatus: "delayed-air" },
      { ...row, route: "placeholder", episodeDate: "0001-01-01T00:00:00Z" },
      { ...row, route: "invalid", episodeDate: "2026-02-30T16:00:00Z" }]);
  } });
  assert.deepEqual(result.entries, [{providerRoute: "synthetic-cour-two", firstEpisode: 13,
    lastEpisode: 14, scheduledAt: "2026-12-19T16:00:00.000Z"}]);
  assert.equal(result.attributionURL, "https://animeschedule.net/");
});

test("contradictory exact ranges and malformed numbering produce no claims", async () => {
  const result = await loadEnglishDubWeek(week, { env, fetchImpl: async () => Response.json([
    row, { ...row, episodeDate: "2026-12-20T16:00:00Z" },
    { ...row, route: "other", subtractedEpisodeNumber: 15 },
  ]) });
  assert.deepEqual(result.entries, []);
});

test("fails closed before requests when disabled, unconfigured, or invalid", async () => {
  const fetchImpl = () => assert.fail("no request permitted");
  await assert.rejects(loadEnglishDubWeek(week, { env: {}, fetchImpl }), /disabled/);
  await assert.rejects(loadEnglishDubWeek(week, { env: { ANIMESCHEDULE_ENABLED: "1" }, fetchImpl }), /credential/);
  await assert.rejects(loadEnglishDubWeek({ ...week, week: 54 }, { env, fetchImpl }), /Invalid/);
});

test("upstream errors never become empty coverage or leak response details", async () => {
  await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async () =>
    Response.json({ secret: "secret upstream" }, { status: 429 }) }), /^Error: Anime timetable rate limited$/);
  await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async () =>
    Response.json({ unexpected: [] }) }), /response invalid/);
  await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async () => {
    throw new Error("secret upstream");
  } }), /^Error: Anime timetable unavailable$/);
});


test("real chunked Response parses a multibyte title using the platform JSON decoder", async () => {
  const payload = new TextEncoder().encode(JSON.stringify([{ ...row, title: "PSYЯEN", native: "薬屋のひとりごと" }]));
  // Deliberately split every UTF-8 character across independent Response chunks.
  const stream = new ReadableStream({
    start(controller) {
      for (const value of payload) controller.enqueue(Uint8Array.of(value));
      controller.close();
    },
  });
  const result = await loadEnglishDubWeek(week, { env, includeTitles: true,
    fetchImpl: async () => new Response(stream, { headers: { "content-type": "application/json ;charset=UTF-8" } }),
  });
  assert.deepEqual(result.entries[0].titles, ["PSYЯEN", "薬屋のひとりごと"]);
});

test("oversize chunked response stops before parsing even without content-length", async () => {
  const stream = new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(1_000_001));
      controller.enqueue(new Uint8Array(1_000_001));
      controller.close();
    },
  });
  await assert.rejects(() => loadEnglishDubWeek(week, { env,
    fetchImpl: async () => new Response(stream, { headers: { "content-type":"application/json" } }),
  }), { message: "Anime timetable response invalid", timetableStage: "body-size" });
});


test("auth never follows redirects and diagnostic outputs no Location / reflected URL", async () => {
  let calls = 0;
  await assert.rejects(() => loadEnglishDubWeek(week, { env, fetchImpl: async (input, options) => {
    calls++;
    assert.equal(typeof input, "string");
    assert.equal(options.redirect, "manual");
    return new Response(null, { status: 307, headers: { location: "https://example.invalid/no-forward" } });
  } }), { message: "Anime timetable unavailable", timetableStage: "http-307" });
  assert.equal(calls, 1);
});

test("provider fetch errors are distinguished by fixed labels only", async () => {
  const pairs = [
    [new DOMException("hidden secret sample", "TimeoutError"), "fetch-timeout"],
    [new DOMException("hidden secret sample", "AbortError"), "fetch-aborted"],
    [new TypeError("Cannot access I/O on behalf of a different request. hidden secret sample"), "fetch-context"],
    [new TypeError("DNS lookup failed. hidden secret sample"), "fetch-dns"],
    [new TypeError("TLS certificate rejected. hidden secret sample"), "fetch-tls"],
    [new TypeError("Network connection lost. hidden secret sample"), "fetch-reset"],
    [new TypeError("hidden secret sample"), "fetch-error"],
  ];
  for (const [reason, expected] of pairs) {
    await assert.rejects(() => loadEnglishDubWeek(week, { env, fetchImpl: async () => { throw reason; } }),
      { message: "Anime timetable unavailable", timetableStage: expected });
  }
});
