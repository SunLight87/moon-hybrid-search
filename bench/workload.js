async ({count, rounds}) => {
  const {createEngine} = await import('/engine.js');
  const engine = await createEngine({dim:384});
  const memory = () => engine.memoryBytes();
  let seed = 917;
  function vector(){
    return Array.from({length:384}, () => {
      seed = (Math.imul(seed,1664525) + 1013904223) >>> 0;
      return ((seed >>> 16) - 32768) / 32768;
    });
  }
  const topics = ['安装','缓存','部署','索引','数据','备份','查询','日志'];
  let buildMs = 0, chars = 0, min = Infinity, max = 0;
  const checkpoints = [];
  for(let n=0;n<count;n+=100){
    const docs = Array.from({length:100},(_,j)=>{
      const i=n+j;
      const text = '搜索引擎 '+topics[i%8]+' handbook module'+(i%127)+' issue-'+i+' 版本 v'+(i%11);
      chars += text.length;
      min = Math.min(min,text.length); max = Math.max(max,text.length);
      return {id:'d'+i,text,vector:vector(),metadata:{team:'t'+(i%10)}};
    });
    const start=performance.now();
    if(engine.upsertMany(docs)!==100) throw Error('batch failed');
    buildMs+=performance.now()-start;
    if((n+100)%10000===0) {
      checkpoints.push({count:n+100,buildMs,bytes:memory()});
      console.log(JSON.stringify(checkpoints.at(-1)));
    }
  }
  const result = {count,rounds,buildMs,checkpoints,chars:{min,max,mean:chars/count},queries:{}};
  const queries=Array.from({length:rounds+12},(_,i)=>({
    text:(i%3===0?'搜索引擎 ': '')+topics[i%8]+' module'+(i%127),vector:vector(),k:10
  }));
  for(const mode of ['bm25','vector','hybrid','filteredVector','filteredHybrid']){
    const samples=[],ids=[];
    for(const [i,q] of queries.entries()){
      const params={...q,mode};
      if(mode==='bm25') delete params.vector;
      if(mode.startsWith('filtered')){
        params.mode=mode==='filteredVector'?'vector':'hybrid';
        params.filter={team:'t'+(i%10)};
      }
      const start=performance.now();
      const hits=engine.search(params);
      const elapsed=performance.now()-start;
      if(hits.length!==10 || (params.filter && hits.some(h=>Number(h.id.slice(1))%10!==i%10)))
        throw Error('unexpected Top-K '+mode);
      if(i>=12){ samples.push(+elapsed.toFixed(3)); ids.push(hits.map(h=>h.id)); }
    }
    const sorted=[...samples].sort((a,b)=>a-b);
    const hash = await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(ids)));
    result.queries[mode]={p50:sorted[Math.ceil(rounds*.5)-1],p95:sorted[Math.ceil(rounds*.95)-1],
      samples,idsHash:Array.from(new Uint8Array(hash),x=>x.toString(16).padStart(2,'0')).join('')};
  }
  result.searchBytes=memory();
  if(count<=10000){
    const snapshot=engine.exportSnapshot();
    result.snapshotBytes=new TextEncoder().encode(snapshot).length;
    result.afterSnapshotBytes=memory();
  }
  engine.dispose();
  return result;
}
