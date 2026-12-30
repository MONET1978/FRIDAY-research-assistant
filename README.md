# FRIDAY 科研助理（v1.3）

> 常驻 macOS 桌面的 FRIDAY 风格科研语音助手：一颗由动态光点汇成的圆球，持续听你说话，懂你的研究背景，也能检索你的本地科研知识库并给出有依据的回答。

项目目录与开发代号为 **FRIDAY**（早期版本叫 Aether）；App 显示名为 **FRIDAY 科研助理**，bundle id 为 `com.brinley.friday`。

---

## 1. 这一版做了什么

### FRIDAY 形象与人格

- 桌面圆球默认换成 **FRIDAY 暖琥珀主题**：近黑玻璃球体 + 琥珀/橙红粒子与辉光（仍可在“外观”一键切回玄墨纯黑，或任意调色）。
- 人格设定为科研助手：干练、可靠、专业、反应快，偶尔带一点克制的幽默；称你为 Binhe，偶尔可以叫你“老板”，但不油腻、不强行角色扮演。
- 声音升级为**本地神经语音 Kokoro v1.1-zh + MeloTTS**（v1.2，彻底替换生硬的系统默认声线）：
  - **默认 `沉稳女声 · Kokoro`**：Kokoro v1.1-zh 32 位浮点 ONNX 模型（24 kHz，103 音色库中的 speaker 8；实测中位基频约 209 Hz，明显低于 MeloTTS 的约 255 Hz），中英混读自然、语调克制；
  - 另内置 **`沉稳男声 · Kokoro`**（speaker 58，约 122 Hz）、**`低沉男声 · Kokoro`**（speaker 81，最低沉）与 **`温暖女声 · MeloTTS`**（44.1 kHz）；全部由 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 在本机推理，**完全离线**、不依赖任何在线语音服务；可在 `设置 → 声音` 一键切换预设并试听；
  - 默认语速按模型校准（Kokoro 滑块 0.51 约映射到 1.01×，不再额外拖慢）；默认音高 -1 个半音，并默认开启「温暖音色」均衡器（`AVAudioUnitEQ`：180 Hz 低频 +2 dB、4.8 kHz 高频 -1.5 dB，可关闭）；可在 `设置 → 声音` 用“语速 / 音高”滑块继续微调（音高范围 0 至 -5.0 半音）并点击“试听当前声音”；
  - **中英混读与领域词补丁**：内置 `lexicon-tech-en.txt`（API、GPU、DeepSeek、Ollama、RAG、JSON、PDF 等）与 `lexicon-friday-domain.txt`（AOA、NDVI、FT-Transformer、dnnGrassland、MODIS、Binhe、FRIDAY 等）；中文日期/数字由 `phone-zh.fst / date-zh.fst / number-zh.fst` 正则化；
  - **自定义语音模型界面**：`设置 → 声音 → 自定义语音模型` 可以选择一个 sherpa-onnx 兼容的离线 TTS 模型文件夹（VITS / MeloTTS / Piper / Kokoro），自动识别 `model.onnx`、`tokens.txt`、`lexicon*.txt`、`voices*.bin`、`*.fst` 等文件，填写名称 / 说话人编号 / 语言后即可“测试声音”与“保存并使用”；Kokoro 模型支持 0–102 号音色（0–2 英文女声、3–57 中文女声、58–102 中文男声）；也可一键打开兼容模型下载页；
  - 第一句生成完就立即合成并播放，其余句子在播放期间合成；Kokoro 的 fp32 模型较重，合成并发被限制为 1 并优先保证首句；模型首次加载后会预热并常驻文件缓存；
  - 如果内置引擎缺失或合成失败，会自动回退到 macOS 系统女声（中文 Tingting / 英文 Moira 爱尔兰口音）；设置里也可以关闭神经语音，直接使用系统声音。
- 说明：FRIDAY 是漫威《钢铁侠》中的 AI 助理；本项目是个人向的粉丝式致敬与科研场景实现，没有克隆演员声音，也与 Marvel / Disney / OpenAI 没有关联。

### 精准语音识别（v1.3 新）

