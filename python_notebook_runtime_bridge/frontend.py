"""IPython frontend for Python Notebook Runtime Bridge."""

import json
import os
import select
import subprocess
import sys
import threading
from pathlib import Path


class RuntimeBridge:

    def __init__(
        self, python_executable, backend_script,
        working_directory=None, log_path=None,
        timeout=600, image_dpi=140, expected_backend_version=None,
    ):
        self.python = os.path.abspath(os.path.expanduser(str(python_executable)))
        self.backend = str(Path(backend_script).resolve())
        self.working_directory = str(
            Path(working_directory or os.getcwd()).resolve()
        )
        self.log_path = Path(
            log_path or Path(self.working_directory) / "runtime_bridge.log"
        )
        self.timeout = timeout
        self.image_dpi = image_dpi
        self.expected_backend_version = expected_backend_version
        self.process = None
        self.ready = None
        self.log_handle = None
        self.shell = None
        self.transformer = None
        self.lock = threading.Lock()
        def notebook_execute(source):
            self.execute(source)
            # Return None so IPython never renders the internal wire envelope.
        self.execute_callback = notebook_execute

    def _stop_process(self, graceful=True):
        process = self.process
        self.process = None
        self.ready = None

        if process is not None:
            if process.poll() is None:
                if graceful and process.stdin and not process.stdin.closed:
                    try:
                        process.stdin.close()
                    except OSError:
                        pass
                else:
                    process.terminate()

                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)

            for stream in (
                process.stdin, process.stdout, process.stderr
            ):
                if stream is not None and not stream.closed:
                    stream.close()

        if self.log_handle is not None:
            self.log_handle.close()
            self.log_handle = None

    def start(self):
        if self.process is not None:
            if self.process.poll() is None:
                return self.ready
            self._stop_process(graceful=False)

        for path in (self.python, self.backend):
            if not Path(path).is_file():
                raise FileNotFoundError(path)

        if not Path(self.working_directory).is_dir():
            raise NotADirectoryError(self.working_directory)

        if self.image_dpi <= 0:
            raise ValueError("image_dpi must be positive")

        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        self.log_handle = open(self.log_path, "a", encoding="utf-8")

        try:
            self.process = subprocess.Popen(
                [
                    self.python, "-u", self.backend,
                    "--working-directory", self.working_directory,
                    "--image-dpi", str(self.image_dpi),
                ],
                cwd=self.working_directory,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=self.log_handle,
                text=True,
                encoding="utf-8",
                bufsize=1,
            )

            ready = self.read_response(30)

            if ready.get("status") != "ready":
                raise RuntimeError(
                    f"Backend startup failed: {ready}"
                )

            if ready.get("protocol_version") != 1:
                raise RuntimeError(
                    f"Unsupported backend protocol: {ready}"
                )

            if self.expected_backend_version is not None and (
                ready.get("implementation") != "cpython"
                or ready.get("version_info") != list(self.expected_backend_version)
                or ready.get("executable") != self.python
            ):
                raise RuntimeError(f"Backend interpreter identity mismatch: {ready}")

            self.ready = ready
            return ready

        except BaseException:
            self._stop_process(graceful=False)
            raise

    def read_response(self, timeout=None):
        if self.process is None:
            raise RuntimeError("Backend has not started")

        ready, _, _ = select.select(
            [self.process.stdout], [], [],
            self.timeout if timeout is None else timeout,
        )

        if not ready:
            raise TimeoutError("Backend response timeout")

        line = self.process.stdout.readline()

        if not line:
            raise RuntimeError("Backend process exited unexpectedly")

        return json.loads(line)

    def request(self, source, timeout=None):
        if not isinstance(source, str):
            raise TypeError("source must be a string")

        if self.process is None or self.process.poll() is not None:
            raise RuntimeError("Backend is not running")

        with self.lock:
            try:
                self.process.stdin.write(
                    json.dumps(
                        {"code": source}, ensure_ascii=False
                    ) + "\n"
                )
                self.process.stdin.flush()

                response = self.read_response(timeout)

                if response.get("status") not in (
                    "done", "protocol_error"
                ):
                    raise RuntimeError(
                        f"Unexpected response: {response}"
                    )

                return response

            except (OSError, RuntimeError, TimeoutError, ValueError):
                # A lost response may desynchronize the JSONL protocol.
                self._stop_process(graceful=False)
                raise

    def execute(self, source):
        response = self.request(source)

        if response.get("stdout"):
            sys.stdout.write(response["stdout"])

        if response.get("stderr"):
            sys.stderr.write(response["stderr"])

        if response.get("error"):
            sys.stderr.write(response["error"])

        if response.get("has_result"):
            print(response["result"])

        from IPython.display import Image, display

        for filename in response.get("images", []):
            path = Path(filename)
            try:
                if path.is_file():
                    display(Image(data=path.read_bytes()))
            finally:
                try:
                    path.unlink()
                except FileNotFoundError:
                    pass

        if response.get("error"):
            kind = "Backend protocol error" if response["status"] == "protocol_error" else "Backend cell failed"
            detail = response["error"].strip().splitlines()[-1]
            raise RuntimeError(f"{kind}: {detail}")

        return response

    def transform_cell(self, lines):
        source = "".join(lines)

        if not source.strip():
            return lines

        if source.lstrip().startswith("_bridge_execute("):
            return lines

        return ["_bridge_execute(" + repr(source) + ");\n"]

    def install(self, shell=None):
        from IPython import get_ipython

        shell = shell or get_ipython()

        if shell is None:
            raise RuntimeError("An active IPython shell is required")

        if self.shell is not None and self.shell is not shell:
            self.uninstall()

        self.shell = shell
        shell.user_ns["_bridge_execute"] = self.execute_callback

        if self.transformer is None:
            owner = self

            def transformer(lines):
                return owner.transform_cell(lines)

            transformer.__name__ = "_runtime_bridge_cell_transformer"
            transformer._runtime_bridge_owner = self

            shell.input_transformers_post.append(transformer)
            self.transformer = transformer

        return self

    def uninstall(self):
        if self.shell is not None:
            if self.transformer is not None:
                self.shell.input_transformers_post = [
                    item for item in self.shell.input_transformers_post
                    if item is not self.transformer
                ]

            if (
                self.shell.user_ns.get("_bridge_execute")
                is self.execute_callback
            ):
                self.shell.user_ns.pop("_bridge_execute", None)

        self.shell = None
        self.transformer = None

    def close(self):
        self.uninstall()
        self._stop_process(graceful=True)

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, *args):
        self.close()
        return False
