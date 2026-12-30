import { readFile,writeFile } from 'node:fs/promises';
import assert from 'node:assert/strict';
import { createEngine } from '../web/engine.js';

const modes = ['bm25','vector','hybrid'];
const label = process.argv[2] ?? '';
assert(/^[a-zA-Z0-9_-]*$/.test(label), 'invalid output label');
const suffix = label ? '-' + label : '';
const dcg = ranks => ranks.reduce((s,rank)=>s+1/Math.log2(rank+1),0);
function metrics(ids,relevant){
  const gold = new Set(relevant);
  assert(gold.size>0);
  const ranks=ids.flatMap((id,i)=>gold.has(id)?[i+1]:[]);
  const ideal=Array.from({length:Math.min(10,gold.size)},(_,i)=>i+1);
  return [ranks.length/gold.size,ranks.length?1/ranks[0]:0,dcg(ranks)/dcg(ideal)];
}
assert.deepEqual(metrics(['x','a'],['a','b']),[.5,.5,dcg([2])/dcg([1,2])]);
assert.deepEqual(metrics([],['a']),[0,0,0]);
for(const name of ['bilingual','scifact']){
  const {model,documents,queries}=JSON.parse(await readFile('_build/assets/'+name+'.json','utf8'));
  const ids=new Set(documents.map(d=>d.id));
  assert.equal(ids.size,documents.length);
  const e=await createEngine({dim:384});
  for(let i=0;i<documents.length;i+=64)e.upsertMany(documents.slice(i,i+64));
  const totals=Object.fromEntries(modes.map(m=>[m,[0,0,0]]));
  const rows=queries.map(({id,text,vector,relevant})=>{
    assert(relevant.every(doc=>ids.has(doc)));
    const hits={},scores={};
    for(const mode of modes){
      hits[mode]=e.search({mode,text,vector:mode==='bm25'?undefined:vector,k:10}).map(h=>h.id);
      assert.equal(new Set(hits[mode]).size,hits[mode].length);
      scores[mode]=metrics(hits[mode],relevant);
      scores[mode].forEach((x,i)=>totals[mode][i]+=x);
    }
    return {id,relevant,hits,deltaVsBestSingle:+(scores.hybrid[2]-Math.max(scores.bm25[2],scores.vector[2])).toFixed(6)};
  });
  const means=Object.fromEntries(modes.map(m=>[m,totals[m].map(x=>+(x/rows.length).toFixed(6))]));
  const result={model,documents:ids.size,queries:rows.length,metrics:['Recall@10','MRR@10','nDCG@10'],means,
    worseThanBestSingle:rows.filter(q=>q.deltaVsBestSingle<0).length};
  console.log(name,result);
  await writeFile('eval/'+name+suffix+'-results.json',JSON.stringify(result,null,2)+'\n');
  await writeFile('eval/'+name+suffix+'-rankings.jsonl',rows.map(row=>JSON.stringify(row)).join('\n')+'\n');
  e.dispose();
}
