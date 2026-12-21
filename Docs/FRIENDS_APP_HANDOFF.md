# Friends app integration

This app draft expects the paired Friends Supabase migration and test matrix.
Use a disposable environment and synthetic accounts; do not use real watch
history to verify permission rules. The app uses the signed-in user's existing
Supabase session, never a privileged credential.

- Account > My Watch History reads only the local, current-generation library.
- Account > Friends handles exact usernames, expiring invitations, pending
  requests, and friend histories. Forwarding a link does not confer access.
- Making or accepting a request is explicit consent to mutual recent history
  access after acceptance. Upload is gated separately in the client by that
  action on this installation and in the service by account and accepted
  friendship. A device that has not taken that action never uploads an
  unrelated local/iCloud library on sign-in. The server stores a bounded
  replacement snapshot; no Trakt IDs, watchlist, notes, tokens, device IDs,
  local record IDs, or profiles are included.
- The app refreshes an authorized, current account snapshot on foreground,
  library revision, and Friends refresh. The sender’s first upload after
  acceptance happens on their next eligible refresh, even outside Friends.
  This first pass does not poll in the background. Friends history is not
  persisted on the reading device.
- Verify account removal and server cleanup of Friends rows alongside the
  existing account deletion flow before release. Review App Store privacy
  disclosures, abuse handling/review requirements, and the site invite fallback.

## Cards and scanning

Card QR codes use durable opaque tokens distinct from invitations. Resetting
a QR makes already-exported tickets stop opening the profile, without affecting
accepted friends. The share sheet sends the rendered ticket and link; the app
asks for camera access only if someone chooses **Use Camera**. Paste fallback
uses the same friend preview and confirmation, and can be exercised in an
isolated simulator. Verify the actual Camera permission, optical contrast,
and real QR recognition on supported hardware before claiming hardware coverage.

## Links

The app already has `applinks:tylerkeegan.com` for the Trakt callback.
The site still needs separately authorized changes: add
`/iwatch/friends/invite/*` and `/iwatch/friends/card/*` to the existing association components for
`XKQ424HQ33.com.tyler.iWatch` without altering the Trakt callback, and provide
a no-store/no-referrer fallback page for people who do not have iWatch.
The page should not reflect the token into analytics or third-party content.
Verify the AASA document and test an actual HTTPS share on an installed iPhone.
The app also supports pasting the invite code, which does not depend on AASA;
the custom URL scheme is used by the synthetic simulator test only.
