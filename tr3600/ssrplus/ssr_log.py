"""Apply and verify the three TR3600 SSR log scripts for both package and packed image."""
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
V137 = {
    "usr/bin/ssr-switch": "e9f92ee684413c31bad3ac24b1b0d24ecdfc1b1efe0e384dc00d46e7edd47847",
    "usr/bin/ssr-rules": "1809df07111742a0ddcd801ad7bf559922afcf3d70d7171c22597b33c1e448ee",
    "etc/init.d/shadowsocksr": "c18f41c37af70fb4bf017c53bb38b6cf67435f87bcaf3843707327c854162f51"
}


AFTER = {
    "etc/init.d/shadowsocksr": "0c05fb6b797c66dd1d72373c13c7817f2e4ff67d27f8817058db8320e5af48f8",
    "usr/bin/ssr-rules": "92065729d6b04f9553c6ddb62974c6eb37bc5a33de7738ed2933e2985338d0de",
    "usr/bin/ssr-switch": "4ae34c5e8df2d597a2a73860451cd3615c9ec643605563389988a04299a70f40"
}


def check(root, expected):
    for name, sha in expected.items():
        actual = hashlib.sha256((root / name).read_bytes()).hexdigest()
        if actual != sha:
            raise ValueError(f'{name}: expected {sha}, got {actual}')


def patch_subscription(root, luci):
    controller = luci / 'controller/shadowsocksr.lua'
    text = controller.read_text(encoding='utf-8')
    old = ': > /var/log/ssrplus.log && /usr/bin/lua /usr/share/shadowsocksr/subscribe.lua'
    if text.count(old) != 1:
        raise ValueError('Subscription update command changed')
    controller.write_text(text.replace(old, old.split(' && ')[1]), encoding='utf-8')
    # A longer history must not retain subscription links or raw parser input.
    sub = root / 'usr/share/shadowsocksr/subscribe.lua'
    text = sub.read_text(encoding='utf-8')
    for old, new in (
        ('print(os.date("%Y-%m-%d %H:%M:%S ") .. table.concat({...}, " "))',
         r'''local line = table.concat({...}, " "):gsub("%a[%w+.-]*://%S+", "[URL]")
    print(os.date("%Y-%m-%d %H:%M:%S ") .. line:gsub("[%c]", " "))'''),
        (r'log(string.format("解析节点出错: %s\n原始数据: %s", tostring(err), tostring(v)))',
         'log("解析节点出错，已跳过该节点")'),
    ):
        if text.count(old) != 1:
            raise ValueError('Subscription log format changed')
        text = text.replace(old, new)
    sub.write_text(text, encoding='utf-8')


def verify_logs(root, luci=None):
    check(root, AFTER)
    luci = luci or root / 'usr/lib/lua/luci'
    controller = (luci / 'controller/shadowsocksr.lua').read_text(encoding='utf-8')
    update = controller.split('function subscribe()', 1)[1].split('\nend', 1)[0]
    assert ': > /var/log/ssrplus.log' not in update
    assert '>>/var/log/ssrplus.log' in update
    sub = (root / 'usr/share/shadowsocksr/subscribe.lua').read_text(encoding='utf-8')
    assert '原始数据: %s' not in sub and '"[URL]"' in sub
    for name in AFTER:
        subprocess.run(['sh', '-n', root / name], check=True)
    subprocess.run(['sh', HERE / 'test-ssr-log.sh', root], check=True)
    subprocess.run(['sh', HERE / 'test-ssr-restore.sh', root], check=True)
    return AFTER


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--apply', type=Path, required=True)
    parser.add_argument('--packed', action='store_true',
                        help='Use the installed LuCI path in an unpacked baseline image')
    args = parser.parse_args()
    root = args.apply.resolve()
    check(root, BEFORE)
    subprocess.run(['patch', '--batch', '--forward', '--fuzz=0', '-p1',
                    '-i', HERE / 'ssr-log.patch'], cwd=root, check=True)
    check(root, V137)
    subprocess.run(['patch', '--batch', '--forward', '--fuzz=0', '-p1',
                    '-i', HERE / 'ssr-log-1.3.8.patch'], cwd=root, check=True)
    luci = root / 'usr/lib/lua/luci' if args.packed else root.parent / 'luasrc'
    patch_subscription(root, luci)
    verify_logs(root, luci)