- **两级识别架构**：内置 Apple `SFSpeechRecognizer` 继续负责实时字幕、实时音量与“一句话说完”的停顿检测；检测到结束后，立即把这一句的完整音频交给内置 **whisper.cpp（v1.9.6，Metal 加速） + Whisper large-v3-turbo（q5_0，约 547 MB）** 在本机重新转写，用更准确的文本替换实时字幕，再交给 DeepSeek。
- **中英文混说**：Whisper prompt 注入领域词表（FRIDAY、Binhe、dnnGrassland、Formation、Alliance、AOA、FT-Transformer、MODIS、NDVI、GEE、XGBoost、GeoAI、空间分块交叉验证……）；默认跟随中文（`zh`）以保留句中的英文术语，英文句子自动用 `en`。实测混合句“FRIDAY，用一句话解释一下 dnnGrassland 里 Formation 和 AOA 的不确定性分级，顺便看看 FT-Transformer 的结果”可完整还原术语与标点。
- **断句与标点修复**：后处理会修复 Whisper 的常见问题——把中文里的半角逗号/句号/问号转为全角，恢复带“怎么/什么/多少/是否/吗/呢…”疑问句的问号，在“另外/最后/然后/因此/但是…”等新句起点前补句号，并修复被拆开的术语（`DNN、Grassland` → `dnnGrassland`、`High Light` → `HighLight`、`FT Transformer` → `FT-Transformer`）与中英之间的空格。
- **完全离线且不留存**：Whisper 在本机 Metal 运行，不上传音频；当前这句话的音频只会短暂写入 `~/Library/Application Support/FRIDAY/ASR/tmp`，转写完成后立即删除。
- **延迟与回退**：模型在启动时后台预热；缓存热后每句转写约 1–2 秒（本机实测 1.2–2.6 秒），冷启动首句可能多等数秒；Whisper 失败或超时会自动回退到 Apple 转写。`设置 → 助手 → 精准转写（Whisper 本地大模型）` 可随时关闭（关闭后只用 Apple，速度更快但中英混说和术语较弱）。
- 体积增加约 550 MB，App 总计约 1.2 GB。

### 本地科研知识库（新）

- 从你指定的三个工作区构建：
  - `~/Desktop/HighLight`
  - `~/Desktop/机器学习`
  - `~/Desktop/HighLight/my_research`
- 在设备上完成文档提取、分块、向量化与检索，**文件原文不离开本机**；每次回答前只把检索到的若干片段注入提示词，交给 DeepSeek 生成回答。
- 检索方式：**Apple NaturalLanguage 本机语义嵌入**（简体中文 512 维 + English 512 维，本机计算，不调用外部 embedding API）叠加 **关键词/数字/文件名加权**；然后做来源去重。
- 回答时可以自然引用来源（如“根据你的研究计划……”），字幕气泡与控制面板会显示“参考：文件名”。
- 设置中新增“知识库”页：查看覆盖率、索引片段数、构建时间、目录可达性，在线测试检索，一键后台重建（会优先保留高优先级文档，避免大 PDF 挤掉其他工作区）。

### 延续 v1.0 的能力

- 桌面悬浮透明光点球（Metal 渲染，约 1500 个光点，可调密度/大小/辉光/漂浮/置顶）。
- 持续语音聆听：AVAudioEngine 采集 → 单声道化 → SFSpeechRecognizer 流式转写与停顿检测（约 1.85 秒）→ Whisper large-v3-turbo 本地精准转写后提交（详见上文“精准语音识别”）。
- DeepSeek 流式对话：默认 `deepseek-flash`（低延迟、关闭思考），可切换 `deepseek-v4-pro`（轻度推理）。
- 流式字幕气泡 + 按句语音播报；说话时麦克风关闭，避免听见自己。
- 控制面板：实时转写、字幕记录、文字输入、参考来源、快捷提示；单击圆球打开，Esc/点击别处收起。
- ↩ 全局快捷键 `⌃⌥Space`：开始/暂停聆听；回答过程中按下可打断。双击圆球可打断当前回答并继续聆听。
- 菜单栏图标：查看状态、暂停/打断、切换语音播报/字幕、打开面板/设置/知识库，退出。
- 个人档案：支持从 ChatGPT Classic 读取或导入昵称、身份、记忆摘要与表达偏好；**真实档案只保存在本机，不随仓库分发**（仓库仅附带脱敏示例 `chatgpt_classic_profile.example.json`）；设置 → 个人档案可编辑，也可导入 ChatGPT 官方导出包更新。

---

## 2. 当前交付物（本机）

| 内容 | 位置 |
|---|---|
| 已安装 App | `~/Applications/FRIDAY.app` |
| 项目源码 | 本目录 `FRIDAY/`；GitHub 仓库：<https://github.com/MONET1978/FRIDAY-research-assistant>（默认私有） |
| 模型与运行时 | 不随 Git 分发（约 1.2 GB）；运行 `./Scripts/fetch_resources.sh` 一键下载 |
| 应用数据 / 档案 / 索引 | `~/Library/Application Support/FRIDAY/` |
| 运行日志 | `~/Library/Application Support/FRIDAY/friday.log` |
| 知识库种子索引 | App 包内 `Contents/Resources/KnowledgeSeed/`，首次启动自动复制到应用数据目录 |
| DeepSeek Key | 优先环境变量 `DEEPSEEK_API_KEY`，否则读取本机 `~/.dsh/.credentials.yaml` 的 `DEEPSEEK_API_KEY`（只在运行时读入内存，不另存副本）；手动填写的 Key 存 macOS 钥匙串 `com.brinley.friday.deepseek` |

