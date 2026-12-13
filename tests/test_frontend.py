import contextlib
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

WORK = Path(__file__).resolve().parents[1]
PKG = WORK / "python_notebook_runtime_bridge"
sys.path.insert(0, str(WORK))

from python_notebook_runtime_bridge.frontend import RuntimeBridge

BACKEND = PKG / "backend.py"


class FakeShell:
    def __init__(self):
        self.user_ns = {}
        self.input_transformers_post = []


class FrontendTests(unittest.TestCase):

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.bridge = RuntimeBridge(
            os.environ.get("BRIDGE_BACKEND_PYTHON", sys.executable),
            BACKEND,
            working_directory=self.temp.name,
            log_path=Path(self.temp.name) / "backend.log",
            timeout=15,
        )

    def tearDown(self):
        self.bridge.close()
        self.temp.cleanup()

    def test_start_is_idempotent_and_restartable(self):
        first = self.bridge.start()
        process = self.bridge.process

        self.assertEqual(first["status"], "ready")
        self.assertIs(self.bridge.start(), first)
        self.assertIs(self.bridge.process, process)

        process.terminate()
        process.wait(timeout=5)

        restarted = self.bridge.start()

        self.assertEqual(restarted["status"], "ready")
        self.assertIsNot(self.bridge.process, process)

    def test_persistent_namespace_and_output(self):
        self.bridge.start()

        out = io.StringIO()
        err = io.StringIO()

        with contextlib.redirect_stdout(out), \
             contextlib.redirect_stderr(err):
            self.bridge.execute("x = 40")
            self.bridge.execute(
                "import sys\n"
                "print('FRONTEND_STDOUT')\n"
                "print('FRONTEND_STDERR', file=sys.stderr)\n"
                "x + 2"
            )

        self.assertIn("42", out.getvalue())
        self.assertIn("FRONTEND_STDOUT", out.getvalue())
        self.assertIn("FRONTEND_STDERR", err.getvalue())

    def test_exception_recovery(self):
        self.bridge.start()

        failed = self.bridge.request(
            "raise ValueError('EXPECTED_FRONTEND_ERROR')"
        )
        self.assertIn("EXPECTED_FRONTEND_ERROR", failed["error"])

        recovered = self.bridge.request("6 * 7")
        self.assertEqual(recovered["result"], "42")
        self.assertIsNone(recovered["error"])

    def test_image_display_and_cleanup(self):
        self.bridge.start()
        captured = []
        original = self.bridge.request

        def recording_request(source, timeout=None):
            result = original(source, timeout)
            captured.extend(result.get("images", []))
            return result

        self.bridge.request = recording_request

        with patch("IPython.display.display") as display_mock:
            self.bridge.execute(
                "import matplotlib.pyplot as plt\n"
                "plt.plot([1, 2], [1, 2])\n"
                "plt.show()"
            )

        self.assertEqual(len(captured), 1)
        self.assertTrue(display_mock.called)
        self.assertFalse(Path(captured[0]).exists())

    def test_transformer_install_uninstall(self):
        self.bridge.start()
        shell = FakeShell()

        self.bridge.install(shell)
        self.bridge.install(shell)

        self.assertEqual(len(shell.input_transformers_post), 1)

        transformed = shell.input_transformers_post[0](
            ["x = 40\n", "x + 2\n"]
        )

        self.assertTrue(
            transformed[-1].rstrip().endswith(";"),
            "Transformed bridge call must suppress IPython's raw return display",
        )

        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            exec("".join(transformed), shell.user_ns)

        self.assertIn("42", out.getvalue())

        self.bridge.uninstall()

        self.assertEqual(shell.input_transformers_post, [])
        self.assertNotIn("_bridge_execute", shell.user_ns)

    def test_close_releases_process(self):
        self.bridge.start()
        process = self.bridge.process

        self.bridge.close()

        self.assertIsNotNone(process.poll())
        self.assertIsNone(self.bridge.process)


if __name__ == "__main__":
    unittest.main(verbosity=2)
