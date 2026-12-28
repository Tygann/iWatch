import assert from "node:assert/strict";
import { test } from "node:test";
import { createHandler } from "./index.mjs";

const route = "https://iwatch-api.tylerkeegan.com/internal/anime-schedule/v1/dub?year=2026&week=51";
const credential = "fixture.server.credential";
const req = (url = route, method = "GET") => new Request(url, {
  method, headers: { "CF-Connecting-IP": "192.0.2.1" },
});
function fixture(status = 200) {
  const requests = [], limiterKeys = [], cachePuts = [];
  const saved = new Map();
  const limits = { limit: async ({ key }) => (limiterKeys.push(key), { success: true }) };
  const env = {
    ANIMESCHEDULE_ENABLED: "1", ANIMESCHEDULE_API_TOKEN: credential,
    CLIENT_LIMIT: limits, EDGE_LIMIT: limits,
  };
  const handler = createHandler(async (url, options) => {
    assert.equal(typeof url, "string");
    assert.equal(options.redirect, "manual");
    requests.push([url, options.headers.Authorization]);
    return Response.json([], { status });
  }, {
    match: async (key) => saved.get(key)?.clone(),
    put: async (key, value) => { cachePuts.push([key, value.headers.get("cache-control")]); saved.set(key, value); },
  });
  return { env, handler, requests, limiterKeys, cachePuts };
}

test("default disabled, absent credential, bad inputs and writes never reach provider", async () => {
  const { env, handler, requests } = fixture();
  assert.equal((await handler(req(), { ...env, ANIMESCHEDULE_ENABLED: "0" })).status, 404);
  assert.equal((await handler(req(), { ...env, ANIMESCHEDULE_API_TOKEN: undefined })).status, 503);
  assert.equal((await handler(req(route + "&week=51"), env)).status, 400);
  assert.equal((await handler(req(route, "POST"), env)).status, 405);
  assert.deepEqual(requests, []);
});

test("success caches only canonical week, including reversed query order and no client credentials", async () => {
  const { env, handler, requests, limiterKeys, cachePuts } = fixture();
  const response = await handler(req(), env);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "private, no-store");
  assert.deepEqual(await response.json(), {
    source: "AnimeSchedule", attributionURL: "https://animeschedule.net/", year: 2026, week: 51, entries: [],
  });
  assert.equal((await handler(req(route.replace("year=2026&week=51","week=51&year=2026")), env)).status, 200);
  assert.deepEqual(requests, [["https://animeschedule.net/api/v3/timetables/dub?year=2026&week=51&tz=UTC", "Bearer " + credential]]);
  assert.deepEqual(cachePuts, [[route, "public, max-age=300"]]);
  assert.deepEqual(limiterKeys, ["anime-schedule:192.0.2.1", "anime-schedule", "anime-schedule:192.0.2.1"]);
});

test("provider failures are not cached", async () => {
  const { env, handler, requests, cachePuts } = fixture(500);
  assert.equal((await handler(req(), env)).status, 502);
  assert.equal((await handler(req(), env)).status, 502);
  assert.equal(requests.length, 2);
  assert.deepEqual(cachePuts, []);
});

test("client and aggregate throttles block a provider call", async () => {
  for (const name of ["CLIENT_LIMIT", "EDGE_LIMIT"]) {
    const { env, handler, requests } = fixture();
    env[name] = { limit: async () => ({ success: false }) };
    assert.equal((await handler(req(), env)).status, 429);
    assert.deepEqual(requests, []);
  }
});

test("error diagnostics are disabled by default and opt-in only emits fixed status", async () => {
  const { env, handler, requests, cachePuts } = fixture(500);
  const ordinary = await handler(req(), env);
  assert.equal(ordinary.status, 502);
  assert.equal(ordinary.headers.get("x-iwatch-dub-stage"), null);
  assert.deepEqual(await ordinary.json(), { error: "upstream_error" });
  const diagnosed = await handler(req(), { ...env, ANIMESCHEDULE_DIAGNOSTICS: "1" });
  assert.equal(diagnosed.status, 502);
  assert.equal(diagnosed.headers.get("x-iwatch-dub-stage"), "http-500");
  assert.deepEqual(await diagnosed.json(), { error: "upstream_error" });
  assert.equal(requests.length, 2);
  assert.deepEqual(cachePuts, []);
});
