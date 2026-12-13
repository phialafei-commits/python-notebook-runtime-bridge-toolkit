#!/usr/bin/env bash
# Exercise ordinary move failures against an existing isolated test installation.
set -euo pipefail
[[ $# == 5 ]] || { echo "Usage: $0 FRONTEND BACKEND PREFIX JUPYTER_DATA_DIR KERNEL" >&2; exit 2; }
F="$1"; B="$2"; P="$3"; export JUPYTER_DATA_DIR="$4"; N="$5"
K="$JUPYTER_DATA_DIR/kernels/$N"
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ "$P" == "$RC2_PREFIX" && -d "$P" && -d "$K" && "$N" == rc2-review-portable ]] || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/rc2-rollback.XXXXXXXX")
printf 'ROLLBACK_EVIDENCE=%s\n' "$T"
REAL_MV=$(command -v mv)
export REAL_MV P K
cat > "$T/mv" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
dest=${@: -1}
when=${MODE#*-}
case "${MODE%-*}" in
    prefix) wanted="$P";;
    kernel) wanted="$K";;
esac
# Only publication moves; allow actual recovery moves.
src=${@: -2:1}
if [[ "$dest" == "$wanted" && ( "$src" == *'/.rc2-stage.'*'/payload' || "$src" == *'/.rc2-review-portable.stage.'* ) ]]; then
    if [[ "$when" == after ]]; then "$REAL_MV" "$@"; fi
    exit 74
fi
exec "$REAL_MV" "$@"
SH
chmod +x "$T/mv"
snapshot() {
    find "$P" "$K" -type f -print0 | sort -z | xargs -0 -r sha256sum
}
snapshot > "$T/before.sha"
for MODE in prefix-before prefix-after kernel-before kernel-after; do
    set +e
    MODE="$MODE" PATH="$T:$PATH" bash "$ROOT/install.sh" --frontend-python "$F" --backend-python "$B"         --prefix "$P" --kernel-name "$N" --replace > "$T/$MODE.log" 2>&1
    rc=$?
    set -e
    [[ "$rc" == 74 ]] || { cat "$T/$MODE.log"; exit 1; }
    grep -q INSTALL_ROLLBACK_COMPLETE "$T/$MODE.log"
    snapshot > "$T/$MODE.after.sha"
    cmp "$T/before.sha" "$T/$MODE.after.sha"
    echo "ROLLBACK_${MODE}_PASS"
done
