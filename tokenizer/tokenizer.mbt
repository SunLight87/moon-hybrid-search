///|
/// Configuration for lightweight multilingual (ASCII + CJK) tokenization.
#derive(Eq, Debug)
pub(all) struct TokenizerConfig {
  lowercase : Bool
  enable_cjk_bigram : Bool
  min_token_len : Int32
  stopwords : Array[String]
}

///|
/// Returns the default tokenizer configuration.
pub fn TokenizerConfig::default() -> TokenizerConfig {
  { lowercase: true, enable_cjk_bigram: true, min_token_len: 1, stopwords: [], }
}

///|
/// Creates a custom tokenizer configuration.
pub fn TokenizerConfig::new(
  lowercase~ : Bool = true,
  enable_cjk_bigram~ : Bool = true,
  min_token_len~ : Int32 = 1,
  stopwords~ : Array[String] = [],
) -> TokenizerConfig {
  let min_len = if min_token_len < 1 { 1 } else { min_token_len }
  { lowercase, enable_cjk_bigram, min_token_len: min_len, stopwords, }
}

///|
/// Returns true if the character is a CJK Unified Ideograph.
pub fn is_cjk_char(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3400 && code <= 0x4DBF)
}

///|
/// Returns true if the character is an ASCII alphanumeric character or underscore.
pub fn is_ascii_word_char(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 48 && code <= 57) ||
  (code >= 65 && code <= 90) ||
  (code >= 97 && code <= 122) ||
  code == 95
}

///|
fn to_ascii_lower(c : Char) -> Char {
  let code = c.to_int()
  if code >= 65 && code <= 90 {
    Int32::unsafe_to_char(code + 32)
  } else {
    c
  }
}

///|
fn char_to_string(c : Char) -> String {
  let buf = StringBuilder()
  buf.write_char(c)
  buf.to_string()
}

///|
fn two_chars_to_string(a : Char, b : Char) -> String {
  let buf = StringBuilder()
  buf.write_char(a)
  buf.write_char(b)
  buf.to_string()
}

///|
fn build_stopword_set(
  stopwords : Array[String],
  lowercase : Bool,
) -> Map[String, Bool] {
  let set : Map[String, Bool] = Map([])
  for word in stopwords {
    if word.is_empty() {
      continue
    }
    let normalized = if lowercase {
      let buf = StringBuilder()
      for c in word {
        buf.write_char(to_ascii_lower(c))
      }
      buf.to_string()
    } else {
      word
    }
    set.set(normalized, true)
  }
  set
}

///|
fn flush_ascii_buffer(
  ascii_buf : Array[Char],
  out : Array[String],
  config : TokenizerConfig,
  stopset : Map[String, Bool],
) -> Unit {
  if ascii_buf.is_empty() {
    return
  }
  if ascii_buf.length() >= config.min_token_len {
    let sb = StringBuilder()
    for ch in ascii_buf {
      sb.write_char(ch)
    }
    let token = sb.to_string()
    if !stopset.contains(token) {
      out.push(token)
    }
  }
  ascii_buf.clear()
}

///|
fn flush_cjk_buffer(
  cjk_buf : Array[Char],
  out : Array[String],
  config : TokenizerConfig,
  stopset : Map[String, Bool],
) -> Unit {
  if cjk_buf.is_empty() {
    return
  }
  let n = cjk_buf.length()
  for i = 0; i < n; i = i + 1 {
    let uni = char_to_string(cjk_buf[i])
    if !stopset.contains(uni) {
      out.push(uni)
    }
  }
  if config.enable_cjk_bigram && n >= 2 {
    for i = 0; i + 1 < n; i = i + 1 {
      let bi = two_chars_to_string(cjk_buf[i], cjk_buf[i + 1])
      if !stopset.contains(bi) {
        out.push(bi)
      }
    }
  }
  cjk_buf.clear()
}

///|
/// Tokenizes input text into normalized ASCII word tokens and CJK unigrams/bigrams.
pub fn tokenize(
  text : String,
  config~ : TokenizerConfig = TokenizerConfig::default(),
) -> Array[String] {
  let out : Array[String] = []
  if text.is_empty() {
    return out
  }
  let stopset = build_stopword_set(config.stopwords, config.lowercase)
  let ascii_buf : Array[Char] = []
  let cjk_buf : Array[Char] = []

  for c in text {
    if is_ascii_word_char(c) {
      flush_cjk_buffer(cjk_buf, out, config, stopset)
      let ch = if config.lowercase { to_ascii_lower(c) } else { c }
      ascii_buf.push(ch)
    } else if is_cjk_char(c) {
      flush_ascii_buffer(ascii_buf, out, config, stopset)
      cjk_buf.push(c)
    } else {
      flush_ascii_buffer(ascii_buf, out, config, stopset)
      flush_cjk_buffer(cjk_buf, out, config, stopset)
    }
  }
  flush_ascii_buffer(ascii_buf, out, config, stopset)
  flush_cjk_buffer(cjk_buf, out, config, stopset)
  out
}

///|
/// Counts term frequencies from a token array.
pub fn term_frequencies(tokens : Array[String]) -> Map[String, Int32] {
  let freqs : Map[String, Int32] = Map([])
  for token in tokens {
    match freqs.get(token) {
      Some(count) => freqs.set(token, count + 1)
      None => freqs.set(token, 1)
    }
  }
  freqs
}
