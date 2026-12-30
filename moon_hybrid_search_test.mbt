///|
test "hybrid engine atomic upsert validation and crud" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  assert_eq(
    engine.upsert_document("", "text", [1.0, 0.0]),
    Err(@moon_hybrid_search.EngineError::EmptyDocId),
  )

  let meta : Map[String, String] = Map([("tag", "v1")])
  assert_eq(
    engine.upsert_document("d1", "moonbit wasm", [1.0, 0.0], metadata=meta),
    Ok(()),
  )
  assert_eq(engine.doc_count(), 1)

  // Invalid overwrite must NOT corrupt existing document in BM25 or metadata
  assert_eq(
    engine.upsert_document("d1", "corrupted text", [0.0, 0.0]),
    Err(
      @moon_hybrid_search.EngineError::Vector(
        @vector.VectorError::ZeroNormVector,
      ),
    ),
  )
  match engine.get_document("d1") {
    Some(doc) => {
      assert_eq(doc.text, "moonbit wasm")
      assert_eq(doc.metadata.get("tag"), Some("v1"))
    }
    None => fail("d1 should remain intact")
  }

  // Valid overwrite updates all stores cleanly
  let meta2 : Map[String, String] = Map([("tag", "v2")])
  assert_eq(
    engine.upsert_document(
      "d1",
      "hybrid rag search",
      [0.0, 1.0],
      metadata=meta2,
    ),
    Ok(()),
  )
  assert_eq(engine.search_bm25("wasm", 5), [])
  assert_eq(engine.search_bm25("rag", 5).length(), 1)

  assert_true(engine.delete_document("d1"))
  assert_eq(engine.doc_count(), 0)
  assert_eq(engine.get_document("d1"), None)
}

///|
test "hybrid search modes filtering and snapshot roundtrip" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  ignore(
    engine.upsert_document(
      "doc-rag-zh",
      "端侧本地 RAG 混合检索引擎 BM25 向量",
      [0.95, 0.2, 0.1],
      metadata=Map([("topic", "rag"), ("lang", "zh")]),
    ),
  )
  ignore(
    engine.upsert_document(
      "doc-rag-en",
      "Embedded hybrid RAG search engine with BM25 and cosine",
      [0.92, 0.25, 0.1],
      metadata=Map([("topic", "rag"), ("lang", "en")]),
    ),
  )
  ignore(
    engine.upsert_document(
      "doc-db-zh",
      "分布式关系数据库事务隔离级别与锁机制",
      [0.1, 0.95, 0.1],
      metadata=Map([("topic", "db"), ("lang", "zh")]),
    ),
  )

  // Text-only hybrid search
  match engine.search("混合检索 BM25", None, 2) {
    Ok(hits) => {
      assert_eq(hits.length(), 2)
      assert_eq(hits[0].doc_id, "doc-rag-zh")
      assert_true(hits[0].bm25_rank is Some(_))
      assert_true(hits[0].vector_rank is None)
    }
    Err(_) => fail("text-only search failed")
  }

  // Vector-only hybrid search
  match engine.search("", Some([0.1, 0.99, 0.05]), 1) {
    Ok(hits) => {
      assert_eq(hits.length(), 1)
      assert_eq(hits[0].doc_id, "doc-db-zh")
      assert_true(hits[0].bm25_rank is None)
      assert_eq(hits[0].vector_rank, Some(1))
    }
    Err(_) => fail("vector-only search failed")
  }

  // Filtered hybrid search
  let filter = @fusion.MetadataFilter::And([
    @fusion.MetadataFilter::Eq("topic", "rag"),
    @fusion.MetadataFilter::Eq("lang", "en"),
  ])
  match
    engine.search("RAG BM25", Some([0.95, 0.2, 0.1]), 5, filter=Some(filter)) {
    Ok(hits) => {
      assert_eq(hits.length(), 1)
      assert_eq(hits[0].doc_id, "doc-rag-en")
    }
    Err(_) => fail("filtered search failed")
  }

  // Same fixture and order as the JavaScript WASM bridge parity test.
  assert_eq(
    engine.search_bm25("混合检索 BM25", 2).map(fn(hit) { hit.doc_id }),
    ["doc-rag-zh", "doc-rag-en"],
  )
  match engine.search_vector([0.1, 0.99, 0.05], 3) {
    Ok(hits) =>
      assert_eq(hits.map(fn(hit) { hit.doc_id }), [
        "doc-db-zh", "doc-rag-en", "doc-rag-zh",
      ])
    Err(_) => fail("vector parity query failed")
  }
  match engine.search("混合检索 RAG", Some([0.95, 0.2, 0.1]), 3) {
    Ok(hits) =>
      assert_eq(hits.map(fn(hit) { hit.doc_id }), [
        "doc-rag-zh", "doc-rag-en", "doc-db-zh",
      ])
    Err(_) => fail("hybrid parity query failed")
  }

  // Snapshot roundtrip yields identical results
  let json_text = engine.export_snapshot_json()
  match @moon_hybrid_search.HybridEngine::from_snapshot_json(json_text) {
    Ok(restored) => {
      assert_eq(restored.doc_count(), engine.doc_count())
      assert_eq(restored.dimension(), engine.dimension())
      let orig_hits = engine.search(
        "混合检索 RAG",
        Some([0.95, 0.2, 0.1]),
        3,
      )
      let rest_hits = restored.search(
        "混合检索 RAG",
        Some([0.95, 0.2, 0.1]),
        3,
      )
      assert_eq(orig_hits, rest_hits)
    }
    Err(_) => fail("snapshot restore failed")
  }
}

