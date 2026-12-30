///|
test "whitebox internal stores stay synchronized across mutations" {
  let engine = HybridEngine::new()
  for i = 0; i < 10; i = i + 1 {
    let id = "w-\{i}"
    ignore(
      engine.upsert_document(
        id,
        "document \{i} payload",
        hashed_embedding("document \{i}", 8),
        metadata=Map([("idx", "\{i}")]),
      ),
    )
  }
  assert_eq(engine.bm25_index.doc_count(), 10)
  assert_eq(engine.vector_index.doc_count(), 10)
  assert_eq(engine.metadata_store.length(), 10)

  ignore(engine.delete_document("w-3"))
  ignore(engine.delete_document("w-7"))
  assert_eq(engine.bm25_index.doc_count(), 8)
  assert_eq(engine.vector_index.doc_count(), 8)
  assert_eq(engine.metadata_store.length(), 8)

  engine.clear()
  assert_eq(engine.bm25_index.doc_count(), 0)
  assert_eq(engine.vector_index.doc_count(), 0)
  assert_eq(engine.metadata_store.length(), 0)
}
