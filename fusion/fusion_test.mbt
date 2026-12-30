///|
test "metadata filter predicates and boolean combinators" {
  let meta : Map[String, String] = Map([
    ("category", "rag"),
    ("lang", "zh"),
    ("tier", "edge"),
  ])
  assert_true(
    @fusion.matches_filter(meta, @fusion.MetadataFilter::Eq("lang", "zh")),
  )
  assert_true(
    !@fusion.matches_filter(meta, @fusion.MetadataFilter::Eq("lang", "en")),
  )
  assert_true(
    @fusion.matches_filter(meta, @fusion.MetadataFilter::NotEq("lang", "en")),
  )
  assert_true(
    @fusion.matches_filter(meta, @fusion.MetadataFilter::NotEq("missing", "x")),
  )
  assert_true(
    @fusion.matches_filter(
      meta,
      @fusion.MetadataFilter::In("category", ["wasm", "rag"]),
    ),
  )
  assert_true(
    @fusion.matches_filter(meta, @fusion.MetadataFilter::HasKey("tier")),
  )
  assert_true(
    !@fusion.matches_filter(meta, @fusion.MetadataFilter::HasKey("owner")),
  )

  let complex = @fusion.MetadataFilter::And([
    @fusion.MetadataFilter::Eq("category", "rag"),
    @fusion.MetadataFilter::Or([
      @fusion.MetadataFilter::Eq("lang", "en"),
      @fusion.MetadataFilter::Not(@fusion.MetadataFilter::Eq("tier", "cloud")),
    ]),
  ])
  assert_true(@fusion.matches_filter(meta, complex))
  assert_true(!@fusion.matches_filter(meta, @fusion.MetadataFilter::Or([])))
  assert_true(@fusion.matches_filter(meta, @fusion.MetadataFilter::And([])))
}

///|
test "rrf_fuse rewards dual-channel consensus and respects weights" {
  let bm25 : Array[@fusion.RankedItem] = [
    { doc_id: "only-bm25", score: 5.0, },
    { doc_id: "both", score: 4.0, },
  ]
  let vec : Array[@fusion.RankedItem] = [
    { doc_id: "only-vec", score: 0.99, },
    { doc_id: "both", score: 0.91, },
  ]

  let hits = @fusion.rrf_fuse(bm25, vec, 3)
  assert_eq(hits.length(), 3)
  assert_eq(hits[0].doc_id, "both")
  assert_eq(hits[0].bm25_rank, Some(2))
  assert_eq(hits[0].vector_rank, Some(2))

  // When vector weight heavily dominates, only-vec can overtake only-bm25
  let vec_heavy = @fusion.RrfConfig::new(
    k=60.0,
    bm25_weight=0.2,
    vector_weight=2.0,
  )
  let weighted_hits = @fusion.rrf_fuse(bm25, vec, 3, config=vec_heavy)
  assert_eq(weighted_hits[0].doc_id, "both")
  assert_eq(weighted_hits[1].doc_id, "only-vec")
  assert_eq(weighted_hits[2].doc_id, "only-bm25")
}

///|
test "rrf_fuse handles duplicates empty inputs and top_k zero" {
  let bm25 : Array[@fusion.RankedItem] = [
    { doc_id: "dup", score: 3.0, },
    { doc_id: "dup", score: 1.0, },
  ]
  let hits = @fusion.rrf_fuse(bm25, [], 5)
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].bm25_rank, Some(1))
  assert_eq(@fusion.rrf_fuse(bm25, [], 0), [])
  assert_eq(@fusion.rrf_fuse([], [], 5), [])
}

///|
test "rrf breaks cross-channel score ties by lexical document ID" {
  let bm25 : Array[@fusion.RankedItem] = [
    { doc_id: "z", score: 2.0, },
    { doc_id: "z", score: 1.0, },
    { doc_id: "recall", score: 0.5, },
  ]
  let vector : Array[@fusion.RankedItem] = [{ doc_id: "alpha", score: 0.8, }]
  let hits = @fusion.rrf_fuse(bm25, vector, 3)
  assert_eq(hits.map(fn(hit) { hit.doc_id }), ["alpha", "z", "recall"])
  assert_eq(hits[0].score, hits[1].score)
  assert_eq(hits[1].bm25_score, Some(2.0))
  assert_eq(hits[2].bm25_rank, Some(3))
  assert_eq(@fusion.rrf_fuse(bm25, vector, 1), [hits[0]])
}
