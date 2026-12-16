"""Fail early on real namespace tests using the released TR3600 1.3.7 ARM64 core.

Final verification repeats the tests against the new packed image. This step
only avoids a full toolchain rebuild before catching runtime integration bugs.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
REPO=HERE.parents[1]
BASELINE_TAG='tr3600-v1.3.7'
BASELINE_BIN_SHA='a287f8ffedeb609a654f486f63afae03129112e17c5156aecf1fb9e1efecbd7e'

def run(*args,**kw):return subprocess.run(args,check=True,**kw)
def load(name):
    spec=importlib.util.spec_from_file_location(name,HERE/(name+'.py'))
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m

imagefile=REPO/'baseline.bin'
assert hashlib.sha256(imagefile.read_bytes()).hexdigest()==BASELINE_BIN_SHA
with tempfile.TemporaryDirectory(prefix='unified-preflight-',dir='/tmp') as tmp:
    tmp=Path(tmp);tmp.chmod(0o755)
    with tarfile.open(imagefile) as t:
        members=[m for m in t if m.isfile() and m.name.endswith('/root')];assert len(members)==1
        squash=tmp/'root.squashfs';squash.write_bytes(t.extractfile(members[0]).read())
    root=tmp/'rootfs'
    run('sudo','unsquashfs','-no-progress','-d',str(root),str(squash))
    run('sudo','chown','-hR',str(os.getuid())+':'+str(os.getgid()),str(root))
    assert (root/'etc/cudy-release').read_text().strip()=='tr3600-ssrplus-ikev2-1.3.7'
    run('python3',str(HERE/'ssr_log.py'),'--from-137','--apply',str(root))
    core_sha=hashlib.sha256((root/'usr/bin/xray').read_bytes()).hexdigest()
    # Build the new runtime exactly as the firmware source preparation does.
    run('python3',str(HERE/'profile.py'))
    fixture=tmp/'fixture';runtime=fixture/'package/luci-app-cudy-ss'
    shutil.copytree(REPO/'tr3600/luci-app-cudy-ss',runtime)
    owned={p.relative_to(runtime/'root') for p in (runtime/'root').rglob('*') if p.is_file()}
    with tarfile.open(REPO/'pinned-ssr.tar.gz') as t:
        prefix='helloworld-'+load('profile').SSR_COMMIT+'/luci-app-ssr-plus/'
        for name in ('luasrc/model/cbi/shadowsocksr/server-config.lua','luasrc/model/cbi/shadowsocksr/server.lua',
            'luasrc/model/cbi/shadowsocksr/status.lua','luasrc/controller/shadowsocksr.lua','root/etc/init.d/shadowsocksr'):
            content=t.extractfile(prefix+name).read()
            p=fixture/'feeds/helloworld/luci-app-ssr-plus'/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(content)
    (fixture/'files/etc/uci-defaults').mkdir(parents=True)
    load('patch-ss-server').patch(fixture);load('unify-ss').patch(fixture)
    run(str(REPO/'.test-venv/bin/python'),str(HERE/'test_unified_ss.py'),'--integration-root',str(fixture))
    for relative in owned:
        if not (runtime/'root'/relative).exists():
            target=root/relative
            if target.is_file():target.unlink()
    shutil.copytree(runtime/'root',root,dirs_exist_ok=True)
    env=os.environ.copy();env.update(LUA_PATH=str(root/'usr/lib/lua/?.lua')+';'+str(root/'usr/lib/lua/?/init.lua'),
        LUA_CPATH=str(root/'usr/lib/lua/?.so'))
    # Validate the new importer with native lyaml and the unchanged pinned
    # generator/core before starting the long build. Final verification repeats
    # this against the newly packed image, rather than trusting this baseline.
    shutil.copyfile(HERE/'yaml_nodes.lua',root/'usr/share/shadowsocksr/yaml_nodes.lua')
    version=subprocess.check_output(['qemu-aarch64-static','-L',str(root),str(root/'usr/bin/xray'),'version'],text=True).splitlines()[0]
    yaml_sandbox=tmp/'yaml-preflight'
    yaml_result=subprocess.run(['qemu-aarch64-static','-L',str(root),str(root/'usr/bin/lua'),
        str(HERE/'test-yaml-packed.lua'),str(root),str(yaml_sandbox),
        str(HERE/'yaml-nodes-fixture.yaml'),version],env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    (REPO/'reports/yaml-nodes-native-preflight.log').write_text(yaml_result.stdout)
    print(yaml_result.stdout,end='');yaml_result.check_returncode()
    for protocol in ('anytls','vmess','hysteria2'):
        run('qemu-aarch64-static','-L',str(root),str(root/'usr/bin/xray'),'run','-test','-config',str(yaml_sandbox/(protocol+'.json')))
    result=subprocess.run(['qemu-aarch64-static','-L',str(root),str(root/'usr/bin/lua'),str(HERE/'test-remove-private.lua'),
        str(root/'usr/lib/cudy-ss/remove-private.lua'),str(tmp/'native-cleanup')],env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
    (REPO/'reports/private-ss-deletion-preflight.log').write_text(result.stdout);print(result.stdout,end='')
    result.check_returncode()
    assert 'PASS all 5 native private SS deletion cases' in result.stdout
    qemu=json.loads((REPO/'reports/ddns-qemu-build.json').read_text())
    executable=REPO/qemu['executable']
    assert hashlib.sha256(executable.read_bytes()).hexdigest()==qemu['executable_sha256']
    run('python3',str(HERE/'test_unified_ss_packed.py'),'--root',str(root),
        '--report',str(REPO/'reports/unified-ss-preflight.json'),'--qemu',str(executable))
    assert core_sha==hashlib.sha256((root/'usr/bin/xray').read_bytes()).hexdigest()
    (REPO/'reports/preflight-provenance.json').write_text(json.dumps({'baseline_run':49501070206,
        'baseline_release':BASELINE_TAG,'baseline_image_sha256':BASELINE_BIN_SHA,'baseline_xray_sha256':core_sha,
        'runtime_source':'current commit','new_image_verified':False,'router_changed':False},indent=2)+'\n')
