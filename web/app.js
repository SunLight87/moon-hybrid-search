import { createEngine } from "./engine.js";

const $ = (selector) => document.querySelector(selector);
const els = {
  engineStatus: $("#engineStatus"),
  queryInput: $("#queryInput"),
  querySource: $("#querySource"),
  presetSelect: $("#presetSelect"),
  topicFilter: $("#topicFilter"),
  searchForm: $("#searchForm"),
  searchButton: $("#searchButton"),
  resetQueryButton: $("#resetQueryButton"),
  runStatus: $("#runStatus"),
  bm25Weight: $("#bm25Weight"),
  bm25WeightValue: $("#bm25WeightValue"),
  vectorWeight: $("#vectorWeight"),
  vectorWeightValue: $("#vectorWeightValue"),
  resultCount: $("#resultCount"),
  resultCountValue: $("#resultCountValue"),
  enableEmbed: $("#enableEmbed"),
  embedHelp: $("#embedHelp"),
  resultSummary: $("#resultSummary"),
  resultCountSummary: $("#resultCountSummary"),
  bm25Results: $("#bm25Results"),
  vectorResults: $("#vectorResults"),
  hybridResults: $("#hybridResults"),
  hybridWeightsLabel: $("#hybridWeightsLabel"),
  contextDescription: $("#contextDescription"),
  contextOutput: $("#contextOutput"),
  copyContextButton: $("#copyContextButton"),
  exportSnapshotButton: $("#exportSnapshotButton"),
  importSnapshotButton: $("#importSnapshotButton"),
  snapshotFile: $("#snapshotFile"),
};

const state = {
  engine: null,
  model: "",
  modelLabel: "",
  documents: new Map(),
  queries: [],
  activeVector: null,
  activePresetIndex: -1,
  runId: 0,
  abortController: null,
  lastContextText: "",
  ready: false,
  snapshotImporting: false,
};

function setEngineStatus(message, kind = "") {
  els.engineStatus.textContent = message;
  if (kind) els.engineStatus.dataset.state = kind;
  else delete els.engineStatus.dataset.state;
}

function shortModelName(model) {
  const segments = String(model).split("/");
  const tagged = segments.find((segment) => segment.includes("@"));
  let label = (tagged ?? segments[segments.length - 1] ?? String(model)).split("@")[0];
  label = label.replace(/^paraphrase-multilingual-/i, "");
  return label.length > 28 ? `${label.slice(0, 27)}…` : label;
}

function setRunStatus(message, kind = "") {
  els.runStatus.textContent = message;
  if (kind) els.runStatus.dataset.state = kind;
  else delete els.runStatus.dataset.state;
}

function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    "\"": "&quot;",
    "'": "&#39;",
  })[char]);
}

function asVector(value) {
  if (!Array.isArray(value) && !(value instanceof Float32Array)) return null;
  const vector = Array.from(value);
  if (vector.length !== 384 || !vector.some(x => x !== 0) || vector.some((item) => !Number.isFinite(item))) return null;
  return vector;
}

function selectedMode() {
  return document.querySelector('input[name="mode"]:checked')?.value ?? "compare";
}

function currentWeights() {
  return [Number(els.bm25Weight.value), Number(els.vectorWeight.value)];
}

function documentSource(doc, id) {
  const meta = doc?.metadata ?? {};
  return meta.source || meta.title || meta.file || `示例库 / ${id}`;
}

function getDocument(id, hit) {
  let current = null;
  try { current = state.engine?.get(id) ?? null; } catch { /* A stale or malformed id stays a result with fallback text. */ }
  return current ?? state.documents.get(id) ?? hit ?? {};
}

function clearRenderedResults(message = "等待检索") {
  for (const node of [els.bm25Results, els.vectorResults, els.hybridResults]) {
    node.innerHTML = `<p class="empty-state">${escapeHtml(message)}</p>`;
  }
  els.resultSummary.textContent = "运行检索后，结果会按相同问题和筛选条件并列显示。";
  els.resultCountSummary.textContent = "";
  els.contextDescription.textContent = "运行检索后，这里会整理混合结果中的片段与来源。";
  els.contextOutput.innerHTML = '<p class="empty-state">尚无可用片段。</p>';
  els.copyContextButton.disabled = true;
  state.lastContextText = "";
}

