# Install and verify

Requires Bash, GNU coreutils, Linux x86_64 with glibc 2.28 or newer, and separate **CPython 3.7.17** and **CPython 3.11.18** venvs. Pass the venv executables, not the paths to which their symlinks resolve. Use fresh, dedicated environments. The installer does not roll back pip changes and does not support concurrent operations on an installation.

## Dependencies

Recommended: follow the README to fetch the pinned wheelhouse from PyPI. Give that directory to `--offline-wheelhouse`. Its two manifests must match the source-pinned filenames and hashes, and the metadata must match both package/version locks. The installer verifies both groups before using `pip --no-index --no-deps`. An old wheelhouse may contain different wheels and is not silently accepted.

If dependencies are already prepared, omit the dependency flag. The alternative `--install-deps` uses pip and the name/version locks, can access the network, and is not byte-pinned reproduction.

## Install and check

From the extracted source, set FRONT and BACK to the full venv Python paths and set WHEELS to the verified wheelhouse. Keep the example kernel name if you run the bundled smoke test, which looks up that exact name.

    work=$(mktemp -d)
    mkdir "$work/data" "$work/config" "$work/runtime"
    export JUPYTER_DATA_DIR="$work/data" JUPYTER_CONFIG_DIR="$work/config"
    export JUPYTER_RUNTIME_DIR="$work/runtime" MPLCONFIGDIR="$work/mpl"
    export RC2_PREFIX="$work/bridge"
    bash install.sh --frontend-python "$FRONT" --backend-python "$BACK" --prefix "$RC2_PREFIX" --kernel-name rc2-review-portable --offline-wheelhouse "$WHEELS"
    "$FRONT" -I -B acceptance_tests/synthetic_kernel_smoke.py

Kernel names are case-insensitive in Jupyter. Use a distinct name if any directory entry in the target Jupyter kernels directory already uses another capitalization of that name. The installer refuses the collision rather than overwriting or creating a second entry. Existing installations keep their original spelling for upgrade and explicit removal.

The dedicated kernel launcher must establish the bridge before running Jupyter's main loop. A failed startup exits instead of giving users a legacy kernel that can execute their cell normally. A cell exception prints its original traceback to stderr and sends a structured Jupyter failure (reported as a wrapper RuntimeError); the backend namespace remains usable. The health check also validates interpreter paths, stream separation, and PNG decoding. Start Jupyter with the same Jupyter data directory.

## Upgrade or remove

`--replace` is required for upgrade. The installer requires a matching local installation record, transaction marker, and full kernelspec before replacing either target. It can recognize a complete earlier installation layout; incomplete or mismatched installs require manual inspection and are not removed automatically. Old kernel specs are kept outside Jupyter's live kernels directory. Use the same prefix, frontend and Jupyter data directory for upgrade.

The installed uninstaller can locate the recorded paths. Review the dry run before removal:

    bash "$RC2_PREFIX/uninstall.sh"
    bash "$RC2_PREFIX/uninstall.sh" --confirm

Alternatively invoke the source or installed uninstaller with matching explicit arguments. The Jupyter data directory may be a symlink to the recorded directory; a different directory or symlinked `kernels` subdirectory is refused:

    bash uninstall.sh --frontend-python "$FRONT" --prefix "$RC2_PREFIX" --kernel-name rc2-review-portable
    bash uninstall.sh --frontend-python "$FRONT" --prefix "$RC2_PREFIX" --kernel-name rc2-review-portable --confirm

Both forms refuse missing or inconsistent installation metadata, including a missing/mismatched kernelspec. A confirmed removal does not delete the Python venvs or backups. The self-locating mode requires `python3` on PATH.
