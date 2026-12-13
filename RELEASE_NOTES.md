# Implementation notes

- The CPython 3.7.17 Jupyter frontend starts the CPython 3.11.18 backend before processing cells. A missing or incorrect backend aborts startup.
- Cell exceptions produce a traceback on stderr and a Jupyter error reply. The backend namespace remains available to later cells.
- The installer checks interpreter versions, pinned wheel hashes, and existing installation identity. It refuses kernel names that would collide under Jupyter's case-insensitive lookup.
- Upgrade and removal verify installation records and kernelspecs. Kernel backups stay outside the active Jupyter kernels directory.
- Synthetic acceptance checks cover separate output streams, PNG decoding, single and dual kernels, startup failures, and rollback around both file moves.

The installer does not support concurrent operations on the same installation. Recovery after forced termination is not guaranteed.
