import test from "node:test";
import assert from "node:assert/strict";
import { loadEnglishDubWeek, timetableDiagnosticHeaders } from "./anime-schedule-timetable.mjs";

const week = { year: 2026, week: 51 };
const env = { ANIMESCHEDULE_ENABLED: "1", ANIMESCHEDULE_API_TOKEN: "synthetic-fixture" };
const row = { route: "synthetic-cour-two", airType: "dub", episodeNumber: 14,
  subtractedEpisodeNumber: 13, episodeDate: "2026-12-19T16:00:00Z", airingStatus: "unaired" };

test("fixed documented UTC dub route and raw provider numbering, never playback claims", async () => {
  const result = await loadEnglishDubWeek(week, { env, fetchImpl: async (url, opts) => {
    assert.equal(typeof url, "string");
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

test("redirects are never followed with the server credential", async () => {
  let calls = 0;
  await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async (url, opts) => {
    calls++;
    assert.equal(typeof url, "string");
    assert.equal(opts.redirect, "manual");
    return Response.redirect("https://example.invalid/private-sensitive-location", 302);
  } }), error => error.message === "Anime timetable unavailable" &&
    error.timetableStage === "http-302" && !error.message.includes("private-sensitive-location"));
  assert.equal(calls, 1);
});

test("provider-native vendor JSON accepted while wrong types and malformed shapes fail closed", async () => {
  const good = await loadEnglishDubWeek(week, { env, fetchImpl: async () =>
    new Response(JSON.stringify([row]), { headers: { "content-type": "application/vnd.api+json; charset=utf-8" } }) });
  assert.equal(good.entries.length, 1);
  for (const [response, stage] of [
    [new Response("[]", { headers: { "content-type": "text/html" } }), "media-type"],
    [new Response("{malformed", { headers: { "content-type": "application/json" } }), "body-json"],
    [Response.json({ unexpected: [] }), "shape"],
  ]) {
    await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async () => response }),
      error => error.message === "Anime timetable response invalid" && error.timetableStage === stage);
  }
});

test("response cap applies both to declared length and chunked decoded body", async () => {
  const declared = new Response("[]", { headers: {
    "content-type": "application/json", "content-length": "2000001",
  } });
  const chunks = new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(1_000_000));
      controller.enqueue(new Uint8Array(1_000_001));
      controller.close();
    },
  });
  const chunked = new Response(chunks, { headers: { "content-type": "application/json" } });
  for (const response of [declared, chunked]) {
    await assert.rejects(loadEnglishDubWeek(week, { env, fetchImpl: async () => response }),
      error => error.message === "Anime timetable response invalid" && error.timetableStage === "body-size");
  }
});

test("diagnostics are opt-in fixed labels, never raw credential, URL or exception text", async () => {
  let failure;
  try {
    await loadEnglishDubWeek(week, { env, fetchImpl: async () => {
      throw new Error("DNS failed: https://secret.invalid?token=fixture");
    } });
    assert.fail("expected failure");
  } catch(error) { failure = error; }
  assert.equal(failure.message, "Anime timetable unavailable");
  assert.deepEqual(timetableDiagnosticHeaders(env, failure), {});
  const diagnosed = { ...env, ANIMESCHEDULE_DIAGNOSTICS: "1" };
  assert.deepEqual(timetableDiagnosticHeaders(diagnosed, failure), { "x-iwatch-dub-stage": "fetch-dns" });
  assert.deepEqual(timetableDiagnosticHeaders(diagnosed, { timetableStage: "secret.invalid?token=fixture" }), {});
  assert.ok(!JSON.stringify(timetableDiagnosticHeaders(diagnosed, failure)).includes("secret.invalid"));
});
