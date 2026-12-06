#!/usr/bin/env bash
# Headless test (#949): smoke::preflight_macos_beta exits 2 with a "no Accessibility permission"
# reason when System Events refuses access (-25211 / -1719), so the report lists Mac as not run
# instead of filing false journey FAILs. Stubs osascript and pgrep; needs no app.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }

mkdir -p "$TMP/bin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/pgrep"
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/lsappinfo"
cat > "$TMP/osa" <<'OSA'
#!/bin/sh
case "$OSA_MODE" in
  denied) echo "execution error: osascript is not allowed assistive access. (-25211)" >&2; exit 1 ;;
  denied2) echo "execution error: System Events got an error: (-1719)" >&2; exit 1 ;;
  other) echo "boom" >&2; exit 1 ;;
  *) echo "Couch Tour Beta"; exit 0 ;;
esac
OSA
chmod +x "$TMP/bin/"* "$TMP/osa"

probe() { # mode -> sets RC, OUT
  OUT="$(PATH="$TMP/bin:$PATH" OSA_MODE="$1" CCTV_SMOKE_OSASCRIPT="$TMP/osa" CCTV_SMOKE_RESPONSIBLE_PROCESS=bash \
    bash -c 'source "$1/lib.sh"; smoke::preflight_macos_beta' _ "$DIR" 2>&1)"; RC=$?
}
probe denied;  [[ $RC == 2 && $OUT == *"no Accessibility permission for bash"* ]] && ok "-25211 exits 2 naming process" || bad "-25211 ($RC: $OUT)"
probe denied2; [[ $RC == 2 && $OUT == *"no Accessibility permission"* ]] && ok "-1719 exits 2" || bad "-1719 ($RC: $OUT)"
probe other;   [[ $RC == 2 && $OUT != *"no Accessibility permission"* ]] && ok "other probe failure exits 2" || bad "other ($RC: $OUT)"
probe granted; [[ $RC == 0 ]] && ok "granted passes" || bad "granted ($RC: $OUT)"
(( failures == 0 )) && echo "all ok" || exit 1
