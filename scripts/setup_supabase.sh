#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

SUPABASE_BIN="${SUPABASE_BIN:-$(command -v supabase || true)}"
if [ -z "$SUPABASE_BIN" ] && [ -x "/opt/homebrew/bin/supabase" ]; then
    SUPABASE_BIN="/opt/homebrew/bin/supabase"
fi

if [ -z "$SUPABASE_BIN" ]; then
    echo "❌ Supabase CLI not found. Install it with: brew install supabase/tap/supabase"
    exit 1
fi

PROJECTS_JSON="$("$SUPABASE_BIN" projects list --output json 2>/dev/null || true)"
if [ -z "$PROJECTS_JSON" ] || ! printf '%s' "$PROJECTS_JSON" | python3 -c 'import json,sys; data=json.load(sys.stdin); assert isinstance(data, list)' 2>/dev/null; then
    echo "❌ Not logged in to Supabase CLI. Run 'supabase login' in your terminal first, then re-run ./scripts/setup_supabase.sh."
    exit 1
fi

PROJECT_REF="$(printf '%s' "$PROJECTS_JSON" | python3 -c '
import json, sys
projects = json.load(sys.stdin)
for p in projects:
    if p.get("name", "").lower() == "morph":
        print(p["id"])
        sys.exit(0)
if projects:
    print(projects[0]["id"])
')"

if [ -z "$PROJECT_REF" ]; then
    echo "❌ No Supabase project found in your account. Create one in Supabase or run: supabase projects create morph"
    exit 1
fi

echo "✅ Using Supabase project: $PROJECT_REF"

API_KEYS_JSON="$("$SUPABASE_BIN" projects api-keys --project-ref "$PROJECT_REF" --output json)"
ANON_KEY="$(printf '%s' "$API_KEYS_JSON" | python3 -c '
import json, sys
keys = json.load(sys.stdin)
for k in keys:
    if k.get("name") == "anon":
        print(k.get("api_key", ""))
        sys.exit(0)
')"

if [ -z "$ANON_KEY" ]; then
    echo "❌ Could not read anon API key for project $PROJECT_REF."
    exit 1
fi

mkdir -p "$HOME/.config/morph"
ENV_FILE="$HOME/.config/morph/.env"
touch "$ENV_FILE"
chmod 600 "$ENV_FILE"

python3 - "$ENV_FILE" "$PROJECT_REF" "$ANON_KEY" <<'PY'
import sys
from pathlib import Path

env_path = Path(sys.argv[1])
project_ref = sys.argv[2]
anon_key = sys.argv[3]
supabase_url = f"https://{project_ref}.supabase.co"

updates = {
    "MORPH_SUPABASE_PROJECT_REF": project_ref,
    "MORPH_SUPABASE_URL": supabase_url,
    "MORPH_SUPABASE_ANON_KEY": anon_key,
}

lines = env_path.read_text(encoding="utf-8").splitlines() if env_path.exists() else []
out = []
seen = set()
for line in lines:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("#"):
        key = stripped.split("=", 1)[0].strip()
        if key in updates:
            out.append(f"{key}={updates[key]}")
            seen.add(key)
            continue
    out.append(line)

for key, val in updates.items():
    if key not in seen:
        out.append(f"{key}={val}")

env_path.write_text("\n".join(l for l in out if l.strip()) + "\n", encoding="utf-8")
PY

echo "✅ Saved Supabase URL and anon key to $ENV_FILE"

"$SUPABASE_BIN" link --project-ref "$PROJECT_REF" >/dev/null 2>&1 || true
"$SUPABASE_BIN" db push --remote="$PROJECT_REF" --yes || echo "⚠️  Run 'supabase db push --remote=$PROJECT_REF' if database password is required."

if [ -n "${MORPH_GOOGLE_CLIENT_ID:-}" ] || [ -n "${MORPH_GOOGLE_CLIENT_SECRET:-}" ]; then
    if [ -z "${MORPH_GOOGLE_CLIENT_ID:-}" ] || [ -z "${MORPH_GOOGLE_CLIENT_SECRET:-}" ]; then
        echo "❌ Both MORPH_GOOGLE_CLIENT_ID and MORPH_GOOGLE_CLIENT_SECRET must be set."
        exit 1
    fi
    case "$MORPH_GOOGLE_CLIENT_ID" in
        "..."|your-*|*\<*|*\>*)
            echo "❌ MORPH_GOOGLE_CLIENT_ID is a placeholder ('$MORPH_GOOGLE_CLIENT_ID'). Paste your real Google Cloud OAuth Client ID (*.apps.googleusercontent.com)."
            exit 1
            ;;
        *.apps.googleusercontent.com)
            ;;
        *)
            echo "❌ MORPH_GOOGLE_CLIENT_ID must end with '.apps.googleusercontent.com' (got '$MORPH_GOOGLE_CLIENT_ID')."
            exit 1
            ;;
    esac
    case "$MORPH_GOOGLE_CLIENT_SECRET" in
        "..."|your-*|*\<*|*\>*)
            echo "❌ MORPH_GOOGLE_CLIENT_SECRET is a placeholder. Paste your real Google Cloud OAuth Client Secret."
            exit 1
            ;;
    esac
    "$SUPABASE_BIN" config push --remote="$PROJECT_REF" --yes
    echo "✅ Enabled Google Sign-In on Supabase project morph."
fi

echo "✅ Supabase setup complete for Morph."
