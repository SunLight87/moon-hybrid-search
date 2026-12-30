///|
/// Errors raised during dense vector validation or retrieval.
#derive(Eq, Debug)
pub(all) enum VectorError {
  EmptyVector
  DimensionMismatch(Int32, Int32)
  ZeroNormVector
  InvalidNumber
}

///|
/// A single dense vector retrieval hit.
#derive(Eq, Debug)
pub(all) struct VectorHit {
  doc_id : String
  score : Double
}

///|
fn validate_numbers(v : Array[Double]) -> Result[Unit, VectorError] {
  if v.is_empty() {
    return Err(EmptyVector)
  }
  for x in v {
    if x.is_nan() || x.is_inf() {
      return Err(InvalidNumber)
    }
  }
  Ok(())
}

///|
fn sum_squares(v : Array[Double]) -> Double {
  let mut sum = 0.0
  for x in v {
    sum = sum + x * x
  }
  sum
}

///|
fn needs_scaling(sum : Double) -> Bool {
  // Squaring may overflow or lose significant bits in the subnormal range.
  sum.is_inf() || sum < 2.2250738585072014e-308
}

///|
fn scaled_norm(v : Array[Double]) -> (Double, Double) {
  let mut scale = 0.0
  for x in v {
    if x.abs() > scale {
      scale = x.abs()
    }
  }
  if scale == 0.0 || scale.is_inf() {
    return (scale, 1.0)
  }
  let mut sum = 0.0
  for x in v {
    let scaled = x / scale
    sum = sum + scaled * scaled
  }
  (scale, sum.sqrt())
}

///|
/// Computes the Euclidean (L2) norm of a dense vector.
pub fn l2_norm(v : Array[Double]) -> Double {
  let sum = sum_squares(v)
  if needs_scaling(sum) {
    let (scale, norm) = scaled_norm(v)
    scale * norm
  } else {
    sum.sqrt()
  }
}

///|
/// Returns the L2-normalized unit vector, rejecting empty, non-finite, or zero vectors.
pub fn normalize(v : Array[Double]) -> Result[Array[Double], VectorError] {
  match validate_numbers(v) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let sum = sum_squares(v)
  if !needs_scaling(sum) {
    let norm = sum.sqrt()
    return Ok(v.map(fn(x) { x / norm }))
  }
  let (scale, norm) = scaled_norm(v)
  if scale == 0.0 {
    return Err(ZeroNormVector)
  }
  Ok(v.map(fn(x) { x / scale / norm }))
}

///|
/// Computes the inner (dot) product of two equal-length vectors.
pub fn dot_product(
  a : Array[Double],
  b : Array[Double],
) -> Result[Double, VectorError] {
  match validate_numbers(a) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  match validate_numbers(b) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  if a.length() != b.length() {
    return Err(DimensionMismatch(a.length(), b.length()))
  }
  let mut sum = 0.0
  for i = 0; i < a.length(); i = i + 1 {
    sum = sum + a[i] * b[i]
  }
  Ok(sum)
}

///|
/// Computes cosine similarity between two dense vectors.
pub fn cosine_similarity(
  a : Array[Double],
  b : Array[Double],
) -> Result[Double, VectorError] {
  if a.length() != b.length() && !a.is_empty() && !b.is_empty() {
    return Err(DimensionMismatch(a.length(), b.length()))
  }
  let ua = match normalize(a) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let ub = match normalize(b) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  Ok(normalized_dot(ua, ub))
}

///|
fn normalized_dot(a : Array[Double], b : Array[Double]) -> Double {
  let mut sum = 0.0
  for i = 0; i < a.length(); i = i + 1 {
    sum = sum + a[i] * b[i]
  }
  // Unit-vector roundoff can put the raw dot product just outside [-1, 1].
  if sum > 1.0 {
    1.0
  } else if sum < -1.0 {
    -1.0
  } else {
    sum
  }
}

///|
/// Returns true if hit `a` is strictly worse than hit `b` (for a Top-K min-heap).
/// Worse means lower score, or equal score with lexicographically larger doc_id.
fn is_worse_hit(a : VectorHit, b : VectorHit) -> Bool {
  if a.score < b.score {
    true
  } else if a.score > b.score {
    false
  } else {
    a.doc_id.lexical_compare(b.doc_id) > 0
  }
}

///|
fn heap_sift_up(heap : Array[VectorHit], idx : Int32) -> Unit {
  let mut i = idx
  while i > 0 {
    let parent = (i - 1) / 2
    if is_worse_hit(heap[i], heap[parent]) {
      let tmp = heap[i]
      heap[i] = heap[parent]
      heap[parent] = tmp
      i = parent
    } else {
      break
    }
  }
}

///|
fn heap_sift_down(heap : Array[VectorHit], idx : Int32) -> Unit {
  let n = heap.length()
  let mut i = idx
  while i < n / 2 {
    let left = 2 * i + 1
    let right = 2 * i + 2
    let mut worst = i
    if left < n && is_worse_hit(heap[left], heap[worst]) {
      worst = left
    }
    if right < n && is_worse_hit(heap[right], heap[worst]) {
      worst = right
    }
    if worst != i {
      let tmp = heap[i]
      heap[i] = heap[worst]
      heap[worst] = tmp
      i = worst
    } else {
      break
    }
  }
}

