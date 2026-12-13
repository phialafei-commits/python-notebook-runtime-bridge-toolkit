#!/usr/bin/env bash
set -euo pipefail
[[ $# == 3 ]] || { echo 'Usage: bash acceptance_tests/from_zero.sh BASE_PY37 BASE_PY311 WHEELHOUSE' >&2; exit 2; }
front_base="$1"; back_base="$2"; wheels="$(cd -- "$3" && pwd -P)"
source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
T=$(mktemp -d); printf 'TEST_ROOT=%s\n' "$T"
mkdir "$T/home" "$T/data" "$T/config" "$T/runtime" "$T/other-data"
export HOME="$T/home" JUPYTER_DATA_DIR="$T/data" JUPYTER_CONFIG_DIR="$T/config" JUPYTER_RUNTIME_DIR="$T/runtime" MPLCONFIGDIR="$T/mpl" RC2_PREFIX="$T/bridge" PYTHONDONTWRITEBYTECODE=1
unset PYTHONPATH PYTHONHOME PYTHONOPTIMIZE VIRTUAL_ENV
"$front_base" -I -m venv "$T/frontend"
"$back_base" -I -m venv "$T/backend"
F="$T/frontend/bin/python"; B="$T/backend/bin/python"
"$F" -I -c 'import importlib.util; import sys; sys.exit(0 if importlib.util.find_spec("ipykernel") is None else 1)'
"$B" -I -c 'import importlib.util; import sys; sys.exit(0 if importlib.util.find_spec("matplotlib") is None else 1)'
echo VERIFIED_TWO_EMPTY_VENVS
net=()
if [[ "${RC2_TEST_NO_NETWORK:-0}" == 1 ]]; then unshare --net -- true; net=(unshare --net --); fi
N=rc2-review-portable
printf 'NETWORK_ISOLATION=%s\n' "${net[*]:-pip no-index}"
install_offline() {
    "${net[@]}" bash "$source_dir/install.sh" --frontend-python "$F" --backend-python "$B" --prefix "$RC2_PREFIX" --kernel-name "$N" --offline-wheelhouse "$1"
}
env_inventory() {
    find "$T/frontend" "$T/backend" -type f -print0 | sort -z | xargs -0 -r sha256sum
}
env_inventory > "$T/empty.sha"
cp -a --reflink=auto -- "$wheels" "$T/negative-wheels"
for role in frontend backend; do
    d="$T/negative-wheels/$role"
    read -r hash wheel < "$d/SHA256SUMS"
    mv -- "$d/$wheel" "$T/hidden-wheel"
    if install_offline "$T/negative-wheels" > "$T/$role-missing.log" 2>&1; then echo MISSING_WHEEL_ACCEPTED; exit 1; fi
    grep -q 'missing or symlink wheel' "$T/$role-missing.log"
    printf 'not the pinned wheel' > "$d/$wheel"
    if install_offline "$T/negative-wheels" > "$T/$role-damaged.log" 2>&1; then echo CORRUPTED_WHEEL_ACCEPTED; exit 1; fi
    grep -q 'wheel hash mismatch' "$T/$role-damaged.log"
    mv -f -- "$T/hidden-wheel" "$d/$wheel"
    test ! -e "$RC2_PREFIX"
    test ! -e "$JUPYTER_DATA_DIR/kernels/$N"
    env_inventory > "$T/$role-unchanged.sha"
    cmp "$T/empty.sha" "$T/$role-unchanged.sha"
done
echo MISSING_AND_DAMAGED_WHEELS_REFUSED_BEFORE_MUTATION_PASS
install_offline "$wheels"
# Reject another spelling of the same Jupyter kernel before touching either installation.
case_prefix="$T/case-collision"
case_log="$T/kernel-case-collision.log"
case_inventory() {
    find "$RC2_PREFIX" "$JUPYTER_DATA_DIR/kernels" -type f -print0 | sort -z | xargs -0 -r sha256sum
}
case_inventory > "$T/case-before.sha"
if bash "$source_dir/install.sh" --frontend-python "$F" --backend-python "$B" --prefix "$case_prefix" \
        --kernel-name RC2-Review-Portable > "$case_log" 2>&1; then
    echo KERNEL_CASE_COLLISION_ACCEPTED
    exit 1
fi
grep -q KERNEL_NAME_CASE_COLLISION "$case_log"
test ! -e "$case_prefix"
test ! -e "$JUPYTER_DATA_DIR/kernels/RC2-Review-Portable"
case_inventory > "$T/case-after.sha"
cmp "$T/case-before.sha" "$T/case-after.sha"
"$F" -I -B -c 'from jupyter_client.kernelspec import KernelSpecManager
import sys
m = KernelSpecManager(kernel_dirs=[sys.argv[1]], ensure_native_kernel=False)
want = {sys.argv[2]: sys.argv[1] + "/" + sys.argv[2]}
if m.find_kernel_specs() != want or m.get_kernel_spec(sys.argv[2].upper()).resource_dir != want[sys.argv[2]]:
    raise SystemExit("Jupyter kernel listing and lookup do not agree")' "$JUPYTER_DATA_DIR/kernels" "$N"
echo KERNEL_CASE_COLLISION_REFUSED_AND_JUPYTER_LOOKUP_CONSISTENT_PASS
for x in synthetic_kernel_smoke dual_kernel_lifecycle startup_guard; do timeout 240 "$F" -I -B "$source_dir/acceptance_tests/$x.py"; done
timeout 240 "$F" -I -B -O "$source_dir/acceptance_tests/synthetic_kernel_smoke.py"
echo OPTIMIZED_SMOKE_CLIENT_PASS
K="$JUPYTER_DATA_DIR/kernels/$N/kernel.json"; U="$RC2_PREFIX/uninstall.sh"
JUPYTER_DATA_DIR="$T/other-data" bash "$U" | tee "$T/uninstall-dry-run.log"
grep -q NO_FILES_REMOVED "$T/uninstall-dry-run.log"; test -f "$K"; echo SELF_LOCATING_DRY_RUN_PASS
cp "$K" "$T/spec.before"
P="$RC2_PREFIX/.rc2-transaction-id"
mv "$P" "$T/transaction.before"
if bash "$U" --confirm > "$T/uninstall-missing-marker.log" 2>&1; then echo MISSING_MARKER_UNSAFE; exit 1; fi
if bash "$U" --frontend-python "$F" --prefix "$RC2_PREFIX" --kernel-name "$N" --confirm > "$T/uninstall-explicit-missing-marker.log" 2>&1; then echo MISSING_MARKER_EXPLICIT_UNSAFE; exit 1; fi
[[ -f "$K" && -f "$U" && ! -e "$P" ]]
grep -q UNSAFE_OR_MISSING_INSTALLATION_METADATA "$T/uninstall-missing-marker.log"
grep -q UNSAFE_OR_MISSING_INSTALLATION_METADATA "$T/uninstall-explicit-missing-marker.log"
mv "$T/transaction.before" "$P"
if JUPYTER_DATA_DIR="$T/other-data" bash "$U" --frontend-python "$F" --prefix "$RC2_PREFIX" --kernel-name "$N" --confirm > "$T/uninstall-wrong-directory.log" 2>&1; then echo WRONG_DIRECTORY_UNSAFE; exit 1; fi
grep -q INSTALLATION_ARGUMENT_MISMATCH "$T/uninstall-wrong-directory.log"
[[ -f "$K" && -f "$U" ]]
echo MISSING_MARKER_AND_WRONG_DIRECTORY_REJECTED
"$B" -I -c 'import json,sys; from pathlib import Path; p=Path(sys.argv[1]); d=json.loads(p.read_text()); d["rc2_transaction_id"]="0"*32; p.write_text(json.dumps(d))' "$K"
if bash "$U" --confirm > "$T/uninstall-wrong-transaction.log" 2>&1; then echo WRONG_TRANSACTION_UNSAFE; exit 1; fi
grep -q KERNEL_TRANSACTION_MISMATCH "$T/uninstall-wrong-transaction.log"
if bash "$source_dir/install.sh" --frontend-python "$F" --backend-python "$B" --prefix "$RC2_PREFIX" --kernel-name "$N" --replace > "$T/upgrade-wrong-transaction.log" 2>&1; then echo WRONG_TRANSACTION_UPGRADE_UNSAFE; exit 1; fi
grep -q KERNEL_TRANSACTION_MISMATCH "$T/upgrade-wrong-transaction.log"
test -f "$K"; test -f "$U"; cp "$T/spec.before" "$K"; echo WRONG_TRANSACTION_REJECTED_WITH_TARGETS_PRESERVED
bash "$source_dir/acceptance_tests/rollback_paths.sh" "$F" "$B" "$RC2_PREFIX" "$JUPYTER_DATA_DIR" "$N"
if bash "$source_dir/install.sh" --frontend-python "$F" --backend-python "$B" --prefix "$RC2_PREFIX" --kernel-name "$N" > "$T/implicit-upgrade.log" 2>&1; then echo IMPLICIT_REPLACE_UNSAFE; exit 1; fi
grep -q EXISTING_INSTALLATION_ABORT "$T/implicit-upgrade.log"
cp "$P" "$T/transaction.valid"
bash "$source_dir/install.sh" --frontend-python "$F" --backend-python "$B" --prefix "$RC2_PREFIX" --kernel-name "$N" --replace > "$T/upgrade.log"
! cmp -s "$P" "$T/transaction.valid" || { echo UPGRADE_TRANSACTION_UNCHANGED; exit 1; }
find "$JUPYTER_DATA_DIR/.rc2-kernel-backups" -name kernel.json | grep -q kernel.json
[[ "$(find "$JUPYTER_DATA_DIR/kernels" -name kernel.json | wc -l)" -eq 1 ]]
echo UPGRADE_BACKUP_NOT_LISTED_AS_LIVE_KERNEL_PASS
ln -s "$JUPYTER_DATA_DIR" "$T/data-alias"
ln -s "$T/other-data" "$T/other-alias"
JUPYTER_DATA_DIR="$T/data-alias" bash "$U" --frontend-python "$F" --prefix "$RC2_PREFIX" --kernel-name "$N" > "$T/alias-dry-run.log"
grep -q NO_FILES_REMOVED "$T/alias-dry-run.log"
if JUPYTER_DATA_DIR="$T/other-alias" bash "$U" --frontend-python "$F" --prefix "$RC2_PREFIX" --kernel-name "$N" > "$T/wrong-alias.log" 2>&1; then
    echo WRONG_ALIAS_UNSAFE
    exit 1
fi
grep -q INSTALLATION_ARGUMENT_MISMATCH "$T/wrong-alias.log"
[[ -f "$K" && -f "$U" ]]
echo EXPLICIT_UNINSTALL_ALIAS_MATCHES_RECORDED_DIRECTORY_PASS
JUPYTER_DATA_DIR="$T/other-data" bash "$U" --confirm
[[ ! -e "$RC2_PREFIX" && ! -e "$(dirname "$K")" && -x "$F" && -x "$B" ]]
echo SELF_LOCATING_UNINSTALL_REMOVES_ONLY_INSTALLATION_PASS
