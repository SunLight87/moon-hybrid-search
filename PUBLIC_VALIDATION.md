# Reproducible validation / 可复现实验摘要

本摘要是拟公开的工程验证说明（公开前由项目所有者审核），不是公称硬件能力或生产 SLA。

## 复现实验

```sh
moon check --deny-warn
moon test --target wasm
moon test --target wasm-gc
moon test --target js
node scripts/build-web.mjs
node --test scripts/test-bridge.mjs
node scripts/demo.mjs
python -m pip install -r scripts/requirements.txt
python -m playwright install chromium
python scripts/test-web.py
python scripts/embeddings.py demo bilingual scifact
python scripts/test-web.py --embed
node scripts/evaluate.mjs local
python bench/run.py local
node bench/check.mjs local
```

默认离线示例使用官方 Apache-2.0 多语 MiniLM 上游 ONNX (AVX2 8-bit) 的预生成向量，与下表历史 Xenova 同基座但不同量化文件，不能直接归用下表指标。历史指标对应原 Xenova 量化版，须在设置环境变量 MOON_HYBRID_EMBEDDING=historical-xenova 后本地重生成；默认官方模型评测需另行记录。固定真实模型版本、哈希、数据来源、合成场景由脚本给出；模型或公开数据下载仅在可选重生成/评测时发生。许可证与许可边界见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。示例文本出版须经所有者确认。

- 检索核心是纯 MoonBit，JS 通过无导入的独立 WASM 模块执行，不将数据发往远端；可选 embedding 服务仅在本机运行。
- 当前 MoonBit 2026-12-18 工具链下 wasm/wasm-gc/js 的 Debug 与 Release 各 34/34，Node bridge 9/9，浏览器离线和本机真实 embedding 回退/切换、异常快照回归通过。Windows Native Debug/Release 各 34/34，使用 MSVC 19.44.35230、Windows SDK 10.0.26100.0；原生 release build 与 CLI 快照恢复通过；无构建缓存的独立目录完成 WASM、桥接、本地预生成真实模型向量 CLI、浏览器离线复验。
- 新索引快照恢复及已有索引晚失败原子性，384 维 1,000 与 10,000 篇的资源受控独立进程检查通过，结果 ID/排序、分数与快照文本一致。10,000 条新实例恢复约 614 ms，已有实例约 596 ms，完整快照 68,391,811 bytes。恢复后 WASM 容量约 415 MiB，测试进程树 RSS 抽样峰值约 1.32–1.50 GiB（共享页可重复计）；与标准基准的索引内存不是同一口径。更大单串快照受浏览器/JS 字符串和内存限制。

## 浏览器检索性能

Windows 11、Core i9-14900HX、Chromium 156.0.8078.4、384 维 Top-10。合成固定文本约 38–44 UTF-16 units，预热 12 次，每路 100 次。计时为 JS 调用与 WASM 结果返回路径，模型、渲染、数据生成另计。内存值为 WASM 线性内存容量，不等于整个浏览器内存峰值。

| 10,000篇 | 历史基线 P95 ms | 优化版复测 P50/P95 ms | 预设验收 P95 ms |
| --- | ---: | ---: | ---: |
| BM25 | 46.9 | 0.3 / 3.1 | 50 |
| 向量 | 27.7 | 5.8 / 6.7 | 40 |
| 混合 | 81.5 | 6.4 / 10.1 | 100 |
| 过滤向量 | 45.0 | 2.2 / 10.9 | 30 |
| 过滤混合 | 94.5 | 5.2 / 14.5 | 80 |

建索引累计 1.187 s；检索及导出后的线性内存为 136 MiB，历史基线导出后为 1,088 MiB。快照 68,391,811 bytes，五路 ID 排序散列保持一致。当前结果是对既有优化的重复验证，不是新的优化效果。基线复测存在实际环境的时间波动；本表不是任意浏览器/设备承诺。

10 万篇仅压力测试，历史构建和查询完成（1,088 MiB 线性内存，混合 P95 144.7 ms），再次压力观察受同时运行工作影响（383.4 ms），不能由此声称生产稳定支持或 10 万快照恢复。

## 检索质量

同一语料和查询、固定真实模型、默认参数、每个数据集单独报告。

| 数据 | 模式 | Recall@10 | MRR@10 | nDCG@10 |
| --- | --- | ---: | ---: | ---: |
| SciFact 5,183 文档 / 300 问 | BM25 | .781611 | .633721 | .664390 |
| SciFact | 向量 | .591889 | .436107 | .465609 |
| SciFact | 混合 | .801833 | .562731 | .613379 |
| 自建双语 24 文档 / 24 问 | BM25 | .666667 | .597222 | .615077 |
| 自建双语 | 向量 | 1.000000 | .916667 | .938488 |
| 自建双语 | 混合 | .958333 | .806944 | .844985 |

在公开集，混合提高召回但 nDCG 低于 BM25；在自建集，混合 nDCG 低于向量。分别有 97 / 6 个查询的混合 nDCG 低于最强单路。用独立语料真实标签做验收，合成或手工特征哈希只测流程。逐题原始记录由评测脚本在本地重建，不将第三方标注直接混入项目许可证。

## AI 协作复盘

- 初始 Agent 实现核心分词、索引、融合、存储与 CLI；随后工作区已有数值、过滤、Top-K、分块快照、真实模型和浏览器的实现与历史基准。
- 本轮 Dot 子智能体直接读取现有计划和工作区，保留未提交成果，在真实 Windows 环境独立重复验收；不把历史速度提升归于新修改。
- 重点补独立实例恢复、异常快照后旧数据不污染、MoonBit 与 JS 同样例顺序，以及适合将来发布的 registry 白名单、解包消费者和资源守卫。不把缺失 C 工具链、资源跳过、演示数据或本地打包误报道为正式上线。
- 工作流程遵循先基线/冻结条件、后改功能、再用独立入口复验；真实模型迭代、第三方数据授权及外部发布均与核心验收分开。待发布后再验证实际 registry 安装。