///|
fn heap_push_top_k(
  heap : Array[VectorHit],
  candidate : VectorHit,
  k : Int32,
) -> Unit {
  if heap.length() < k {
    heap.push(candidate)
    heap_sift_up(heap, heap.length() - 1)
  } else if is_worse_hit(heap[0], candidate) {
    heap[0] = candidate
    heap_sift_down(heap, 0)
  }
}

///|
/// Exact dense vector index using L2-normalized storage and a deterministic Top-K min-heap.
pub struct VectorIndex {
  mut dim : Int32?
  fixed_dim : Bool
  raw_vectors : Map[String, Array[Double]]
  unit_vectors : Map[String, Array[Double]]
}

///|
/// Creates a new vector index. If `dim` is omitted, it is inferred from the first inserted vector.
pub fn VectorIndex::new(dim~ : Int32? = None) -> VectorIndex {
  let (resolved_dim, is_fixed) = match dim {
    Some(d) if d > 0 => (Some(d), true)
    _ => (None, false)
  }
  {
    dim: resolved_dim,
    fixed_dim: is_fixed,
    raw_vectors: Map([]),
    unit_vectors: Map([]),
  }
}

///|
/// Returns the currently active vector dimension, if known.
pub fn VectorIndex::dimension(self : VectorIndex) -> Int32? {
  self.dim
}

///|
/// Returns the number of stored vectors.
pub fn VectorIndex::doc_count(self : VectorIndex) -> Int32 {
  self.unit_vectors.length()
}

///|
/// Returns true if `doc_id` is stored in the index.
pub fn VectorIndex::contains(self : VectorIndex, doc_id : String) -> Bool {
  self.unit_vectors.contains(doc_id)
}

///|
/// Returns a copy of the stored raw vector for `doc_id`.
pub fn VectorIndex::get_vector(
  self : VectorIndex,
  doc_id : String,
) -> Array[Double]? {
  match self.raw_vectors.get(doc_id) {
    Some(v) => Some(v.copy())
    None => None
  }
}

///|
/// Inserts or updates a document vector.
pub fn VectorIndex::upsert(
  self : VectorIndex,
  doc_id : String,
  vector : Array[Double],
) -> Result[Unit, VectorError] {
  let unit = match normalize(vector) {
    Ok(u) => u
    Err(e) => return Err(e)
  }
  match self.dim {
    Some(expected) =>
      if unit.length() != expected {
        return Err(DimensionMismatch(expected, unit.length()))
      }
    None => self.dim = Some(unit.length())
  }
  self.raw_vectors.set(doc_id, vector.copy())
  self.unit_vectors.set(doc_id, unit)
  Ok(())
}

///|
/// Removes a vector by document ID. Returns true if it existed.
pub fn VectorIndex::remove(self : VectorIndex, doc_id : String) -> Bool {
  if !self.unit_vectors.contains(doc_id) {
    return false
  }
  self.raw_vectors.remove(doc_id)
  self.unit_vectors.remove(doc_id)
  if self.unit_vectors.length() == 0 && !self.fixed_dim {
    self.dim = None
  }
  true
}

///|
/// Clears all vectors from the index.
pub fn VectorIndex::clear(self : VectorIndex) -> Unit {
  self.raw_vectors.clear()
  self.unit_vectors.clear()
  if !self.fixed_dim {
    self.dim = None
  }
}

///|
/// Exports stored raw vectors sorted deterministically by doc_id.
pub fn VectorIndex::export_vectors(
  self : VectorIndex,
) -> Array[(String, Array[Double])] {
  let items : Array[(String, Array[Double])] = []
  self.raw_vectors.each(fn(id, vec) { items.push((id, vec.copy())) })
  items.sort_by(fn(a, b) { a.0.compare(b.0) })
  items
}

///|
/// Performs exact cosine similarity Top-K search using a bounded min-heap.
pub fn VectorIndex::search(
  self : VectorIndex,
  query : Array[Double],
  top_k : Int32,
) -> Result[Array[VectorHit], VectorError] {
  self.search_where(query, top_k, _ => true)
}

///|
/// Exact ranking within matching documents. The predicate must not mutate the index.
pub fn VectorIndex::search_where(
  self : VectorIndex,
  query : Array[Double],
  top_k : Int32,
  accepts : (String) -> Bool,
) -> Result[Array[VectorHit], VectorError] {
  if top_k <= 0 {
    return Ok([])
  }
  match self.dim {
    Some(expected) =>
      if query.length() != expected && !query.is_empty() {
        return Err(DimensionMismatch(expected, query.length()))
      }
    None =>
      if self.unit_vectors.length() == 0 {
        match normalize(query) {
          Ok(_) => return Ok([])
          Err(e) => return Err(e)
        }
      }
  }
  let q_unit = match normalize(query) {
    Ok(u) => u
    Err(e) => return Err(e)
  }
  if self.unit_vectors.length() == 0 {
    return Ok([])
  }

  let heap : Array[VectorHit] = []
  self.unit_vectors.each(fn(doc_id, u_vec) {
    if accepts(doc_id) {
      let score = normalized_dot(q_unit, u_vec)
      if heap.length() < top_k || score >= heap[0].score {
        heap_push_top_k(heap, { doc_id, score, }, top_k)
      }
    }
  })

  heap.sort_by(fn(a, b) {
    if a.score > b.score {
      -1
    } else if a.score < b.score {
      1
    } else {
      a.doc_id.lexical_compare(b.doc_id)
    }
  })
  Ok(heap)
}
