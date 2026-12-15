"""Apply and verify the three TR3600 SSR log scripts against the field-tested bytes."""
import argparse
import hashlib
from pathlib import Path
import subprocess

HERE = Path(__file__).resolve().parent
BEFORE = {
    "usr/bin/ssr-switch": "af9337281d1a1cdf963337fe9e83e2975c93f9d238a6e8860f36243067a6a43f",
    "usr/bin/ssr-rules": "74a775907abcda19bdd5f639a744c6e5ff3cda2a9a7de969e07c16edba872d90",
    "etc/init.d/shadowsocksr": "bda7d82f45ebae92de873ff95d65649d06213ee587fa479797c795ec858bd159"
}
AFTER = {
    "usr/bin/ssr-switch": "e9f92ee684413c31bad3ac24b1b0d24ecdfc1b1efe0e384dc00d46e7edd47847",
    "usr/bin/ssr-rules": "1809df07111742a0ddcd801ad7bf559922afcf3d70d7171c22597b33c1e448ee",
    "etc/init.d/shadowsocksr": "c18f41c37af70fb4bf017c53bb38b6cf67435f87bcaf3843707327c854162f51"
}


def check(root, expected):
    for name, sha in expected.items():
        actual = hashlib.sha256((root / name).read_bytes()).hexdigest()
        if actual != sha:
            raise ValueError(f'{name}: expected {sha}, got {actual}')


def verify_logs(root):
    check(root, AFTER)
    for name in AFTER:
        subprocess.run(['sh', '-n', root / name], check=True)
    subprocess.run(['sh', HERE / 'test-ssr-log.sh', root], check=True)
    return AFTER


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--apply', type=Path, required=True)
    root = parser.parse_args().apply.resolve()
    check(root, BEFORE)
    subprocess.run(['patch', '--batch', '--forward', '--fuzz=0', '-p1',
                    '-i', HERE / 'ssr-log.patch'], cwd=root, check=True)
    verify_logs(root)
