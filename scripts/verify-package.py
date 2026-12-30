from pathlib import Path
import subprocess, tempfile, shutil, zipfile, json, hashlib, os
root=Path.cwd().resolve()
assert (root/'moon.mod').is_file(), 'run from module root'
expected={'LICENSE','README.mbt.md','moon.mod','moon.pkg','moon_hybrid_search.mbt',
          'moon_hybrid_search_test.mbt','moon_hybrid_search_wbtest.mbt','pkg.generated.mbti'}
packages={'bm25':['bm25.mbt','bm25_test.mbt'],'bridge':['bridge.mbt'],
          'cmd/main':['main.mbt'],'fusion':['fusion.mbt','fusion_test.mbt'],
          'storage':['storage.mbt','storage_test.mbt'],'tokenizer':['tokenizer.mbt','tokenizer_test.mbt'],
          'vector':['vector.mbt','vector_test.mbt']}
for pkg, sources in packages.items():
    expected.update(f'{pkg}/{n}' for n in [*sources,'moon.pkg','pkg.generated.mbti'])
def run(args, cwd):
    print('>', ' '.join(args), flush=True)
    subprocess.run(args,cwd=cwd,check=True,env={**os.environ,'RUST_LOG':'error'})
base=(root/'_build').resolve()
assert base.parent==root
base.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='registry-check-',dir=base) as tmp:
    tmp=Path(tmp).resolve()
    assert tmp.parent==base and tmp.name.startswith('registry-check-')
    source=tmp/'source'
    for name in sorted(expected|{'.moonignore'}):
        target=source/name
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(root/name,target)
    # Deny-by-default canaries: content invented for this check, no credentials.
    for name in ['.env','debug.private.log','web/engine.wasm','eval/private.json','bm25/private.txt','_build/assets/model.onnx']:
        target=source/name
        target.parent.mkdir(parents=True,exist_ok=True)
        target.write_text('synthetic deny-list canary','utf8')
    run(['git','init','-q'],source) # disposable metadata only; no staging or commit
    run(['moon','package','--list'],source)
    archives=list((source/'_build'/'publish').glob('*.zip'))
    assert len(archives)==1
    package=archives[0]
    extracted=tmp/'unpacked'
    with zipfile.ZipFile(package) as z:
        names=z.namelist()
        assert len(names)==len(set(names)), 'duplicate archive entries'
        assert set(names)==expected, 'unexpected or missing registry file: '+str(set(names)^expected)
        hashes={name:hashlib.sha256(z.read(name)).hexdigest() for name in sorted(names)}
        z.extractall(extracted) # exact allowlist verified
    run(['moon','test','--target','wasm'],extracted)
    consumer=tmp/'consumer'
    consumer.mkdir()
    (tmp/'moon.work').write_text('members = ["unpacked", "consumer"]\n','utf8')
    (consumer/'moon.mod').write_text('name = "releasecheck/consumer"\nversion = "0.1.0"\nimport { "sunlight87/moon_hybrid_search@0.1.0" }\n','utf8')
    (consumer/'moon.pkg').write_text('import { "sunlight87/moon_hybrid_search" @search }\npkgtype(kind: "executable")\n','utf8')
    (consumer/'main.mbt').write_text("""
fn main {
  let engine = @search.HybridEngine::new()
  assert_eq(engine.upsert_document("test", "offline retrieval", [1.0, 0.0]), Ok(()))
  assert_eq(engine.search_bm25("retrieval", 1)[0].doc_id, "test")
  match @search.HybridEngine::from_snapshot_json(engine.export_snapshot_json()) {
    Ok(restored) => assert_eq(restored.search_bm25("retrieval", 1)[0].doc_id, "test")
    Err(_) => fail("restore failed")
  }
  println("REGISTRY CONSUMER PASS")
}
""",'utf8')
    run(['moon','run','.', '--target','wasm'],consumer)
    output={'archive':package.name,'bytes':package.stat().st_size,'sha256':hashlib.sha256(package.read_bytes()).hexdigest(),
            'files':hashes,'checks':['archive exact allowlist','deny canaries absent','unpacked MoonBit WASM tests','local workspace dependency consumer import'], 'published':False}
    (root/'release').mkdir(exist_ok=True)
    (root/'release'/'package-manifest.json').write_text(json.dumps(output,indent=2)+'\n','utf8')
    print('PACKAGE VALIDATED',len(names),output['bytes'],output['sha256'],flush=True)

