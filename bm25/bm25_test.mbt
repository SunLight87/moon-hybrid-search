///|
test "bm25 empty index and edge queries" {
  let idx = @bm25.Bm25Index::new()
  assert_eq(idx.doc_count(), 0)
  assert_eq(idx.vocab_size(), 0)
  assert_eq(idx.avg_doc_len(), 0.0)
  assert_eq(idx.search("moonbit", 5), [])

  idx.upsert_document("d1", "MoonBit search engine")
  assert_eq(idx.search("", 5), [])
  assert_eq(idx.search("   !!! ", 5), [])
  assert_eq(idx.search("moonbit", 0), [])
  assert_eq(idx.search("moonbit", -3), [])
}

///|
test "bm25 ranking relevance and non-negative idf on tiny corpus" {
  let idx = @bm25.Bm25Index::new()
  idx.upsert_document("d1", "MoonBit WASM hybrid search engine")
  idx.upsert_document("d2", "MoonBit language compiler")
  idx.upsert_document("d3", "Hybrid search BM25 BM25 ranking engine")

  let hits = idx.search("BM25 hybrid search", 3)
  assert_eq(hits.length(), 2)
  assert_eq(hits[0].doc_id, "d3")
  assert_eq(hits[1].doc_id, "d1")
  assert_true(hits[0].score > hits[1].score)
  assert_true(hits[1].score > 0.0)
}

///|
test "bm25 deterministic tie breaking by doc_id" {
  let idx = @bm25.Bm25Index::new()
  idx.upsert_document("doc-b", "alpha beta")
  idx.upsert_document("doc-a", "alpha beta")
  idx.upsert_document("doc-aa", "alpha beta")
  idx.upsert_document("doc-c", "alpha beta")

  let hits = idx.search("alpha", 3)
  assert_eq(hits.length(), 3)
  assert_eq(hits[0].doc_id, "doc-a")
  assert_eq(hits[1].doc_id, "doc-aa")
  assert_eq(hits[2].doc_id, "doc-b")
}

///|
test "bm25 upsert replacement and delete clean up postings" {
  let idx = @bm25.Bm25Index::new()
  idx.upsert_document("d1", "legacy keyword only")
  assert_eq(idx.search("legacy", 5).length(), 1)

  // Overwrite same doc_id should remove stale term postings
  idx.upsert_document("d1", "modern moonbit engine")
  assert_eq(idx.doc_count(), 1)
  assert_eq(idx.search("legacy", 5), [])
  assert_eq(idx.search("moonbit", 5).length(), 1)

  assert_true(idx.remove_document("d1"))
  assert_true(!idx.remove_document("d1"))
  assert_eq(idx.doc_count(), 0)
  assert_eq(idx.vocab_size(), 0)
  assert_eq(idx.avg_doc_len(), 0.0)
}

///|
test "bm25 bilingual chinese retrieval" {
  let idx = @bm25.Bm25Index::new()
  idx.upsert_document(
    "zh1", "嵌入式本地混合检索支持中文分词与倒排索引",
  )
  idx.upsert_document("zh2", "云计算集群调度与容器网络架构")

  let hits = idx.search("混合检索 倒排索引", 2)
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].doc_id, "zh1")
  assert_true(hits[0].score > 0.0)
}

///|
test "bm25 scores stay finite with a finite k1 near the double limit" {
  let index = @bm25.Bm25Index::new(
    config=@bm25.Bm25Config::new(k1=1.7e308, b=1.0),
  )
  index.upsert_document("dense", "alpha alpha")
  index.upsert_document("sparse", "alpha beta beta beta beta beta")
  let hits = index.search("alpha", 2)
  assert_eq(hits.map(fn(hit) { hit.doc_id }), ["dense", "sparse"])
  // In this limit the saturation factor approaches tf / (dl / avgdl).
  assert_true((hits[0].score / hits[1].score - 6.0).abs() < 1.0e-12)
  for hit in hits {
    assert_true(hit.score > 0.0 && !hit.score.is_inf())
  }
}

///|
test "bounded lexical heap matches full order after slot reuse" {
  let index = @bm25.Bm25Index::new()
  for i in 0..<95 {
    let id = "doc-\{i}"
    let text = if i % 3 == 0 { "rare rare common" } else { "common" }
    index.upsert_document(id, text)
  }
  for i in 0..<45 {
    assert_true(index.remove_document("doc-\{i}"))
    index.upsert_document("new-\{i}", "common rare")
  }
  for query in ["rare common", "common", "rare rare", "none"] {
    let all = index.search(query, 200)
    for k in 1..<100 {
      let hits = index.search(query, k)
      assert_eq(hits, all[:k.min(all.length())].to_owned())
    }
  }
  index.clear()
  index.upsert_document("after-clear", "common")
  assert_eq(index.search("rare", 1), [])
  assert_eq(index.search("common", 1)[0].doc_id, "after-clear")
}
