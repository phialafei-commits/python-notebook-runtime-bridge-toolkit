import argparse
import ast
import contextlib
import io
import json
import os
import shutil
import sys
import tempfile
import traceback
import uuid
from pathlib import Path


def capture_figures(plt, image_dir, dpi=140):
    images = []
    for number in list(plt.get_fignums()):
        fig = plt.figure(number)
        path = os.path.join(image_dir, f"{uuid.uuid4().hex}.png")
        try:
            fig.savefig(path, bbox_inches="tight", dpi=dpi)
            images.append(path)
        finally:
            plt.close(number)
    return images


def execute_code(source, namespace, capture_show, images):
    stdout_buffer = io.StringIO()
    stderr_buffer = io.StringIO()
    error_text = None
    has_result = False
    result_text = None

    try:
        tree = ast.parse(source)

        with contextlib.redirect_stdout(stdout_buffer), \
             contextlib.redirect_stderr(stderr_buffer):

            if tree.body and isinstance(tree.body[-1], ast.Expr):
                preceding = tree.body[:-1]
                final_expr = tree.body[-1].value

                if preceding:
                    module = ast.Module(
                        body=preceding,
                        type_ignores=tree.type_ignores
                    )
                    exec(compile(module, "<cell>", "exec"), namespace)

                result = eval(
                    compile(ast.Expression(final_expr), "<cell>", "eval"),
                    namespace
                )

                if result is not None:
                    has_result = True
                    result_text = repr(result)
            else:
                exec(compile(tree, "<cell>", "exec"), namespace)

    except Exception:
        error_text = traceback.format_exc()

    finally:
        try:
            capture_show()
        except Exception:
            if error_text is None:
                error_text = traceback.format_exc()

    return {
        "status": "done",
        "stdout": stdout_buffer.getvalue(),
        "stderr": stderr_buffer.getvalue(),
        "error": error_text,
        "has_result": has_result,
        "result": result_text,
        "images": images,
    }


def run(working_directory=None, image_dpi=140):
    protocol_stdout = sys.stdout
    working_directory = str(
        Path(working_directory or os.getcwd()).resolve()
    )

    if not Path(working_directory).is_dir():
        raise NotADirectoryError(working_directory)

    os.chdir(working_directory)
    if working_directory not in sys.path:
        sys.path.insert(0, working_directory)

    os.environ["MPLBACKEND"] = "Agg"
    import matplotlib.pyplot as plt

    image_dir = tempfile.mkdtemp(
        prefix="python-notebook-runtime-bridge-"
    )

    namespace = {
        "__name__": "__main__",
        "__file__": str(
            Path(working_directory) / "__bridge_execution__.py"
        ),
    }

    def send(data):
        protocol_stdout.write(
            json.dumps(data, ensure_ascii=False) + "\n"
        )
        protocol_stdout.flush()

    send({
        "status": "ready",
        "python": sys.version,
        "implementation": sys.implementation.name,
        "version_info": list(sys.version_info[:3]),
        "executable": sys.executable,
        "working_directory": working_directory,
        "protocol_version": 1,
    })

    try:
        for line in sys.stdin:
            try:
                request = json.loads(line)
                if not isinstance(request, dict):
                    raise ValueError("Request must be a JSON object")

                source = request.get("code", "")
                if not isinstance(source, str):
                    raise TypeError("'code' must be a string")

                images = []

                def capture_show(*args, **kwargs):
                    images.extend(
                        capture_figures(plt, image_dir, image_dpi)
                    )

                plt.show = capture_show

                response = execute_code(
                    source, namespace, capture_show, images
                )
                send(response)

            except Exception:
                send({
                    "status": "protocol_error",
                    "error": traceback.format_exc(),
                })

    finally:
        plt.close("all")
        shutil.rmtree(image_dir, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--working-directory", default=os.getcwd())
    parser.add_argument("--image-dpi", type=int, default=140)
    args = parser.parse_args()
    run(args.working_directory, args.image_dpi)


if __name__ == "__main__":
    main()