///|
test "hashed_embedding offline end-to-end scale check" {
  let engine = @moon_hybrid_search.HybridEngine::new(
    config=@moon_hybrid_search.EngineConfig::new(dim=Some(32)),
  )
  for i = 0; i < 60; i = i + 1 {
    let text = if i == 42 {
      "MoonBit WASM embedded hybrid search engine target document"
    } else {
      "generic synthetic telemetry record number \{i} in batch stream"
    }
    let vec = @moon_hybrid_search.hashed_embedding(text, 32)
    let id = "item-\{i}"
    assert_eq(engine.upsert_document(id, text, vec), Ok(()))
  }
  assert_eq(engine.doc_count(), 60)

  let q = "MoonBit hybrid search engine"
  let q_vec = @moon_hybrid_search.hashed_embedding(q, 32)
  match engine.search(q, Some(q_vec), 5) {
    Ok(hits) => {
      assert_eq(hits.length(), 5)
      assert_eq(hits[0].doc_id, "item-42")
    }
    Err(_) => fail("scale search failed")
  }
}

///|
test "hybrid top-k expansion saturates at the corpus size" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  assert_eq(engine.upsert_document("a", "alpha", [1.0, 0.0]), Ok(()))
  assert_eq(engine.upsert_document("b", "beta", [0.0, 1.0]), Ok(()))
  let expected = engine.search("alpha", Some([1.0, 0.0]), 2)
  for k in [536870912, 1073741824, 2147483647] {
    assert_eq(engine.search("alpha", Some([1.0, 0.0]), k), expected)
  }
}

///|
test "hybrid structured snapshot restore validates version and rejects duplicate IDs" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  assert_eq(engine.upsert_document("doc", "alpha", [1.0, 0.0]), Ok(()))
  let snapshot = engine.export_snapshot()
  assert_true(
    @moon_hybrid_search.HybridEngine::from_snapshot({ ..snapshot, version: 99, })
    is Err(
      @moon_hybrid_search.EngineError::Snapshot(
        @storage.SnapshotError::UnsupportedVersion(99),
      ),
    ),
  )
  let duplicate = {
    ..snapshot,
    documents: [snapshot.documents[0], snapshot.documents[0]],
  }
  assert_true(
    @moon_hybrid_search.HybridEngine::from_snapshot(duplicate)
    is Err(
      @moon_hybrid_search.EngineError::Snapshot(
        @storage.SnapshotError::InvalidFormat(_),
      ),
    ),
  )
  let wrong_dimension = { ..snapshot, dim: Some(3), }
  assert_true(
    @moon_hybrid_search.HybridEngine::from_snapshot(wrong_dimension)
    is Err(
      @moon_hybrid_search.EngineError::Vector(
        @vector.VectorError::DimensionMismatch(3, 2),
      ),
    ),
  )
}

