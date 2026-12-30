///|
/// Current snapshot schema version.
pub const SNAPSHOT_VERSION : Int32 = 1

///|
/// Errors encountered while decoding a JSON engine snapshot.
#derive(Eq, Debug)
pub(all) enum SnapshotError {
  JsonParseError(String)
  InvalidFormat(String)
  UnsupportedVersion(Int32)
}

///|
/// Serializable document record stored inside a snapshot.
#derive(Eq, Debug)
pub(all) struct DocumentRecord {
  id : String
  text : String
  vector : Array[Double]
  metadata : Map[String, String]
}

///|
/// Serializable full state of a HybridEngine instance.
#derive(Eq, Debug)
pub(all) struct EngineSnapshot {
  version : Int32
  dim : Int32?
  bm25_k1 : Double
  bm25_b : Double
  rrf_k : Double
  bm25_weight : Double
  vector_weight : Double
  documents : Array[DocumentRecord]
}

///|
/// Serializes an EngineSnapshot into a deterministic JSON value.
pub fn to_json(snapshot : EngineSnapshot) -> Json {
  let root : Map[String, Json] = Map([])
  root.set("version", Json::number(snapshot.version.to_double()))
  match snapshot.dim {
    Some(d) => root.set("dim", Json::number(d.to_double()))
    None => root.set("dim", Json::null())
  }
  root.set("bm25_k1", Json::number(snapshot.bm25_k1))
  root.set("bm25_b", Json::number(snapshot.bm25_b))
  root.set("rrf_k", Json::number(snapshot.rrf_k))
  root.set("bm25_weight", Json::number(snapshot.bm25_weight))
  root.set("vector_weight", Json::number(snapshot.vector_weight))

  let sorted_docs = snapshot.documents.copy()
  sorted_docs.sort_by(fn(a, b) { a.id.compare(b.id) })

  let docs_json : Array[Json] = []
  for doc in sorted_docs {
    let doc_obj : Map[String, Json] = Map([])
    doc_obj.set("id", Json::string(doc.id))
    doc_obj.set("text", Json::string(doc.text))

    let vec_json : Array[Json] = []
    for x in doc.vector {
      vec_json.push(Json::number(x))
    }
    doc_obj.set("vector", Json::array(vec_json))

    let meta_keys : Array[String] = []
    doc.metadata.each(fn(k, _v) { meta_keys.push(k) })
    meta_keys.sort_by(fn(a, b) { a.compare(b) })
    let meta_obj : Map[String, Json] = Map([])
    for k in meta_keys {
      match doc.metadata.get(k) {
        Some(v) => meta_obj.set(k, Json::string(v))
        None => ()
      }
    }
    doc_obj.set("metadata", Json::object(meta_obj))
    docs_json.push(Json::object(doc_obj))
  }
  root.set("documents", Json::array(docs_json))
  Json::object(root)
}

///|
/// Serializes an EngineSnapshot into a JSON string.
pub fn to_json_string(snapshot : EngineSnapshot, indent~ : Int32 = 0) -> String {
  let j = to_json(snapshot)
  if indent > 0 {
    j.stringify(indent~)
  } else {
    j.stringify()
  }
}

///|
fn require_number(
  obj : Map[String, Json],
  key : String,
) -> Result[Double, SnapshotError] {
  match obj.get(key) {
    Some(Json::Number(v, ..)) => Ok(v)
    Some(_) => Err(InvalidFormat("field '\{key}' must be a number"))
    None => Err(InvalidFormat("missing required number field '\{key}'"))
  }
}

///|
fn require_integer(
  value : Double,
  key : String,
) -> Result[Int32, SnapshotError] {
  let integer = value.to_int()
  if integer.to_double() == value {
    Ok(integer)
  } else {
    Err(InvalidFormat("field '\{key}' must be a 32-bit integer"))
  }
}

///|
fn require_string(
  obj : Map[String, Json],
  key : String,
) -> Result[String, SnapshotError] {
  match obj.get(key) {
    Some(Json::String(s)) => Ok(s)
    Some(_) => Err(InvalidFormat("field '\{key}' must be a string"))
    None => Err(InvalidFormat("missing required string field '\{key}'"))
  }
}

