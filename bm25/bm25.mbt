///|
/// Configuration for Okapi BM25 ranking.
#derive(Eq, Debug)
pub(all) struct Bm25Config {
  k1 : Double
  b : Double
  tokenizer : @tokenizer.TokenizerConfig
}

///|
/// Returns the default BM25 configuration (k1 = 1.5, b = 0.75).
pub fn Bm25Config::default() -> Bm25Config {
  { k1: 1.5, b: 0.75, tokenizer: @tokenizer.TokenizerConfig::default(), }
}

///|
/// Creates a custom BM25 configuration with safe parameter clamping.
pub fn Bm25Config::new(
  k1~ : Double = 1.5,
  b~ : Double = 0.75,
  tokenizer~ : @tokenizer.TokenizerConfig = @tokenizer.TokenizerConfig::default(),
) -> Bm25Config {
  let safe_k1 = if k1 < 0.0 || k1.is_nan() || k1.is_inf() { 1.5 } else { k1 }
  let safe_b = if b < 0.0 || b > 1.0 || b.is_nan() || b.is_inf() {
    0.75
  } else {
    b
  }
  { k1: safe_k1, b: safe_b, tokenizer, }
}

///|
/// A single BM25 search hit.
#derive(Eq, Debug)
pub(all) struct Bm25Hit {
  doc_id : String
  score : Double
}

///|
/// In-memory inverted index supporting Okapi BM25 scoring with CRUD operations.
pub struct Bm25Index {
  config : Bm25Config
  docs : Map[String, String]
  doc_terms : Map[String, Map[String, Int32]]
  // Stable handles avoid repeated string hashing on common posting lists.
  slots : Map[String, Int32]
  ids : Array[String]
  lengths : Array[Int32]
  free_slots : Array[Int32]
  postings : Map[String, Map[Int32, Int32]]
  mut total_doc_len : Int64
}

///|
/// Creates an empty BM25 index.
pub fn Bm25Index::new(
  config~ : Bm25Config = Bm25Config::default(),
) -> Bm25Index {
  {
    config,
    docs: Map([]),
    doc_terms: Map([]),
    slots: Map([]),
    ids: [],
    lengths: [],
    free_slots: [],
    postings: Map([]),
    total_doc_len: 0,
  }
}

///|
/// Returns the BM25 configuration.
pub fn Bm25Index::config(self : Bm25Index) -> Bm25Config {
  self.config
}

///|
/// Returns the number of indexed documents.
pub fn Bm25Index::doc_count(self : Bm25Index) -> Int32 {
  self.docs.length()
}

///|
/// Returns the number of distinct terms in the inverted index.
pub fn Bm25Index::vocab_size(self : Bm25Index) -> Int32 {
  self.postings.length()
}

///|
/// Returns the average document token length across indexed documents.
pub fn Bm25Index::avg_doc_len(self : Bm25Index) -> Double {
  let n = self.docs.length()
  if n == 0 {
    0.0
  } else {
    self.total_doc_len.to_double() / n.to_double()
  }
}

///|
/// Checks whether a document ID exists in the index.
pub fn Bm25Index::contains(self : Bm25Index, doc_id : String) -> Bool {
  self.docs.contains(doc_id)
}

///|
/// Retrieves the stored raw text for a document ID.
pub fn Bm25Index::get_text(self : Bm25Index, doc_id : String) -> String? {
  self.docs.get(doc_id)
}

///|
/// Inserts or updates a document by ID. Updating an existing ID cleanly replaces old postings.
pub fn Bm25Index::upsert_document(
  self : Bm25Index,
  doc_id : String,
  text : String,
) -> Unit {
  if self.docs.contains(doc_id) {
    ignore(self.remove_document(doc_id))
  }
  let tokens = @tokenizer.tokenize(text, config=self.config.tokenizer)
  let tf_map = @tokenizer.term_frequencies(tokens)
  let doc_len = tokens.length()

  self.docs.set(doc_id, text)
  self.doc_terms.set(doc_id, tf_map)
  let slot = match self.free_slots.pop() {
    Some(slot) => {
      self.ids[slot] = doc_id
      self.lengths[slot] = doc_len
      slot
    }
    None => {
      self.ids.push(doc_id)
      self.lengths.push(doc_len)
      self.ids.length() - 1
    }
  }
  self.slots.set(doc_id, slot)
  self.total_doc_len = self.total_doc_len + doc_len.to_int64()

  tf_map.each(fn(term, freq) {
    match self.postings.get(term) {
      Some(posting) => posting.set(slot, freq)
      None => {
        let posting : Map[Int32, Int32] = Map([])
        posting.set(slot, freq)
        self.postings.set(term, posting)
      }
    }
  })
}

///|
/// Removes a document by ID. Returns true if the document existed.
pub fn Bm25Index::remove_document(self : Bm25Index, doc_id : String) -> Bool {
  guard self.slots.get(doc_id) is Some(slot) else { return false }
  self.docs.remove(doc_id)
  self.total_doc_len = self.total_doc_len - self.lengths[slot].to_int64()
  self.slots.remove(doc_id)
  self.ids[slot] = ""
  self.lengths[slot] = 0
  self.free_slots.push(slot)
  match self.doc_terms.get(doc_id) {
    Some(tf_map) => {
      tf_map.each(fn(term, _freq) {
        match self.postings.get(term) {
          Some(posting) => {
            posting.remove(slot)
            if posting.length() == 0 {
              self.postings.remove(term)
            }
          }
          None => ()
        }
      })
      self.doc_terms.remove(doc_id)
    }
    None => ()
  }
  true
}

