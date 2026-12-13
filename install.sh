#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

FRONTEND_PYTHON=""
BACKEND_PYTHON=""
PREFIX="${HOME}/.local/share/python-notebook-runtime-bridge/rc2"
KERNEL_NAME="py37-runtime-bridge-rc2-portable"
INSTALL_DEPS=0
OFFLINE_WHEELS=""
REPLACE=0

usage() {
    echo "Usage: bash install.sh --frontend-python PATH --backend-python PATH [--prefix PATH] [--kernel-name NAME] [--install-deps | --offline-wheelhouse DIR] [--replace]"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --frontend-python)
            [[ $# -ge 2 ]] || { echo "MISSING_FRONTEND_PYTHON"; exit 2; }
            FRONTEND_PYTHON="$2"; shift 2 ;;
        --backend-python)
            [[ $# -ge 2 ]] || { echo "MISSING_BACKEND_PYTHON"; exit 2; }
            BACKEND_PYTHON="$2"; shift 2 ;;
        --prefix)
            [[ $# -ge 2 ]] || { echo "MISSING_PREFIX"; exit 2; }
            PREFIX="$2"; shift 2 ;;
        --kernel-name)
            [[ $# -ge 2 ]] || { echo "MISSING_KERNEL_NAME"; exit 2; }
            KERNEL_NAME="$2"; shift 2 ;;
        --offline-wheelhouse)
            [[ $# -ge 2 && -n "$2" ]] || { echo MISSING_OFFLINE_WHEELHOUSE; exit 2; }
            OFFLINE_WHEELS="$2"; shift 2 ;;
        --install-deps)
            INSTALL_DEPS=1; shift ;;
        --replace)
            REPLACE=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            echo "Unknown argument: $1"
            usage
            exit 2 ;;
    esac
done

[[ -n "$FRONTEND_PYTHON" && -n "$BACKEND_PYTHON" ]] || {
    usage
    exit 2
}

[[ "$KERNEL_NAME" =~ ^[A-Za-z0-9._-]+$ && "$KERNEL_NAME" != . && "$KERNEL_NAME" != .. ]] || {
    echo "Invalid kernel name"
    exit 1
}

for PY in "$FRONTEND_PYTHON" "$BACKEND_PYTHON"; do
    [[ -x "$PY" ]] || {
        echo "Python unavailable: $PY"
        exit 1
    }
done

FRONTEND_PYTHON="$(cd -- "$(dirname -- "$FRONTEND_PYTHON")" && pwd -P)/$(basename -- "$FRONTEND_PYTHON")"
BACKEND_PYTHON="$(cd -- "$(dirname -- "$BACKEND_PYTHON")" && pwd -P)/$(basename -- "$BACKEND_PYTHON")"

PREFIX_INPUT="$PREFIX"

[[ -n "$PREFIX_INPUT" ]] || {
    echo "EMPTY_PREFIX_ABORT"
    exit 1
}

[[ ! -L "$PREFIX_INPUT" ]] || {
    echo "PREFIX_SYMLINK_ABORT"
    exit 1
}

case "$PREFIX_INPUT" in
    /*) ;;
    *) PREFIX_INPUT="$PWD/$PREFIX_INPUT" ;;
esac

PREFIX_BASE="$(basename -- "$PREFIX_INPUT")"

[[ "$PREFIX_BASE" != "." && "$PREFIX_BASE" != ".." && "$PREFIX_BASE" != "/" ]] || {
    echo "UNSAFE_PREFIX_NAME_ABORT"
    exit 1
}

PREFIX_PARENT="$(readlink -m -- "$(dirname -- "$PREFIX_INPUT")")"

if [[ "$PREFIX_PARENT" == "/" ]]; then
    PREFIX="/$PREFIX_BASE"
else
    PREFIX="$PREFIX_PARENT/$PREFIX_BASE"
fi

HOME_REAL="$(readlink -m -- "$HOME")"

[[ "$PREFIX" != "/" && "$PREFIX" != "$HOME_REAL" ]] || {
    echo "UNSAFE_PREFIX_ABORT"
    exit 1
}

[[ ! -L "$PREFIX" ]] || {
    echo "PREFIX_SYMLINK_ABORT"
    exit 1
}

echo "===== 1. PYTHON VERSION CHECK ====="

for role in frontend backend; do
    if [[ "$role" == frontend ]]; then PY="$FRONTEND_PYTHON"; want=3.7.17; else PY="$BACKEND_PYTHON"; want=3.11.18; fi
    "$PY" -I -c 'import platform,sys
actual = platform.python_version()
if (sys.implementation.name, actual) != ("cpython", sys.argv[1]):
    raise SystemExit("INTERPRETER_VERSION_MISMATCH: expected CPython %s, got %s %s" % (sys.argv[1], sys.implementation.name, actual))
print(actual)' "$want"
done

echo "===== 2. RESOLVE JUPYTER LOCATION ====="

# Resolve the Linux Jupyter data directory before dependency installation.
# Prefer the actual Jupyter API when already available.

if "$FRONTEND_PYTHON" -c \
    'import jupyter_core.paths' >/dev/null 2>&1; then

    DATA_DIR="$("$FRONTEND_PYTHON" -c \
        'import jupyter_core.paths; print(jupyter_core.paths.jupyter_data_dir())')"

elif [[ -n "${JUPYTER_DATA_DIR:-}" ]]; then

    DATA_DIR="$JUPYTER_DATA_DIR"

elif [[ -n "${XDG_DATA_HOME:-}" ]]; then

    DATA_DIR="$XDG_DATA_HOME/jupyter"

else

    DATA_DIR="$HOME/.local/share/jupyter"

fi

[[ -n "$DATA_DIR" ]] || {
    echo "JUPYTER_DATA_DIR_UNAVAILABLE"
    exit 1
}

DATA_DIR="$(readlink -m -- "$DATA_DIR")"

KERNEL_PARENT="$DATA_DIR/kernels"
KERNEL_DIR="$KERNEL_PARENT/$KERNEL_NAME"

[[ "$KERNEL_DIR" != "$PREFIX" &&
   "$KERNEL_DIR" != "$PREFIX/"* &&
   "$PREFIX" != "$KERNEL_DIR/"* ]] || {
    echo "PREFIX_KERNEL_PATH_OVERLAP_ABORT"
    exit 1
}

[[ ! -L "$KERNEL_PARENT" ]] || { echo UNSAFE_JUPYTER_KERNEL_DIRECTORY; exit 1; }

check_kernel_name_collision() {
    # Jupyter lowercases resource directory names when listing and resolving.
    # Keep exact-name upgrades compatible, but never create a second spelling.
    "$FRONTEND_PYTHON" -I -c '
from pathlib import Path
import sys
parent, name = Path(sys.argv[1]), sys.argv[2]
if parent.exists():
    for sibling in sorted(parent.iterdir()):
        if sibling.name != name and sibling.name.lower() == name.lower():
            raise SystemExit("KERNEL_NAME_CASE_COLLISION: {!r} conflicts with {!r}".format(name, sibling.name))
' "$KERNEL_PARENT" "$KERNEL_NAME"
}
check_kernel_name_collision

if [[ -e "$PREFIX" || -L "$PREFIX" || -e "$KERNEL_DIR" || -L "$KERNEL_DIR" ]]; then
    [[ "$REPLACE" == 1 ]] || { echo EXISTING_INSTALLATION_ABORT; exit 1; }
    echo "===== VERIFY EXISTING INSTALLATION OWNERSHIP ====="
    "$FRONTEND_PYTHON" -I "$SCRIPT_DIR/kernel/installation_identity.py" existing "$PREFIX" "$FRONTEND_PYTHON" "$DATA_DIR" "$KERNEL_NAME"
fi

echo "===== 3. DEPENDENCY PREPARATION ====="

if [[ -n "$OFFLINE_WHEELS" ]]; then
    [[ "$INSTALL_DEPS" != 1 ]] || { echo CONFLICTING_DEPENDENCY_OPTIONS; exit 2; }
    [[ -d "$OFFLINE_WHEELS" ]] || { echo MISSING_OFFLINE_WHEELHOUSE; exit 2; }
    for interp in "$FRONTEND_PYTHON" "$BACKEND_PYTHON"; do
        "$interp" -I -c 'import sys; sys.exit(0 if sys.prefix != sys.base_prefix else 1)' || { echo REQUIRE_DEDICATED_VENV; exit 2; }
    done
    "$BACKEND_PYTHON" -I "$SCRIPT_DIR/environment/offline_wheels.py" verify "$OFFLINE_WHEELS" "$SCRIPT_DIR"
    "$FRONTEND_PYTHON" -I "$SCRIPT_DIR/environment/offline_wheels.py" frontend "$OFFLINE_WHEELS" "$SCRIPT_DIR"
    "$BACKEND_PYTHON" -I "$SCRIPT_DIR/environment/offline_wheels.py" backend "$OFFLINE_WHEELS" "$SCRIPT_DIR"
elif [[ "$INSTALL_DEPS" == 1 ]]; then
    "$FRONTEND_PYTHON" -m pip install \
        -r "$SCRIPT_DIR/environment/frontend-py37.lock"

    "$BACKEND_PYTHON" -m pip install \
        -r "$SCRIPT_DIR/environment/backend-py311.lock"
fi

echo "===== 4. DEPENDENCY VALIDATION ====="

"$FRONTEND_PYTHON" -c \
'import IPython, ipykernel, jupyter_client, jupyter_core; print("FRONTEND_PASS")'

"$BACKEND_PYTHON" -c \
'import matplotlib, numpy, sklearn; print("BACKEND_PASS")'

echo "===== 5. VERIFY JUPYTER LOCATION ====="

ACTUAL_DATA_DIR="$("$FRONTEND_PYTHON" -c \
'import jupyter_core.paths; print(jupyter_core.paths.jupyter_data_dir())')"

ACTUAL_DATA_DIR="$(readlink -m -- "$ACTUAL_DATA_DIR")"

[[ "$ACTUAL_DATA_DIR" == "$DATA_DIR" ]] || {
    echo "JUPYTER_DATA_DIR_CHANGED_ABORT"
    echo "PRECHECK_DATA_DIR=$DATA_DIR"
    echo "ACTUAL_DATA_DIR=$ACTUAL_DATA_DIR"
    exit 1
}

echo "JUPYTER_DATA_DIR_VERIFIED"
check_kernel_name_collision

# A1.2: rollback-aware installation transaction.

TX_ID="$("$FRONTEND_PYTHON" -c 'import uuid; print(uuid.uuid4().hex)')"
[[ "$TX_ID" =~ ^[0-9a-f]{32}$ ]] || exit 1
STAGE=""
KERNEL_STAGE=""
PAYLOAD=""

PREFIX_BACKUP=""
KERNEL_BACKUP=""

PREFIX_BACKUP_MOVED=0
KERNEL_BACKUP_MOVED=0

PREFIX_PUBLISH_ATTEMPTED=0
KERNEL_PUBLISH_ATTEMPTED=0

SUCCESS=0
ROLLBACK_FAILED=0

path_exists() {
    [[ -e "$1" || -L "$1" ]]
}

prefix_is_ours() {
    local base="$1" marker="$1/.rc2-transaction-id"
    [[ -d "$base" && ! -L "$base" && -f "$marker" && ! -L "$marker" ]] &&
        [[ "$(cat -- "$marker")" == "$TX_ID" ]]
}

kernel_is_ours() {
    local base="$1" spec="$1/kernel.json"
    [[ -d "$base" && ! -L "$base" && -f "$spec" && ! -L "$spec" ]] || return 1
    "$FRONTEND_PYTHON" - "$spec" "$TX_ID" <<'PY_CHECK_TX'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as handle:
    spec = json.load(handle)
sys.exit(0 if isinstance(spec, dict) and spec.get("rc2_transaction_id") == sys.argv[2] else 1)
PY_CHECK_TX
}

cleanup() {
    local rc=$?

    trap - EXIT HUP INT TERM
    set +e

    if [[ "$SUCCESS" != 1 ]]; then

        echo "===== INSTALL ROLLBACK BEGIN =====" >&2

        # 1. Remove newly published Kernel.

        if [[ "$KERNEL_PUBLISH_ATTEMPTED" == 1 ]] &&
           [[ -n "$KERNEL_STAGE" ]] &&
           ! path_exists "$KERNEL_STAGE" &&
           path_exists "$KERNEL_DIR"; then

            if ! kernel_is_ours "$KERNEL_DIR"; then
                echo "ROLLBACK_KERNEL_OWNERSHIP_UNVERIFIED" >&2
                ROLLBACK_FAILED=1
            elif rm -rf -- "$KERNEL_DIR" && ! path_exists "$KERNEL_DIR"; then
                echo "ROLLBACK_NEW_KERNEL_REMOVED"
            else
                echo "ROLLBACK_NEW_KERNEL_REMOVE_FAILED"
                ROLLBACK_FAILED=1
            fi
        fi

        # 2. Remove newly published Prefix.

        if [[ "$PREFIX_PUBLISH_ATTEMPTED" == 1 ]] &&
           [[ -n "$PAYLOAD" ]] &&
           ! path_exists "$PAYLOAD" &&
           path_exists "$PREFIX"; then

            if path_exists "$KERNEL_DIR" || ! prefix_is_ours "$PREFIX"; then
                echo "ROLLBACK_PREFIX_PRESERVED" >&2
                ROLLBACK_FAILED=1
            elif rm -rf -- "$PREFIX" && ! path_exists "$PREFIX"; then
                echo "ROLLBACK_NEW_PREFIX_REMOVED"
            else
                echo "ROLLBACK_NEW_PREFIX_REMOVE_FAILED"
                ROLLBACK_FAILED=1
            fi
        fi

        # 3. Restore original Kernel.

        if [[ -n "$KERNEL_BACKUP" ]] &&
           path_exists "$KERNEL_BACKUP"; then

            if [[ "$KERNEL_BACKUP_MOVED" == 1 ]] ||
               ! path_exists "$KERNEL_DIR"; then

                if path_exists "$KERNEL_DIR"; then
                    echo "ROLLBACK_KERNEL_TARGET_OCCUPIED"
                    ROLLBACK_FAILED=1

                elif mv -Tn -- "$KERNEL_BACKUP" "$KERNEL_DIR" &&
                     ! path_exists "$KERNEL_BACKUP" &&
                     path_exists "$KERNEL_DIR"; then

                    echo "ROLLBACK_OLD_KERNEL_RESTORED"

                else
                    echo "ROLLBACK_OLD_KERNEL_RESTORE_FAILED"
                    ROLLBACK_FAILED=1
                fi
            fi

        elif [[ "$KERNEL_BACKUP_MOVED" == 1 ]]; then

            echo "ROLLBACK_KERNEL_BACKUP_MISSING"
            ROLLBACK_FAILED=1
        fi

        # 4. Restore original Prefix.

        if [[ -n "$PREFIX_BACKUP" ]] &&
           path_exists "$PREFIX_BACKUP"; then

            if [[ "$PREFIX_BACKUP_MOVED" == 1 ]] ||
               ! path_exists "$PREFIX"; then

                if path_exists "$PREFIX"; then
                    echo "ROLLBACK_PREFIX_TARGET_OCCUPIED"
                    ROLLBACK_FAILED=1

                elif mv -Tn -- "$PREFIX_BACKUP" "$PREFIX" &&
                     ! path_exists "$PREFIX_BACKUP" &&
                     path_exists "$PREFIX"; then

                    echo "ROLLBACK_OLD_PREFIX_RESTORED"

                else
                    echo "ROLLBACK_OLD_PREFIX_RESTORE_FAILED"
                    ROLLBACK_FAILED=1
                fi
            fi

        elif [[ "$PREFIX_BACKUP_MOVED" == 1 ]]; then

            echo "ROLLBACK_PREFIX_BACKUP_MISSING"
            ROLLBACK_FAILED=1
        fi

    fi

    # 5. Remove temporary workspaces.

    if [[ -n "$STAGE" ]] && path_exists "$STAGE"; then
        if ! rm -rf -- "$STAGE"; then
            echo "STAGE_CLEANUP_FAILED"
            [[ "$SUCCESS" == 1 ]] || ROLLBACK_FAILED=1
        fi
    fi

    if [[ -n "$KERNEL_STAGE" ]] &&
       path_exists "$KERNEL_STAGE"; then

        if ! rm -rf -- "$KERNEL_STAGE"; then
            echo "KERNEL_STAGE_CLEANUP_FAILED"
            [[ "$SUCCESS" == 1 ]] || ROLLBACK_FAILED=1
        fi
    fi

    if [[ "$ROLLBACK_FAILED" == 1 ]]; then
        echo "INSTALL_ROLLBACK_INCOMPLETE" >&2
        rc=90

    elif [[ "$SUCCESS" != 1 ]]; then
        echo "INSTALL_ROLLBACK_COMPLETE" >&2
    fi

    exit "$rc"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# 1. Create staging directories.

mkdir -p "$(dirname "$PREFIX")" "$KERNEL_PARENT"

STAGE="$(mktemp -d "$(dirname "$PREFIX")/.rc2-stage.XXXXXX")"

KERNEL_STAGE="$(mktemp -d "$KERNEL_PARENT/.${KERNEL_NAME}.stage.XXXXXX")"

PAYLOAD="$STAGE/payload"

mkdir -p "$PAYLOAD/python_notebook_runtime_bridge"
mkdir -p "$PAYLOAD/kernel"
mkdir -p "$PAYLOAD/environment"

cp -a "$SCRIPT_DIR/python_notebook_runtime_bridge/." \
    "$PAYLOAD/python_notebook_runtime_bridge/"

cp "$SCRIPT_DIR/kernel/"*.py "$PAYLOAD/kernel/"

cp "$SCRIPT_DIR/environment/"*.lock \
    "$PAYLOAD/environment/"

cp "$SCRIPT_DIR/INSTALL.md" "$SCRIPT_DIR/uninstall.sh" "$PAYLOAD/"
"$FRONTEND_PYTHON" -I - "$PAYLOAD/.rc2-installation.json" "$PREFIX" "$FRONTEND_PYTHON" "$BACKEND_PYTHON" "$DATA_DIR" "$KERNEL_NAME" "$TX_ID" <<'PY_CONFIG'
import json
import os
import sys
output, prefix, frontend, backend, jupyter_data, kernel, tx_id = sys.argv[1:]
with open(output, 'x', encoding='utf-8') as f:
    os.fchmod(f.fileno(), 0o600)
    json.dump(dict(schema=1,prefix=prefix,frontend=frontend,backend=backend,jupyter_data=jupyter_data,kernel=kernel,transaction_id=tx_id),f,sort_keys=True)
    f.write('\n')
PY_CONFIG

printf "%s\n" "PYTHON_NOTEBOOK_RUNTIME_BRIDGE_RC2" \
    > "$PAYLOAD/.rc2-install-marker"
printf '%s\n' "$TX_ID" > "$PAYLOAD/.rc2-transaction-id"

# 2. Generate Kernel specification.

echo "===== 4. GENERATE KERNEL SPEC ====="

"$FRONTEND_PYTHON" - \
    "$FRONTEND_PYTHON" \
    "$BACKEND_PYTHON" \
    "$PREFIX/kernel/rc2_kernel_bootstrap.py" \
    "$KERNEL_STAGE/kernel.json" "$TX_ID" <<'PY'
import json
import os
import sys

frontend, backend, bootstrap, output, tx_id = sys.argv[1:]

spec = {
    "rc2_transaction_id": tx_id,
    "argv": [
        os.path.abspath(frontend),
        "-I",
        os.path.abspath(bootstrap),
        "-f",
        "{connection_file}"
    ],
    "display_name": "Python 3.7 Runtime Bridge RC2",
    "language": "python",
    "env": {
        "RC2_BACKEND_PYTHON": os.path.abspath(backend)
    },
    "metadata": {
        "debugger": True
    }
}

with open(output, "w") as f:
    json.dump(spec, f, indent=2)

print("KERNEL_SPEC_GENERATED")
PY

# 3. Validate staging payload.

[[ -d "$PAYLOAD" ]]
[[ -f "$PAYLOAD/.rc2-install-marker" ]]
[[ -f "$PAYLOAD/kernel/rc2_kernel_bootstrap.py" ]]
[[ -f "$KERNEL_STAGE/kernel.json" ]]
prefix_is_ours "$PAYLOAD"
kernel_is_ours "$KERNEL_STAGE"

echo "STAGING_VALIDATION_PASS"

# 4. Backup existing installation.

echo "===== 5. BACKUP EXISTING INSTALLATION ====="

STAMP="$(date -u +%Y%m%dT%H%M%SZ)_$$"

if path_exists "$PREFIX"; then

    CANDIDATE="${PREFIX}.backup.${STAMP}"

    if path_exists "$CANDIDATE"; then
        echo "PREFIX_BACKUP_COLLISION_ABORT"
        exit 1
    fi

    PREFIX_BACKUP="$CANDIDATE"

    mv -Tn -- "$PREFIX" "$PREFIX_BACKUP"

    if path_exists "$PREFIX"; then
        echo "PREFIX_BACKUP_MOVE_FAILED"
        exit 1
    fi

    PREFIX_BACKUP_MOVED=1

    [[ -d "$PREFIX_BACKUP" ]] || {
        echo "PREFIX_BACKUP_VERIFICATION_FAILED"
        exit 1
    }

    echo "PREFIX_BACKUP_VERIFIED"
fi

if path_exists "$KERNEL_DIR"; then

    KERNEL_BACKUP_ROOT="$DATA_DIR/.rc2-kernel-backups"
    [[ ! -L "$KERNEL_BACKUP_ROOT" ]] || { echo UNSAFE_KERNEL_BACKUP_DIRECTORY; exit 1; }
    mkdir -p -- "$KERNEL_BACKUP_ROOT"
    CANDIDATE="$KERNEL_BACKUP_ROOT/${KERNEL_NAME}.backup.${STAMP}"

    if path_exists "$CANDIDATE"; then
        echo "KERNEL_BACKUP_COLLISION_ABORT"
        exit 1
    fi

    KERNEL_BACKUP="$CANDIDATE"

    mv -Tn -- "$KERNEL_DIR" "$KERNEL_BACKUP"

    if path_exists "$KERNEL_DIR"; then
        echo "KERNEL_BACKUP_MOVE_FAILED"
        exit 1
    fi

    KERNEL_BACKUP_MOVED=1

    [[ -d "$KERNEL_BACKUP" ]] || {
        echo "KERNEL_BACKUP_VERIFICATION_FAILED"
        exit 1
    }

    echo "KERNEL_BACKUP_VERIFIED"
fi

# 5. Publish Prefix and Kernel.

echo "===== 6. PUBLISH INSTALLATION ====="

if path_exists "$PREFIX"; then
    echo "PREFIX_DESTINATION_OCCUPIED_ABORT"
    exit 1
fi

PREFIX_PUBLISH_ATTEMPTED=1

mv -Tn -- "$PAYLOAD" "$PREFIX"

if path_exists "$PAYLOAD"; then
    echo "PREFIX_PUBLISH_FAILED"
    exit 1
fi

[[ -d "$PREFIX" ]] || {
    echo "PREFIX_PUBLISH_VERIFICATION_FAILED"
    exit 1
}

echo "PREFIX_PUBLISHED"

if path_exists "$KERNEL_DIR"; then
    echo "KERNEL_DESTINATION_OCCUPIED_ABORT"
    exit 1
fi

KERNEL_PUBLISH_ATTEMPTED=1

mv -Tn -- "$KERNEL_STAGE" "$KERNEL_DIR"

if path_exists "$KERNEL_STAGE"; then
    echo "KERNEL_PUBLISH_FAILED"
    exit 1
fi

[[ -d "$KERNEL_DIR" ]] || {
    echo "KERNEL_PUBLISH_VERIFICATION_FAILED"
    exit 1
}

echo "KERNEL_PUBLISHED"

# 6. Verify the complete published installation.

echo "===== 7. VERIFY PUBLISHED INSTALLATION ====="

[[ -f "$PREFIX/.rc2-install-marker" ]]
[[ -f "$PREFIX/kernel/rc2_kernel_bootstrap.py" ]]
[[ -f "$KERNEL_DIR/kernel.json" ]]
prefix_is_ours "$PREFIX"
kernel_is_ours "$KERNEL_DIR"

grep -Fxq \
    "PYTHON_NOTEBOOK_RUNTIME_BRIDGE_RC2" \
    "$PREFIX/.rc2-install-marker"

"$FRONTEND_PYTHON" -I "$SCRIPT_DIR/kernel/installation_identity.py" published "$PREFIX" "$FRONTEND_PYTHON" "$DATA_DIR" "$KERNEL_NAME" "$BACKEND_PYTHON"

echo "PUBLISHED_INSTALLATION_VERIFIED"

# 7. Commit.

SUCCESS=1

echo "===== INSTALLATION PASS ====="
echo "PREFIX=$PREFIX"
echo "KERNEL=$KERNEL_NAME"
echo "KERNEL_DIR=$KERNEL_DIR"
echo "FRONTEND=$FRONTEND_PYTHON"
echo "BACKEND=$BACKEND_PYTHON"

[[ -z "$PREFIX_BACKUP" ]] || echo "PREFIX_BACKUP=$PREFIX_BACKUP"
[[ -z "$KERNEL_BACKUP" ]] || echo "KERNEL_BACKUP=$KERNEL_BACKUP"

