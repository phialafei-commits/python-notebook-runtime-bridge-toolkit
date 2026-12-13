"""Start the bridge before Jupyter accepts any cell requests."""
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main():
    if sys.implementation.name != 'cpython' or sys.version_info[:3] != (3, 7, 17):
        raise SystemExit('RC2_FRONTEND_VERSION_MISMATCH')
    configured = os.environ.get('RC2_BACKEND_PYTHON')
    if not configured or not Path(configured).is_absolute():
        raise SystemExit('RC2_BACKEND_PYTHON must be an absolute executable path')
    if not Path(configured).is_file():
        raise SystemExit('RC2_BACKEND_IDENTITY_MISMATCH: configured interpreter not found')
    if os.path.abspath(configured) == sys.executable:
        raise SystemExit('RC2_BACKEND_IDENTITY_MISMATCH: frontend is not the backend')
    from ipykernel.kernelapp import IPKernelApp
    sys.path.insert(0, str(ROOT))
    from python_notebook_runtime_bridge.frontend import RuntimeBridge

    bridge = RuntimeBridge(
        python_executable=configured,
        backend_script=ROOT / 'python_notebook_runtime_bridge' / 'backend.py',
        working_directory=os.getcwd(),
        log_path=Path.cwd() / '.runtime_bridge' / 'runtime_bridge.log',
        timeout=600,
        image_dpi=140,
        expected_backend_version=(3, 11, 18),
    )
    try:
        try:
            bridge.start()
        except Exception as exc:
            raise RuntimeError('RC2_BACKEND_IDENTITY_MISMATCH: backend startup failed') from exc
        app = IPKernelApp.instance()
        app.initialize()
        bridge.install(app.shell)
        app.start()
    finally:
        bridge.close()


if __name__ == '__main__':
    main()