> 知识库种子是构建时对本机三个工作区生成的快照：6000 个片段、798 个高优先级文档（仅本机，不随 Git 分发）。文档更新后请点“知识库 → 重建 / 更新知识库”，或运行下面的命令行重建。

---

## 3. 构建与安装

### 环境要求

- macOS 14 及以上（本机为 macOS 26.6，Apple M5）
- Xcode Command Line Tools（`swiftc`、`codesign`、`iconutil`、`textutil`），无需完整 Xcode
- Python 3 + Pillow + numpy（仅在重新生成 App 图标时需要）
- 磁盘建议预留约 2.5 GB（App 约 1.2 GB；首次构建/安装需要额外临时空间）

### 从 GitHub 克隆后的首次准备

```bash
git clone https://github.com/MONET1978/FRIDAY-research-assistant.git
cd FRIDAY-research-assistant

# 下载本地语音模型与识别模型（约 1.2 GB，不纳入 Git）
./Scripts/fetch_resources.sh
```

仓库**不包含**：真实个人档案（`Resources/chatgpt_classic_profile.json`）、从私有工作区生成的知识库索引（`Resources/KnowledgeSeed/`）、三套大模型权重与 sherpa-onnx 运行时（由上面的脚本下载）。首次构建会自动使用脱敏示例档案；知识库可在 App 的“知识库”页从你自己的目录重建，或运行 `--build-kb`。**不要在公开仓库中提交真实档案或知识库种子。**

### 命令

```bash
cd FRIDAY   # 或你的仓库目录

# 1) 构建 App（约 10–30 秒）
./Scripts/build_app.sh

# 2) 安装到 ~/Applications 并启动
./Scripts/install.sh
```

构建脚本输出 `.build/FRIDAY.app`，做 ad-hoc 签名（本地使用不需要 Developer ID）。如需重新生成图标：

```bash
python3 Scripts/make_icon.py
```

### 重新构建知识库种子（可选）

```bash
# 在项目目录下运行；输出到 .build/kb-data/Knowledge
./.build/FRIDAY.app/Contents/MacOS/FRIDAY --build-kb

# 把新索引复制为 App 内置种子，再重新构建 App
rm -rf Resources/KnowledgeSeed
cp -R .build/kb-data/Knowledge Resources/KnowledgeSeed
./Scripts/build_app.sh
```

完整重建本机约需 5–6 分钟（6000 个片段，每个片段按语言选用中文或英文模型，约 4 个 230 字段）。构建日志会写到 `.build/kb-data/friday.log` 与标准输出。

### 在 App 内重建

设置 → 知识库 → “重建 / 更新知识库”。重建在后台执行，不会阻塞对话；首次访问桌面工作区时 macOS 可能弹出“访问桌面文件夹”的授权提示。

---

## 4. 首次启动与权限

1. 首次启动会依次请求：
   - **麦克风**：持续聆听；
   - **语音识别**：把语音转成文字（默认使用 Apple 在线识别，对中英混说和科研术语更准确；可在设置里开启“优先本机识别（离线）”，音频则留在本机）；
   - **桌面文件夹**（仅当在 App 内重建知识库时）：读取 HighLight / 机器学习工作区。
2. 首次启动时 App 会自动从本机配置读取 DeepSeek Key（不写入 Keychain）；如果读不到，会显示“未配置 API Key”。此时打开 `设置 → 助手`，粘贴 `sk-...` 并点“保存并测试”，Key 会保存到 macOS 登录钥匙串。
   神经语音与精准转写已完全本地化：App 包内置 sherpa-onnx 可执行文件、ONNX Runtime 动态库、Kokoro v1.1-zh 模型（370 MB）、MeloTTS 模型（183 MB）、领域词典，以及 whisper.cpp（v1.9.6）+ Whisper large-v3-turbo q5_0 模型（547 MB），总计约 1.15 GB；不需要 Python，朗读文本不离开本机，Whisper 转写也完全在本机完成。App 体积约 1.2 GB（安装时请预留约 2.5 GB 临时空间）。
