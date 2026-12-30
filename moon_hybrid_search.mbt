///|
/// Errors raised by HybridEngine operations.
#derive(Eq, Debug)
pub(all) enum EngineError {
  EmptyDocId
  Vector(@vector.VectorError)
  Snapshot(@storage.SnapshotError)
}

///|
/// Unified configuration for HybridEngine.
#derive(Eq, Debug)
pub(all) struct EngineConfig {
  dim : Int32?
  bm25 : @bm25.Bm25Config
  rrf : @fusion.RrfConfig
}

///|
/// Returns the default HybridEngine configuration.
pub fn EngineConfig::default() -> EngineConfig {
  {
    dim: None,
    bm25: @bm25.Bm25Config::default(),
    rrf: @fusion.RrfConfig::default(),
  }
}

///|
/// Creates a custom HybridEngine configuration.
pub fn EngineConfig::new(
  dim~ : Int32? = None,
  bm25~ : @bm25.Bm25Config = @bm25.Bm25Config::default(),
  rrf~ : @fusion.RrfConfig = @fusion.RrfConfig::default(),
) -> EngineConfig {
  { dim, bm25, rrf, }
}

///|
/// A stored document with text, dense vector, and string key-value metadata.
#derive(Eq, Debug)
pub(all) struct Document {
  id : String
  text : String
  vector : Array[Double]
  metadata : Map[String, String]
}

///|
/// Pure MoonBit embedded hybrid search engine combining BM25, dense cosine search,
/// metadata filtering, RRF fusion, and deterministic JSON snapshot persistence.
pub struct HybridEngine {
  config : EngineConfig
  bm25_index : @bm25.Bm25Index
  vector_index : @vector.VectorIndex
  metadata_store : Map[String, Map[String, String]]
}

///|
/// Creates an empty HybridEngine instance.
pub fn HybridEngine::new(
  config~ : EngineConfig = EngineConfig::default(),
) -> HybridEngine {
  {
    config,
    bm25_index: @bm25.Bm25Index::new(config=config.bm25),
    vector_index: @vector.VectorIndex::new(dim=config.dim),
    metadata_store: Map([]),
  }
}

///|
/// Returns the active vector dimension if inferred or configured.
pub fn HybridEngine::dimension(self : HybridEngine) -> Int32? {
  self.vector_index.dimension()
}

///|
/// Returns the total number of indexed documents.
pub fn HybridEngine::doc_count(self : HybridEngine) -> Int32 {
  self.bm25_index.doc_count()
}

///|
/// Returns the number of distinct BM25 terms.
pub fn HybridEngine::vocab_size(self : HybridEngine) -> Int32 {
  self.bm25_index.vocab_size()
}

///|
/// Checks whether a document exists by ID.
pub fn HybridEngine::contains(self : HybridEngine, doc_id : String) -> Bool {
  self.bm25_index.contains(doc_id)
}

///|
fn clone_metadata(meta : Map[String, String]) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  meta.each(fn(k, v) { out.set(k, v) })
  out
}

///|
/// Retrieves a full stored Document copy by ID.
pub fn HybridEngine::get_document(
  self : HybridEngine,
  doc_id : String,
) -> Document? {
  let text = match self.bm25_index.get_text(doc_id) {
    Some(t) => t
    None => return None
  }
  let vector = match self.vector_index.get_vector(doc_id) {
    Some(v) => v
    None => return None
  }
  let metadata = match self.metadata_store.get(doc_id) {
    Some(m) => clone_metadata(m)
    None => Map([])
  }
  Some({ id: doc_id, text, vector, metadata, })
}

///|
/// Inserts or atomically updates a document in both BM25 and dense vector indexes.
/// If vector validation fails, neither index is modified.
pub fn HybridEngine::upsert_document(
  self : HybridEngine,
  doc_id : String,
  text : String,
  vector : Array[Double],
  metadata~ : Map[String, String] = Map([]),
) -> Result[Unit, EngineError] {
  if doc_id.is_empty() {
    return Err(EmptyDocId)
  }
  // Validate and upsert vector first so invalid vectors never leave partial BM25 state.
  match self.vector_index.upsert(doc_id, vector) {
    Ok(_) => ()
    Err(e) => return Err(Vector(e))
  }
  self.bm25_index.upsert_document(doc_id, text)
  self.metadata_store.set(doc_id, clone_metadata(metadata))
  Ok(())
}

