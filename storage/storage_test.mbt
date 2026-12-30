///|
test "storage snapshot json roundtrip and deterministic output" {
  let meta_a : Map[String, String] = Map([("b", "2"), ("a", "1")])
  let meta_b : Map[String, String] = Map([("a", "1"), ("b", "2")])

  let snap1 : @storage.EngineSnapshot = {
    version: @storage.SNAPSHOT_VERSION,
    dim: Some(3),
    bm25_k1: 1.5,
    bm25_b: 0.75,
    rrf_k: 60.0,
    bm25_weight: 1.0,
    vector_weight: 1.2,
    documents: [
      {
        id: "doc-2",
        text: "second",
        vector: [0.0, 1.0, 0.0],
        metadata: meta_a,
      },
      {
        id: "doc-1",
        text: "first",
        vector: [1.0, 0.0, 0.0],
        metadata: Map([]),
      },
    ],
  }
  let snap2 : @storage.EngineSnapshot = {
    version: @storage.SNAPSHOT_VERSION,
    dim: Some(3),
    bm25_k1: 1.5,
    bm25_b: 0.75,
    rrf_k: 60.0,
    bm25_weight: 1.0,
    vector_weight: 1.2,
    documents: [
      {
        id: "doc-1",
        text: "first",
        vector: [1.0, 0.0, 0.0],
        metadata: Map([]),
      },
      {
        id: "doc-2",
        text: "second",
        vector: [0.0, 1.0, 0.0],
        metadata: meta_b,
      },
    ],
  }

  let s1 = @storage.to_json_string(snap1)
  let s2 = @storage.to_json_string(snap2)
  assert_eq(s1, s2)

  match @storage.from_json_string(s1) {
    Ok(decoded) => {
      assert_eq(decoded.version, 1)
      assert_eq(decoded.dim, Some(3))
      assert_eq(decoded.documents.length(), 2)
      assert_eq(decoded.documents[0].id, "doc-1")
      assert_eq(decoded.documents[1].id, "doc-2")
      assert_eq(decoded.documents[1].metadata.get("a"), Some("1"))
    }
    Err(_) => fail("expected snapshot decode Ok")
  }
}

///|
test "storage rejects malformed json and invalid schema" {
  match @storage.from_json_string("{not valid json") {
    Err(@storage.SnapshotError::JsonParseError(_)) => ()
    _ => fail("expected JsonParseError")
  }

  let wrong_ver =
    #|{"version":99,"dim":2,"bm25_k1":1.5,"bm25_b":0.75,"rrf_k":60,"bm25_weight":1,"vector_weight":1,"documents":[]}
  assert_eq(
    @storage.from_json_string(wrong_ver),
    Err(@storage.SnapshotError::UnsupportedVersion(99)),
  )

  let bad_vec =
    #|{"version":1,"dim":2,"bm25_k1":1.5,"bm25_b":0.75,"rrf_k":60,"bm25_weight":1,"vector_weight":1,"documents":[{"id":"d1","text":"hi","vector":["x"],"metadata":{}}]}
  match @storage.from_json_string(bad_vec) {
    Err(@storage.SnapshotError::InvalidFormat(_)) => ()
    _ => fail("expected InvalidFormat for non-number vector element")
  }
}

///|
test "storage rejects corrupt numeric fields and duplicate document IDs" {
  for
    (version, dim, weight) in [
      ("1.5", "2", "1"),
      ("1", "2.5", "1"),
      ("1", "2147483648", "1"),
      ("1", "2", "1e999"),
    ] {
    let raw =
      $|{"version":\{version},"dim":\{dim},"bm25_k1":1.5,"bm25_b":0.75,"rrf_k":60,"bm25_weight":\{weight},"vector_weight":1,"documents":[]}
    assert_true(
      @storage.from_json_string(raw)
      is Err(@storage.SnapshotError::InvalidFormat(_)),
    )
  }
  let invalid_vector =
    #|{"version":1,"dim":1,"bm25_k1":1.5,"bm25_b":0.75,"rrf_k":60,"bm25_weight":1,"vector_weight":1,"documents":[{"id":"doc","text":"text","vector":[1e999]}]}
  assert_true(
    @storage.from_json_string(invalid_vector)
    is Err(@storage.SnapshotError::InvalidFormat(_)),
  )
  let duplicate =
    #|{"version":1,"dim":1,"bm25_k1":1.5,"bm25_b":0.75,"rrf_k":60,"bm25_weight":1,"vector_weight":1,"documents":[{"id":"dup","text":"first","vector":[1]},{"id":"dup","text":"second","vector":[-1]}]}
  assert_true(
    @storage.from_json_string(duplicate)
    is Err(@storage.SnapshotError::InvalidFormat(_)),
  )
}
