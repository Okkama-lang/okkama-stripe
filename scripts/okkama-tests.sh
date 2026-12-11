#!/usr/bin/env bash
# A clean Blade project with a copy of this repository as pkg/stripe: blade
# sync, blade build of the quickstart, the quickstart run against the fake
# Responses API of tests/fake.ok (output compared with examples/quickstart.out), then
# every suite in tests/. Needs `okkama` and `blade` (0.7.5) on PATH; only
# 127.0.0.1 is contacted. OKKAMA_STRIPE_CHECK_ONLY=1 stops after blade sync
# and type-checks and lints every program.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="${OKKAMA_STRIPE_TEST_DIR:-$here/.test}/blade"
rm -rf "$work"
mkdir -p "$work/stripe" "$work/app/src" "$work/app/tests" "$work/app/tools"
(cd "$here" && git ls-files -co --exclude-standard | grep -v '^\.test/' | rsync -a --files-from=- ./ "$work/stripe/")
cd "$work/app"
cat > blade.toml <<TOML
[module]
name = "suite"
version = "1.0.0"

[build]
entry = "src/main.ok"
output = "target/quickstart.spb"

[dependencies]
stripe = { path = "../stripe", version = "0.1.0" }
TOML
cp "$here/examples/quickstart.ok" src/main.ok
cp "$here"/tests/*.ok tests/
cp "$here"/tools/*.ok tools/
blade sync
if [[ "${OKKAMA_STRIPE_CHECK_ONLY:-}" == 1 ]]; then
    for f in src/main.ok tests/*.ok tools/*.ok; do
        echo "== okkama check + lint $f"
        okkama check "$f"
        okkama lint "$f"
    done
    exit 0
fi
blade build

# The quickstart against the fake Stripe API.
rm -f "$work/port" "$work/stop"
okkama run tools/fake_server.ok "$work/port" "$work/stop" &
fake=$!
trap 'touch "$work/stop"; wait "$fake" 2>/dev/null || true' EXIT
for _ in $(seq 1 100); do [[ -s "$work/port" ]] && break; sleep 0.1; done
port="$(cat "$work/port")"
STRIPE_SECRET_KEY=sk_test_fake STRIPE_API_BASE="http://127.0.0.1:$port" blade run -- order-7 > "$work/quickstart.out"
diff -u "$here/examples/quickstart.out" "$work/quickstart.out"

for f in tests/*.ok; do
    [[ "$(basename "$f")" == fake.ok ]] && continue
    echo "== $(basename "$f" .ok)"
    okkama run -t "$f"
done
