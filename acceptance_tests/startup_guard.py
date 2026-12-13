"""A broken bridge must never reach a running Jupyter frontend."""
import os
from pathlib import Path
import subprocess
import tempfile

from jupyter_client import KernelManager


name = 'rc2-review-portable'
manager = KernelManager(kernel_name=name)
with tempfile.TemporaryDirectory(prefix='rc2-startup-') as tmp:
    directory = Path(tmp)
    manager.connection_file = str(directory / 'test-connection.json')
    manager.write_connection_file()
    spec = manager.kernel_spec
    argv = [str(manager.connection_file) if x == '{connection_file}' else x for x in spec.argv]
    # A missing backend must prevent startup; the frontend's own Python is also
    # syntactically valid but must not pass the backend identity requirement.
    if argv[1] != '-I':
        raise RuntimeError('Unexpected launcher flags: ' + repr(argv[1:2]))
    for flags, expected_level in ((['-I'], b'0'), (['-I', '-O'], b'1')):
        check = subprocess.check_output(
            [argv[0], *flags, '-c', 'import sys; print(sys.flags.optimize)'], timeout=15)
        if check.strip() != expected_level:
            raise RuntimeError('Unexpected optimization level: ' + repr(check))
        for backend in (str(directory / 'missing-backend'), argv[0], '/bin/false'):
            env = dict(os.environ, RC2_BACKEND_PYTHON=backend)
            proc = subprocess.run([argv[0], *flags, *argv[2:]], cwd=tmp, env=env,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
            guard = b'RC2_BACKEND_IDENTITY_MISMATCH'
            if proc.returncode != 1 or guard not in proc.stderr:
                raise RuntimeError('Not a verified startup rejection at optimization level {}: {} {}'.format(
                    expected_level.decode(), proc.returncode, repr(proc.stderr)))
        print('INVALID_BACKENDS_EXIT_WITHOUT_STARTING_JUPYTER_PASS optimize={}'.format(
            expected_level.decode()), flush=True)
