#!/bin/sh
# Configures Trakt and optional Supabase settings after Copy Bundle Resources. Never prints values.
set -eu

bundle="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}"
info="${TARGET_BUILD_DIR}/${INFOPLIST_PATH:?}"
secrets="$bundle/Secrets.plist"
plistbuddy=/usr/libexec/PlistBuddy

fail() { echo "error: API configuration: $1" >&2; exit 1; }
read_key() {
    if [ -f "$1" ]; then
        "$plistbuddy" -c "Print :$2" "$1" 2>/dev/null || true
    fi
}
valid_value() {
    case "$1" in
        ''|*[![:space:]]*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        ''|*replace-with-*|*YOUR_*|*your-*|*'$('*|*'${'*) return 1 ;;
    esac
}

# The synchronized group excludes the ignored local plist. Rebuild a fresh
# bundled fallback from allowlisted values only; never copy a plist wholesale.
local_secrets="${SRCROOT:?}/iWatch/Secrets.plist"
/bin/rm -f "$secrets"
for key in TMDB_API_KEY TRAKT_CLIENT_ID TRAKT_CLIENT_SECRET TRAKT_REDIRECT_URI SUPABASE_URL SUPABASE_PUBLISHABLE_KEY; do
    /usr/bin/plutil -remove "$key" "$info" 2>/dev/null || true
done

# Exit before signing if the generated plist is unreadable or still has a legacy credential.
/usr/bin/plutil -lint "$info" >/dev/null 2>&1 || fail "Generated Info.plist is invalid."
for key in TMDB_API_KEY TRAKT_CLIENT_SECRET; do
    if "$plistbuddy" -c "Print :$key" "$info" >/dev/null 2>&1; then
        fail "Could not remove a legacy credential from the generated Info.plist."
    fi
done

# Environment variables override local configuration. The legacy TMDb key
# and Trakt client secret are never read from local configuration or CI.
for key in TRAKT_CLIENT_ID TRAKT_REDIRECT_URI SUPABASE_URL SUPABASE_PUBLISHABLE_KEY; do
    case "$key" in
        TRAKT_CLIENT_ID) value="${TRAKT_CLIENT_ID:-}" ;;
        TRAKT_REDIRECT_URI) value="${TRAKT_REDIRECT_URI:-}" ;;
        SUPABASE_URL) value="${SUPABASE_URL:-}" ;;
        SUPABASE_PUBLISHABLE_KEY) value="${SUPABASE_PUBLISHABLE_KEY:-}" ;;
    esac
    if [ -n "$value" ]; then
        # AppConfig prefers Info.plist. Preserve the environment override.
        /usr/bin/plutil -replace "$key" -string "$value" "$info"
    else
        value="$(read_key "$local_secrets" "$key")"
    fi
    if [ -n "$value" ]; then
        if [ ! -f "$secrets" ]; then
            /usr/bin/plutil -create xml1 "$secrets"
        fi
        /usr/bin/plutil -replace "$key" -string "$value" "$secrets"
    fi
done

# Migrate only the known legacy callback in the build product, never the local file.
redirect="$(read_key "$info" TRAKT_REDIRECT_URI)"
if [ -z "$redirect" ]; then redirect="$(read_key "$secrets" TRAKT_REDIRECT_URI)"; fi
case "$redirect" in
    ''|com.tyler.iWatch://oauth/callback|com.tyler.iwatch://oauth/callback)
        /usr/bin/plutil -replace TRAKT_REDIRECT_URI -string https://tylerkeegan.com/iwatch/oauth/trakt "$info" ;;
esac

# Debug remains usable without remote service configuration.
if [ "${CONFIGURATION:-}" != Release ] && [ "${ACTION:-}" != install ]; then
    exit 0
fi

for key in TRAKT_CLIENT_ID TRAKT_REDIRECT_URI; do
    value="$(read_key "$info" "$key")"
    if ! valid_value "$value"; then
        # An invalid nonempty Info value would mask the bundled fallback.
        if [ -n "$value" ]; then
            fail "$key in Info.plist is blank, unresolved, or a placeholder."
        fi
        value="$(read_key "$secrets" "$key")"
    fi
    if [ "$key" = TRAKT_REDIRECT_URI ] && [ -z "$value" ]; then
        value="https://tylerkeegan.com/iwatch/oauth/trakt"
    fi
    valid_value "$value" || fail "$key is missing or a placeholder. Supply private build environment variables or a local iWatch/Secrets.plist."
    if [ "$key" = TRAKT_REDIRECT_URI ]; then
        case "$value" in
            https://tylerkeegan.com/iwatch/oauth/trakt) ;;
            *) fail "TRAKT_REDIRECT_URI must use the registered HTTPS callback: https://tylerkeegan.com/iwatch/oauth/trakt. Match it exactly in the Trakt application settings." ;;
        esac
    fi
done
echo "Trakt release configuration validated."

# A cloud archive must not ship a model that Production cannot store.
case "${CI_XCODE_CLOUD:-}" in
    TRUE|true|YES|1) /usr/bin/env python3 "$SRCROOT/scripts/check-cloudkit-schema.py" --live ;;
esac
