///|
test "tokenize empty and punctuation only" {
  assert_eq(@tokenizer.tokenize(""), [])
  assert_eq(@tokenizer.tokenize("   \t\n  !@#$%^&*()，。！？；： "), [])
}

///|
test "tokenize mixed ascii and cjk with bigrams" {
  let tokens = @tokenizer.tokenize("MoonBit 引擎2026!")
  assert_eq(tokens, ["moonbit", "引", "擎", "引擎", "2026"])
}

///|
test "tokenize cjk unigram only when bigram disabled" {
  let cfg = @tokenizer.TokenizerConfig::new(enable_cjk_bigram=false)
  let tokens = @tokenizer.tokenize("混合检索", config=cfg)
  assert_eq(tokens, ["混", "合", "检", "索"])
}

///|
test "tokenize stopwords min_token_len and case sensitivity" {
  let cfg = @tokenizer.TokenizerConfig::new(lowercase=true, min_token_len=2, stopwords=[
    "The", "a", "的",
  ])
  let tokens = @tokenizer.tokenize("The AI x engine 的检索", config=cfg)
  assert_eq(tokens, ["ai", "engine", "检", "索", "的检", "检索"])

  let case_cfg = @tokenizer.TokenizerConfig::new(lowercase=false)
  assert_eq(@tokenizer.tokenize("RAG MoonBit", config=case_cfg), [
    "RAG", "MoonBit",
  ])
}

///|
test "term_frequencies counts repeated tokens accurately" {
  let freqs = @tokenizer.term_frequencies(["rag", "bm25", "rag", "rag", "wasm"])
  assert_eq(freqs.get("rag"), Some(3))
  assert_eq(freqs.get("bm25"), Some(1))
  assert_eq(freqs.get("wasm"), Some(1))
  assert_eq(freqs.get("missing"), None)
}
