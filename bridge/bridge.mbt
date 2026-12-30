///|
priv struct BridgeState {
  mut engine : @search.HybridEngine
  mut rrf_k : Double
  mut input : Bytes
  mut pending : @storage.EngineSnapshot?
  mut output : Bytes
}

///|
let state : BridgeState = {
  engine: @search.HybridEngine::new(),
  rrf_k: @fusion.RrfConfig::default().k,
  input: b"",
  pending: None,
  output: b"",
}

///|
// The exported address is the byte payload, as in core/env/env_wasip1.mbt.
#borrow(buffer)
extern "wasm" fn byte_address(buffer : Bytes) -> Int32 =
  #| (func (param i32) (result i32) (local.get 0))

///|
#export_name("allocate_input")
pub fn allocate_input(length : Int32) -> Int32 {
  state.input = Bytes::make(length, 0)
  byte_address(state.input)
}

///|
#export_name("output_pointer")
pub fn output_pointer() -> Int32 {
  byte_address(state.output)
}

///|
#export_name("output_length")
pub fn output_length() -> Int32 {
  state.output.length()
}

///|
#export_name("release_output")
pub fn release_output() -> Unit {
  state.output = b""
}

///|
fn dispatch(handler : (String) -> String raise) -> Int32 {
  let incoming = state.input
  state.input = b""
  try {
    state.output = @utf8.encode(handler(@utf8.decode(incoming[:])))
    0
  } catch {
    err => {
      let (code, message) = match err {
        BridgeError::Request(reason) => ("INVALID_REQUEST", reason)
        BridgeError::Engine(reason) => describe_engine_error(reason)
        _ => ("INVALID_REQUEST", err.to_string())
      }
      let payload : Json = { "code": code, "message": message }
      state.output = @utf8.encode(payload.stringify())
      1
    }
  }
}

///|
priv suberror BridgeError {
  Request(String)
  Engine(@search.EngineError)
}

///|
fn describe_engine_error(error : @search.EngineError) -> (String, String) {
  match error {
    EmptyDocId => ("EMPTY_DOCUMENT_ID", "Document ID must not be empty")
    Vector(EmptyVector) => ("EMPTY_VECTOR", "Vector must not be empty")
    Vector(DimensionMismatch(expected, actual)) =>
      (
        "DIMENSION_MISMATCH",
        "Expected a vector of dimension \{expected}, received \{actual}",
      )
    Vector(ZeroNormVector) =>
      ("ZERO_NORM_VECTOR", "Vector must have a finite, nonzero norm")
    Vector(InvalidNumber) =>
      ("INVALID_VECTOR_NUMBER", "Vector elements must be finite")
    Snapshot(JsonParseError(reason) | InvalidFormat(reason)) =>
      ("INVALID_SNAPSHOT", reason)
    Snapshot(UnsupportedVersion(version)) =>
      (
        "UNSUPPORTED_SNAPSHOT_VERSION",
        "Unsupported snapshot version \{version}",
      )
  }
}

///|
fn[T : @json.FromJson] parse_input(input : String) -> T raise {
  @json.from_json(@json.parse(input))
}

///|
fn[T : @json.FromJson] nullable_input(value : Json) -> T? raise {
  match value {
    Null => None
    _ => Some(@json.from_json(value))
  }
}

///|
fn[T : ToJson] nullable_output(value : T?) -> Json {
  match value {
    None => Json::null()
    Some(v) => @json.to_json(v)
  }
}

///|
fn[T] unwrap_engine(
  result : Result[T, @search.EngineError],
) -> T raise BridgeError {
  match result {
    Ok(value) => value
    Err(err) => raise BridgeError::Engine(err)
  }
}

///|
#derive(@json.FromJson, ToJson)
priv struct WireDocument {
  id : String
  text : String
  vector : Array[Double]
  metadata : Map[String, String]
}

///|
#derive(@json.FromJson)
priv struct WireQuery {
  mode : String
  text : String
  vector : Json
  k : Int32
  filter : Map[String, String]
  weights : Json
}

///|
#export_name("configure")
pub fn configure() -> Int32 {
  dispatch(input => {
    let dim : Int32? = nullable_input(@json.parse(input))
    state.engine = @search.HybridEngine::new(
      config=@search.EngineConfig::new(dim~),
    )
    state.rrf_k = @fusion.RrfConfig::default().k
    "null"
  })
}

///|
fn insert_document(doc : WireDocument) -> Unit raise BridgeError {
  unwrap_engine(
    state.engine.upsert_document(
      doc.id,
      doc.text,
      doc.vector,
      metadata=doc.metadata,
    ),
  )
}

///|
#export_name("upsert")
pub fn upsert() -> Int32 {
  dispatch(input => {
    insert_document(parse_input(input))
    "null"
  })
}

