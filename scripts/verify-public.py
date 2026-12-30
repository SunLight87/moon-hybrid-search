"""Prepare a proposed public GitHub file manifest. No git staging, commit, or network write."""
from pathlib import Path
import hashlib, json, shutil, tempfile, subprocess, os
root=Path.cwd().resolve()
assert (root/'moon.mod').is_file()
package=json.loads((root/'release'/'package-manifest.json').read_text('utf8'))
files=set(package['files'])
for name,digest in package['files'].items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest()==digest, f'package manifest stale: {name}'
files.update([
    '.gitignore','.moonignore','.github/workflows/stable_check.yml',
    'README.md','PUBLIC_VALIDATION.md','THIRD_PARTY_NOTICES.md',
    'bench/baseline.json','bench/limits.json','bench/check.mjs','bench/run.py','bench/workload.js',
    'bench/snapshot-check.py','bench/snapshot-roundtrip.js',
    'eval/demo.json','eval/bilingual.json',
    'scripts/build-web.mjs','scripts/demo.mjs','scripts/embeddings.py','scripts/evaluate.mjs',
    'scripts/requirements.txt','scripts/serve.py','scripts/test-bridge.mjs','scripts/test-web.py',
    'scripts/verify-package.py','scripts/verify-public.py',
    'web/app.js','web/demo.json','web/engine.js','web/index.html','web/style.css',
])
# Owner must review exact contents, particularly fixtures and generated vectors.
base=(root/'_build').resolve()
assert base.parent==root
records={}
with tempfile.TemporaryDirectory(prefix='public-check-',dir=base) as tmp:
    dest=Path(tmp).resolve()
    assert dest.parent==base and dest.name.startswith('public-check-')
    for name in sorted(files):
        source=(root/name).resolve()
        assert source.is_relative_to(root) and source.is_file()
        target=dest/name
        target.parent.mkdir(exist_ok=True,parents=True)
        shutil.copyfile(source,target)
        records[name]={'bytes':target.stat().st_size,'sha256':hashlib.sha256(target.read_bytes()).hexdigest()}
    assert not (dest/'web'/'engine.wasm').exists()
    cmds=[['moon','check','--deny-warn'],['moon','test','--target','wasm'],['node','scripts/build-web.mjs'],
          ['node','--test','scripts/test-bridge.mjs'],['node','scripts/demo.mjs']]
    for cmd in cmds:
        print('>', ' '.join(cmd),flush=True)
        subprocess.run(cmd,cwd=dest,env={**os.environ,'RUST_LOG':'error'},check=True)
manifest={'status':'proposed-awaiting-owner-review','target':'https://github.com/SunLight87/moon-hybrid-search',
          'candidate_files':records,'requires_confirmation':['GitHub account and public repository',
          'synthetic examples and vector redistribution','historical commit disclosure or clean initial public tree'],
          'verified':'clean allowlisted candidate check, MoonBit WASM tests, bridge build, Node tests, offline CLI',
          'published':False}
out=root/'release'/'github-public-manifest.json'
out.write_text(json.dumps(manifest,indent=2,ensure_ascii=False)+'\n','utf8')
print('PUBLIC CANDIDATE VALIDATED',len(records),'files',sum(v['bytes'] for v in records.values()),'bytes',flush=True)

