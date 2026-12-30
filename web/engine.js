const wasmUrl = new URL("./engine.wasm", import.meta.url);
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const maxInt32 = 0x7fffffff;
let compiledModule;

export class EngineError extends Error {
  constructor(code, message) {
    super(message);
    this.name = "EngineError";
    this.code = code;
  }
}

async function compileWasm() {
  if (wasmUrl.protocol === "file:" && globalThis.process?.versions?.node) {
    const { readFile } = await import("node:fs/promises");
    return WebAssembly.compile(await readFile(wasmUrl));
  }
  const response = await fetch(wasmUrl);
  if (!response.ok) {
    throw new Error(`Could not load engine.wasm (HTTP ${response.status})`);
  }
  return WebAssembly.compile(await response.arrayBuffer());
}

function loadModule() {
  compiledModule ??= compileWasm().catch(error => {
    compiledModule = undefined;
    throw error;
  });
  return compiledModule;
}

function requireObject(value, label) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new TypeError(`${label} must be an object`);
  }
  return value;
}

function requireString(value, label) {
  if (typeof value !== "string") {
    throw new TypeError(`${label} must be a string`);
  }
  return value;
}

function requireInteger(value, label, min) {
  if (!Number.isInteger(value) || value < min || value > maxInt32) {
    throw new RangeError(`${label} must be an integer between ${min} and ${maxInt32}`);
  }
  return value;
}

function stringRecord(value, label) {
  if (value === undefined) {
    return {};
  }
  requireObject(value, label);
  const prototype = Object.getPrototypeOf(value);
  if (prototype !== null && prototype !== Object.prototype) {
    throw new TypeError(`${label} must be a plain object with string values`);
  }
  const entries = Object.entries(value);
  for (const [key, item] of entries) {
    requireString(item, `${label}.${key}`);
  }
  return Object.fromEntries(entries);
}

function numericVector(vector) {
  const isTypedArray = ArrayBuffer.isView(vector) && typeof vector.length === "number";
  if (!Array.isArray(vector) && !isTypedArray) {
    throw new TypeError("vector must be an array or a numeric typed array");
  }
  return Array.from(vector, value => {
    if (!Number.isFinite(value)) {
      throw new EngineError("INVALID_VECTOR_NUMBER", "Vector elements must be finite numbers");
    }
    return value;
  });
}

function wireDocument(doc) {
  const { id, text, vector, metadata } = requireObject(doc, "document");
  return {
    id: requireString(id, "id"),
    text: requireString(text, "text"),
    vector: numericVector(vector),
    metadata: stringRecord(metadata, "metadata"),
  };
}

function wireWeights(weights) {
  if (weights === undefined) {
    return null;
  }
  if (!Array.isArray(weights) || weights.length !== 2) {
    throw new TypeError("weights must be an array of [keywordWeight, vectorWeight]");
  }
  const pair = Array.from(weights);
  if (pair.some(weight => !Number.isFinite(weight) || weight < 0)) {
    throw new RangeError("weights must be finite, nonnegative numbers");
  }
  return pair;
}

function wireQuery(options) {
  const { mode = "hybrid", text = "", vector, k = 10, filter, weights } =
    requireObject(options, "search options");
  if (mode !== "bm25" && mode !== "vector" && mode !== "hybrid") {
    throw new TypeError("mode must be bm25, vector, or hybrid");
  }
  return {
    mode,
    text: requireString(text, "text"),
    vector: vector === undefined ? null : numericVector(vector),
    k: requireInteger(k, "k", 0),
    filter: stringRecord(filter, "filter"),
    weights: wireWeights(weights),
  };
}

/** Create an independent MoonBit WebAssembly search engine. */
export async function createEngine(options = {}) {
  const { dim } = requireObject(options, "engine options");
  const dimension = dim === undefined ? null : requireInteger(dim, "dim", 1);
  const module = await loadModule();
  let wasm = (await WebAssembly.instantiate(module)).exports;

  function activeWasm() {
    if (wasm === null) {
      throw new EngineError("DISPOSED", "This search engine has been disposed");
    }
    return wasm;
  }

  function invoke(operation, payload) {
    const runtime = activeWasm();
    const input = encoder.encode(payload);
    const pointer = runtime.allocate_input(input.length) >>> 0;
    new Uint8Array(runtime.memory.buffer, pointer, input.length).set(input);

    try {
      const status = runtime[operation]();
      const start = runtime.output_pointer() >>> 0;
      const length = runtime.output_length() >>> 0;
      const output = decoder.decode(new Uint8Array(runtime.memory.buffer, start, length));
      if (status !== 0) {
        const { code, message } = JSON.parse(output);
        throw new EngineError(code, message);
      }
      return output;
    } finally {
      runtime.release_output();
    }
  }

  function request(operation, value) {
    return JSON.parse(invoke(operation, JSON.stringify(value)));
  }

  request("configure", dimension);
  return {
    upsert(document) {
      request("upsert", wireDocument(document));
    },
    upsertMany(documents) {
      if (!Array.isArray(documents)) {
        throw new TypeError("documents must be an array");
      }
      return request("upsert_many", Array.from(documents, wireDocument));
    },
    get(id) {
      return request("get", requireString(id, "id"));
    },
    delete(id) {
      return request("delete_document", requireString(id, "id"));
    },
    search(options = {}) {
      return request("search", wireQuery(options));
    },
    exportSnapshot() {
      const header = invoke("snapshot", "");
      try {
        if (!header.endsWith('"documents":[]}')) throw Error("Unknown snapshot schema");
        const parts = [header.slice(0, -2)];
        for (let i = 0; ; i += 64) {
          const batch = invoke("snapshot_batch", String(i));
          if (batch === "[]") break;
          if (i) parts.push(",");
          parts.push(batch.slice(1, -1));
        }
        parts.push("]}");
        return parts.join("");
      } finally {
        wasm.snapshot_end();
      }
    },
    restore(snapshot) {
      invoke("restore", requireString(snapshot, "snapshot"));
    },
    memoryBytes() {
      return activeWasm().memory.buffer.byteLength;
    },
    dispose() {
      wasm = null;
    },
  };
}