///|
/// Deletes a document from both indexes and metadata store.
pub fn HybridEngine::delete_document(
  self : HybridEngine,
  doc_id : String,
) -> Bool {
  let removed_bm25 = self.bm25_index.remove_document(doc_id)
  let removed_vec = self.vector_index.remove(doc_id)
  self.metadata_store.remove(doc_id)
  removed_bm25 || removed_vec
}

///|
/// Clears all documents, vectors, and metadata from the engine.
pub fn HybridEngine::clear(self : HybridEngine) -> Unit {
  self.bm25_index.clear()
  self.vector_index.clear()
  self.metadata_store.clear()
}

///|
fn HybridEngine::passes_filter(
  self : HybridEngine,
  doc_id : String,
  filter : @fusion.MetadataFilter?,
) -> Bool {
  match filter {
    None => true
    Some(f) =>
      match self.metadata_store.get(doc_id) {
        Some(meta) => @fusion.matches_filter(meta, f)
        None => @fusion.matches_filter(Map([]), f)
      }
  }
}

///|
/// Runs BM25 lexical search with optional metadata filtering.
pub fn HybridEngine::search_bm25(
  self : HybridEngine,
  query_text : String,
  top_k : Int32,
  filter~ : @fusion.MetadataFilter? = None,
) -> Array[@bm25.Bm25Hit] {
  if top_k <= 0 || self.doc_count() == 0 {
    return []
  }
  self.bm25_index.search_where(query_text, top_k, id => {
    self.passes_filter(id, filter)
  })
}

///|
/// Runs exact dense vector cosine similarity search with optional metadata filtering.
pub fn HybridEngine::search_vector(
  self : HybridEngine,
  query_vector : Array[Double],
  top_k : Int32,
  filter~ : @fusion.MetadataFilter? = None,
) -> Result[Array[@vector.VectorHit], EngineError] {
  if top_k <= 0 {
    return Ok([])
  }
  match
    self.vector_index.search_where(query_vector, top_k, id => {
      self.passes_filter(id, filter)
    }) {
    Ok(hits) => Ok(hits)
    Err(e) => Err(Vector(e))
  }
}

///|
/// Runs hybrid search combining BM25 lexical recall and dense vector semantic recall via RRF.
/// Supports optional metadata filtering and per-query RRF overrides.
pub fn HybridEngine::search(
  self : HybridEngine,
  query_text : String,
  query_vector : Array[Double]?,
  top_k : Int32,
  filter~ : @fusion.MetadataFilter? = None,
  rrf~ : @fusion.RrfConfig? = None,
) -> Result[Array[@fusion.HybridHit], EngineError] {
  if top_k <= 0 {
    return Ok([])
  }
  let candidate_k = match filter {
    Some(_) => self.doc_count()
    None => {
      let total = self.doc_count()
      if top_k > total / 4 {
        total
      } else {
        top_k * 4
      }
    }
  }

  let bm25_ranked : Array[@fusion.RankedItem] = []
  if !query_text.is_empty() && candidate_k > 0 {
    let bm25_hits = self.search_bm25(query_text, candidate_k, filter~)
    for hit in bm25_hits {
      bm25_ranked.push({ doc_id: hit.doc_id, score: hit.score, })
    }
  }

  let vector_ranked : Array[@fusion.RankedItem] = []
  match query_vector {
    Some(qv) => {
      let vec_hits = match self.search_vector(qv, candidate_k, filter~) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      for hit in vec_hits {
        vector_ranked.push({ doc_id: hit.doc_id, score: hit.score, })
      }
    }
    None => ()
  }

  let effective_rrf = match rrf {
    Some(cfg) => cfg
    None => self.config.rrf
  }
  Ok(@fusion.rrf_fuse(bm25_ranked, vector_ranked, top_k, config=effective_rrf))
}