///|
/// Clears all documents and postings from the index.
pub fn Bm25Index::clear(self : Bm25Index) -> Unit {
  self.docs.clear()
  self.doc_terms.clear()
  self.slots.clear()
  self.ids.clear()
  self.lengths.clear()
  self.free_slots.clear()
  self.postings.clear()
  self.total_doc_len = 0
}

///|
/// Exports all documents sorted deterministically by doc_id.
pub fn Bm25Index::export_documents(self : Bm25Index) -> Array[(String, String)] {
  let items : Array[(String, String)] = []
  self.docs.each(fn(id, text) { items.push((id, text)) })
  items.sort_by(fn(a, b) { a.0.compare(b.0) })
  items
}

///|
fn compute_idf(doc_count : Int32, doc_freq : Int32) -> Double {
  let n = doc_count.to_double()
  let df = doc_freq.to_double()
  // Non-negative Lucene/BM25+ style IDF guarantees positive weights even on tiny corpora.
  @math.ln(1.0 + (n - df + 0.5) / (df + 0.5))
}

///|
/// Searches the index with Okapi BM25 and returns up to top_k hits sorted deterministically.
pub fn Bm25Index::search(
  self : Bm25Index,
  query : String,
  top_k : Int32,
) -> Array[Bm25Hit] {
  self.search_where(query, top_k, _ => true)
}

///|
/// Exact ranking within matching documents. The predicate must not mutate the index.
pub fn Bm25Index::search_where(
  self : Bm25Index,
  query : String,
  top_k : Int32,
  accepts : (String) -> Bool,
) -> Array[Bm25Hit] {
  if top_k <= 0 || self.docs.length() == 0 {
    return []
  }
  let query_tokens = @tokenizer.tokenize(query, config=self.config.tokenizer)
  if query_tokens.is_empty() {
    return []
  }
  let avgdl = self.avg_doc_len()
  if avgdl <= 0.0 {
    return []
  }

  let query_tf = @tokenizer.term_frequencies(query_tokens)
  // Keep accumulators query-local. Only touched slots enter Top-K selection.
  let scores = Array::make(self.ids.length(), 0.0)
  let touched : Array[Int32] = []
  let n = self.docs.length()
  let k1 = self.config.k1
  let b = self.config.b

  query_tf.each(fn(term, q_weight) {
    match self.postings.get(term) {
      Some(posting) => {
        let df = posting.length()
        if df > 0 {
          let idf = compute_idf(n, df)
          let qw = q_weight.to_double()
          posting.each(fn(slot, tf) {
            let dl = self.lengths[slot].to_double()
            let tf_d = tf.to_double()
            let length_factor = 1.0 - b + b * dl / avgdl
            let denom = tf_d + k1 * length_factor
            if denom > 0.0 {
              let numerator = tf_d * (k1 + 1.0)
              let saturation = if numerator.is_inf() || denom.is_inf() {
                // Divide both sides by k1 to avoid intermediate overflow.
                tf_d * (1.0 + 1.0 / k1) / (tf_d / k1 + length_factor)
              } else {
                numerator / denom
              }
              let contrib = qw * idf * saturation
              if scores[slot] == 0.0 && contrib > 0.0 {
                touched.push(slot)
              }
              scores[slot] = scores[slot] + contrib
            }
          })
        }
      }
      None => ()
    }
  })

  // Retain only the best k in a max-heap under final ranking order.
  let hits : Array[Bm25Hit] = []
  for slot in touched {
    let doc_id = self.ids[slot]
    let score = scores[slot]
    if score > 0.0 && accepts(doc_id) {
      if hits.length() < top_k {
        let hit = { doc_id, score, }
        let mut i = hits.length()
        hits.push(hit)
        while i > 0 {
          let parent = (i - 1) / 2
          if compare_hit(hit, hits[parent]) <= 0 {
            break
          }
          hits[i] = hits[parent]
          i = parent
        }
        hits[i] = hit
      } else if score >= hits[0].score {
        let hit = { doc_id, score, }
        if compare_hit(hit, hits[0]) < 0 {
          let mut i = 0
          while i < top_k / 2 {
            let left = i * 2 + 1
            let right = left + 1
            let worse = if right < top_k &&
              compare_hit(hits[right], hits[left]) > 0 {
              right
            } else {
              left
            }
            if compare_hit(hit, hits[worse]) >= 0 {
              break
            }
            hits[i] = hits[worse]
            i = worse
          }
          hits[i] = hit
        }
      }
    }
  }
  hits.sort_by(compare_hit)
  hits
}

///|
fn compare_hit(a : Bm25Hit, b : Bm25Hit) -> Int32 {
  if a.score > b.score {
    -1
  } else if a.score < b.score {
    1
  } else {
    a.doc_id.lexical_compare(b.doc_id)
  }
}