///|
test "hybrid updates and deletes agree with a rebuild for all small corpus states" {
  let docs = [
    ("z", "legacy alpha", "updated beta beta"),
    ("aa", "legacy beta beta", "updated alpha"),
    ("c", "legacy alpha alpha", "updated beta"),
  ]
  for state in 0..<27 {
    let engine = @moon_hybrid_search.HybridEngine::new()
    let rebuilt = @moon_hybrid_search.HybridEngine::new()
    for (id, original, _) in docs {
      assert_eq(
        engine.upsert_document(
          id,
          original,
          [1.0, 0.0],
          metadata=Map([("kind", "original")]),
        ),
        Ok(()),
      )
    }
    let mut remaining = state
    // Build the reference in reverse order without modifying any of its documents.
    for i = docs.length() - 1; i >= 0; i = i - 1 {
      let (id, original, updated) = docs[i]
      match remaining % 3 {
        0 =>
          assert_eq(
            rebuilt.upsert_document(
              id,
              original,
              [1.0, 0.0],
              metadata=Map([("kind", "original")]),
            ),
            Ok(()),
          )
        1 => {
          let meta = Map([("kind", "updated")])
          assert_eq(
            engine.upsert_document(id, updated, [0.0, 1.0], metadata=meta),
            Ok(()),
          )
          assert_eq(
            rebuilt.upsert_document(id, updated, [0.0, 1.0], metadata=meta),
            Ok(()),
          )
        }
        _ => {
          assert_true(engine.delete_document(id))
          assert_false(engine.delete_document(id))
        }
      }
      remaining = remaining / 3
    }
    assert_eq(engine.doc_count(), rebuilt.doc_count())
    assert_eq(engine.vocab_size(), rebuilt.vocab_size())
    assert_eq(engine.dimension(), rebuilt.dimension())
    let snapshot = engine.export_snapshot_json()
    assert_eq(snapshot, rebuilt.export_snapshot_json())
    let restored = match
      @moon_hybrid_search.HybridEngine::from_snapshot_json(snapshot) {
      Ok(restored) => restored
      Err(_) => fail("valid snapshot should restore")
    }
    assert_eq(restored.export_snapshot_json(), snapshot)
    let filter = @fusion.MetadataFilter::Eq("kind", "updated")
    for query in ["alpha alpha legacy", "beta updated", "absent"] {
      for k in [1, 3, 5] {
        assert_eq(engine.search_bm25(query, k), rebuilt.search_bm25(query, k))
        let expected = rebuilt.search(
          query,
          Some([0.0, 1.0]),
          k,
          filter=Some(filter),
        )
        assert_eq(
          engine.search(query, Some([0.0, 1.0]), k, filter=Some(filter)),
          expected,
        )
        assert_eq(
          restored.search(query, Some([0.0, 1.0]), k, filter=Some(filter)),
          expected,
        )
      }
    }
  }
}

///|
test "metadata filter fills top-k from eligible documents and recomputes channel ranks" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  for i in 0..<6 {
    assert_eq(
      engine.upsert_document("blocked-\{i}", "alpha", [1.0, 0.0]),
      Ok(()),
    )
  }
  for id in ["z", "aa"] {
    assert_eq(
      engine.upsert_document(
        id,
        "alpha beta beta beta",
        [0.0, 1.0],
        metadata=Map([("kind", "allowed")]),
      ),
      Ok(()),
    )
  }
  let filter = @fusion.MetadataFilter::HasKey("kind")
  let query = [1.0, 0.0]
  assert_eq(engine.search_bm25("alpha", 1)[0].doc_id, "blocked-0")
  assert_eq(engine.search_bm25("alpha", 1, filter=Some(filter))[0].doc_id, "aa")
  for k in [1, 2, 3] {
    let expected = if k == 1 { ["aa"] } else { ["aa", "z"] }
    let vector = match engine.search_vector(query, k, filter=Some(filter)) {
      Ok(hits) => hits
      Err(_) => fail("valid query should return vector hits")
    }
    assert_eq(vector.map(fn(hit) { hit.doc_id }), expected)
    let fused = match
      engine.search("alpha", Some(query), k, filter=Some(filter)) {
      Ok(hits) => hits
      Err(_) => fail("valid query should return fused hits")
    }
    assert_eq(fused.map(fn(hit) { hit.doc_id }), expected)
    for i in 0..<fused.length() {
      assert_eq(fused[i].bm25_rank, Some(i + 1))
      assert_eq(fused[i].vector_rank, Some(i + 1))
    }
  }
}

///|
test "invalid vector mutations leave stored copies and inferred dimension intact" {
  let engine = @moon_hybrid_search.HybridEngine::new()
  assert_true(
    engine.upsert_document("invalid", "never inserted", [1.0 / 0.0])
    is Err(
      @moon_hybrid_search.EngineError::Vector(
        @vector.VectorError::InvalidNumber,
      ),
    ),
  )
  assert_eq(engine.dimension(), None)
  let input = [1.0, 0.0]
  let metadata = Map([("kind", "original")])
  assert_eq(engine.upsert_document("doc", "alpha", input, metadata~), Ok(()))
  let original = engine.export_snapshot_json()
  input[0] = 0.0
  metadata.set("kind", "changed")
  match engine.get_document("doc") {
    Some(doc) => {
      doc.vector[0] = 0.0
      doc.metadata.set("kind", "also changed")
    }
    None => fail("document should exist")
  }
  assert_eq(engine.export_snapshot_json(), original)
  for invalid in [[1.0], [0.0, 0.0], [0.0 / 0.0, 1.0], []] {
    assert_true(engine.upsert_document("doc", "corrupt", invalid) is Err(_))
    assert_eq(engine.export_snapshot_json(), original)
  }
  assert_eq(engine.dimension(), Some(2))
  engine.clear()
  assert_eq(engine.dimension(), None)
  assert_eq(engine.upsert_document("doc", "", [1.0, 1.0, 1.0]), Ok(()))
  assert_eq(engine.dimension(), Some(3))
}