function invalidateResults(message = "参数已变化，请重新运行检索。") {
  state.runId += 1;
  if (state.abortController) state.abortController.abort();
  state.abortController = null;
  clearRenderedResults(message);
  if (state.ready) setRunStatus(message);
  els.searchButton.disabled = !state.ready || state.snapshotImporting;
}

function setInputsEnabled(enabled) {
  for (const element of [els.queryInput, els.presetSelect, els.topicFilter, els.searchButton, els.resetQueryButton, els.exportSnapshotButton, els.importSnapshotButton]) {
    element.disabled = !enabled;
  }
}

function populatePresets(queries) {
  els.presetSelect.innerHTML = '<option value="custom">自由输入</option>';
  queries.forEach((query, index) => {
    const option = document.createElement("option");
    option.value = String(index);
    option.textContent = query.text;
    els.presetSelect.append(option);
  });
  els.presetSelect.value = queries.length ? "0" : "custom";
}

function populateTopics(documents) {
  const topics = [...new Set(documents.map((doc) => doc?.metadata?.topic).filter((topic) => typeof topic === "string" && topic.trim()))].sort((a, b) => a.localeCompare(b, "zh-CN"));
  els.topicFilter.innerHTML = '<option value="">全部主题</option>';
  for (const topic of topics) {
    const option = document.createElement("option");
    option.value = topic;
    option.textContent = topic;
    els.topicFilter.append(option);
  }
}

function setPreset(index, { invalidate = true } = {}) {
  const query = state.queries[index];
  if (!query) return;
  state.activePresetIndex = index;
  state.activeVector = asVector(query.vector);
  els.presetSelect.value = String(index);
  els.queryInput.value = query.text;
  els.querySource.textContent = state.activeVector
    ? `样例向量 · ${state.modelLabel}`
    : "样例问题 · 未提供可用向量";
  els.resetQueryButton.disabled = false;
  if (invalidate) invalidateResults();
}

function syncQuerySource() {
  const text = els.queryInput.value.trim();
  const matchingIndex = state.queries.findIndex((query) => query.text.trim() === text);
  if (matchingIndex >= 0) {
    state.activePresetIndex = matchingIndex;
    state.activeVector = asVector(state.queries[matchingIndex].vector);
    els.presetSelect.value = String(matchingIndex);
    els.querySource.textContent = state.activeVector
      ? `样例向量 · ${state.modelLabel}`
      : "样例问题 · 未提供可用向量";
  } else {
    state.activePresetIndex = -1;
    state.activeVector = null;
    els.presetSelect.value = "custom";
    els.querySource.textContent = "自由输入";
  }
  els.resetQueryButton.disabled = !state.queries.length || matchingIndex >= 0;
}

function updateTuningLabels() {
  const weights = currentWeights();
  els.bm25WeightValue.value = weights[0].toFixed(2);
  els.vectorWeightValue.value = weights[1].toFixed(2);
  els.resultCountValue.value = els.resultCount.value;
  els.hybridWeightsLabel.textContent = `BM25 ${weights[0].toFixed(2)} · 向量 ${weights[1].toFixed(2)}`;
}