3. 如果之前拒绝过权限：点菜单栏图标 → “打开系统设置授权…”，或到“系统设置 → 隐私与安全性 → 麦克风 / 语音识别”中重新允许 FRIDAY。
4. 重建 App（ad-hoc 签名变化）后，macOS 可能重新询问麦克风/语音识别权限，并要求重新输入手动保存的 Keychain Key；这是系统对本地未公证 App 的正常行为。

---

## 5. 使用方式

| 操作 | 效果 |
|---|---|
| 直接说话 | 停顿约 1.5 秒后自动提交给 DeepSeek；回答边生成边显示字幕并朗读 |
| 单击圆球 | 打开/收起控制面板（文字输入、字幕记录、来源、快捷提示） |
| 拖动圆球 | 移动位置；位置会记住；面板打开时暂停漂浮 |
| 双击圆球 | 打断当前回答并继续聆听 |
| 右键圆球 | 快捷菜单：打开面板、打断、暂停/开始聆听、语音播报、设置、知识库、退出 |
| `⌃⌥Space` | 开始/暂停聆听；回答中按下可打断 |
| 菜单栏图标 | 状态、知识库片段数、全部快捷入口 |
| 控制面板输入框 | 直接输入研究问题，Enter 发送；更长的提问建议文字输入 |

首次启动后的开场白类似：“FRIDAY 在线，Binhe。本地知识库已连接（6000 个片段）。今天想先推进哪件事？”

---

## 6. 科研助手如何回答

- 系统提示词（`Sources/Stores.swift`）包含：
  - FRIDAY 人格与科研助手定位；
  - 你的个人档案：昵称、身份/研究方向、记忆摘要、表达偏好（仓库仅含脱敏示例，真实档案仅在本机）；
  - 知识库使用规则：优先依据片段、不要编造、无依据要说明、引用时自然说依据、语音中不念长路径；
  - 回答风格：1–3 句口语化为主（可在设置切换“简短口语 / 平衡 / 详细解释”），不用 Markdown、标题、表格、代码块、emoji。
- 当你提问时（`AppState.submitUserText`）：
  1. 先把当前问题（必要时拼接上一轮问题，处理“那这个呢”这类追问）在本机检索；
  2. 取回最多 `参考片段数`（默认 5）条片段，按文件去重后最多取 3 个来源显示；
  3. 将片段作为“本地知识库检索结果”附加到系统提示词；
  4. 调用 DeepSeek 流式生成（Flash 关闭思考；V4 Pro 轻度推理）；
  5. 回答末尾显示来源标签：`参考 my_research/研究计划.md · ...`。
- 若关闭“回答时使用本地知识库”，则只使用档案与对话上下文。
- 如果检索没有命中，仍会正常回答通用问题，只是提示词中不会出现知识库片段。

---

## 7. 本地知识库细节

### 收录规则

收录（按大小/优先级限制，避免把原始数据塞进索引）：

- Markdown / txt / Python / 小型 JSON、CSV / HTML / BIB / TEX；
- PDF 论文与报告（单文件 ≤ 45 MB、最多前 85 页、最多约 4.5 万字）；
- docx / doc / rtf / odt（用 macOS 自带 `textutil` 转文本；≤ 45 MB）；
- Jupyter Notebook（提取 markdown/code cell）。

跳过：

- 图片（jpg/png）、GeoTIFF、模型权重（pt/npy/npz）、压缩包；
- YOLO 标签、文件列表、原始样本表、原始训练数据；
- 超大的扫描版植被志/工具书（如 458 MB 的《中国植被》）与未加密但无文本层的扫描 PDF；
- `my_research/web/api-*` 这类抓取到的 API 原始响应、reCAPTCHA 页面；
- 与已收录 PDF/Word 同名同大小的重复副本。

### 分段与向量

- 文本规范化后按段落/句子切成约 **760 字符** 的片段，相邻片段尽量保留约 80 字符上下文；
- 每个片段在建立索引时按语言选模型：中文为主用简体中文模型（512 维），其余用 English 模型（512 维）；向量文件每片段保留 `512 + 512` 维布局（未使用的一半为 0）；
- 查询时用**两个模型分别**嵌入问题，对每个片段取较高余弦相似度，再加关键词加权（ASCII 词/数字/文件名 + 中文 bigram/短语），并加上来源优先级微调；
- 片段总数上限 6000，三个根目录各有配额（`my_research` 2600 / `机器学习` 500 / `HighLight` 2800，余量再按优先级补足），防止大 PDF 挤掉其他工作区。

### 索引文件

`~/Library/Application Support/FRIDAY/Knowledge/`：

