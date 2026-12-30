import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import { createEngine, EngineError } from "../web/engine.js";

const moon = {
  id: "月兔😀",
  text: "月兔本地混合检索",
  vector: [1, 0],
  metadata: { lang: "中文", category: "检索" },
};
const database = {
  id: "database",
  text: "database query analytics",
  vector: [0, 1],
  metadata: { lang: "en", category: "检索" },
};

test("the build produces a standalone WebAssembly module", async () => {
  const bytes = await readFile(new URL("../web/engine.wasm", import.meta.url));
  const module = await WebAssembly.compile(bytes);
  assert.deepEqual(WebAssembly.Module.imports(module), []);
});

test("isolates engines, copies documents, and allows repeat disposal", async () => {
  const [one, two] = await Promise.all([createEngine(), createEngine({ dim: 3 })]);
  one.upsert({ ...moon, vector: new Float32Array(moon.vector) });
  assert.deepEqual(one.get(moon.id), moon);
  assert.equal(two.get(moon.id), null);
  assert.throws(() => two.upsert(moon), { code: "DIMENSION_MISMATCH" });

  const copy = one.get(moon.id);
  copy.vector[0] = 0;
  copy.metadata.lang = "en";
  assert.deepEqual(one.get(moon.id), moon);
  assert.equal(one.delete(moon.id), true);
  assert.equal(one.delete(moon.id), false);
  one.upsert({ id: "new", text: "", vector: [1, 0, 0] });
  assert.deepEqual(one.get("new").metadata, {});
  assert.equal(two.get("new"), null);

  two.dispose();
  two.dispose();
  assert.throws(() => two.exportSnapshot(), { code: "DISPOSED" });
  assert.throws(() => two.memoryBytes(), { code: "DISPOSED" });
  assert.equal(one.get("new").id, "new");
  one.dispose();
});

test("runs all search modes and combines exact filters before ranking", async () => {
  const engine = await createEngine({ dim: 2 });
  engine.upsertMany([moon, database, {
    id: "other",
    text: "另一种检索",
    vector: [-1, -1],
    metadata: { lang: "中文", category: "别类" },
  }]);

  const bm25 = engine.search({ mode: "bm25", text: "混合检索", k: 1 });
  assert.equal(bm25[0].id, moon.id);
  assert.ok(bm25[0].score > 0);
  assert.deepEqual(
    engine.search({ mode: "vector", vector: [0, 1], k: 1 }),
    [{ id: database.id, score: 1 }],
  );
  assert.deepEqual(
    engine.search({
      mode: "vector",
      vector: [0, 1],
      k: 1,
      filter: { lang: "中文", category: "检索" },
    }),
    [{ id: moon.id, score: 0 }],
  );
  assert.deepEqual(engine.search({ text: "检索", filter: { lang: "中文 ", category: "检索" } }), []);
  assert.deepEqual(engine.search({ text: "检索", filter: {} }), engine.search({ text: "检索" }));

  const query = { mode: "hybrid", text: "混合检索", vector: [0, 1], k: 1 };
  const [keywordHit] = engine.search({ ...query, weights: [1, 0] });
  assert.equal(keywordHit.id, moon.id);
  assert.equal(keywordHit.bm25Rank, 1);
  assert.equal(keywordHit.vectorRank, 2);
  const [vectorHit] = engine.search({ ...query, weights: [0, 1] });
  assert.equal(vectorHit.id, database.id);
  assert.equal(vectorHit.bm25Rank, null);
  assert.equal(vectorHit.bm25Score, null);
  assert.equal(vectorHit.vectorRank, 1);
  assert.equal(vectorHit.vectorScore, 1);
  assert.equal(engine.search({ text: "混合检索" })[0].vectorRank, null);
  assert.equal(engine.search({ vector: [0, 1], k: 0 }).length, 0);
  assert.equal(engine.search({ vector: [0, 1], k: 0x7fffffff }).length, 3);
  engine.dispose();
});

test("rejects invalid operations and leaves existing documents intact", async () => {
  await assert.rejects(createEngine({ dim: 1.5 }), RangeError);
  const engine = await createEngine({ dim: 2 });
  engine.upsert(moon);
  const before = engine.exportSnapshot();
  for (const [vector, code] of [
    [[], "EMPTY_VECTOR"],
    [[0, 0], "ZERO_NORM_VECTOR"],
    [[1, 0, 0], "DIMENSION_MISMATCH"],
    [[1, Infinity], "INVALID_VECTOR_NUMBER"],
  ]) {
    assert.throws(
      () => engine.upsert({ ...moon, text: "overwritten", vector }),
      error => error instanceof EngineError && error.code === code,
    );
    assert.equal(engine.exportSnapshot(), before);
  }
  assert.throws(() => engine.upsert({ ...moon, id: "" }), { code: "EMPTY_DOCUMENT_ID" });
  assert.throws(() => engine.search({ mode: "vector" }), { code: "INVALID_REQUEST" });
  assert.throws(() => engine.search({ mode: "vector", vector: [1] }), {
    code: "DIMENSION_MISMATCH",
  });
  assert.throws(() => engine.search({ weights: [1, -1] }), RangeError);
  assert.throws(() => engine.search({ filter: { lang: 123 } }), TypeError);
  assert.equal(engine.exportSnapshot(), before);
  engine.dispose();
});

