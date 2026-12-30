# moon-hybrid-search

纯 MoonBit 实现的轻量级、零外部依赖嵌入式混合检索引擎，面向端侧与 WebAssembly（WASM）场景下的 AI Agent 本地记忆与轻量 RAG 检索需求。

A pure MoonBit, zero-dependency embedded hybrid search engine combining **BM25 lexical search**, **exact dense vector cosine similarity**, **weighted RRF fusion**, **recursive metadata filtering**, and **deterministic JSON snapshots** for edge/WASM AI agents.

## 核心特性

- **零外部重依赖 & 极致 WASM 体积**：仅依赖 MoonBit 官方核心库（`moonbitlang/core`）。研发仓库中的 PUBLIC_VALIDATION.md 记录拟公开验收与实测；registry 包仅交付 MoonBit 核心、桥接源码、CLI 和测试。
- **双语轻量分词（`tokenizer`）**：支持 ASCII 大小写归一化、数字与标识符保留、停用词过滤，以及中文（CJK）Unigram + Bigram 混合切分。
- **可增删改查的 Okapi BM25 倒排索引（`bm25`）**：支持文档新增、幂等覆盖更新与干净删除（自动回收空倒排桶与更新平均长度），采用非负 IDF 公式确保小语料库场景下打分稳定。
- **精确 Top-K 最小堆向量检索（`vector`）**：预计算 L2 单位向量、严格校验维度与非法数值（拒绝空向量、零向量、`NaN`/`Inf`），基于确定性 Top-K 最小堆实现精确余弦相似度召回。
- **可解释 RRF 融合与元数据过滤（`fusion`）**：支持可配置平滑常数 `k` 与通道权重（`bm25_weight` / `vector_weight`），每条结果保留双通道排名与原始分；内置递归过滤 DSL（`Eq` / `NotEq` / `In` / `HasKey` / `And` / `Or` / `Not`）。
- **确定性 JSON 快照持久化（`storage`）**：支持全量状态导出为确定性排序 JSON 字符串及严格模式反序列化恢复，快照重建后检索得分逐位一致。
- **原子化更新语义**：`upsert_document` 先校验并写入向量索引再更新 BM25 与元数据，避免非法向量导致内部状态割裂。

## 架构概览

```text
sunlight87/moon_hybrid_search
├── moon_hybrid_search.mbt   # HybridEngine 统一门面 + hashed_embedding 离线演示向量器
├── tokenizer/               # 中英文混合分词、归一化、停用词与词频统计
├── bm25/                    # Okapi BM25 倒排索引、CRUD 与确定性排序
├── vector/                  # L2 归一化、余弦相似度与确定性 Top-K 最小堆检索
├── fusion/                  # 加权 RRF 融合与递归 MetadataFilter DSL
├── storage/                 # 引擎快照 Schema v1 的确定性 JSON 序列化与校验
└── cmd/main/                # 端到端中英文 AI Agent 本地 RAG 检索 CLI 演示
```

## 快速开始

### 1. 运行纯 MoonBit CLI 接口演示（合成向量）

```bash
moon run cmd/main
```

演示内容包含：5 篇中英文技术文档入库、未过滤混合检索、复合元数据过滤（`category=rag AND lang=zh`）以及 JSON 快照导出与无损重建对比。注意这里是手工构造的 4 维合成向量，不代表真实模型语义质量。

### 2. 运行多目标测试与检查

```bash
# 严格零警告检查
moon check --deny-warn

# 默认目标（wasm）测试
moon test

# 多目标测试（wasm / wasm-gc / js）
moon test --target wasm
moon test --target wasm-gc
moon test --target js

# 构建 WASM Release 产物
moon build --target wasm --release
```

### 3. 库 API 使用示例

```moonbit nocheck
let engine = @search.HybridEngine::new(
  config=@search.EngineConfig::new(
    dim=Some(4),
    rrf=@fusion.RrfConfig::new(k=60.0, bm25_weight=1.0, vector_weight=1.2),
  ),
)

let meta : Map[String, String] = Map([("category", "rag"), ("lang", "zh")])
ignore(
  engine.upsert_document(
    "doc-1",
    "嵌入式本地混合检索通过 BM25 与向量检索结合 RRF 融合提升准确率",
    [0.6, 0.98, 0.4, 0.1],
    metadata=meta,
  ),
)

// 混合检索 + 元数据过滤
let filter = @fusion.MetadataFilter::And([
  @fusion.MetadataFilter::Eq("category", "rag"),
  @fusion.MetadataFilter::Eq("lang", "zh"),
])
let hits = engine.search("混合检索 BM25", Some([0.65, 0.95, 0.45, 0.05]), 5, filter=Some(filter))

// 导出与恢复 JSON 快照
let snapshot_json = engine.export_snapshot_json(indent=2)
let restored = @search.HybridEngine::from_snapshot_json(snapshot_json)
```