- `manifest.json`：构建时间、根目录、文档数、片段数、维度、模型 ID、耗时、跳过统计；
- `chunks.json`：片段元数据与原文（路径、标题、序号、root、文本）；
- `vectors.f32`：Float32 向量（每片段 `512+512` 维）。

App 包内 `Contents/Resources/KnowledgeSeed/` 是构建时快照；首次启动复制到应用数据目录。重建采用 staging 目录 + 原子替换，避免损坏当前索引。

---

## 8. 隐私与数据流

| 数据 | 是否离开本机 | 说明 |
|---|---|---|
| 麦克风音频 | Apple 实时识别默认会发送给 Apple 语音识别服务；开启“优先本机识别（离线）”后 Apple 部分不联网。开启“精准转写”时，当前句音频还会短暂写入本机 `ASR/tmp` 交给本机 Whisper 重新识别并立即删除（不上传） | 设置 → 助手 → “精准转写 / 优先本机识别” |
| 语音转写文本、你的问题 | 是 → DeepSeek API | 用于生成回答 |
| 朗读文本（回答字幕） | 否 | 由内置 MeloTTS 或导入的本地模型在本机合成语音，文本不离开本机 |
| ChatGPT Classic 个人档案摘要 | 是（作为系统提示） | 不发完整档案文件；只发提示词中的摘要与偏好 |
| 本地知识库文件原文 | 否 | 只有被检索命中的片段进入 DeepSeek 请求 |
| 本地知识库索引（chunks + 向量） | 否 | 只存在本机 App 包/应用数据目录 |
| DeepSeek API Key | 否（只在请求头发给 DeepSeek） | 手动填写时保存到 macOS 钥匙串；自动读取的环境变量 / Harness 凭据只放内存 |
| 日志 | 否 | 只写事件、耗时、文件路径、片段数，不写 Key、语音、对话正文；位于 `FRIDAY/friday.log` |

DeepSeek 的数据处理政策以其官方条款为准；如处理敏感未发表数据，请先确认是否适合发送片段给第三方模型。

---

## 9. 代码结构与架构

```
FRIDAY/
├── Sources/
│   ├── main.swift                 入口：GUI / --selftest / --build-kb / --kb-search
│   ├── AppDelegate.swift          启动、状态栏菜单、全局快捷键、窗口装配
│   ├── AppState.swift             对话状态机、聆听/打断/TTS、知识库检索与提示词注入
│   ├── Models.swift               设置、主题、档案、消息模型
│   ├── Stores.swift               档案/设置/日志/Keychain、系统提示词
│   ├── DeepSeekClient.swift       OpenAI 兼容 SSE 流式客户端与错误映射
│   ├── SpeechListener.swift       麦克风、单声道缓冲、SFSpeechRecognizer、停顿检测、权限
│   ├── SpeechSpeaker.swift        神经语音队列/并行合成/变调播放/回退、系统语音（Tingting / Moira）、分句
│   ├── NeuralTTS.swift            sherpa-onnx 子进程桥接、模型文件夹扫描（VITS/Piper/MeloTTS/Kokoro）、预热与错误处理
│   ├── WhisperASR.swift           whisper.cpp 子进程桥接、音频裁剪/WAV、术语修复与中文标点/断句后处理
│   ├── VoicePreview.swift         “声音”设置页的试听播放器（与朗读相同的变调链路）
│   ├── KnowledgeBase.swift        文档提取、分块、Apple 语义嵌入、关键词检索、索引构建
│   ├── OrbRenderer.swift          Metal 光点球着色器、粒子模拟、鼠标交互
│   ├── OrbWindow.swift            透明悬浮窗、拖动、漂移、位置记忆
│   ├── BubbleView.swift           字幕气泡窗口
│   ├── ControlPanelView.swift     控制面板、快捷提示、来源标签
│   ├── SettingsView.swift         助手 / 知识库 / 外观 / 个人档案 / 关于
│   ├── ChatGPTExportImporter.swift ChatGPT 导出包导入与摘要
│   └── SelfTest.swift             无头自测与知识库 CLI
├── Resources/
│   ├── Info.plist                 LSUIElement、权限说明、版本 1.3.0
│   ├── AppIcon.icns               FRIDAY 暖琥珀光点球图标
│   ├── chatgpt_classic_profile.example.json 脱敏示例档案（真实档案不纳入 Git）
│   ├── KnowledgeSeed/             本地知识库种子索引（私有数据，不纳入 Git；可用 --build-kb 重建）
│   ├── NeuralTTS/                 lexicons/（入库）；bin/ 与 models/{kokoro-multi-lang-v1_1,melo-zh-en}/（由 fetch_resources.sh 下载）
│   └── NeuralASR/                 bin/whisper-cli + lib/{libwhisper,libggml,libggml-base,libomp} + 许可证（入库）；models/ggml-large-v3-turbo-q5_0.bin（由脚本下载）
├── Scripts/
│   ├── build_app.sh               无需 Xcode 的构建脚本
│   ├── fetch_resources.sh         下载未入库的语音/识别模型与运行时（约 1.2 GB）
│   ├── install.sh                 安装到 ~/Applications
│   └── make_icon.py               生成图标
├── Design/AppIcon-1024.png
├── README.md
└── LICENSE
```

