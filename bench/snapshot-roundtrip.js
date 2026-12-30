async ({count, mode}) => {
  const {createEngine} = await import('/engine.js');
  let seed = 917;
  function vector() {
    return Array.from({length:384}, () => {
      seed = (Math.imul(seed,1664525) + 1013904223) >>> 0;
      return ((seed >>> 16)-32768)/32768;
    });
  }
  const topics = ['安装','缓存','部署','索引','数据','备份','查询','日志'];
  const source = await createEngine({dim:384});
  let buildMs = 0;
  for (let n=0; n<count; n+=64) {
    const docs = Array.from({length:Math.min(64,count-n)},(_,j)=>{
      const i=n+j;
      return {id:'d'+i,text:'搜索引擎 '+topics[i%8]+' handbook module'+(i%127)+' issue-'+i+' 版本 v'+(i%11),vector:vector(),metadata:{team:'t'+(i%10)}};
    });
    const start=performance.now();
    if(source.upsertMany(docs)!==docs.length) throw Error('insert');
    buildMs += performance.now()-start;
  }
  const queries = [
    {mode:'bm25',text:'搜索引擎 安装 module1',k:10},
    {mode:'vector',vector:vector(),k:10},
    {mode:'hybrid',text:'缓存 module2',vector:vector(),k:10},
    {mode:'hybrid',text:'查询 module3',vector:vector(),k:10,filter:{team:'t3'}},
  ];
  const search = e=>queries.map(q=>e.search(q));
  const expected = JSON.stringify(search(source));
  const indexedBytes=source.memoryBytes();
  const t0=performance.now();
  const snapshot=source.exportSnapshot();
  const exportMs=performance.now()-t0;
  const units=snapshot.length;
  const snapshotBytes=new TextEncoder().encode(snapshot).length;
  const afterExportBytes=source.memoryBytes();
  source.dispose();
  const target=await createEngine({dim:384});
  let atomicFailure=null;
  if(mode==='populated'){
    const sentinel={id:'sentinel',text:'保留旧索引',vector:vector(),metadata:{team:'prior'}};
    target.upsert(sentinel);
    const oldSnapshot=target.exportSnapshot();
    const oldResults=JSON.stringify(target.search({mode:'bm25',text:'保留旧索引',k:10}));
    const bad=JSON.parse(snapshot);
    bad.documents[bad.documents.length-1].vector=[0];
    let failed=false;
    try{target.restore(JSON.stringify(bad));}catch{failed=true;}
    if(!failed || target.exportSnapshot()!==oldSnapshot ||
        JSON.stringify(target.search({mode:'bm25',text:'保留旧索引',k:10}))!==oldResults)
      throw Error('late-invalid restore changed the live index');
    atomicFailure=true;
  }
  const t1=performance.now();
  target.restore(snapshot);
  const restoreMs=performance.now()-t1;
  const restoredBytes=target.memoryBytes();
  if(JSON.stringify(search(target))!==expected) throw Error('post-restore ranked hits/score mismatch');
  if(!target.get('d0') || !target.get('d'+(count-1)) || target.get('sentinel')!==null)
    throw Error('restored document set mismatch');
  // Re-encoding validates the full document set, not just sampled hits.
  if(target.exportSnapshot()!==snapshot) throw Error('restored snapshot bytes differ');
  target.dispose();
  return {count,mode,buildMs,exportMs,restoreMs,indexedBytes,afterExportBytes,restoredBytes,
    snapshotBytes,utf16CodeUnits:units,identicalSnapshot:true,rankedHitsAndScoresEqual:true,lateInvalidAtomic:atomicFailure};
}
