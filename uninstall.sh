#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_FILE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/$(basename -- "${BASH_SOURCE[0]}")"
IDENTITY="$(dirname -- "$SCRIPT_FILE")/kernel/installation_identity.py"
if [[ $# == 0 || ( $# == 1 && "$1" == --confirm ) ]]; then
    exec python3 -I "$IDENTITY" locate "$(dirname -- "$SCRIPT_FILE")" "$SCRIPT_FILE" "$@"
fi
FRONTEND_PYTHON=""
PREFIX="${HOME}/.local/share/python-notebook-runtime-bridge/rc2"
KERNEL_NAME="py37-runtime-bridge-rc2-portable"
CONFIRM=0

usage() {
    echo "Usage:"
    echo "  bash uninstall.sh --frontend-python PATH [--prefix PATH] [--kernel-name NAME] [--confirm]"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --frontend-python)
            [[ $# -ge 2 ]] || exit 2
            FRONTEND_PYTHON="$2"
            shift 2 ;;
        --prefix)
            [[ $# -ge 2 ]] || exit 2
            PREFIX="$2"
            shift 2 ;;
        --kernel-name)
            [[ $# -ge 2 ]] || exit 2
            KERNEL_NAME="$2"
            shift 2 ;;
        --confirm)
            CONFIRM=1
            shift ;;
        -h|--help)
            usage
            exit 0 ;;
        *)
            echo "UNKNOWN_ARGUMENT: $1"
            exit 2 ;;
    esac
done

echo "===== 1. VERIFY ARGUMENTS ====="

[[ -x "$FRONTEND_PYTHON" ]] || {
    echo "FRONTEND_PYTHON_UNAVAILABLE"
    exit 1
}

[[ "$KERNEL_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || {
    echo "INVALID_KERNEL_NAME"
    exit 1
}

FRONTEND_PYTHON="$(cd -- "$(dirname -- "$FRONTEND_PYTHON")" && pwd -P)/$(basename -- "$FRONTEND_PYTHON")"

echo "===== 2. VERIFY PACKAGE OWNERSHIP ====="

[[ -d "$PREFIX" && ! -L "$PREFIX" ]] || {
    echo "PACKAGE_DIRECTORY_MISSING_OR_INVALID"
    exit 1
}

PREFIX="$(cd "$PREFIX" && pwd -P)"

[[ "$PREFIX" != "/" && "$PREFIX" != "$(readlink -m -- "$HOME")" ]] || {
    echo "UNSAFE_PREFIX_ABORT"
    exit 1
}

DATA_DIR="$("$FRONTEND_PYTHON" -I -c \
'import jupyter_core.paths; print(jupyter_core.paths.jupyter_data_dir())')"
[[ -n "$DATA_DIR" ]] || {
    echo "JUPYTER_DATA_DIR_UNAVAILABLE"
    exit 1
}

# Match the installer: a data-directory alias must identify the same real
# directory, while the identity check still rejects a symlinked kernels directory.
DATA_DIR="$(readlink -m -- "$DATA_DIR")"
KERNEL_DIR="$DATA_DIR/kernels/$KERNEL_NAME"
"$FRONTEND_PYTHON" -I "$IDENTITY" existing "$PREFIX" "$FRONTEND_PYTHON" "$DATA_DIR" "$KERNEL_NAME"

echo "===== 5. UNINSTALL PLAN ====="

echo "PACKAGE=$PREFIX"

echo "KERNEL=$KERNEL_DIR"

echo "BACKUPS_WILL_BE_PRESERVED"

if [[ "$CONFIRM" != 1 ]]; then
    echo "DRY_RUN_PASS"
    echo "NO_FILES_REMOVED"
    echo "Add --confirm to execute uninstall."
    exit 0
fi

echo "===== 6. REMOVE VERIFIED KERNEL ====="

rm -rf -- "$KERNEL_DIR"

echo "===== 7. REMOVE VERIFIED PACKAGE ====="

rm -rf -- "$PREFIX"

echo "===== UNINSTALL_SUCCESS ====="
echo "BACKUPS_PRESERVED"
