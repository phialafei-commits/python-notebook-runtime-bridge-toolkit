"""Linux process-level smoke test for two simultaneously live kernels."""
import json, os, sys, tempfile, time
from pathlib import Path
from jupyter_client import KernelManager

NAME = 'rc2-review-portable'

def require(ok, detail):
    if not ok:
        raise RuntimeError(detail)

def process_identity(pid):
    try:
        # starttime, field 22, after the closing parenthesis of comm.
        return (Path('/proc') / str(pid) / 'stat').read_text().rsplit(')', 1)[1].split()[19]
    except FileNotFoundError:
        return None

class Session:
    def __init__(self, cwd):
        self.manager = KernelManager(kernel_name=NAME)
        expected = Path(os.environ['JUPYTER_DATA_DIR']) / 'kernels' / NAME
        require(Path(self.manager.kernel_spec.resource_dir) == expected, "Wrong kernelspec")
        self.client = None
        self.manager.start_kernel(cwd=str(cwd))
        try:
            self.client = self.manager.client()
            self.client.start_channels()
            self.client.wait_for_ready(timeout=35)
        except BaseException:
            self.close()
            raise

    def ask(self, code):
        key = self.client.execute(code, store_history=False)
        text = []
        while True:
            m = self.client.get_iopub_msg(timeout=30)
            if m['parent_header'].get('msg_id') != key:
                continue
            typ = m['msg_type']; data = m['content']
            if typ == 'error':
                raise AssertionError(str(data))
            if typ == 'stream':
                text.append(data['text'])
            if typ == 'status' and data['execution_state'] == 'idle':
                break
        return ''.join(text)

    def close(self):
        if self.client is not None:
            self.client.stop_channels()
        if self.manager.is_alive():
            self.manager.shutdown_kernel(now=False)
        require(not self.manager.is_alive(), "Kernel did not stop")

def wait_reaped(pid, identity):
    end = time.monotonic() + 10
    while time.monotonic() < end:
        if process_identity(pid) != identity:
            return
        time.sleep(.1)
    raise AssertionError('backend still exists after kernel shutdown: {}'.format(pid))

with tempfile.TemporaryDirectory(prefix='rc2-dual-') as tmp:
    one = Path(tmp)/'one'; two = Path(tmp)/'two'
    one.mkdir(); two.mkdir()
    a = b = None
    try:
        a = Session(one); b = Session(two)
        probe = 'import os, sys, json; print(json.dumps([os.getpid(), os.getcwd(), list(sys.version_info[:3])]))'
        pa, da, va = json.loads(a.ask(probe)); pb, db, vb = json.loads(b.ask(probe))
        ia = process_identity(pa); ib = process_identity(pb)
        require(ia and ib and pa != pb and va == vb == [3, 11, 18], "Backend process identity/version mismatch")
        require(Path(da) == one and Path(db) == two, "Backend cwd mismatch")
        a.ask('token = 101')
        require(b.ask("print('token' in globals())").strip() == 'False', "Namespace leaked into B")
        b.ask('token = 202')
        require(a.ask('print(token)').strip() == '101', "A namespace changed")
        require(b.ask('print(token)').strip() == '202', "B state did not persist")
        print('DISTINCT_BACKEND_PIDS_NAMESPACE_AND_CWD_PASS', flush=True)
        a.close(); wait_reaped(pa, ia); a = None
        require(process_identity(pb) == ib, "Sibling process changed")
        require(b.ask('print(token)').strip() == '202', "Sibling state changed")
        b.close(); wait_reaped(pb, ib); b = None
        print('BACKEND_PROCESSES_REAPED_WITH_SIBLING_UNAFFECTED_PASS', flush=True)
    finally:
        for running in (a, b):
            if running is not None:
                running.close()