无第三方 Swift 依赖；全部使用系统框架：AppKit、SwiftUI、Metal/MetalKit、AVFoundation、Speech、NaturalLanguage、PDFKit、Accelerate、Security、Carbon。

---

## 10. 自测与调试

```bash
cd FRIDAY

# 无头自测：档案/提示词、语音文本工具、FRIDAY 语音选择、导入器、DeepSeek 流式与一次性补全
./.build/FRIDAY.app/Contents/MacOS/FRIDAY --selftest

# 额外验证本地神经语音合成（离线，约 5 秒）
AETHER_TTS_TEST=1 ./.build/FRIDAY.app/Contents/MacOS/FRIDAY --selftest

# 额外验证 Whisper 中英文识别与断句/标点（会调用 say 生成测试音频，约 5–10 秒）
AETHER_ASR_TEST=1 ./.build/FRIDAY.app/Contents/MacOS/FRIDAY --selftest

# 用当前 App 数据目录里的索引测试检索
AETHER_DATA_DIR="$PWD/.build/kb-data" ./.build/FRIDAY.app/Contents/MacOS/FRIDAY --kb-search "空间分块交叉验证怎么设计？"

# 重新构建索引（写入 .build/kb-data/Knowledge）
./.build/FRIDAY.app/Contents/MacOS/FRIDAY --build-kb
```

`--selftest` 不会写 Keychain，也不会把用户档案内容发给 API（流式测试只发固定问候语）。`--selftest` 使用 `.build/selftest-data` 作为数据目录。

可选环境变量（仅调试/QA 用，正常使用不需要）：

| 变量 | 作用 |
|---|---|
| `DEEPSEEK_API_KEY` | 优先使用的 DeepSeek Key（不写入 Keychain） |
| `AETHER_DATA_DIR` / `FRIDAY_DATA_DIR` | 覆盖应用数据目录（自测/索引构建用） |
| `AETHER_SKIP_KEYCHAIN=1` | 不读取 Keychain，直接用环境变量/Harness 凭据 |
| `AETHER_DEMO_PANEL=1` | 启动后自动打开控制面板 |
| `AETHER_DEMO_MESSAGE="..."` | 启动后自动打开面板并发送一条文字消息 |
| `AETHER_DEMO_SETTINGS=1` | 启动后自动打开设置（外观页） |
| `AETHER_SPEECH_FILE=/path/audio.aiff` | 用一段本地音频文件代替麦克风走一轮转写→回答（走同一 SFSpeechRecognizer 配置，绕过麦克风） |
| `AETHER_DEEPSEEK_BASE_URL` | 覆盖 DeepSeek API 基址（代理调试） |
| `AETHER_TTS_TEST=1` | 自测时额外合成一小段本地神经语音，验证 sherpa-onnx + 默认 Kokoro 声音 |
| `AETHER_TTS_CUSTOM_DIR=/path/to/model` | 自测时额外验证一个自定义模型文件夹的识别与合成（VITS 类） |
| `AETHER_ASR_TEST=1` | 自测时生成中英文混说与多句问答音频，验证 Whisper 转写、术语修复、问号与断句 |
| `AETHER_DEBUG=1` | 同时把日志写到 stderr |

---

## 11. 开源灵感与致谢

以下项目的公开思路启发了本应用的交互与视觉；**本应用为原创 Swift / Metal 实现，没有直接复制其代码**：

