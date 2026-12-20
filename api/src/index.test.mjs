import { test } from "node:test";
import assert from "node:assert/strict";
import { createHandler } from "./index.mjs";

const origin = "https://iwatch-api.tylerkeegan.com";
const fake = "example-placeholder-not-a-live-credential";
const always = { limit: async () => ({ success: true }) };
const env = { TMDB_API_KEY: fake, CLIENT_LIMIT: always, EDGE_LIMIT: always };
const req = (path, options = {}) => new Request(origin + path, {
  headers: { "CF-Connecting-IP": "192.0.2.1", cookie: "not-forwarded", authorization: "not-forwarded" },
  ...options
});
const fixture = () => {
  const calls = [];
  const handler = createHandler(async (url, init) => {
    calls.push({ url, init });
    return new Response('{"results":[]}', {
      headers: { "content-type": "application/json", "set-cookie": "not-forwarded" }
    });
  });
  return { calls, handler };
};
test("proxies only iWatch read shapes, preserving queries and JSON", async () => {
  const { calls, handler } = fixture();
  for (const path of [
    "/search/multi?query=film%20%26%20tv&page=1&include_adult=false",
    "/movie/11?append_to_response=credits%2Cvideos%2Cwatch%2Fproviders%2Crelease_dates",
    "/collection/726871", "/movie/now_playing", "/movie/upcoming", "/movie/11", "/tv/11",
    "/tv/11?append_to_response=credits%2Cvideos%2Cwatch%2Fproviders%2Ccontent_ratings",
    "/tv/11/season/0", "/tv/11/season/1/episode/1?append_to_response=credits%2Cimages%2Cvideos%2Cexternal_ids",
    "/person/12?append_to_response=combined_credits%2Cexternal_ids",
    "/trending/all/day", "/trending/movie/week", "/trending/tv/day",
    "/tv/on_the_air", "/movie/popular", "/tv/popular", "/tv/top_rated", "/movie/top_rated",
    "/watch/providers/tv?watch_region=US", "/watch/providers/movie?watch_region=US",
    "/discover/movie?with_watch_providers=8&with_watch_monetization_types=flatrate%7Cfree%7Cads&watch_region=US&include_adult=false&sort_by=popularity.desc"
  ]) {
    const response = await handler(req("/tmdb/3" + path), env);
    assert.equal(response.status, 200, path);
    assert.deepEqual(await response.json(), { results: [] });
    assert.equal(response.headers.get("Set-Cookie"), null);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
  }
  const first = calls[0];
  assert.equal(first.url.origin, "https://api.themoviedb.org");
  assert.equal(first.url.pathname, "/3/search/multi");
  assert.equal(first.url.searchParams.get("query"), "film & tv");
  assert.equal(first.url.searchParams.get("api_key"), fake);
  assert.deepEqual(first.init.headers, { accept: "application/json" });
  assert.equal(first.init.redirect, "manual");
});
test("recommendations allow only the first page for a single numeric movie ID", async () => {
  const { calls, handler } = fixture();
  for (const [request, code] of [
    [req("/tmdb/3/movie/0/recommendations"), 404],
    [req("/tmdb/3/movie/438631/recommendations/other"), 404],
    [req("/tmdb/3/tv/438631/recommendations"), 404],
    [req("/tmdb/3/movie/438631/recommendations?page=2"), 400],
    [req("/tmdb/3/movie/438631/recommendations", { method: "POST" }), 405],
  ]) {
    assert.equal((await handler(request, env)).status, code, request.url);
  }
  assert.equal(calls.length, 0);
  assert.equal((await handler(req("/tmdb/3/movie/438631/recommendations"), env)).status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url.pathname, "/3/movie/438631/recommendations");
});
test("rejects unsupported shapes without calling upstream", async () => {
  const { calls, handler } = fixture();
  const cases = [
    [req("/tmdb/3/account/4"), 404],
    [req("/tmdb/3/collection/0"), 404],
    [req("/tmdb/3/collection/0726871"), 404],
    [req("/tmdb/3/collection/726871/images"), 404],
    [req("/tmdb/3/collection/726871?language=en-US"), 400],
    [req("/tmdb/3/collection/726871", { method: "POST" }), 405],
    [req("/tmdb/3/movie/11?api_key=placeholder"), 400],
    [req("/tmdb/3/search/multi?query=Example&page=501&include_adult=false"), 400],
    [req("/tmdb/3/search/multi?query=Example&page=1&page=2&include_adult=false"), 400],
    [req("/tmdb/3/search/multi?query=Example&page=1&include_adult=true"), 400],
    [req("/tmdb/3/movie/11?append_to_response=images"), 400],
    [req("/tmdb/3/watch/providers/tv?watch_region=usa"), 400],
    [req("/tmdb/3/tv/11", { method: "POST", body: "example" }), 405],
    [new Request("https://other.example/tmdb/3/movie/11"), 404],
  ];
  for (const [request, code] of cases) assert.equal((await handler(request, env)).status, code, request.url);
  assert.equal(calls.length, 0);
});
test("checks both rate limits and fails closed if unavailable", async () => {
  const { calls, handler } = fixture();
  for (const name of ["CLIENT_LIMIT", "EDGE_LIMIT"]) {
    const limited = await handler(req("/tmdb/3/movie/11"), {
      ...env, [name]: { limit: async () => ({ success: false }) }
    });
    assert.equal(limited.status, 429);
    assert.equal(limited.headers.get("Retry-After"), "60");
  }
  assert.equal((await handler(req("/tmdb/3/movie/11"), { ...env, EDGE_LIMIT: undefined })).status, 503);
  assert.equal((await handler(req("/tmdb/3/movie/11", { headers: {} }), env)).status, 503);
  assert.equal((await handler(req("/tmdb/3/movie/11"), { ...env, TMDB_API_KEY: "" })).status, 503);
  assert.equal(calls.length, 0);
});
test("sanitizes redirects, upstream errors, and unexpected content", async () => {
  for (const [status, mime, expected] of [
    [301, "application/json", 502], [401, "application/json", 502], [404, "application/json", 404],
    [429, "application/json", 429], [500, "text/html", 502], [200, "text/html", 502]
  ]) {
    const handler = createHandler(async () => new Response(fake, {
      status, headers: { "content-type": mime, "location": "https://example.invalid" }
    }));
    const result = await handler(req("/tmdb/3/movie/11"), env);
    assert.equal(result.status, expected);
    assert.equal(result.headers.get("Location"), null);
    assert.ok(!(await result.text()).includes(fake));
  }
  const err = createHandler(async () => { throw new Error(fake); });
  const result = await err(req("/tmdb/3/movie/11"), env);
  assert.equal(result.status, 502);
  assert.ok(!(await result.text()).includes(fake));
});
test("health reports configuration without contacting TMDB", async () => {
  const { calls, handler } = fixture();
  assert.deepEqual(await (await handler(req("/health"), env)).json(), { status: "ok" });
  assert.equal((await handler(req("/health"), {})).status, 503);
  assert.equal(calls.length, 0);
});
