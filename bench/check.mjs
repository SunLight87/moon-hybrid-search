import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read = label => JSON.parse(readFileSync(new URL(label+'.json',import.meta.url),'utf8'));
const baseline=read('baseline'), limits=read('limits');
for (const label of process.argv.length>2 ? process.argv.slice(2) : ['optimized','optimized-repeat']) {
  const r=read(label);
  assert.equal(r.count,limits.count);
  assert.equal(r.rounds,baseline.rounds);
  assert.ok(r.buildMs <= limits.buildMs, 'build time');
  assert.ok(r.searchBytes <= limits.searchMiB*1048576, 'search memory');
  assert.ok(r.afterSnapshotBytes <= limits.afterSnapshotMiB*1048576, 'snapshot memory');
  assert.equal(r.snapshotBytes,baseline.snapshotBytes);
  for(const [mode,limit] of Object.entries(limits.p95Ms)){
    const q=r.queries[mode];
    assert.equal(q.samples.length,r.rounds);
    assert.equal(q.idsHash,baseline.queries[mode].idsHash,mode+' ranking changed');
    assert.equal(q.p95,q.samples.slice().sort((x,y)=>x-y)[Math.ceil(.95*r.rounds)-1]);
    assert.ok(q.p95<=limit,mode+' P95 '+q.p95+' > '+limit+' ms');
  }
  console.log(label+' passed');
}