test("batch upserts are atomic and duplicate IDs are processed in order", async () => {
  const engine = await createEngine();
  assert.throws(
    () => engine.upsertMany([moon, { ...database, vector: [1] }]),
    { code: "DIMENSION_MISMATCH" },
  );
  assert.equal(engine.get(moon.id), null);
  assert.equal(JSON.parse(engine.exportSnapshot()).dim, null);
  assert.equal(engine.upsertMany([moon, database, { ...moon, text: "updated" }]), 3);
  assert.equal(engine.get(moon.id).text, "updated");
  assert.equal(engine.upsertMany([]), 0);
  const before = engine.exportSnapshot();
  assert.throws(
    () => engine.upsertMany([moon, { ...database, vector: [0, 0] }]),
    { code: "ZERO_NORM_VECTOR" },
  );
  assert.equal(engine.exportSnapshot(), before);
  engine.dispose();
});

test("round-trips snapshots and keeps the live engine on restore failure", async () => {
  const source = await createEngine({ dim: 2 });
  const destination = await createEngine({ dim: 3 });
  source.upsertMany([moon, database, {
    id: "escape\u0000\"",
    text: "引号\"、反斜杠\\、\n、𐐷",
    vector: [1, 1],
    metadata: { ["__proto__"]: "literal", constructor: "plain key" },
  }]);
  const serialized = source.exportSnapshot();
  destination.restore(serialized);
  assert.equal(destination.exportSnapshot(), serialized);
  assert.deepEqual(destination.get("escape\u0000\""), source.get("escape\u0000\""));
  assert.ok(Object.hasOwn(destination.get("escape\u0000\"").metadata, "__proto__"));
  const query = { text: "混合检索", vector: [1, 0], k: 4, weights: [1, 0] };
  assert.deepEqual(destination.search(query), source.search(query));

  const parsed = JSON.parse(serialized);
  for (const [bad, code] of [
    ["{ broken", "INVALID_SNAPSHOT"],
    [JSON.stringify({ ...parsed, version: 999 }), "UNSUPPORTED_SNAPSHOT_VERSION"],
    [JSON.stringify({ ...parsed, documents: [
      ...parsed.documents, { ...moon, id: "broken", vector: [1] },
    ] }),
      "DIMENSION_MISMATCH"],
  ]) {
    assert.throws(() => destination.restore(bad), { code });
    assert.equal(destination.exportSnapshot(), serialized);
  }
  destination.restore(JSON.stringify({ ...parsed, rrf_k: 12 }));
  assert.equal(destination.search(query)[0].score, 1 / 13);
  assert.equal(source.search(query)[0].score, 1 / 61);
  source.dispose();
  destination.dispose();
});

test("large requests round-trip across WASM memory growth", async () => {
  const engine = await createEngine({ dim: 16 });
  const initialBytes = engine.memoryBytes();
  assert.ok(initialBytes > 0);
  const documents = Array.from({ length: 512 }, (_, index) => ({
    id: `doc-${index}`,
    text: `批量资料 ${index} ${"离线检索内容 ".repeat(12)}`,
    vector: Array.from({ length: 16 }, (_, axis) => 1 + index / (axis + 1)),
    metadata: { batch: "规模测试" },
  }));
  assert.equal(engine.upsertMany(documents), documents.length);
  assert.ok(engine.memoryBytes() > initialBytes);
  assert.deepEqual(engine.get("doc-511"), documents[511]);
  assert.equal(engine.search({ mode: "bm25", text: "离线检索", k: 4 }).length, 4);
  const snapshot = engine.exportSnapshot();
  engine.restore(snapshot);
  assert.equal(JSON.parse(engine.exportSnapshot()).documents.length, documents.length);
  engine.dispose();
});

test("batch export preserves every record around chunk boundaries", async () => {
  for (const n of [0, 1, 63, 64, 65, 128, 129]) {
    const e = await createEngine({ dim: 2 });
    const docs = Array.from({length: n}, (_,i) => ({
      id: String(i), text: '中文"\\\n😀' + i, vector: [1,i], metadata: { note: "[]}" }
    }));
    e.upsertMany(docs);
    const snapshot = e.exportSnapshot();
    const parsed = JSON.parse(snapshot);
    assert.deepEqual(parsed.documents.sort((a,b)=>Number(a.id)-Number(b.id)), docs);
    e.restore(snapshot);
    assert.equal(e.exportSnapshot(), snapshot);
    e.dispose();
  }
});

test("matches the MoonBit fixture across the WASM boundary", async () => {
  const e = await createEngine({dim: 3});
  try {
    e.upsertMany([
      {id:"doc-rag-zh", text:"端侧本地 RAG 混合检索引擎 BM25 向量", vector:[.95,.2,.1], metadata:{topic:"rag",lang:"zh"}},
      {id:"doc-rag-en", text:"Embedded hybrid RAG search engine with BM25 and cosine", vector:[.92,.25,.1], metadata:{topic:"rag",lang:"en"}},
      {id:"doc-db-zh", text:"分布式关系数据库事务隔离级别与锁机制", vector:[.1,.95,.1], metadata:{topic:"db",lang:"zh"}},
    ]);
    const queries = [
      [{mode:"bm25",text:"混合检索 BM25",k:2}, ["doc-rag-zh","doc-rag-en"]],
      [{mode:"vector",vector:[.1,.99,.05],k:3}, ["doc-db-zh","doc-rag-en","doc-rag-zh"]],
      [{mode:"hybrid",text:"混合检索 RAG",vector:[.95,.2,.1],k:3}, ["doc-rag-zh","doc-rag-en","doc-db-zh"]],
      [{mode:"hybrid",text:"RAG BM25",vector:[.95,.2,.1],filter:{topic:"rag",lang:"en"},k:5}, ["doc-rag-en"]],
    ];
    for (const [query, expected] of queries) assert.deepEqual(e.search(query).map(h=>h.id), expected);
    const restored = await createEngine();
    try {
      restored.restore(e.exportSnapshot());
      for (const [query] of queries) assert.deepEqual(restored.search(query), e.search(query));
    } finally { restored.dispose(); }
  } finally { e.dispose(); }
});
