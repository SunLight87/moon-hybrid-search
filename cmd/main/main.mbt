///|
/// End-to-end CLI demo of moon-hybrid-search for an embedded bilingual AI Agent knowledge base.
fn build_meta(category : String, lang : String) -> Map[String, String] {
  let m : Map[String, String] = Map([])
  m.set("category", category)
  m.set("lang", lang)
  m
}

///|
fn format_opt_int(v : Int32?) -> String {
  match v {
    Some(n) => "#\{n}"
    None => "-"
  }
}

///|
fn print_hits(title : String, hits : Array[@fusion.HybridHit]) -> Unit {
  println("=== \{title} ===")
  if hits.is_empty() {
    println("  (no results)")
    return
  }
  for i = 0; i < hits.length(); i = i + 1 {
    let h = hits[i]
    println(
      "  #\{i + 1} [\{h.doc_id}] rrf=\{h.score} bm25=\{format_opt_int(h.bm25_rank)} vec=\{format_opt_int(h.vector_rank)}",
    )
  }
}

///|
fn main {
  let engine = @search.HybridEngine::new(
    config=@search.EngineConfig::new(
      dim=Some(4),
      rrf=@fusion.RrfConfig::new(k=60.0, bm25_weight=1.0, vector_weight=1.2),
    ),
  )

  // Semantic 4D demo vectors: [wasm/edge, rag/search, moonbit/lang, ops/security]
  let corpus : Array[(String, String, Array[Double], String, String)] = [
    (
      "doc-1",
      "MoonBit 编译到 WebAssembly 具有极小体积与高性能，适合端侧 AI Agent 运行时。",
      [0.9, 0.3, 0.95, 0.1],
      "moonbit",
      "zh",
    ),
    (
      "doc-2",
      "嵌入式本地混合检索通过 BM25 关键词召回与余弦向量检索结合 RRF 融合提升 RAG 准确率。",
      [0.6, 0.98, 0.4, 0.1],
      "rag",
      "zh",
    ),
    (
      "doc-3",
      "Hybrid RAG combines lexical BM25 inverted index and dense cosine similarity with Reciprocal Rank Fusion.",
      [0.5, 0.96, 0.3, 0.1],
      "rag",
      "en",
    ),
    (
      "doc-4",
      "Edge AI agents require deterministic zero-dependency memory snapshots in JSON format.",
      [0.85, 0.75, 0.35, 0.3],
      "agent",
      "en",
    ),
    (
      "doc-5",
      "服务端权限审计与密钥轮换策略用于保障生产环境多租户隔离安全。",
      [0.1, 0.1, 0.1, 0.99],
      "security",
      "zh",
    ),
  ]

  for item in corpus {
    let (id, text, vec, cat, lang) = item
    match
      engine.upsert_document(id, text, vec, metadata=build_meta(cat, lang)) {
      Ok(_) => ()
      Err(_) => println("Failed to insert \{id}")
    }
  }

  println(
    "Indexed documents: \{engine.doc_count()}, BM25 vocab: \{engine.vocab_size()}",
  )

  // 1. Hybrid search: Chinese lexical terms + RAG/WASM semantic query vector
  let query_text = "端侧 RAG 混合检索 BM25"
  let query_vec = [0.65, 0.95, 0.45, 0.05]
  match engine.search(query_text, Some(query_vec), 3) {
    Ok(hits) => print_hits("Hybrid Search (Unfiltered)", hits)
    Err(_) => println("Search error")
  }

  // 2. Hybrid search with structured metadata filter (category == "rag" AND lang == "zh")
  let filter = @fusion.MetadataFilter::And([
    @fusion.MetadataFilter::Eq("category", "rag"),
    @fusion.MetadataFilter::Eq("lang", "zh"),
  ])
  match engine.search(query_text, Some(query_vec), 3, filter=Some(filter)) {
    Ok(hits) => print_hits("Hybrid Search (category=rag AND lang=zh)", hits)
    Err(_) => println("Filtered search error")
  }

  // 3. Persist snapshot to JSON and restore into a fresh engine
  let snapshot_json = engine.export_snapshot_json(indent=2)
  println("=== Snapshot Exported (\{snapshot_json.length()} chars) ===")
  match @search.HybridEngine::from_snapshot_json(snapshot_json) {
    Ok(restored) => {
      println(
        "Restored documents: \{restored.doc_count()}, dim: \{format_opt_int(restored.dimension())}",
      )
      match restored.search(query_text, Some(query_vec), 3) {
        Ok(hits) => print_hits("Restored Engine Hybrid Search", hits)
        Err(_) => println("Restored search error")
      }
    }
    Err(_) => println("Restore failed")
  }
}
