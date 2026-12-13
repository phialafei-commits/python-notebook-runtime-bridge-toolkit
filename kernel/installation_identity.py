"""Validate a complete RC2 installation before mutating either target."""
import json
import os
import re
import sys
from pathlib import Path

MARKER = 'PYTHON_NOTEBOOK_RUNTIME_BRIDGE_RC2'
BOOTSTRAP = 'kernel/rc2_kernel_bootstrap.py'


def refuse(reason):
    raise SystemExit(reason)


def read(path):
    if path.is_symlink() or not path.is_file():
        refuse('UNSAFE_OR_MISSING_INSTALLATION_METADATA: ' + path.name)
    return path.read_text(encoding='utf-8')


def read_record(prefix):
    if prefix.is_symlink() or not prefix.is_dir() or prefix.resolve() != prefix:
        refuse('PACKAGE_DIRECTORY_MISSING_OR_INVALID')
    if read(prefix / '.rc2-install-marker').strip() != MARKER:
        refuse('PACKAGE_OWNERSHIP_UNVERIFIED_ABORT')
    tx = read(prefix / '.rc2-transaction-id').strip()
    meta = json.loads(read(prefix / '.rc2-installation.json'))
    if not isinstance(meta, dict) or type(meta.get('schema')) is not int or meta['schema'] != 1:
        refuse('INVALID_INSTALLATION_SCHEMA')
    if meta.get('prefix') != str(prefix) or not re.fullmatch(r'[0-9a-f]{32}', tx) or meta.get('transaction_id') != tx:
        refuse('INVALID_INSTALLATION_IDENTITY')
    for key in ('frontend', 'backend', 'jupyter_data'):
        value = meta.get(key)
        if not isinstance(value, str) or not os.path.isabs(value) or os.path.normpath(value) != value or '\0' in value:
            refuse('INVALID_INSTALLATION_PATH: ' + key)
    name = meta.get('kernel')
    if not isinstance(name, str) or not re.fullmatch(r'[a-zA-Z0-9_.-]+', name) or name in ('.', '..'):
        refuse('INVALID_KERNEL_NAME')
    return meta


def verify(prefix, frontend, data, name, allow_legacy=False, expected_backend=None):
    meta = read_record(prefix)
    if (frontend, str(data), name) != (meta['frontend'], meta['jupyter_data'], meta['kernel']):
        refuse('INSTALLATION_ARGUMENT_MISMATCH')
    if expected_backend is not None and expected_backend != meta['backend']:
        refuse('INSTALLATION_BACKEND_MISMATCH')
    if not data.is_absolute() or data.resolve() != data or (data / 'kernels').is_symlink():
        refuse('UNSAFE_JUPYTER_DATA_DIR')
    kernel = data / 'kernels' / name
    if prefix == kernel or prefix in kernel.parents or kernel in prefix.parents:
        refuse('PREFIX_KERNEL_PATH_OVERLAP_ABORT')
    if kernel.is_symlink() or not kernel.is_dir():
        refuse('KERNEL_DIRECTORY_MISSING_OR_INVALID')
    spec = json.loads(read(kernel / 'kernel.json'))
    if not isinstance(spec, dict) or spec.get('rc2_transaction_id') != meta['transaction_id']:
        refuse('KERNEL_TRANSACTION_MISMATCH')
    bootstrap = str(prefix / BOOTSTRAP)
    read(prefix / BOOTSTRAP)
    modern = [frontend, '-I', bootstrap, '-f', '{connection_file}']
    legacy = [frontend, '-m', 'ipykernel_launcher', '-f', '{connection_file}', '--IPKernelApp.exec_files=' + bootstrap]
    if spec.get('argv') != modern and not (allow_legacy and spec.get('argv') == legacy):
        refuse('KERNEL_ARGV_MISMATCH')
    if spec.get('env') != {'RC2_BACKEND_PYTHON': meta['backend']}:
        refuse('KERNEL_ENV_MISMATCH')
    print('KERNEL_OWNERSHIP_VERIFIED', flush=True)


if __name__ == '__main__':
    mode, prefix, *args = sys.argv[1:]
    prefix = Path(prefix)
    if mode == 'locate':
        script, *flags = args
        meta = read_record(prefix)
        verify(prefix, meta['frontend'], Path(meta['jupyter_data']), meta['kernel'], allow_legacy=True)
        os.environ['JUPYTER_DATA_DIR'] = meta['jupyter_data']
        os.execvp('bash', ['bash', script, '--frontend-python', meta['frontend'], '--prefix', str(prefix), '--kernel-name', meta['kernel']] + flags)
    elif mode in ('existing', 'published'):
        frontend, data, name, *backend = args
        verify(prefix, frontend, Path(data), name, allow_legacy=mode == 'existing', expected_backend=backend[0] if backend else None)
    else:
        refuse('UNKNOWN_IDENTITY_MODE')
