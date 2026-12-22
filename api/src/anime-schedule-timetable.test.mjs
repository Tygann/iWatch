import test from "node:test";
import assert from "node:assert/strict";
import { loadEnglishDubWeek } from "./anime-schedule-timetable.mjs";

const week = { year: 2026, week: 51 };
const env = { ANIMESCHEDULE_ENABLED: "1", ANIMESCHEDULE_API_TOKEN: "synthetic-fixture" };
const row = { route: "synthetic-cour-two", airType: "dub", episodeNumber: 14,
  subtractedEpisodeNumber: 13, episodeDate: "2026-12-19T16:00:00Z", airingStatus: "unaired" };

test("fixed documented UTC dub route and raw provider numbering, never playback claims", async () => {
  const result = await loadEnglishDubWeek(week, { env, fetchImpl: async (url, opts) => {
    assert.equal(url.href, "https://animeschedule.net/api/v3/timetables/dub?year=2026&week=51&tz=UTC");
    assert.equal(opts.method, "GET");
    assert.equal(opts.redirect, "error");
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