### 4. JS / WASM：离线演示与可选真实模型接入（完整源码仓库）

本章及下章的 web/、scripts/、bench/ 和 eval/ 属于项目源码仓库（计划发布至 [GitHub](https://github.com/SunLight87/moon-hybrid-search)），不属于 Mooncakes registry 核心包。

前提：MoonBit 工具链（验收版本见 PUBLIC_VALIDATION.md）、Node.js 22+、Python 3.12（仅本地 HTTP 演示服务）。核心 MoonBit 库及 JS/WASM 检索无需安装 Python 模型包。

```sh
node scripts/build-web.mjs
node --test scripts/test-bridge.mjs
node scripts/demo.mjs
node scripts/demo.mjs "登录密码"
python scripts/serve.py --port 8173
```

浏览器打开 http://127.0.0.1:8173 。默认预设问题与文档共用官方 Apache-2.0 多语 MiniLM 上游 ONNX (AVX2 8-bit) 的本地预生成 384 维真实模型向量，CLI 和浏览器共用 `web/demo.json`。自由输入未提供对应查询向量时仅运行 BM25；可选实时模型接入启动下面的服务；索引与查询必须保持相同的 embedding 模型和 revision。离线演示不需要 API 密钥、联网或模型权重。

JS 集成示例：

```js
import { createEngine } from "./web/engine.js";

const engine = await createEngine({ dim: 3 });
try {
  engine.upsert({ id: "d1", text: "混合检索", vector: [1, 0, 0],
    metadata: { lang: "zh" } }); // 示例向量；真实应用须使用同一个 embedding 配置
  const hits = engine.search({ mode: "hybrid", text: "混合检索", vector: [1, 0, 0],
    k: 10, filter: { lang: "zh" }, weights: [1, 1] });
  const snapshot = engine.exportSnapshot();
  const restored = await createEngine();
  try {
    restored.restore(snapshot);
    // 按调用方需要写入文件或其他本地存储；不要把快照自动上传。
    console.log(hits, restored.get("d1"));
  } finally { restored.dispose(); }
} finally { engine.dispose(); }
```

接口：`createEngine({dim?})`、`upsert(document)`、`upsertMany(documents)`（整个批次先校验）、`get(id)`、`delete(id)`、`search({mode,text,vector,k,filter,weights})`、`exportSnapshot()`、`restore(snapshot)`、`memoryBytes()`、`dispose()`。每个实例独立，非法更新不会覆盖已有记录。JS 的 filter 是字符串键值相等 AND 过滤；MoonBit API 另提供递归过滤 DSL。三路搜索分数口径不同；不得直接跨路比较原始分数。WASM 内存统计指线性内存容量而非进程 RSS。

快照 Schema v1 不带 embedding 模型标识，也不保留 tokenizer 自定义设置或固定/推断维度模式。应用方应另外记录模型 revision、池化、截断、归一化、维度，恢复时确认当前查询模型匹配。浏览器示例只接受与预置语料 ID、文本、向量一致的快照，并在新实例验证成功后切换。

### 5. 可选模型接入与质量、性能复验

```sh
python -m pip install -r scripts/requirements.txt
python -m playwright install chromium
python scripts/test-web.py
python scripts/serve.py --embed --port 8173
# 另一终端；模型及公开数据生成会下载固定版本的公开文件
python scripts/embeddings.py demo bilingual scifact
python scripts/test-web.py --embed
node scripts/evaluate.mjs local
python bench/run.py local
node bench/check.mjs local
python bench/run.py local-stress 100000
```

模型和公开语料来源、分发许可、测试口径、P50/P95、质量退步案例见 源码仓库的 PUBLIC_VALIDATION.md。1 万篇是正式验收，10 万篇仅压力测试；不可据此宣称完整稳定支持 10 万篇。模型权重、完整公开语料与生成缓存不随核心包或 GitHub 源码分发；GitHub 中仅包含项目示例的官方模型输出。原始压测与评测记录由脚本在本地生成，不随仓库分发。

## 开发复盘与架构说明

完整的架构取舍、边界条件验证矩阵与 AI 协作开发复盘见 源码仓库的 PUBLIC_VALIDATION.md。

## 开源协议

本项目基于 [Apache-2.0](./LICENSE) 协议开源。
