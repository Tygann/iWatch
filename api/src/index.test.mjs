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
test("existing movie detail append gains only optional keywords, without changing the client contract", async () => {
  const { calls, handler } = fixture();
  const movieAppend = "credits,videos,watch/providers,release_dates";
  const showAppend = "credits,videos,watch/providers,content_ratings";
  for (const [path, expected] of [
    ["/movie/11?append_to_response=" + encodeURIComponent(movieAppend), movieAppend + ",keywords"],
    ["/movie/11", null],
    ["/tv/11?append_to_response=" + encodeURIComponent(showAppend), showAppend],
  ]) {
    const response = await handler(req("/tmdb/3" + path), env);
    assert.equal(response.status, 200);
    assert.equal(calls.at(-1).url.searchParams.get("append_to_response"), expected);
    assert.deepEqual(await response.json(), { results: [] });
  }
  for (const query of ["keywords", movieAppend + ",images", movieAppend + ",keywords"]) {
    assert.equal((await handler(req("/tmdb/3/movie/11?append_to_response=" + encodeURIComponent(query)), env)).status, 400);
  }
  assert.equal(calls.length, 3);
});
test("accepts only the exact movie release-evidence append without fetching unrelated metadata", async () => {
  const { calls, handler } = fixture();
  const path = "/tmdb/3/movie/11?append_to_response=release_dates";
  assert.equal((await handler(req(path), env)).status, 200);
  assert.equal(calls[0].url.searchParams.get("append_to_response"), "release_dates");
  for (const invalid of [
    "/tmdb/3/tv/11?append_to_response=release_dates",
    "/tmdb/3/movie/11?append_to_response=release_dates%2Ckeywords",
    "/tmdb/3/movie/11?append_to_response=release_dates&region=US",
    "/tmdb/3/movie/11?append_to_response=release_dates&append_to_response=release_dates",
  ]) assert.equal((await handler(req(invalid), env)).status, 400);
  assert.equal(calls.length, 1);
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

test("accepts bounded regional provider pages and release windows", async () => {
  const { calls, handler } = fixture();
  const filters = "include_adult=false&watch_region=GB&with_watch_providers=8&with_watch_monetization_types=rent";
  for (const [kind, order, filtersToAdd] of [
    ["movie", "popularity.desc", "page=500"],
    ["tv", "popularity.desc", "page=2"],
    ["movie", "primary_release_date.desc", "primary_release_date.gte=2026-02-01&primary_release_date.lte=2026-03-02"],
    ["tv", "first_air_date.desc", "first_air_date.gte=2024-02-01&first_air_date.lte=2024-02-29"],
  ]) {
    const response = await handler(req(`/tmdb/3/discover/${kind}?${filters}&sort_by=${order}&${filtersToAdd}`), env);
    assert.equal(response.status, 200);
    assert.equal(calls.at(-1).url.searchParams.get("watch_region"), "GB");
    assert.equal(calls.at(-1).url.searchParams.get("with_watch_providers"), "8");
    assert.equal(calls.at(-1).url.searchParams.get("with_watch_monetization_types"), "rent");
    for (const [key, value] of new URLSearchParams(filtersToAdd)) {
      assert.equal(calls.at(-1).url.searchParams.get(key), value);
    }
  }
});
test("permits only bounded regional movie discovery and preserves legacy queries", async () => {
  const { calls, handler } = fixture();
  for (const path of ["/movie/now_playing", "/movie/upcoming"]) {
    for (const query of ["", "?region=US", "?region=GB"]) {
      assert.equal((await handler(req("/tmdb/3" + path + query), env)).status, 200);
    }
    for (const query of ["?region=usa", "?region=US&page=501", "?region=US&region=GB", "?api_key=example"]) {
      assert.equal((await handler(req("/tmdb/3" + path + query), env)).status, 400);
    }
  }
  const filters = "include_adult=false&watch_region=US&with_watch_providers=8&with_watch_monetization_types=buy";
  const regional = "sort_by=primary_release_date.desc&region=US&with_release_type=2%7C3%7C4%7C5%7C6&release_date.gte=2026-12-01&release_date.lte=2026-12-24";
  assert.equal((await handler(req("/tmdb/3/discover/movie?" + filters + "&" + regional), env)).status, 200);
  assert.equal(calls.at(-1).url.searchParams.get("region"), "US");
  for (const invalid of [
    regional.replace("region=US", "region=GB"),
    regional.replace("2%7C3%7C4%7C5%7C6", "1"),
    regional.replace("2026-12-24", "2027-01-01"),
    regional + "&page=2",
  ]) {
    assert.equal((await handler(req("/tmdb/3/discover/movie?" + filters + "&" + invalid), env)).status, 400, invalid);
  }
  assert.equal((await handler(req("/tmdb/3/discover/tv?" + filters + "&" + regional), env)).status, 400);
  assert.equal(calls.length, 7);
});
test("rejects unknown, unbounded or invalid provider discovery parameters", async () => {
  const { calls, handler } = fixture();
  const filters = "include_adult=false&watch_region=US&with_watch_providers=8&with_watch_monetization_types=buy";
  for (const tail of [
    "sort_by=popularity.desc&page=0",
    "sort_by=popularity.desc&page=501",
    "sort_by=popularity.desc&page=2&page=3",
    "sort_by=popularity.desc&page=2&with_genres=1",
    "sort_by=primary_release_date.desc&first_air_date.gte=2026-02-01&first_air_date.lte=2026-02-10",
    "sort_by=primary_release_date.desc&primary_release_date.gte=2026-02-01",
    "sort_by=primary_release_date.desc&primary_release_date.gte=2026-02-30&primary_release_date.lte=2026-03-02",
    "sort_by=primary_release_date.desc&primary_release_date.gte=2026-03-10&primary_release_date.lte=2026-03-01",
    "sort_by=primary_release_date.desc&primary_release_date.gte=2026-02-01&primary_release_date.lte=2026-03-03",
    "sort_by=primary_release_date.desc&primary_release_date.gte=2026-02-01&primary_release_date.lte=2026-02-10&page=2",
  ]) {
    const response = await handler(req(`/tmdb/3/discover/movie?${filters}&${tail}`), env);
    assert.equal(response.status, 400, tail);
  }
  assert.equal(calls.length, 0);
});
