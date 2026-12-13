"""Install one verified, fully pinned wheel set without an index."""
import hashlib
import re
import subprocess
import sys
import zipfile
from email.parser import BytesParser
from pathlib import Path
from urllib.parse import urlsplit


def normalize(name):
    return re.sub(r'[-_.]+', '-', name).lower()


def pins(env, role):
    rows = {}
    for line in (env / 'linux-x86_64-wheels.tsv').read_text(encoding='ascii').splitlines():
        if not line or line.startswith('#'):
            continue
        side, digest, name, url = line.split('\t')
        if side != role:
            continue
        parsed = urlsplit(url)
        if (not re.fullmatch(r'[0-9a-f]{64}', digest)
                or not re.fullmatch(r'[A-Za-z0-9_.+-]+\.whl', name)
                or parsed.scheme != 'https' or parsed.netloc != 'files.pythonhosted.org'
                or parsed.query or parsed.fragment or parsed.path.rsplit('/', 1)[-1] != name
                or name in rows):
            raise ValueError('invalid source wheel pin: ' + name)
        rows[name] = digest, url
    if not rows:
        raise ValueError('empty source wheel pins: ' + role)
    return rows


def verify(directory, lock, pinned=None):
    expected = {}
    for line in lock.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if line and not line.startswith('#'):
            name, version = line.split('==', 1)
            key = normalize(name)
            if key in expected or not re.fullmatch(r'[a-z0-9-]+', key):
                raise ValueError('invalid lock entry: ' + line)
            expected[key] = version.strip()
    found = {}
    wheels = []
    names = set()
    for line in (directory / 'SHA256SUMS').read_text(encoding='utf-8').splitlines():
        digest, name = line.split(maxsplit=1)
        if not re.fullmatch(r'[0-9a-f]{64}', digest) or not re.fullmatch(r'[A-Za-z0-9_.+-]+\.whl', name) or name in names:
            raise ValueError('invalid wheel manifest entry')
        if pinned is not None and (name not in pinned or pinned[name][0] != digest):
            raise ValueError('wheel does not match frozen source hash: ' + name)
        names.add(name)
        wheel = directory / name
        if wheel.is_symlink() or not wheel.is_file():
            raise ValueError('missing or symlink wheel: ' + name)
        sha = hashlib.sha256()
        with wheel.open('rb') as f:
            for block in iter(lambda: f.read(1024 * 1024), b''):
                sha.update(block)
        if sha.hexdigest() != digest:
            raise ValueError('wheel hash mismatch: ' + name)
        with zipfile.ZipFile(wheel) as archive:
            metadata, = [item for item in archive.namelist() if item.count('/') == 1 and item.endswith('.dist-info/METADATA')]
            headers = BytesParser().parsebytes(archive.read(metadata), headersonly=True)
        key = normalize(headers['Name']); version = headers['Version']
        if key in found:
            raise ValueError('duplicate package: ' + key)
        found[key] = version
        wheels.append(str(wheel))
    if found != expected or names != {p.name for p in directory.glob('*.whl')} or not names:
        raise ValueError('wheel set does not match lock: {} vs {}'.format(found, expected))
    if pinned is not None and names != set(pinned):
        raise ValueError('wheel manifest does not match frozen source file set')
    return wheels


if __name__ == '__main__':
    mode, root, project = sys.argv[1:]
    dirs = Path(root).resolve()
    env = Path(project) / 'environment'
    roles = {'frontend': 'frontend-py37.lock', 'backend': 'backend-py311.lock'}
    if mode == 'verify':
        for role, lock in roles.items():
            print('WHEELS_VERIFIED {} {}'.format(role, len(verify(dirs / role, env / lock, pins(env, role)))))
    else:
        if sys.prefix == getattr(sys, 'base_prefix', sys.prefix):
            raise SystemExit('offline installation requires a dedicated venv')
        import os
        # Do not load system/user/site pip configuration or use any remote cache.
        os.environ['PIP_CONFIG_FILE'] = os.devnull
        pip = [sys.executable, '-I', '-m', 'pip', '--isolated', '--disable-pip-version-check']
        subprocess.check_call(pip + ['install','--no-index','--no-deps','--no-cache-dir'] + verify(dirs / mode, env / roles[mode], pins(env, mode)))
        subprocess.check_call(pip + ['check'])
