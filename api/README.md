# iWatch metadata relay
The iOS client uses `https://iwatch-api.tylerkeegan.com/tmdb/3`. Artwork URLs still go to TMDB's image CDN. Only the exact read-only routes and query combinations used by iWatch are forwarded. Adding a new route to iOS also requires adding it here and testing it. The existing appended movie-detail request is enriched upstream with movie keywords to identify credit scenes; the client query, access scope, limits, and all other routes are unchanged. The exact movie-only append value `release_dates` is also supported for lightweight release-evidence lookups; it does not add keywords, credits, providers, or videos. Old relay versions reject that new shape with the existing fixed 400 response, and the app falls back to its legacy detail request only for that exact rejection. Movie Now Playing and Upcoming accept only an optional two-letter region; regional Recent Releases uses a bounded first-page date window with the same watch region and public release types. Legacy no-region queries remain supported.

- Validate with `node --test api/src/*.test.mjs`, `git diff --check`, and `wrangler deploy --dry-run --config api/wrangler.jsonc` using Wrangler 4.36 or later.
- Store the TMDB v3 key only in the Cloudflare `TMDB_API_KEY` secret. Never put it in Git, an app bundle, a CLI argument, or chat. A re-usable provider credential is never required on the new client.
- Confirm the custom domain and both Cloudflare rate-limit namespaces before deploying. The two limits are approximate and scoped per Cloudflare location, not global. Use Cloudflare request/error totals, not per-request analytics: search strings and origin URLs should not be logged. Do not configure forwarding of arbitrary headers or upstream URLs.
- Verify the health endpoint, then exercise search, movie/show details, streaming providers, and a season in TestFlight. Replay tests use fixtures, not production credentials.
- Keep the existing key active through the App Store update and the agreed update window. When rotating, change only the Worker secret, verify the public app still resolves metadata, then retire any temporary release config. Before rotating, the safe app rollback is the previous approved app build with the existing credential still active. After rotation, a build that bypasses this Worker is not a safe rollback. Use Cloudflare's deploy history to roll back only to a known-good Worker version, and verify its credential after rollback.

### English-dub timetable (disabled by default)

This uses the existing Worker, not a second metadata relay. The exact GET route is
`/internal/anime-schedule/v1/dub?year=YYYY&week=W`. Keep the deployment flag
`ANIMESCHEDULE_ENABLED=0` until written provider permission and explicit
deployment approval. The route is publicly callable if enabled; internal
TestFlight limits app distribution, not access to this HTTPS endpoint. There is
no custom tester allowlist or client credential. Configure
`ANIMESCHEDULE_API_TOKEN` only as an independent Worker secret. The route uses
distinct per-client and provider-wide limiter keys. Successful schedules are
cached at the edge for five minutes by canonical ISO week/year; failures are
not cached, and client responses remain no-store. Cache entries contain only
normalized public timetable data, not caller data or tokens.
Mock entry-point regression: `node --test api/src/*.test.mjs`.

The iOS preference, **Track English Dubs**, is available under Settings → Preferences
and defaults to off. Turning it on allows the app to request the current and
next ISO weeks from `/internal/anime-schedule/v2/dub`. No build flag or StoreKit
environment is involved. With no matching data, the app uses catalog dates.
The server-side `ANIMESCHEDULE_V2_ENABLED` safeguard is independent of preference
visibility. Do not enable a public deployment without provider permission and
deployment approval. Direct mappings and conservative candidate matching remain
unchanged. Simulator timetable fixtures are offline.


Live-source reconciliation: the deployed timetable modules retain fixed-stage, opt-in diagnostic response headers (disabled unless separately configured), manual redirect refusal with no credential forwarding, a 2 MB decoded-body cap and provider-native JSON parsing. These modules are copied exactly from the reviewed live source so the metadata relay's unrelated regional/credit-scene update cannot accidentally regress them. The repository's disabled-by-default deployment flags remain unchanged; live flags and credentials must be preserved on any separately approved rollout.
