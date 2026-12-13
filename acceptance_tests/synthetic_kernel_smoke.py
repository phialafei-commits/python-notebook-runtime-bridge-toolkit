"""Use Jupyter messages, not console tokens alone, to verify an installed bridge."""
import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import time

from jupyter_client import KernelManager


def require(ok, detail):
    if not ok:
        raise RuntimeError(detail)


def run_cell(client, code):
    request = client.execute(code, store_history=False)
    streams = {'stdout': [], 'stderr': []}
    images, errors = [], []
    end = time.monotonic() + 45

    def remaining():
        value = end - time.monotonic()
        require(value > 0, 'Jupyter cell timed out')
        return value

    while True:
        msg = client.get_iopub_msg(timeout=remaining())
        if msg['parent_header'].get('msg_id') != request:
            continue
        kind, content = msg['msg_type'], msg['content']
        if kind == 'stream':
            streams[content['name']].append(content['text'])
        elif kind == 'execute_result':
            raise RuntimeError('Unexpected direct IPython result; bridge must not echo its wire envelope')
        elif kind == 'display_data':
            png = content.get('data', {}).get('image/png')
            if png is not None:
                images.append(base64.b64decode("".join(png.split()), validate=True))
        elif kind == 'error':
            errors.append(content)
        elif kind == 'status' and content['execution_state'] == 'idle':
            break
    while True:
        reply = client.get_shell_msg(timeout=remaining())
        if reply['parent_header'].get('msg_id') == request:
            require(reply['msg_type'] == 'execute_reply', 'Missing execute_reply')
            break
    return ({channel: ''.join(parts) for channel, parts in streams.items()},
            images, errors, reply['content'])


def main():
    require(sys.implementation.name == 'cpython' and sys.version_info[:3] == (3, 7, 17),
            'Smoke test must use the CPython 3.7.17 frontend')
    prefix = Path(os.environ['RC2_PREFIX'])
    data = Path(os.environ['JUPYTER_DATA_DIR'])
    name = 'rc2-review-portable'
    spec_file = data / 'kernels' / name / 'kernel.json'
    spec = json.loads(spec_file.read_text())
    require(spec['argv'] == [sys.executable, '-I', str(prefix / 'kernel' / 'rc2_kernel_bootstrap.py'),
                             '-f', '{connection_file}'], 'Wrong frontend or launcher')
    require(spec['rc2_transaction_id'] == (prefix / '.rc2-transaction-id').read_text().strip(),
            'Transaction mismatch')
    backend = spec['env']['RC2_BACKEND_PYTHON']
    manager = KernelManager(kernel_name=name)
    require(Path(manager.kernel_spec.resource_dir) == spec_file.parent, 'Unexpected kernelspec')
    client = None
    try:
        manager.start_kernel(cwd=str(data.parent))
        client = manager.client()
        client.start_channels()
        client.wait_for_ready(timeout=50)

        def ok(code):
            streams, images, errors, reply = run_cell(client, code)
            require(reply['status'] == 'ok' and not errors, 'Unexpected cell failure: ' + str(reply))
            return streams, images

        streams, _ = ok("import sys, json; x=40; print(json.dumps([sys.implementation.name, list(sys.version_info[:3]), sys.executable]))")
        require(json.loads(streams['stdout']) == ['cpython', [3, 11, 18], backend],
                'Cell did not run on the configured CPython 3.11.18 interpreter')
        streams, _ = ok('x + 2')
        require(streams['stdout'].strip() == '42', 'State or expression result did not persist')
        streams, _ = ok("print('A_STDOUT'); print('A_STDERR', file=sys.stderr)")
        require(streams == {'stdout': 'A_STDOUT\n', 'stderr': 'A_STDERR\n'}, 'Wrong output channels')
        streams, _, errors, reply = run_cell(client, "raise ValueError('EXPECTED_RECOVERABLE_ERROR')")
        require(reply['status'] == 'error' and len(errors) == 1 and
                errors[0]['ename'] == reply['ename'] == 'RuntimeError' and
                'Backend cell failed: ValueError: EXPECTED_RECOVERABLE_ERROR' in reply['evalue'] and
                'ValueError: EXPECTED_RECOVERABLE_ERROR' in streams['stderr'],
                'Backend failure did not reach stderr and the structured Jupyter reply')
        streams, _ = ok('print(x + 2)')
        require(streams['stdout'].strip() == '42', 'State was lost after error')
        _, images = ok('import matplotlib.pyplot as plt; plt.plot([0,1],[1,0]); plt.show()')
        require(len(images) == 1, 'Expected one figure')
        subprocess.run([backend, '-I', '-c',
                        'import io,sys; from PIL import Image; data=sys.stdin.buffer.read(); '
                        'im=Image.open(io.BytesIO(data)); im.verify(); '
                        'im=Image.open(io.BytesIO(data)); im.load(); '
                        'sys.exit(0 if im.format=="PNG" and min(im.size)>0 else 1)'],
                       input=images[0], check=True, timeout=20)
    finally:
        if client is not None:
            client.stop_channels()
        if manager.has_kernel:
            manager.shutdown_kernel(now=True)
    require(not manager.is_alive(), 'Kernel still running')
    print('BACKEND_VERSION_STATE_STREAMS_RECOVERY_PNG_PASS')
    print('KERNEL_SHUTDOWN_PASS')


if __name__ == '__main__':
    main()
