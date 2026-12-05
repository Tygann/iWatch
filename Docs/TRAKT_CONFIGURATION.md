# Catalog proxy and Trakt build configuration

Trakt credentials belong to the iWatch Trakt application, not the person signing
in. Obtain valid credentials from that application's owner. Do not commit them.

For local builds, copy `iWatch/Secrets.example.plist` to the ignored
`iWatch/Secrets.plist` and replace the applicable placeholder values privately.
The app target excludes both source plists from automatic resource copying.
The Configure Trakt phase constructs the built fallback from allowlisted Trakt
and optional account values only. It never copies the developer file wholesale.

Catalog JSON comes from TMDb through
`https://iwatch-api.tylerkeegan.com/tmdb/3`. iWatch sends requests without an API
key and has no direct-TMDb API fallback. Artwork still uses TMDb's image CDN.
Store the catalog credential only in the Cloudflare Worker configuration.
Do not set a TMDb key in local app configuration or Xcode Cloud for new builds.
If an older app release still uses its embedded key, keep that credential
separate until the migration is deployed and the retirement plan is approved.

For CI and Xcode Cloud, configure private environment variables
`TRAKT_CLIENT_ID` and `TRAKT_REDIRECT_URI` in the build service. Make them
available to the archive action. The build phase places them into the app
build product without changing the source plist. Use `main` as the workflow
source branch. Local Xcode does not inherit Xcode Cloud variables; use the
ignored local file. Environment values override the corresponding local
values. Keep shell tracing disabled and never print configuration values.

The HTTPS redirect is `https://tylerkeegan.com/iwatch/oauth/trakt`.
That value is registered in Trakt and the website association is deployed.
The build phase migrates the known legacy callback in its output without editing
local credential files; unknown callback values fail Release validation. The app supports
Apple's HTTPS authentication callback and declares both applinks and webcredentials
for tylerkeegan.com. Keep the legacy `com.tyler.iWatch://oauth/callback` registration
until the new flow has passed physical-device sign-in/reconnect verification.
New builds default to the HTTPS callback. Physical-device verification is still
required before uploading this authentication change.

OAuth uses a fresh in-memory S256 PKCE verifier for each attempt; state and verifier
are discarded after completion, cancellation, or disconnect. Token exchange and
refresh do not send a client secret. The build phase removes TRAKT_CLIENT_SECRET
from both built plists even if older local/CI inputs still contain it, without
editing the local source file. Remove obsolete CI configuration privately when
convenient. Never print or commit credentials.

Every Release build and archive validates the effective Trakt configuration.
Missing, whitespace-only, placeholder, or unresolved values stop the build.
Debug builds can omit Trakt configuration so local library development and
unit tests remain available. The phase runs on every build and reconstructs
configuration from the current allowlisted inputs so removed settings cannot
survive an incremental build. It strips legacy catalog and Trakt credentials
from the generated Info.plist. App-target script sandboxing is disabled so the
phase can update build-product configuration; this does not change the app's
runtime sandbox.

Before releasing a build with the TMDb proxy, confirm the public Worker is
deployed and passes catalog smoke checks. On the candidate build, verify browse,
search, details, and streaming-provider metadata from a physical device. The
archive should not contain a TMDb key field in Info.plist or the bundled fallback.

Before publishing, use a clean Release archive with the intended private
configuration, then verify sign-in, callback, initial import, token refresh, and
reconnect on a device. Never upload an archive that has not passed this check.
Credentials embedded in a native app can be extracted; build-service secret
storage protects the repository and logs, not the distributed binary.

Changing these inputs requires rebuilding and distributing the app. An installed
build with missing configuration cannot be repaired by retrying Connect.

Run `python3 scripts/test-trakt-configuration.py` to check configuration behavior.
On macOS this exercises Apple's real plist tools; other hosts use substitutes.

CloudKit schema verification uses a separate private workflow variable,
`CLOUDKIT_MANAGEMENT_TOKEN`. See `CLOUDKIT_RELEASE_CHECKLIST.md` for setup and
rotation. It is not an app API credential and must never go in Secrets.plist.
