# Python Notebook Runtime Bridge

Run trusted notebook code in a CPython 3.11.18 backend from a Jupyter kernel using CPython 3.7.17.

The bridge keeps the backend alive between cells, forwards stdout and stderr separately, reports execution errors through Jupyter, and displays Matplotlib output. It lets an existing Jupyter installation use a separate Python environment for notebook execution.

## Requirements

- Linux x86_64 with glibc 2.28 or newer, Bash, and GNU coreutils.
- CPython 3.7.17 and 3.11.18 with `venv` and `ensurepip` support.
- A dedicated environment for each interpreter. The installer does not install Python itself.

CPython 3.7 is end-of-life. Run only trusted code, and do not expose this setup to the internet. The bridge is not a security sandbox.

## Reproduce the synthetic checks

Run from the repository root. The fetch step needs network access to PyPI's file host. It verifies each wheel against the pinned SHA-256. The verified wheel directory may then be transferred to an offline Linux host.

```sh
sha256sum --strict -c SHA256SUMS
/path/to/python3.11 -I -B environment/fetch_wheels.py /path/to/new-wheelhouse
bash acceptance_tests/from_zero.sh /path/to/python3.7 /path/to/python3.11 /path/to/new-wheelhouse
```

The acceptance script creates disposable virtual environments and checks installation, single- and dual-kernel execution over local loopback, startup failures, upgrade, rollback, and removal. It prints the location of the test logs. On hosts that permit Linux network namespaces, `RC2_TEST_NO_NETWORK=1` isolates the install phase; kernel checks still use local loopback. Without this flag, pip runs with `--no-index` during the offline install.

## Scope

This repository includes source code, dependency locks, and synthetic tests. It does not distribute datasets, notebooks, or third-party wheels. The checks verify the bridge's behavior on the documented host configuration; they do not reproduce historical experiments or establish compatibility with other platforms.

- [Installation and removal](INSTALL.md)
- [Implementation notes](RELEASE_NOTES.md)
- [MIT License](LICENSE)