///|
#export_name("upsert_many")
pub fn upsert_many() -> Int32 {
  dispatch(input => {
    let documents : Array[WireDocument] = parse_input(input)
    // Check the whole batch against the inferred or configured dimension
    // before changing either search index.
    let mut dim = state.engine.dimension()
    for doc in documents {
      guard !doc.id.is_empty() else { raise BridgeError::Engine(EmptyDocId) }
      match @vector.normalize(doc.vector) {
        Ok(_) => ()
        Err(err) => raise BridgeError::Engine(Vector(err))
      }
      let actual = doc.vector.length()
      match dim {
        Some(expected) =>
          if expected != actual {
            raise BridgeError::Engine(
              Vector(DimensionMismatch(expected, actual)),
            )
          }
        None => dim = Some(actual)
      }
    }
    for doc in documents {
      insert_document(doc)
    }
    documents.length().to_string()
  })
}

///|
#export_name("get")
pub fn get() -> Int32 {
  dispatch(input => {
    let id : String = parse_input(input)
    match state.engine.get_document(id) {
      Some({ id, text, vector, metadata, }) =>
        @json.to_json(({ id, text, vector, metadata, } : WireDocument)).stringify()
      None => "null"
    }
  })
}

///|
#export_name("delete_document")
pub fn delete_document() -> Int32 {
  dispatch(input => {
    let id : String = parse_input(input)
    state.engine.delete_document(id).to_string()
  })
}

///|
fn filter_for(values : Map[String, String]) -> @fusion.MetadataFilter? {
  let terms : Array[@fusion.MetadataFilter] = []
  values.each(fn(key, value) { terms.push(Eq(key, value)) })
  if terms.is_empty() {
    None
  } else {
    Some(And(terms))
  }
}

///|
fn ranked_hit(id : String, score : Double) -> Json {
  { "id": id, "score": score }
}

///|
#export_name("search")
pub fn search() -> Int32 {
  dispatch(input => {
    let query : WireQuery = parse_input(input)
    let filter = filter_for(query.filter)
    let hits : Array[Json] = match query.mode {
      "bm25" =>
        state.engine
        .search_bm25(query.text, query.k, filter~)
        .map(fn(hit) { ranked_hit(hit.doc_id, hit.score) })
      "vector" => {
        let vector : Array[Double]? = nullable_input(query.vector)
        guard vector is Some(vector) else {
          raise BridgeError::Request("Vector search requires a vector")
        }
        unwrap_engine(state.engine.search_vector(vector, query.k, filter~)).map(fn(
            hit,
          ) {
            ranked_hit(hit.doc_id, hit.score)
          },
        )
      }
      "hybrid" => {
        let vector : Array[Double]? = nullable_input(query.vector)
        let weights : (Double, Double)? = nullable_input(query.weights)
        let rrf = weights.map(fn(weights) {
          @fusion.RrfConfig::new(
            k=state.rrf_k,
            bm25_weight=weights.0,
            vector_weight=weights.1,
          )
        })
        unwrap_engine(
          state.engine.search(query.text, vector, query.k, filter~, rrf~),
        ).map(fn(hit) {
          {
            "id": hit.doc_id,
            "score": hit.score,
            "bm25Rank": nullable_output(hit.bm25_rank),
            "vectorRank": nullable_output(hit.vector_rank),
            "bm25Score": nullable_output(hit.bm25_score),
            "vectorScore": nullable_output(hit.vector_score),
          }
        })
      }
      _ => raise BridgeError::Request("Unknown search mode")
    }
    Json::array(hits).stringify()
  })
}

///|
#export_name("snapshot")
pub fn snapshot() -> Int32 {
  dispatch(_input => {
    let snapshot = state.engine.export_snapshot()
    state.pending = Some(snapshot)
    @storage.to_json_string({ ..snapshot, documents: [], })
  })
}

///|
/// Bound temporary JSON allocations. Each batch uses the canonical v1 encoder.
#export_name("snapshot_batch")
pub fn snapshot_batch() -> Int32 {
  dispatch(input => {
    let start : Int32 = parse_input(input)
    guard state.pending is Some(snapshot) else { return "[]" }
    let docs = snapshot.documents
    if start < 0 || start >= docs.length() {
      return "[]"
    }
    let stop = start + (docs.length() - start).min(64)
    let batch = { ..snapshot, documents: docs[start:stop].to_owned(), }
    guard @storage.to_json(batch) is Object(fields) else {
      abort("invalid snapshot")
    }
    fields["documents"].stringify()
  })
}

///|
#export_name("snapshot_end")
pub fn snapshot_end() -> Unit {
  state.pending = None
}

///|
#export_name("restore")
pub fn restore() -> Int32 {
  dispatch(input => {
    let decoded = match @storage.from_json_string(input) {
      Ok(snapshot) => snapshot
      Err(err) => raise BridgeError::Engine(Snapshot(err))
    }
    let replacement = unwrap_engine(
      @search.HybridEngine::from_snapshot(decoded),
    )
    state.engine = replacement
    state.rrf_k = @fusion.RrfConfig::new(k=decoded.rrf_k).k
    "null"
  })
}