- [Galaxy Shader Orbs](https://github.com/mattjss/Galaxy_Shader_Orbs)：粒子球在“聚合/散开”之间变形、鼠标接近时排斥并产生辉光。
- [Particle Universe · 5000](https://github.com/Ran-git-hub/particle-sphere-3d)：Fibonacci 球面分布、加色混合、声波驱动粒子与主题参数化。
- [Poke Desktop](https://github.com/hummusonrails/poke-desktop)：原生 macOS 菜单栏 + `SFSpeechRecognizer` + 系统语音的语音助手架构参考。
- [VoiceInk](https://github.com/Beingpax/VoiceInk)：开源 macOS 语音输入应用，对本地语音工作流与权限引导的参考。
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp)（MIT）+ [Whisper large-v3-turbo](https://huggingface.co/ggerganov/whisper.cpp)：本机 Metal 加速的语音识别，用于句子结束后的精准转写。
- [Kokoro-82M-v1.1-zh](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh)：开源 Apache-2.0 中英神经语音模型（103 音色）；FRIDAY 默认的沉稳女声/男声预设来自它。
- [MeloTTS](https://github.com/myshell-ai/MeloTTS)：开源多语言神经语音模型（MIT），内置的温暖女声由它合成。
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)：开源本地语音推理框架（Apache-2.0），本应用内置其 macOS 可执行文件与 ONNX Runtime 动态库，离线运行 Kokoro 与 MeloTTS。
- 科技英文与科研领域词典补丁参考/改编自 [cpu-zh-tts-bench](https://github.com/1924605670/cpu-zh-tts-bench)（MIT）及 Kokoro 词典格式。

Apple 框架与 DeepSeek API 的官方文档是本项目实现的主要技术依据。

---

## 12. 已知限制与路线图（v1.3）

- **种子索引是快照**：构建后新增/修改的文件不会自动进入索引；需要在设置里重建或运行 CLI。当前重建是全量重建（约 5 分钟），还不是增量索引。
- **只保留前 6000 个片段**：优先保留 `my_research` 核心笔记/论文、机器学习笔记与 HighLight 重点文档（约 798 个文档）；其余大量实验小文件与部分 PDF 会被配额策略跳过。检索命中率会随资料变化，可在设置“测试检索”里验证。
- **扫描版 PDF / 超大工具书**没有 OCR；它们会被跳过。若需要检索《中国植被》等扫描书，后续可接入 OCR 或本地 PDF 文本化流程。
- **语音识别是两级混合方案**：Apple Speech 负责实时字幕与断句，Whisper large-v3-turbo（q5_0 量化）负责最终转写。Whisper 在 Metal 上约 1–2 秒/句（冷启动更久），生僻术语或口音仍可能误识别；断句/问号有启发式修正而非语义理解，可能偶尔过度纠正；Apple 实时识别默认联网（可开“优先本机识别（离线）”，但准确率会下降），Whisper 与音频临时文件全部在本机。若 Whisper 失败会自动回退 Apple 转写。FRIDAY 不是实时语音对话模型，整体延迟主要来自停顿等待（约 1.85 秒）+ Whisper（约 1–2 秒）+ DeepSeek 首 token + TTS 首句。
- **本地神经语音的体积与延迟**：内置 4 个声音预设（Kokoro 沉稳女声/沉稳男声/低沉男声 + MeloTTS 女声），模型合计约 550 MB；Kokoro fp32 在 CPU 上推理约 0.24–0.4 RTF，但机器繁忙时首句仍需约 2–5 秒，失败时回退系统语音（Tingting / Moira）。更多音色可通过“声音”页导入自定义 sherpa-onnx 模型（Kokoro 模型可填 0–102 的 speaker ID）；不是演员本人的声音克隆。
- **无唤醒词**：默认持续聆听（设置可关闭）；它会把停顿后的每段话当作一轮提问。
- **不做系统操作**：目前不会替你打开软件、发邮件或改文件；也没有接入高德/地图等外部工具；它只回答与检索。
- **FRIDAY 角色仅为个人致敬**：与 Marvel / Disney 无关，请勿用于商业发行。

后续可以考虑：增量索引、OCR 扫描书、按文件夹/项目过滤检索、回答内引用定位（跳转原文件页码）、工具调用（打开文献/生成实验清单）、更细的 FRIDAY HUD 外观（例如全息面板与环形光晕）。

---

## 13. 故障排查

| 现象 | 处理 |
|---|---|
| 圆球不出现 / 菜单栏没有图标 | 查看 `~/Library/Application Support/FRIDAY/friday.log`；确认 App 来自 `~/Applications/FRIDAY.app` 且已启动 |
| 一直“等待授权” | 菜单栏图标 → “打开系统设置授权…”，允许麦克风和语音识别后重新点“开始聆听” |
| 说了一直没反应 | 确认麦克风输入电平（面板右下角 5 根小竖条会随声音跳动）；确认“正在聆听”；若在线识别不可用，可在设置里开启“优先本机识别（离线）”，或稍等自动回退 |
| 说完后要等 1–2 秒才回应 | 这是 Whisper 精准转写在本机重听整句；首次使用还会在后台预热 Metal 模型。若想更快，可在 `设置 → 助手` 关闭“精准转写（Whisper 本地大模型）” |
| 中英文混说/术语识别不准 | 确认“精准转写（Whisper 本地大模型）”已开启；领域词可在设置开启后立即生效。日志会记录识别失败原因，`ASR/tmp` 不会留存音频 |
| 首次回答很慢 | 启动后会在后台预热中英文 embedding（约 4 秒）；预热完成后每次检索约 1.5–2.5 秒（本机 Apple 上下文嵌入）；本地神经语音首句另需约 2–4 秒加载与合成。如果刚启动就提问，请多等几秒 |
| 知识库显示未加载 | 设置 → 知识库 检查索引状态；种子缺失时点“重建 / 更新知识库”，或把 `Resources/KnowledgeSeed` 复制进 App 包后重装 |
| 重建后索引没变化 | 看日志最后的跳过统计；确认三个目录仍存在。可在“测试检索”里确认命中 |
| 无法读取桌面文件（重建失败/空索引） | 系统设置 → 隐私与安全性 → 文件与文件夹（或“完全磁盘访问权限”）中允许 FRIDAY 访问桌面 |
| DeepSeek 401/402 | 设置 → 助手 更新 Key 或检查余额；Key 来源显示在“当前来源” |
| 声音仍然不够沉稳 | 打开 `设置 → 声音`：在内置声音里选「沉稳男声 · Kokoro」或「低沉男声 · Kokoro」；或选沉稳女声后把“音高”向左拖到 -3.5 ~ -4.5 半音，保持“温暖音色”开启，点击“试听当前声音”；也可导入其他自定义模型 |
| 自定义模型导入失败 | 确认文件夹顶层包含 `model.onnx`、`tokens.txt`（Kokoro 还需要 `voices*.bin`）；模型必须是 sherpa-onnx 兼容格式。Piper 原始模型需转换为 sherpa-onnx 目录结构，或直接使用 sherpa-onnx tts-models 发布页里的模型 |
| 神经语音首句较慢 | 每次合成都需加载模型；Kokoro 约 370 MB，在 CPU 繁忙（如 VPN/浏览器占用高）时可能 3–5 秒，启动预热和单并发策略可缓解；可切到更轻的 MeloTTS 女声或关闭神经语音改用 Tingting / Moira |
| 重建后 Keychain 弹出密码框 | 重新输入 Key 保存（ad-hoc 签名重建后系统重新授权）；或在终端 `security delete-generic-password -s com.brinley.friday.deepseek -a api-key` 后重新填写 |

---

## 14. 版本记录

- **v1.3（精准语音识别）**：新增内置 whisper.cpp v1.9.6 + Whisper large-v3-turbo q5_0（Metal）本地转写；Apple Speech 实时字幕/断句 + Whisper 最终转写混合架构；中英文混说术语 prompt、术语拆分/CamelCase 修复、中英边界空格、中文全角标点、疑问句问号与新句断句启发式；`设置 → 助手 → 精准转写（Whisper 本地大模型）` 开关与 `AETHER_ASR_TEST` 自测；音频短暂落盘后即删，完全本机推理；版本号 1.3.0。
- **v1.2（声音引擎迭代）**：内置默认语音升级为 **Kokoro v1.1-zh 沉稳女声**（另含沉稳男声/低沉男声与 MeloTTS 温暖女声预设），纯本地 fp32 推理；新增 `lexicon-tech-en.txt` / `lexicon-friday-domain.txt` 改善科研英文与缩写、`phone/date/number-zh.fst` 中文正则化；默认语速按模型校准、音高 -1 半音、新增「温暖音色」均衡器与自定义模型界面（VITS / Piper / MeloTTS / Kokoro，自动识别、试听、测试、保存）；语音识别默认 Apple 在线识别 + 领域词提示 + 连续失败回退本机；锁屏/失去激活后恢复自动聆听；版本号 1.2.0。
- **v1.1（FRIDAY 科研助理）**：FRIDAY 人格/暖琥珀主题；本地科研知识库（Apple 语义向量 + 关键词检索、来源引用、设置页管理、种子索引、CLI 重建）；知识库上下文注入；面板与气泡显示参考来源；本地 MeloTTS 神经语音与系统声音回退；音频引擎安全重建、深链、焦点与错误提示增强。
- **v1.0（Aether 灵犀）**：桌面 Metal 光点球、持续语音聆听 + 停顿检测、DeepSeek 流式对话、流式字幕 + 按句 TTS、点击/拖动/右键、控制面板、设置（助手/外观/个人档案/关于）、ChatGPT Classic 档案读取与导入。

---

## 15. 许可

见 [LICENSE](LICENSE)（MIT）。FRIDAY 名称与角色形象仅用于个人致敬；相关角色权利归其权利人所有。