///|
/// Builds a deterministic serializable snapshot of the engine state.
pub fn HybridEngine::export_snapshot(
  self : HybridEngine,
) -> @storage.EngineSnapshot {
  let docs_exported = self.bm25_index.export_documents()
  let records : Array[@storage.DocumentRecord] = []
  for pair in docs_exported {
    let id = pair.0
    let text = pair.1
    let vector = match self.vector_index.get_vector(id) {
      Some(v) => v
      None => []
    }
    let metadata = match self.metadata_store.get(id) {
      Some(m) => clone_metadata(m)
      None => Map([])
    }
    records.push({ id, text, vector, metadata, })
  }
  {
    version: @storage.SNAPSHOT_VERSION,
    dim: self.vector_index.dimension(),
    bm25_k1: self.config.bm25.k1,
    bm25_b: self.config.bm25.b,
    rrf_k: self.config.rrf.k,
    bm25_weight: self.config.rrf.bm25_weight,
    vector_weight: self.config.rrf.vector_weight,
    documents: records,
  }
}

///|
/// Exports the engine state as a deterministic JSON string.
pub fn HybridEngine::export_snapshot_json(
  self : HybridEngine,
  indent~ : Int32 = 0,
) -> String {
  @storage.to_json_string(self.export_snapshot(), indent~)
}

///|
/// Validates and reconstructs a HybridEngine from an EngineSnapshot.
pub fn HybridEngine::from_snapshot(
  snapshot : @storage.EngineSnapshot,
) -> Result[HybridEngine, EngineError] {
  match snapshot.validate() {
    Ok(_) => rebuild_from_snapshot(snapshot)
    Err(e) => Err(Snapshot(e))
  }
}

///|
fn rebuild_from_snapshot(
  snapshot : @storage.EngineSnapshot,
) -> Result[HybridEngine, EngineError] {
  let cfg = EngineConfig::new(
    dim=snapshot.dim,
    bm25=@bm25.Bm25Config::new(k1=snapshot.bm25_k1, b=snapshot.bm25_b),
    rrf=@fusion.RrfConfig::new(
      k=snapshot.rrf_k,
      bm25_weight=snapshot.bm25_weight,
      vector_weight=snapshot.vector_weight,
    ),
  )
  let engine = HybridEngine::new(config=cfg)
  for doc in snapshot.documents {
    match
      engine.upsert_document(
        doc.id,
        doc.text,
        doc.vector,
        metadata=doc.metadata,
      ) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  Ok(engine)
}

///|
/// Reconstructs a HybridEngine directly from a serialized JSON snapshot string.
pub fn HybridEngine::from_snapshot_json(
  raw : String,
) -> Result[HybridEngine, EngineError] {
  let snapshot = match @storage.from_json_string(raw) {
    Ok(s) => s
    Err(e) => return Err(Snapshot(e))
  }
  rebuild_from_snapshot(snapshot)
}

///|
fn fnv1a_hash(s : String) -> UInt32 {
  let mut h : UInt32 = 2166136261U
  for c in s {
    let code = c.to_int().reinterpret_as_uint()
    h = (h ^ code) * 16777619U
  }
  h
}

///|
/// Lightweight deterministic feature-hashing embedding helper for offline/edge demos
/// and tests when no external embedding model is attached.
/// Always produces a non-zero L2-normalized vector of length `dim` (clamped to >= 1).
pub fn hashed_embedding(text : String, dim : Int32) -> Array[Double] {
  let d = if dim < 1 { 1 } else { dim }
  let vec = Array::make(d, 0.0)
  let tokens = @tokenizer.tokenize(text)
  if tokens.is_empty() {
    vec[0] = 1.0
    return vec
  }
  for token in tokens {
    let h = fnv1a_hash(token)
    let bucket = (h % d.reinterpret_as_uint()).reinterpret_as_int()
    let sign = if ((h >> 31) & 1U) == 0U { 1.0 } else { -1.0 }
    vec[bucket] = vec[bucket] + sign
  }
  match @vector.normalize(vec) {
    Ok(unit) => unit
    Err(_) => {
      let fallback = Array::make(d, 0.0)
      fallback[0] = 1.0
      fallback
    }
  }
}
