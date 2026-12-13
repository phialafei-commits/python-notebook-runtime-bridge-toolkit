import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


WORK = Path(__file__).resolve().parents[1]
BACKEND = WORK / "python_notebook_runtime_bridge" / "backend.py"


class BackendTests(unittest.TestCase):

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        env = os.environ.copy()
        env["MPLBACKEND"] = "Agg"

        self.process = subprocess.Popen(
            [
                os.environ.get("BRIDGE_BACKEND_PYTHON", sys.executable),
                "-u",
                str(BACKEND),
                "--working-directory",
                self.temp.name
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            bufsize=1,
            env=env
        )

        self.ready = json.loads(self.process.stdout.readline())

        self.assertEqual(self.ready["status"], "ready")
        self.assertEqual(self.ready["protocol_version"], 1)

    def request(self, code):
        self.process.stdin.write(
            json.dumps({"code": code}) + "\n"
        )
        self.process.stdin.flush()

        return json.loads(self.process.stdout.readline())

    def close(self):
        process = self.process

        if process.poll() is None:
            if process.stdin and not process.stdin.closed:
                process.stdin.close()

            try:
                process.wait(timeout=15)
            except subprocess.TimeoutExpired:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)

        for stream in (
            process.stdin,
            process.stdout,
            process.stderr,
        ):
            if stream is not None and not stream.closed:
                stream.close()

        self.temp.cleanup()

    def tearDown(self):
        self.close()

    def test_persistent_namespace(self):
        first = self.request("x = 40")
        second = self.request("x + 2")

        self.assertEqual(first["status"], "done")
        self.assertEqual(second["result"], "42")

    def test_stdout_stderr_capture(self):
        result = self.request(
            "import sys\n"
            "print('HELLO_STDOUT')\n"
            "print('HELLO_STDERR', file=sys.stderr)\n"
            "7"
        )

        self.assertIn("HELLO_STDOUT", result["stdout"])
        self.assertIn("HELLO_STDERR", result["stderr"])
        self.assertEqual(result["result"], "7")

    def test_exception_recovery(self):
        failed = self.request(
            "raise ValueError('EXPECTED_ERROR')"
        )

        self.assertIn("EXPECTED_ERROR", failed["error"])

        recovered = self.request("6 * 7")

        self.assertEqual(recovered["status"], "done")
        self.assertEqual(recovered["result"], "42")
        self.assertIsNone(recovered["error"])

    def test_image_capture_and_cleanup(self):
        result = self.request(
            "import matplotlib.pyplot as plt\n"
            "plt.plot([1, 2], [1, 2])\n"
            "plt.show()"
        )

        self.assertEqual(len(result["images"]), 1)

        image_path = Path(result["images"][0])

        self.assertTrue(image_path.is_file())
        self.assertEqual(
            image_path.read_bytes()[:8],
            b"\x89PNG\r\n\x1a\n"
        )

        self.close()

        self.assertFalse(image_path.exists())

    def test_malformed_protocol_recovery(self):
        self.process.stdin.write("{invalid json\n")
        self.process.stdin.flush()

        error = json.loads(self.process.stdout.readline())

        self.assertEqual(error["status"], "protocol_error")

        recovered = self.request("20 + 22")

        self.assertEqual(recovered["result"], "42")


if __name__ == "__main__":
    unittest.main(verbosity=2)
