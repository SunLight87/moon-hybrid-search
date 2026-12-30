///|
/// Recursive metadata filter DSL for restricting search candidates.
#derive(Eq, Debug)
pub(all) enum MetadataFilter {
  Eq(String, String)
  NotEq(String, String)
  In(String, Array[String])
  HasKey(String)
  And(Array[MetadataFilter])
  Or(Array[MetadataFilter])
  Not(MetadataFilter)
}

///|
/// Evaluates whether a document's metadata satisfies a MetadataFilter predicate.
pub fn matches_filter(
  metadata : Map[String, String],
  filter : MetadataFilter,
) -> Bool {
  match filter {
    Eq(key, expected) =>
      match metadata.get(key) {
        Some(actual) => actual == expected
        None => false
      }
    NotEq(key, expected) =>
      match metadata.get(key) {
        Some(actual) => actual != expected
        None => true
      }
    In(key, allowed) =>
      match metadata.get(key) {
        Some(actual) => {
          for v in allowed {
            if actual == v {
              return true
            }
          }
          false
        }
        None => false
      }
    HasKey(key) => metadata.contains(key)
    And(children) => {
      for child in children {
        if !matches_filter(metadata, child) {
          return false
        }
      }
      true
    }
    Or(children) => {
      if children.is_empty() {
        return false
      }
      for child in children {
        if matches_filter(metadata, child) {
          return true
        }
      }
      false
    }
    Not(inner) => !matches_filter(metadata, inner)
  }
}

///|
/// Configuration for weighted Reciprocal Rank Fusion (RRF).
#derive(Eq, Debug)
pub(all) struct RrfConfig {
  k : Double
  bm25_weight : Double
  vector_weight : Double
}

///|
/// Returns the default RRF configuration (k = 60.0, equal weights).
pub fn RrfConfig::default() -> RrfConfig {
  { k: 60.0, bm25_weight: 1.0, vector_weight: 1.0, }
}

///|
/// Creates a custom RRF configuration with safe parameter validation.
pub fn RrfConfig::new(
  k~ : Double = 60.0,
  bm25_weight~ : Double = 1.0,
  vector_weight~ : Double = 1.0,
) -> RrfConfig {
  let safe_k = if k <= 0.0 || k.is_nan() || k.is_inf() { 60.0 } else { k }
  let safe_bw = if bm25_weight < 0.0 ||
    bm25_weight.is_nan() ||
    bm25_weight.is_inf() {
    1.0
  } else {
    bm25_weight
  }
  let safe_vw = if vector_weight < 0.0 ||
    vector_weight.is_nan() ||
    vector_weight.is_inf() {
    1.0
  } else {
    vector_weight
  }
  { k: safe_k, bm25_weight: safe_bw, vector_weight: safe_vw, }
}

///|
/// A ranked retrieval candidate from a single retriever channel.
#derive(Eq, Debug)
pub(all) struct RankedItem {
  doc_id : String
  score : Double
}

///|
/// An explainable fused search result recording both combined score and per-channel ranks.
#derive(Eq, Debug)
pub(all) struct HybridHit {
  doc_id : String
  score : Double
  bm25_rank : Int32?
  vector_rank : Int32?
  bm25_score : Double?
  vector_score : Double?
}

///|
priv struct FusionAccum {
  mut score : Double
  mut bm25_rank : Int32?
  mut vector_rank : Int32?
  mut bm25_score : Double?
  mut vector_score : Double?
}

///|
/// Combines BM25 and dense vector ranked lists using weighted Reciprocal Rank Fusion.
/// Ranks are 1-indexed: score(d) = w_bm25 / (k + r_bm25) + w_vec / (k + r_vec).
pub fn rrf_fuse(
  bm25_hits : Array[RankedItem],
  vector_hits : Array[RankedItem],
  top_k : Int32,
  config~ : RrfConfig = RrfConfig::default(),
) -> Array[HybridHit] {
  if top_k <= 0 {
    return []
  }
  let accums : Map[String, FusionAccum] = Map([])
  let k = config.k

  for i = 0; i < bm25_hits.length(); i = i + 1 {
    let item = bm25_hits[i]
    let rank = i + 1
    let contrib = config.bm25_weight / (k + rank.to_double())
    match accums.get(item.doc_id) {
      Some(acc) =>
        // Keep the first (best) rank if duplicate IDs appear in the same channel.
        if acc.bm25_rank is None {
          acc.score = acc.score + contrib
          acc.bm25_rank = Some(rank)
          acc.bm25_score = Some(item.score)
        }
      None =>
        accums.set(item.doc_id, {
          score: contrib,
          bm25_rank: Some(rank),
          vector_rank: None,
          bm25_score: Some(item.score),
          vector_score: None,
        })
    }
  }

  for i = 0; i < vector_hits.length(); i = i + 1 {
    let item = vector_hits[i]
    let rank = i + 1
    let contrib = config.vector_weight / (k + rank.to_double())
    match accums.get(item.doc_id) {
      Some(acc) =>
        if acc.vector_rank is None {
          acc.score = acc.score + contrib
          acc.vector_rank = Some(rank)
          acc.vector_score = Some(item.score)
        }
      None =>
        accums.set(item.doc_id, {
          score: contrib,
          bm25_rank: None,
          vector_rank: Some(rank),
          bm25_score: None,
          vector_score: Some(item.score),
        })
    }
  }

  let fused : Array[HybridHit] = []
  accums.each(fn(doc_id, acc) {
    fused.push({
      doc_id,
      score: acc.score,
      bm25_rank: acc.bm25_rank,
      vector_rank: acc.vector_rank,
      bm25_score: acc.bm25_score,
      vector_score: acc.vector_score,
    })
  })

  fused.sort_by(fn(a, b) {
    if a.score > b.score {
      -1
    } else if a.score < b.score {
      1
    } else {
      a.doc_id.lexical_compare(b.doc_id)
    }
  })

  if fused.length() > top_k {
    let out : Array[HybridHit] = []
    for i = 0; i < top_k; i = i + 1 {
      out.push(fused[i])
    }
    out
  } else {
    fused
  }
}
