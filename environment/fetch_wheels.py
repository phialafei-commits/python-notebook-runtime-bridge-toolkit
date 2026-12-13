"""Fetch exact RC2 wheels from the original index, never from a local mirror."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import platform
import shutil
import tempfile
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import urlopen

import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
from offline_wheels import pins, verify


def fetch(directory, name, pin):
    expected, url = pin
    digest = hashlib.sha256()
    with urlopen(url, timeout=45) as response, (directory / name).open('xb') as out:
        actual_url = urlsplit(response.geturl())
        if actual_url.scheme != 'https' or actual_url.netloc != 'files.pythonhosted.org':
            raise ValueError('Unexpected wheel host')
        for block in iter(lambda: response.read(1024 * 1024), b''):
            digest.update(block)
            out.write(block)
    if digest.hexdigest() != expected:
        raise ValueError('Wheel SHA-256 mismatch: ' + name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='a new directory under an existing parent')
    args = parser.parse_args()
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        raise SystemExit('Linux x86_64 required')
    output = args.output.absolute()
    if output.exists() or output.is_symlink():
        raise SystemExit('Destination already exists')
    env = Path(__file__).resolve().parent
    staged = Path(tempfile.mkdtemp(prefix='rc2-wheels-', dir=str(output.parent)))
    try:
        for role, lock in [('frontend', 'frontend-py37.lock'), ('backend', 'backend-py311.lock')]:
            directory = staged / role
            directory.mkdir()
            entries = pins(env, role)
            with ThreadPoolExecutor(max_workers=6) as pool:
                list(pool.map(lambda entry: fetch(directory, *entry), sorted(entries.items())))
            (directory / 'SHA256SUMS').write_text(
                ''.join('{}  {}\n'.format(sha, name) for name, (sha, _) in sorted(entries.items())),
                encoding='ascii')
            verify(directory, env / lock, entries)
        output.mkdir()  # Exclusive: do not replace an existing destination.
        try:
            for role in ('frontend', 'backend'):
                (staged / role).rename(output / role)
        except Exception:
            shutil.rmtree(output)
            raise
    finally:
        shutil.rmtree(staged)
    print('PINNED_WHEELHOUSE_READY: ' + str(output))


if __name__ == '__main__':
    main()