function renderLane(node, hits, mode, { skipped = "" } = {}) {
  if (skipped) {
    node.innerHTML = `<p class="empty-state">${escapeHtml(skipped)}</p>`;
    return;
  }
  if (!Array.isArray(hits) || hits.length === 0) {
    node.innerHTML = '<p class="empty-state">没有匹配片段。</p>';
    return;
  }
  node.innerHTML = hits.map((hit, index) => {
    const doc = getDocument(hit?.id, hit);
    const text = doc?.text ?? hit?.text ?? "此条目未包含可显示的文本片段。";
    const topic = doc?.metadata?.topic ?? hit?.metadata?.topic;
    const source = documentSource(doc, hit?.id ?? "未知条目");
    const score = Number(hit?.score);
    const ranks = mode === "hybrid"
      ? `<p class="hit-ranks">关键词 #${hit.bm25Rank ?? "–"} · 向量 #${hit.vectorRank ?? "–"}</p>`
      : "";
    const scoreText = Number.isFinite(score) ? score.toFixed(4) : "—";
    return `<article class="result-item">
      <div class="hit-meta"><span class="hit-rank">${mode === "bm25" ? "关键词" : mode === "vector" ? "语义" : "混合"} · ${String(index + 1).padStart(2, "0")}</span><span class="hit-score">分数 ${scoreText}</span></div>
      ${ranks}<p class="hit-text">${escapeHtml(text)}</p>
      <div class="hit-source"><strong>${escapeHtml(source)}</strong>${topic ? `<span>${escapeHtml(topic)}</span>` : ""}</div>
    </article>`;
  }).join("");
}

function chooseContextHits(resultMap, vectorAvailable, requestedMode) {
  if (requestedMode === "hybrid" && resultMap.hybrid) return resultMap.hybrid;
  if (requestedMode === "vector" && resultMap.vector) return resultMap.vector;
  if (requestedMode === "bm25" && resultMap.bm25) return resultMap.bm25;
  if (vectorAvailable && resultMap.hybrid) return resultMap.hybrid;
  return resultMap.bm25 ?? resultMap.hybrid ?? resultMap.vector ?? [];
}

function renderContext(hits) {
  const snippets = hits.slice(0, 4).map((hit, index) => {
    const doc = getDocument(hit?.id, hit);
    const text = String(doc?.text ?? hit?.text ?? "").trim();
    const source = documentSource(doc, hit?.id ?? "未知条目");
    const topic = doc?.metadata?.topic ?? hit?.metadata?.topic;
    return { index, text, source, topic };
  }).filter((snippet) => snippet.text);

  if (!snippets.length) {
    els.contextOutput.innerHTML = '<p class="empty-state">当前结果没有可整理的文本片段。</p>';
    els.contextDescription.textContent = "没有可复制的 RAG 片段。";
    els.copyContextButton.disabled = true;
    state.lastContextText = "";
    return;
  }

  state.lastContextText = snippets.map(({ index, text, source, topic }) => {
    const details = topic ? ` · ${topic}` : "";
    return `[片段 ${index + 1}] ${source}${details}\n${text}`;
  }).join("\n\n");
  els.contextOutput.innerHTML = snippets.map(({ index, text, source, topic }) => `<article class="context-snippet">
    <span class="context-source">片段 ${String(index + 1).padStart(2, "0")} · ${escapeHtml(source)}${topic ? ` · ${escapeHtml(topic)}` : ""}</span>
    <p>${escapeHtml(text)}</p>
  </article>`).join("");
  els.contextDescription.textContent = `从本次结果中整理 ${snippets.length} 条上下文片段，并保留文档来源。`;
  els.copyContextButton.disabled = false;
}

async function resolveQueryVector(text, runId) {
  if (state.activeVector) return state.activeVector;
  if (!els.enableEmbed.checked) return null;

  const controller = new AbortController();
  state.abortController = controller;
  const response = await fetch("/embed", {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json" },
    body: JSON.stringify({ text }),
    signal: controller.signal,
  });
  if (!response.ok) throw new Error(`嵌入接口返回 HTTP ${response.status}`);
  const payload = await response.json();
  if (runId !== state.runId) return null;
  if (!payload || payload.model !== state.model) {
    throw new Error(`嵌入模型不匹配，页面要求 ${state.modelLabel}。`);
  }
  const vector = asVector(payload.vector);
  if (!vector) throw new Error("嵌入接口返回的向量无效，预期为 384 维有限数值。");
  return vector;
}

