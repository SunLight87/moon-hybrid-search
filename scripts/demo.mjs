import {readFile} from 'node:fs/promises';
import {createEngine} from '../web/engine.js';

const data=JSON.parse(await readFile(new URL('../web/demo.json',import.meta.url),'utf8'));
const e=await createEngine({dim:384});
e.upsertMany(data.documents);
const text=process.argv.slice(2).join(' ')||data.queries[0].text;
const vector=data.queries.find(q=>q.text===text)?.vector;
console.log(text);
if(!vector) console.log('自由输入未提供向量，仅运行 BM25。');
let context=[];
for(const mode of vector?['bm25','vector','hybrid']:['bm25']){
  const hits=e.search({mode,text,vector,k:3});
  console.log(mode,hits.map(h=>h.id+' '+h.score.toFixed(5)).join(' | '));
  context=hits.map(h=>'['+h.id+'] '+e.get(h.id).text);
}
console.log('RAG 上下文\n'+(context.join('\n')||'没有匹配片段'));
e.dispose();