///|
fn parse_document(value : Json) -> Result[DocumentRecord, SnapshotError] {
  let obj = match value {
    Json::Object(m) => m
    _ => return Err(InvalidFormat("document entry must be a JSON object"))
  }
  let id = match require_string(obj, "id") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let text = match require_string(obj, "text") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let vec_arr = match obj.get("vector") {
    Some(Json::Array(arr)) => arr
    Some(_) => return Err(InvalidFormat("document 'vector' must be an array"))
    None => return Err(InvalidFormat("missing document 'vector' field"))
  }
  let vector : Array[Double] = []
  for item in vec_arr {
    match item {
      Json::Number(v, ..) if !v.is_nan() && !v.is_inf() => vector.push(v)
      _ =>
        return Err(
          InvalidFormat("document 'vector' elements must be finite numbers"),
        )
    }
  }
  let metadata : Map[String, String] = Map([])
  match obj.get("metadata") {
    Some(Json::Object(m)) => {
      let mut bad_meta : String? = None
      m.each(fn(k, v) {
        match v {
          Json::String(s) => metadata.set(k, s)
          _ => bad_meta = Some(k)
        }
      })
      match bad_meta {
        Some(k) =>
          return Err(
            InvalidFormat("metadata value for key '\{k}' must be a string"),
          )
        None => ()
      }
    }
    Some(Json::Null) | None => ()
    Some(_) =>
      return Err(InvalidFormat("document 'metadata' must be an object"))
  }
  Ok({ id, text, vector, metadata, })
}

///|
/// Validates snapshot version, configuration fields, and unique document IDs.
pub fn EngineSnapshot::validate(
  self : EngineSnapshot,
) -> Result[Unit, SnapshotError] {
  if self.version != SNAPSHOT_VERSION {
    return Err(UnsupportedVersion(self.version))
  }
  if self.dim is Some(d) && d <= 0 {
    return Err(InvalidFormat("field 'dim' must be a positive integer"))
  }
  for
    (field, value) in [
      ("bm25_k1", self.bm25_k1),
      ("bm25_b", self.bm25_b),
      ("rrf_k", self.rrf_k),
      ("bm25_weight", self.bm25_weight),
      ("vector_weight", self.vector_weight),
    ] {
    if value.is_nan() || value.is_inf() {
      return Err(InvalidFormat("field '\{field}' must be finite"))
    }
  }
  let ids : Map[String, Unit] = Map([])
  for doc in self.documents {
    if ids.contains(doc.id) {
      return Err(InvalidFormat("duplicate document ID '\{doc.id}'"))
    }
    ids.set(doc.id, ())
  }
  Ok(())
}

///|
/// Deserializes and validates an EngineSnapshot from a parsed Json value.
pub fn from_json(value : Json) -> Result[EngineSnapshot, SnapshotError] {
  let obj = match value {
    Json::Object(m) => m
    _ => return Err(InvalidFormat("snapshot root must be a JSON object"))
  }
  let version_num = match require_number(obj, "version") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let version = match require_integer(version_num, "version") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if version != SNAPSHOT_VERSION {
    return Err(UnsupportedVersion(version))
  }

  let dim : Int32? = match obj.get("dim") {
    Some(Json::Null) | None => None
    Some(Json::Number(v, ..)) =>
      match require_integer(v, "dim") {
        Ok(d) => Some(d)
        Err(e) => return Err(e)
      }
    Some(_) => return Err(InvalidFormat("field 'dim' must be a number or null"))
  }

  let bm25_k1 = match require_number(obj, "bm25_k1") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let bm25_b = match require_number(obj, "bm25_b") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let rrf_k = match require_number(obj, "rrf_k") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let bm25_weight = match require_number(obj, "bm25_weight") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let vector_weight = match require_number(obj, "vector_weight") {
    Ok(v) => v
    Err(e) => return Err(e)
  }

  let docs_arr = match obj.get("documents") {
    Some(Json::Array(arr)) => arr
    Some(_) => return Err(InvalidFormat("field 'documents' must be an array"))
    None => return Err(InvalidFormat("missing required field 'documents'"))
  }
  let documents : Array[DocumentRecord] = []
  for item in docs_arr {
    match parse_document(item) {
      Ok(doc) => documents.push(doc)
      Err(e) => return Err(e)
    }
  }

  let snapshot = {
    version,
    dim,
    bm25_k1,
    bm25_b,
    rrf_k,
    bm25_weight,
    vector_weight,
    documents,
  }
  match snapshot.validate() {
    Ok(_) => Ok(snapshot)
    Err(e) => Err(e)
  }
}

///|
/// Parses a JSON string into a validated EngineSnapshot.
pub fn from_json_string(raw : String) -> Result[EngineSnapshot, SnapshotError] {
  let parsed = @json.parse(raw) catch {
    err => return Err(JsonParseError(err.to_string()))
  }
  from_json(parsed)
}