async function performSearch(event) {
  event?.preventDefault();
  if (!state.ready || !state.engine) return;

  const text = els.queryInput.value.trim();
  if (!text) {
    invalidateResults("请输入问题后再运行检索。");
    setRunStatus("请输入问题后再运行检索。", "error");
    els.queryInput.focus();
    return;
  }

  const runId = ++state.runId;
  if (state.abortController) state.abortController.abort();
  state.abortController = null;
  clearRenderedResults("正在检索…");
  els.searchButton.disabled = true;
  setRunStatus("正在检索…");
  const requestedMode = selectedMode();
  const weights = currentWeights();
  const k = Number(els.resultCount.value);
  const topic = els.topicFilter.value;
  const filter = topic ? { topic } : undefined;

  try {
    let vector = state.activeVector;
    let fallbackReason = "";
    if (!vector && requestedMode !== "bm25") {
      if (!els.enableEmbed.checked) {
        fallbackReason = "未启用 /embed";
      } else {
        try {
          vector = await resolveQueryVector(text, runId);
        } catch (error) {
          if (error?.name === "AbortError" && runId !== state.runId) return;
          fallbackReason = error instanceof Error ? error.message : "嵌入接口不可用";
        }
      }
    }
    if (runId !== state.runId) return;

    const effectiveMode = vector ? requestedMode : "bm25";

    if (["compare","hybrid"].includes(effectiveMode) && weights.every(w => w === 0)) {
      throw new Error("请至少保留一路大于零的融合权重。");
    }
    const resultMap = {};
    const doBm25 = effectiveMode === "compare" || effectiveMode === "bm25";
    const doVector = Boolean(vector) && (effectiveMode === "compare" || effectiveMode === "vector");
    const doHybrid = Boolean(vector) && (effectiveMode === "compare" || effectiveMode === "hybrid");
    const calls = [];
    if (doBm25) calls.push(Promise.resolve(state.engine.search({ mode: "bm25", text, k, filter })).then((hits) => { resultMap.bm25 = hits; }));
    if (doVector) calls.push(Promise.resolve(state.engine.search({ mode: "vector", text, vector, k, filter })).then((hits) => { resultMap.vector = hits; }));
    if (doHybrid) calls.push(Promise.resolve(state.engine.search({ mode: "hybrid", text, vector, k, filter, weights })).then((hits) => { resultMap.hybrid = hits; }));
    await Promise.all(calls);
    if (runId !== state.runId) return;

    renderLane(els.bm25Results, resultMap.bm25, "bm25", { skipped: resultMap.bm25 ? "" : "本轮未运行此路径。" });
    renderLane(els.vectorResults, resultMap.vector, "vector", { skipped: resultMap.vector ? "" : vector ? "本轮未运行此路径。" : "自由输入无向量，仅运行 BM25。" });
    renderLane(els.hybridResults, resultMap.hybrid, "hybrid", { skipped: resultMap.hybrid ? "" : vector ? "本轮未运行此路径。" : "自由输入无向量，仅运行 BM25。" });

    const contextHits = chooseContextHits(resultMap, Boolean(vector), requestedMode);
    renderContext(contextHits);
    const resultTotal = Object.values(resultMap).reduce((total, hits) => total + (Array.isArray(hits) ? hits.length : 0), 0);
    const modeLabel = effectiveMode === "compare" ? "三路对照" : effectiveMode === "bm25" ? (requestedMode === "bm25" ? "BM25" : "BM25 回退") : effectiveMode === "vector" ? "向量检索" : "混合检索";
    els.resultSummary.textContent = `${modeLabel} · ${topic ? `主题：${topic}` : "全部主题"} · 返回上限 ${k}${fallbackReason ? ` · ${fallbackReason}` : ""}`;
    els.resultCountSummary.textContent = `${resultTotal} 条结果记录`;
    if (effectiveMode === "compare") setRunStatus("检索完成，三条路径使用同一问题与筛选条件。", "success");
    else if (requestedMode !== "bm25" && !vector) setRunStatus(`向量路径不可用，已回退到 BM25：${fallbackReason || "当前问题没有向量"}`, "success");
    else setRunStatus(effectiveMode === "bm25" ? "BM25 检索完成。" : "检索完成。", "success");
  } catch (error) {
    if (runId !== state.runId || error?.name === "AbortError") return;
    clearRenderedResults("本次检索未完成。");
    const message = error instanceof Error ? error.message : "检索失败，请检查索引或接口状态。";
    setRunStatus(message, "error");
  } finally {
    if (runId === state.runId) {
      state.abortController = null;
      els.searchButton.disabled = false;
    }
  }
}

