# iWatch Friends v1 backend

This migration does not change the private SwiftData/CloudKit library, Trakt, the existing account-profile API, or production configuration. A username is optional. An exact handle lookup or unexpired invite reveals only a minimal profile card; handles are unique, case-insensitive ASCII. There is no list of stranger profiles. A link expires after 48 hours and is spent on a request; it never accepts a friendship. Requests and accepts must explicitly explain that acceptance shares both people's recent watches.

## Supabase RPC contract

Use a normal signed-in Supabase session. Public functions are security invokers; checked privileged functions and all storage are in the **non-exposed** `iwatch_friends` schema. Keep that schema out of Data API exposure. Application roles have no table privileges; watch-history reads require a current accepted relationship. Account deletion cascades via existing profiles and removes friend data; the final friendship ending clears the owner's last shared snapshot.

- `friends_me()`, `friends_set_handle(p_handle)`, `friends_lookup(p_handle)`, and `friends_preview_invite(p_token)` return rows with id, handle, and display_name. Empty means no match or no handle. Lookup is exact, not prefix search; at most 30 lookups per signed-in account per minute.
- `friends_create_invite()` returns token and expires_at. `friends_request(p_handle, p_expected_person)` returns the existing or new relationship ID, or null if the handle is missing or no longer matches the profile the user confirmed. `friends_request_invite(p_token)` returns the relationship ID. Reciprocal requests never auto-accept; use the normal incoming acceptance flow. At most 30 new requests per account per UTC day.
- `friends_list()` returns id, person_id, handle, display_name, direction (incoming/outgoing/friend), and created_at. `friends_respond(p_id, p_accept)` is recipient-only. `friends_remove(p_id)` is participant-only.
- `friends_history(p_friend, p_limit := 100)` returns up to 100 rows: media_kind (movie/episode), tmdb_id (show ID for episodes), season, episode, watched_at. Movies use zero for season/episode. No pagination in v1. Server authorization is checked on every read.
- `friends_publish_history(p_items, p_expected_owner)` atomically replaces the authenticated owner's shared recent snapshot, deduplicates exact repeats, and rejects publication without an accepted friend or if the session owner differs from the expected account. Send only the minimal recent history from a user-confirmed, fully loaded source. Never upload Trakt credentials or query the remote snapshot for the owner's own history. Do not persist other people's history after browsing.

## Verify in a disposable environment first

After starting and resetting the **local** Supabase project, run this using the local database URL from `supabase status`, not a hosted URL:

```bash
psql -X -v ON_ERROR_STOP=1 "<local database URL>" -f supabase/checks/friends_v1.sql
```

That matrix uses four synthetic accounts and rolls back, covering role grants, private profiles, exact uniqueness, wrong-account/stale-handle requests, invite expiry/reuse, mutual access, revocation, last-friend cleanup, and account deletion. Before internal use, also test the signed-in RPCs through PostgREST in staging, do a two-device publish/revoke pass with synthetic accounts, and confirm displays do not remain accessible after removal. No hosted or production deployment is performed by this migration draft.

## iWatch Card QR

An authenticated owner with a username calls `friends_card()` to reuse or create their opaque card token. An exported card uses the site path `/iwatch/friends/card/<token>`; it does not contain an account ID, username, email, or watch history. The same image is reusable, even after another account used it to request a connection or after a username change. The signed-in scanner calls `friends_preview_card(p_token)` and confirms the resulting minimal profile before `friends_request_card(p_token,p_expected_person)`. That RPC reuses the same pending-request and server rate limits as username invites, returning a UUID or null if the card is no longer valid. It never auto-accepts. `friends_regenerate_card()` retires the prior image immediately without affecting existing requests/friends or one-use invites. Account deletion revokes the card.

With the same disposable test database, also run:

```bash
psql -X -v ON_ERROR_STOP=1 "<local database URL>" -f supabase/checks/iwatch_card.sql
```
