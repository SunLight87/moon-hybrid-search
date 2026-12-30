///|
test "vector validation errors" {
  assert_eq(@vector.normalize([]), Err(@vector.VectorError::EmptyVector))
  assert_eq(
    @vector.normalize([0.0, 0.0, 0.0]),
    Err(@vector.VectorError::ZeroNormVector),
  )
  assert_eq(
    @vector.normalize([1.0, 0.0 / 0.0]),
    Err(@vector.VectorError::InvalidNumber),
  )
  assert_eq(
    @vector.normalize([1.0, 1.0 / 0.0]),
    Err(@vector.VectorError::InvalidNumber),
  )
  assert_eq(
    @vector.cosine_similarity([1.0, 0.0], [1.0, 0.0, 0.0]),
    Err(@vector.VectorError::DimensionMismatch(2, 3)),
  )
}

///|
test "vector cosine similarity values" {
  match @vector.cosine_similarity([3.0, 4.0], [6.0, 8.0]) {
    Ok(s) => assert_true((s - 1.0).abs() < 1.0e-9)
    Err(_) => fail("expected Ok")
  }
  match @vector.cosine_similarity([1.0, 0.0], [0.0, 1.0]) {
    Ok(s) => assert_true(s.abs() < 1.0e-9)
    Err(_) => fail("expected Ok")
  }
  match @vector.cosine_similarity([1.0, 0.0], [-1.0, 0.0]) {
    Ok(s) => assert_true((s + 1.0).abs() < 1.0e-9)
    Err(_) => fail("expected Ok")
  }
}

///|
test "vector index top-k min-heap exact ordering and tie breaking" {
  let idx = @vector.VectorIndex::new()
  assert_eq(idx.upsert("d1", [1.0, 0.0]), Ok(()))
  assert_eq(idx.upsert("d2", [0.8, 0.6]), Ok(()))
  assert_eq(idx.upsert("d3", [0.0, 1.0]), Ok(()))
  assert_eq(idx.upsert("d4", [-1.0, 0.0]), Ok(()))
  assert_eq(idx.upsert("d0", [1.0, 0.0]), Ok(()))
  assert_eq(idx.upsert("d5", [0.9, 0.1]), Ok(()))

  // Dimension mismatch rejected cleanly
  assert_eq(
    idx.upsert("bad", [1.0, 2.0, 3.0]),
    Err(@vector.VectorError::DimensionMismatch(2, 3)),
  )
  assert_eq(idx.doc_count(), 6)

  match idx.search([1.0, 0.0], 3) {
    Ok(hits) => {
      assert_eq(hits.length(), 3)
      // d0 and d1 both have cosine 1.0; deterministic tie-break orders d0 before d1
      assert_eq(hits[0].doc_id, "d0")
      assert_eq(hits[1].doc_id, "d1")
      assert_eq(hits[2].doc_id, "d5")
      assert_true(hits[1].score >= hits[2].score)
    }
    Err(_) => fail("expected Ok search result")
  }
}

///|
test "vector index remove and dynamic vs fixed dimension" {
  let dynamic_idx = @vector.VectorIndex::new()
  assert_eq(dynamic_idx.upsert("a", [1.0, 2.0]), Ok(()))
  assert_eq(dynamic_idx.dimension(), Some(2))
  assert_true(dynamic_idx.remove("a"))
  assert_eq(dynamic_idx.dimension(), None)
  // After emptying dynamic index, new dimension can be established
  assert_eq(dynamic_idx.upsert("b", [1.0, 2.0, 3.0]), Ok(()))
  assert_eq(dynamic_idx.dimension(), Some(3))

  let fixed_idx = @vector.VectorIndex::new(dim=Some(2))
  assert_eq(
    fixed_idx.upsert("x", [1.0, 2.0, 3.0]),
    Err(@vector.VectorError::DimensionMismatch(2, 3)),
  )
  assert_eq(fixed_idx.upsert("x", [1.0, 2.0]), Ok(()))
  assert_true(fixed_idx.remove("x"))
  assert_eq(fixed_idx.dimension(), Some(2))
}

///|
test "vector index normalizes finite vectors across the double exponent range" {
  let huge = 1.0e308
  let tiny = 5.0e-324
  assert_eq(@vector.l2_norm([tiny]), tiny)
  assert_eq(@vector.l2_norm([huge]), huge)
  assert_eq(@vector.normalize([huge, huge]), @vector.normalize([1.0, 1.0]))
  assert_eq(@vector.normalize([tiny, tiny]), @vector.normalize([1.0, 1.0]))
  let index = @vector.VectorIndex::new()
  assert_eq(index.upsert("huge", [huge, huge]), Ok(()))
  assert_eq(index.upsert("tiny", [tiny, tiny]), Ok(()))
  assert_eq(index.upsert("opposite", [-tiny, -tiny]), Ok(()))
  assert_eq(index.upsert("ordinary", [1.0, 1.0]), Ok(()))
  let hits = match index.search([huge, huge], 10) {
    Ok(hits) => hits
    Err(_) => fail("finite extreme query should pass validation")
  }
  assert_eq(hits.map(fn(hit) { hit.doc_id }), [
    "huge", "ordinary", "tiny", "opposite",
  ])
  for i in 0..<3 {
    assert_true((hits[i].score - 1.0).abs() < 1.0e-12)
  }
  assert_true((hits[3].score + 1.0).abs() < 1.0e-12)
}

///|
test "vector top-k agrees with exhaustive sort across all small corpus subsets" {
  let corpus = [
    ("z", [1.0, 0.0]),
    ("aa", [1.0, 0.0]),
    ("d", [0.0, 1.0]),
    ("b", [-1.0, 0.0]),
    ("e", [0.0, -1.0]),
    ("c", [1.0, -1.0]),
  ]
  let queries = [
    [1.0, 0.0],
    [-1.0, 0.0],
    [0.0, 1.0],
    [0.0, -1.0],
    [1.0, 1.0],
    [-1.0, 1.0],
    [1.0, -1.0],
    [-1.0, -1.0],
  ]
  for mask in 0..<(1 << corpus.length()) {
    let index = @vector.VectorIndex::new()
    for i in 0..<corpus.length() {
      if (mask & (1 << i)) != 0 {
        let (id, values) = corpus[i]
        assert_eq(index.upsert(id, values), Ok(()))
      }
    }
    for query in queries {
      let ranked : Array[@vector.VectorHit] = []
      for i in 0..<corpus.length() {
        if (mask & (1 << i)) != 0 {
          let (doc_id, values) = corpus[i]
          let score = match @vector.cosine_similarity(query, values) {
            Ok(value) => value
            Err(_) => fail("valid fixture should have a cosine score")
          }
          ranked.push({ doc_id, score, })
        }
      }
      ranked.sort_by(fn(a, b) {
        if a.score == b.score {
          a.doc_id.lexical_compare(b.doc_id)
        } else {
          b.score.compare(a.score)
        }
      })
      let expected : Array[@vector.VectorHit] = []
      assert_eq(index.search(query, 0), Ok(expected))
      for hit in ranked {
        expected.push(hit)
        assert_eq(index.search(query, expected.length()), Ok(expected))
      }
      assert_eq(index.search(query, corpus.length() + 1), Ok(expected))
    }
  }
}