function downloadSnapshot(snapshot) {
  const blob = new Blob([snapshot], { type: "application/json;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  const timestamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d{3}Z$/, "Z");
  link.href = url;
  link.download = `moon-hybrid-search-snapshot-${timestamp}.json`;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

async function exportSnapshot() {
  if (!state.engine) return;
  try {
    const snapshot = await state.engine.exportSnapshot();
    if (typeof snapshot !== "string") throw new Error("引擎没有返回快照字符串。");
    downloadSnapshot(snapshot);
    setRunStatus("索引快照已导出。", "success");
  } catch (error) {
    setRunStatus(error instanceof Error ? `导出失败：${error.message}` : "快照导出失败。", "error");
  }
}

async function importSnapshot(file) {
  if (!file || !state.engine || state.snapshotImporting) return;
  state.snapshotImporting = true;
  els.importSnapshotButton.disabled = true;
  invalidateResults("正在恢复快照…");
  setRunStatus("正在恢复快照…");
  els.searchButton.disabled = true;
  try {
    const json = await file.text();
    invalidateResults("正在恢复快照…");
    els.searchButton.disabled = true;
    const snapshot = JSON.parse(json);
    if (!isSameModelDemoSnapshot(snapshot)) {
      throw new Error("仅支持当前示例模型导出的快照；文件中的维度、文档或向量与示例索引不一致。");
    }
    const replacement = await createEngine({ dim: 384 });
    let restoredDocuments;
    try {
      replacement.restore(json);
      restoredDocuments = snapshot.documents.map((doc) => replacement.get(doc.id));
      if (restoredDocuments.some(doc => !doc)) throw new Error("快照恢复缺少文档。");
    } catch (error) {
      replacement.dispose();
      throw error;
    }
    const previous = state.engine;
    state.engine = replacement;
    previous.dispose();
    state.documents.clear();
    for (const doc of restoredDocuments) state.documents.set(doc.id, doc);
    populateTopics(restoredDocuments);
    invalidateResults("快照已恢复，请重新运行检索。");
    setRunStatus(`快照已恢复：${file.name}`, "success");
  } catch (error) {
    const message = error instanceof Error ? error.message : "文件无法读取或不是有效快照。";
    setRunStatus(`导入失败：${message}`, "error");
  } finally {
    els.snapshotFile.value = "";
    state.snapshotImporting = false;
    els.importSnapshotButton.disabled = !state.ready;
    els.searchButton.disabled = !state.ready;
  }
}

function isSameModelDemoSnapshot(snapshot) {
  if (!snapshot || snapshot.dim !== 384 || !Array.isArray(snapshot.documents) || snapshot.documents.length !== state.documents.size) return false;
  const seen = new Set();
  for (const doc of snapshot.documents) {
    const original = state.documents.get(doc?.id);
    if (!original || seen.has(doc.id) || doc.text !== original.text ||
        !Array.isArray(doc.vector) || doc.vector.length !== original.vector.length) return false;
    seen.add(doc.id);
    for (let index = 0; index < doc.vector.length; index += 1) {
      if (typeof doc.vector[index] !== "number" || doc.vector[index] !== original.vector[index]) return false;
    }
  }
  return true;
}

async function initialize() {
  try {
    const response = await fetch("./demo.json", { headers: { Accept: "application/json" } });
    if (!response.ok) throw new Error(`demo.json 返回 HTTP ${response.status}`);
    const demo = await response.json();
    if (!demo || typeof demo.model !== "string" || !Array.isArray(demo.documents) || !Array.isArray(demo.queries)) {
      throw new Error("demo.json 结构无效，预期包含 model、documents 和 queries。");
    }
    const invalidDocument = demo.documents.find((doc) => !doc || typeof doc.id !== "string" || typeof doc.text !== "string" || !asVector(doc.vector));
    if (invalidDocument) throw new Error("示例文档缺少 id、text 或有效的 384 维 vector。");

    state.model = demo.model;
    state.modelLabel = shortModelName(demo.model);
    state.queries = demo.queries.filter((query) => query && typeof query.text === "string");
    state.engine = await createEngine({ dim: 384 });
    for (const doc of demo.documents) {
      const normalized = { ...doc, vector: asVector(doc.vector) };
      state.engine.upsert(normalized);
      state.documents.set(normalized.id, normalized);
    }
    populatePresets(state.queries);
    populateTopics(demo.documents);
    updateTuningLabels();
    state.ready = true;
    setInputsEnabled(true);
    els.searchButton.disabled = false;
    setEngineStatus(`示例索引已就绪 · ${demo.documents.length} 条文档 · ${state.modelLabel}`, "ready");
    if (state.queries.length) {
      setPreset(0, { invalidate: false });
    }
    else {
      els.querySource.textContent = "自由输入";
      els.queryInput.value = "";
    }
    clearRenderedResults("等待检索");
    if (state.queries.length) void performSearch();
    else setRunStatus("选择问题和检索路径后运行。", "success");
  } catch (error) {
    state.engine?.dispose();
    state.engine = null;
    state.ready = false;
    const message = error instanceof Error ? error.message : "初始化失败。";
    setEngineStatus(`索引载入失败：${message}`, "error");
    setRunStatus("无法启动检索，请检查 demo.json 和引擎模块。", "error");
    setInputsEnabled(false);
  }
}

els.searchForm.addEventListener("submit", performSearch);
els.queryInput.addEventListener("input", () => {
  syncQuerySource();
  invalidateResults();
});
els.presetSelect.addEventListener("change", () => {
  if (els.presetSelect.value === "custom") {
    state.activePresetIndex = -1;
    state.activeVector = null;
    els.queryInput.value = "";
    els.querySource.textContent = "自由输入";
    els.resetQueryButton.disabled = !state.queries.length;
    invalidateResults();
    els.queryInput.focus();
    return;
  }
  setPreset(Number(els.presetSelect.value));
  void performSearch();
});
els.resetQueryButton.addEventListener("click", () => {
  const index = state.activePresetIndex >= 0 ? state.activePresetIndex : 0;
  setPreset(index);
});
els.topicFilter.addEventListener("change", () => invalidateResults());
for (const radio of document.querySelectorAll('input[name="mode"]')) {
  radio.addEventListener("change", () => invalidateResults());
}
for (const input of [els.bm25Weight, els.vectorWeight, els.resultCount]) {
  input.addEventListener("input", () => {
    updateTuningLabels();
    invalidateResults();
    if (state.activeVector) void performSearch();
  });
}
els.enableEmbed.addEventListener("change", () => {
  els.embedHelp.textContent = els.enableEmbed.checked
    ? `已启用。只对自由输入请求 /embed，且返回模型必须与 ${state.modelLabel || "示例模型"} 一致。`
    : "未启用时，自由输入只运行 BM25。启用后，点击检索才会向 /embed 发送问题文本。";
  invalidateResults();
});
els.exportSnapshotButton.addEventListener("click", exportSnapshot);
els.importSnapshotButton.addEventListener("click", () => els.snapshotFile.click());
els.snapshotFile.addEventListener("change", () => importSnapshot(els.snapshotFile.files?.[0]));
els.copyContextButton.addEventListener("click", async () => {
  if (!state.lastContextText) return;
  try {
    await navigator.clipboard.writeText(state.lastContextText);
    setRunStatus("RAG 上下文已复制。", "success");
  } catch {
    setRunStatus("复制失败，请从上下文区域手动选择文本。", "error");
  }
});
window.addEventListener("pagehide", (event) => {
  if (event.persisted) return;
  state.abortController?.abort();
  state.engine?.dispose();
  state.engine = null;
});

updateTuningLabels();
initialize();
