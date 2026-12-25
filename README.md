# 弹幕译（DanmuTranslate）

在 iPhone 上捕获 TikTok 固定区域的滚动弹幕，本机 Vision OCR 识别，调用 DeepSeek 翻译为简体中文，并通过画中画（PiP）悬浮显示。仅处理屏幕上的**文字弹幕**，不读取 TikTok 私有接口、不注入客户端、不需要越狱。

> 当前状态：源码、Xcode 工程、资源、图标与构建脚本已生成；工程已通过静态结构校验。当前制作环境是 Windows，未安装 Xcode/Swift，因此**尚未在 macOS 上用 Xcode 实际编译，也未做 iPhone 真机测试**。首次在 Mac 上打开时，如遇编译错误，请按 Xcode 报错定位；运行表现需要真机校准。

## 1. 方案总览

```text
TikTok（iPhone 竖屏）
        │  屏幕内容
        ▼
DanmuBroadcast（ReplayKit Broadcast Upload Extension）
        │  8 fps，只裁剪 ROI 区域，缩放到 1080 宽
        │  写入 App Group 共享的 3 槽帧环（只保留最新帧）
        ▼
DanmuTranslate（主 App，前台启动一次即可，随后可切到 TikTok）
        │  每 0.2 s 取最新帧
        ▼
Vision OCR（.accurate，设备端，多语言同时识别）
        │  文本 + 置信度 + 归一化框
        ▼
TextTracker（跨帧匹配、整行文本投票、稳定确认、低置信二次 OCR）
        │  稳定事件后按原文去重、查缓存
        ▼
DeepSeek JSON 翻译（最多 2 个并发、总超时 1.5 s、temperature=0）
        │  完整响应后做 JSON 结构 + 语言校验；不合法/超时/失败则回退
        ▼
SubtitleStore（原文/译文/未确认，最多 2 条，显示约 3 s）
        ▼
AVPictureInPictureController + AVSampleBufferDisplayLayer（画中画悬浮窗）
```

### 目录

- [DanmuTranslate.xcodeproj](<DanmuTranslate.xcodeproj/project.pbxproj>)：可直接用 Xcode 打开的工程（主 App + 广播扩展）。
- [project.yml](<project.yml>)：XcodeGen 备用描述；已提供 `.xcodeproj`，构建不需要 XcodeGen。
- [DanmuBroadcast](<DanmuBroadcast>)：ReplayKit 屏幕采集扩展。
- [DanmuTranslate](<DanmuTranslate>)：主 App（OCR、跟踪、翻译、UI、画中画）。
- [Shared](<Shared>)：主 App 与扩展共享的常量、ROI 与帧环。
- [tools/generate-xcodeproj.mjs](<tools/generate-xcodeproj.mjs>)：无需外部依赖的 `.xcodeproj` 生成器（Node.js）。仅在增加/删除源文件或修改工程结构后重新运行。

```bash
node tools/generate-xcodeproj.mjs
```

运行后会重新生成 `DanmuTranslate.xcodeproj/project.pbxproj`；`swift` 源文件来自磁盘扫描，不需要维护文件清单。

## 2. 关键设计参数

| 参数 | 当前值 | 位置/说明 |
|---|---|---|
| 最低系统 | iOS 17.0、Swift 5 语言模式（Xcode 15+） | 工程设置 |
| 设备 | 仅 iPhone、仅竖屏、全屏 | 适配 TikTok 竖屏；扩展和设备方向不一致时会失败 |
| 广播采集帧率 | 8 fps | [SharedConstants.swift](<Shared/SharedConstants.swift>) 的 `captureFPS`；滚动较快可调到 10，散热/耗电敏感可降到 6 |
| 裁剪宽度 | 1080 px | 保留小号弹幕可读性，避免传送整屏 |
| ROI 默认 | x=5%、y=54%、宽 90%、高 22% | [ROIConfig.swift](<Shared/ROIConfig.swift>)；在 App 内可实时调整 |
| 主进程取帧周期 | 0.2 s | `PipelineController`；只读最新帧，旧帧被覆盖，避免延迟累积 |
| OCR | Vision `.accurate`，校正关闭，多语言 | 支持简体中文、繁体中文、英文、日文、韩文；设备端执行，屏幕帧不上传 |
| 文本稳定 | 整行文本投票，胜出票比例 ≥60% | 普通行需 2 票；最佳候选平均置信度 <0.62 或任一轮 OCR <0.55 时需 3 票；当前帧必须与胜出文本一致、文字框不贴 ROI 边界 |
| 翻译并发 | 最多 2 个 | 保证每条弹幕有足够时间，又不让网络请求堆积 |
| 翻译截止 | 稳定确认后 1.5 s | 截止时间 = 稳定事件时间 + 1.5 s，含排队与网络读取；连接测试为 15 s |
| 模型参数 | `temperature=0`、`max_tokens=128`、`thinking:{type:"disabled"}`、`stream=true` | 流式只是传输方式；**完整内容收完后校验通过才显示** |
| 字幕显示 | 最多 2 条，约 3 s | `SubtitleStore`；相同原文替换而不是重复堆叠 |
| 画中画画布 | 720×405（16:9） | `SubtitlePiPController`；切到 TikTok 后悬浮显示 |

TikTok 弹幕是原生渲染文字，不是系统字幕，因此不走无障碍/系统字幕接口；本方案只做屏幕像素识别。

## 3. 精度与延迟设计

### 3.1 精度优先的分层策略

1. **只在 ROI 内识别**：避开点赞/评论/分享按钮、底部输入栏、顶部状态栏，减少误识别和 OCR 干扰。
2. **高精度 OCR 模式**：`VNRecognizeTextRequest` 使用 `.accurate`、不开启自动语言校正，并同时提供中/英/日/韩识别语言。TikTok 弹幕常见混合语言和网络用语，自动校正容易“纠正”成错误文本。
3. **多帧确认而非单帧即翻**：同一行文字要在相邻帧中稳定出现，整行 OCR 文本按帧投票（不是逐字符位置投票），并且最新一帧必须与胜出文本一致、文字框不贴 ROI 边界；低置信度文本要求第 3 票，必要时做第二次裁剪 OCR。滚动速度中等时，两帧间隔约 0.2–0.4 s。
4. **模型输出严格校验**：要求 DeepSeek 只返回 `{"translation":"译文"}`；检查输出是纯 JSON 对象、`translation` 非空且为字符串、不含 Markdown 代码块或常见解释前缀、含字母的源文本对应译文必须包含汉字、URL/@/#/数字等 token 得到保留、译文长度不超过上限；客户端还拒绝空输出以及 `finish_reason=length` / `content_filter`。校验失败或超时不自动重试，直接回退显示原文。
5. **简体中文直接放行**：经 `LanguageHeuristic` 判定为简体中文的原文直接显示；繁体中文、日文、韩文等仍送翻译，保证输出统一为简体中文。
6. **缓存与去重**：同一 App 会话内，规范化原文的译文进入最近 50 条 LRU 缓存，App 重启后清空；同一行只提交一次；5 秒内其他行出现相同原文时，文本跟踪层会抑制重复提交。
7. **失败不展示半成品**：超时、HTTP 错误、`finish_reason=length`、`content_filter`、非 JSON 时，不显示猜测译文。已确认的原文会以“原文”标签显示；OCR 尚未确认的低置信内容显示为“未确认”，绝不冒充译文。

> 精度的现实边界：OCR 正确、翻译合理是目标，不是任何场景的保证。当前版本没有离线翻译；网络不可用时只显示原文。若某行文字被其他 UI 遮挡、字号过小、滚动过快或 ROI 包含复杂背景，漏识/误识仍会发生。可控制的部分（ROI、多帧投票、低置信复检、严格校验）都已落地；准确率需要用真机录像样本量化，方法见第 9 节。

### 3.2 延迟预算（设计目标，非实测）

- 采集端 8 fps（125 ms 一帧），主进程每 200 ms 取一次最新帧；取帧永远拿最新，不排长队。
- 稳定确认需要 2 帧一致（低置信 3 帧），正常情况增加约 0.2–0.6 s。
- 翻译截止时间为“稳定确认时刻 + 1.5 s”；从稳定确认起，排队、网络连接和读取流都计入这 1.5 s。超过截止时间仍未完成的任务会被取消并回退原文，不会晚到后突然弹出旧字幕。
- 端到端从弹幕进入 ROI 到译文出现，通常目标在 **1.5–2.5 s** 左右；网络慢或进入翻译队列的任务可能在截止前回退为原文。实际值以真机测试为准。
- 单帧最大有效年龄为 1.0 s；超过 1.0 s 的帧不会进入 OCR。首页状态在超过 1.2 s 没有新帧时显示“未收到屏幕画面”的等待/断开提示。

“略延迟但不高”的取舍方式：**先花少量帧间隔确认文字稳定，再用硬截止时间限制网络等待；宁可显示原文或跳过，不显示延迟的错译、半句或过期字幕。**

## 4. 签名、安装与 App Group（关键步骤）

### 4.1 需要的条件

- 一台 Mac，安装 Xcode 15 或更新版本（iOS 17 SDK）。
- 一部运行 iOS 17 或更新版本的 iPhone，以及 Apple ID。
- 仅自用、无需上架 App Store：使用 Apple 官方**个人团队（免费）**或**付费 Apple Developer Program** 的自动签名即可安装到自己的设备。

免费账号与付费账号的差异：

- Apple 官方能力表将 App Groups 列为免费 Apple Developer 账号可用能力；可使用 App Group 打通主 App 和广播扩展。自动签名若失败，先在 Xcode 中刷新签名、重新添加 App Groups capability；仍无法启用时使用付费 Apple Developer Program 账号。
- 免费个人团队描述文件通常 7 天左右过期，过期后 App 打不开，需要用 Xcode 重新运行安装（见 Apple 账号实际显示）。
- 付费 Apple Developer Program 的描述文件有效期约 1 年，自用安装更省心；如需远程分发给自己，可用 TestFlight 内部测试（无需公开上架）。

### 4.2 第一次打开工程前：改三处标识

仓库里的标识是占位符，**签名前改成你自己的唯一值**：

- App Bundle ID：`com.example.danmu`
- 广播扩展 Bundle ID：`com.example.danmu.broadcast`（必须等于主 App Bundle ID + `.broadcast`；主 App 的 `SystemBroadcastPicker.swift` 会按主 Bundle ID 加 `.broadcast` 自动定位这个扩展）
- App Group ID：`group.com.example.danmu`（必须同时出现在两份 entitlements 和 `SharedConstants.appGroupID` 中）

改动位置：

1. Xcode 中选中 `DanmuTranslate` 工程 → TARGETS → `DanmuTranslate` → Signing & Capabilities：选择你的 Team，改 Bundle Identifier；在 `+ Capability` 添加 **App Groups**。
2. TARGETS → `DanmuBroadcast`：选择同一个 Team，Bundle Identifier 改为 `<你的主 App ID>.broadcast`；同样添加 **App Groups**。
3. 给两个 target 勾选同一个 App Group，例如 `group.com.yourname.danmu`。
4. 如没有自动更新，手动改 [DanmuTranslate.entitlements](<DanmuTranslate/DanmuTranslate.entitlements>)、[DanmuBroadcast.entitlements](<DanmuBroadcast/DanmuBroadcast.entitlements>) 和 [SharedConstants.swift](<Shared/SharedConstants.swift>) 里的 `appGroupID`。三处必须一致。修改源码后重新运行即可。
5. 不打算使用 XcodeGen 时不需要改 [project.yml](<project.yml>)；若你改了它并执行 `xcodegen generate`，它会被当作权威配置，请同步其中的 `PRODUCT_BUNDLE_IDENTIFIER` 和 group 标识。

> 常见错误：Xcode 自动签名只改 `.pbxproj` 的 Bundle ID，但 entitlements 和共享代码仍指向旧 App Group，导致扩展写帧、主 App 读不到，状态显示“未收到屏幕画面”。看到这个提示时先核对三处 App Group 是否完全一致。

### 4.3 免费个人团队写入 iPhone

1. 连接 iPhone 到 Mac；手机上解锁，信任这台电脑；若系统提示，到“设置 → 隐私与安全性 → 开发者模式”开启并重启。
2. 在 Mac 上双击打开 [DanmuTranslate.xcodeproj](<DanmuTranslate.xcodeproj/project.pbxproj>)。
3. Xcode → Settings → Accounts，登录 Apple ID。
4. 按 4.2 为两个 target 选 Team、设置唯一 Bundle ID、启用 App Groups。
5. 顶部 Scheme 选 `DanmuTranslate`，运行目标选你的 iPhone，按 ⌘R。
6. 首次安装后若提示未受信任：iPhone →“设置 → 通用 → VPN 与设备管理”→ 信任你的开发者证书。
7. 回到桌面，先打开一次“弹幕译”。

**没有 Mac 时**仍有官方路径：

- 租用/使用远程 Mac 或云 Mac，通过远程桌面运行 Xcode，按上面的步骤安装到自己的 iPhone。
- 或者使用付费 Apple Developer Program + 云端 macOS CI 构建（如 GitHub Actions 的 macOS runner），签名后通过 TestFlight 内部测试安装到自己的手机。
- 不需要越狱、企业证书或来源不明的描述文件；本方案不依赖这些手段。

## 5. 使用步骤

1. **配置 API**
   打开“弹幕译”→ 右上角“设置”→ 填入 DeepSeek API Key（只存本机钥匙串），默认模型 `deepseek-chat`、默认接口 `https://api.deepseek.com/chat/completions`；点“连接测试”，确认返回通过。需要自定义接口时必须是 HTTPS。
2. **调整识别区域**
   在“识别区域”卡片点“调整识别区域”。默认框是屏幕中下部、宽度 90%、高度 22% 的横向带。只框住 TikTok 的固定弹幕带，尽量避开右侧点赞/评论按钮、底部输入栏和文字描述区域。保存后对广播扩展实时生效。
3. **先启动翻译，再等画中画**
   回到首页点“启动翻译”。App 会启动处理管线并请求开启画中画。等待约 1–2 秒，让画中画小窗出现（显示“等待屏幕画面”）；小窗出现后按钮会变成“重新开启画中画”。
4. **开启屏幕共享**
   点“开启屏幕共享”，系统弹出屏幕录制面板，选择“弹幕译屏幕共享”（不是系统自带“屏幕录制”），再点开始广播。若弹出“请先点击启动翻译…”，说明画中画尚未激活，等小窗出现或再点一次“重新开启画中画”后重试。
5. **打开 TikTok**
   切到 TikTok，保持竖屏。主 App 被切到后台后，画中画会悬浮在其他 App 上；此时识别管线仍在主 App 进程里运行。把画中画拖到**识别区域之外**（建议屏幕右下角或顶部角落）。
6. **确认效果**
   画中画最多显示两条“译 / 原文 / 未确认”字幕，译文默认约 3 秒后消失。回到 App 可看“实时裁剪预览”、最近字幕和本次统计，判断 ROI 是否框歪、OCR 是否稳定。
7. **停止与下一场直播**
   回到 App 点“停止全部”；也可以从系统屏幕共享面板停止。每场新直播重新点“开启屏幕共享”即可，管线会自动重建追踪状态。

开始广播前建议：关闭低电量模式；确认“设置 → 通用 → 画中画 → 自动开启画中画”可用；保持主 App 先前台运行过至少一次。画中画由系统在本机呈现，App 不播放声音，后台音频会话只用于维持画中画；首次如果画中画未出现，把 App 保持前台、等两秒后点“重新开启画中画”。

## 6. 隐私与边界

- 屏幕帧只短暂存放在设备本机的 App Group 共享容器（3 槽帧文件）中，供 Vision OCR 读取，**不上传原始截图或视频**。
- 只有 OCR 识别出的文字、可选的自定义风格提示词和API Key 构成的翻译请求会发送到你配置的翻译接口（默认 DeepSeek）；不发送通讯录、位置、粘贴板、TikTok 账号信息。
- API Key 保存在钥匙串；屏幕广播由 ReplayKit 的系统面板明确授权。App 不调用相机和麦克风。
- 本 App 不保证翻译结果与原文语义完全等价，尤其对反讽、多义词、极短梗、混合语言和 OCR 误差敏感；重要信息请对照原文。
- TikTok 界面、字体和弹幕区域可能随版本更新变化，ROI 需要用户自行调整；iOS 升级也可能改变画中画/屏幕共享行为。

## 7. 已知限制与风险

1. **画中画可能被自己重新识别**：ReplayKit 会捕获整个屏幕，画中画小窗也是屏幕内容。如果小窗压在 ROI 内，字幕本身会被 OCR 再识别，形成重复文本或反馈环。默认 ROI 避开右下角，但用户仍需把 PiP 拖出 ROI。
2. **系统屏幕共享触发方式的兼容性**：`SystemBroadcastPicker.swift` 通过查找 `RPSystemBroadcastPickerView` 内部按钮并发送点击事件来弹出系统面板。这是常见的工程变通做法，并非 Apple 承诺稳定的公开接口；iOS 大版本更新后可能需要调整。如果点击无反应，先确认扩展已正确嵌入（工程中有 Embed App Extensions 阶段）以及 bundle ID 后缀为 `.broadcast`。
3. **严格校验的代价**：梗、超长句、带大量 emoji/URL 的句子可能被校验器拒绝而回退原文；可在设置中调整自定义风格提示词，但协议 JSON 与校验规则固定。该取舍是为了避免错译/半句直接上屏。
4. **串行 OCR 的吞吐限制**：默认先保证高精度和稳定确认，再控制并发。多行同时快速滚动时，低置信行需要复检，会排队；队列满/超时的行会被丢弃，不补显示旧字幕。
5. **只识别滚动文字**：语音、贴纸、表情包里的文字、图片内文字、竖排文字、被遮挡或过小的字可能认不出；横屏、分屏和 iPad 不在适配范围。
6. **延迟是设计目标而非真机实测**：1.5 s 是翻译阶段硬上限，不包含 OCR 等待和稳定确认；实际总延迟受设备性能、网络、弹幕密度和滚动速度影响。网络请求超时会回退原文，但不阻断下一帧。
7. **免费签名成本**：免费个人团队通常需要约每 7 天重装一次；证书/描述文件过期后 App 打不开，这不影响源码和数据配置，但需要重新运行安装。付费账号更省心。
8. **当前未编译/未真机测试**：工程结构、XML/JSON 资源和 pbxproj 引用完整性已静态校验，但这不等同于 Xcode 编译通过或真机运行通过。第一次编译可能出现 Swift 版本相关的警告或错误，按 Xcode 输出定位即可。

## 8. 故障排查

| 现象 | 优先检查 |
|---|---|
| 屏幕共享面板没有“弹幕译屏幕共享” | 确认 `DanmuBroadcast` 扩展 target 已嵌入主 App；扩展 Bundle ID = 主 App ID + `.broadcast`；两个 target 都已安装。首次可重启手机后再试。 |
| 已开始共享但一直“未收到屏幕画面” | 两个 target 的 App Group 是否一致且都在 entitlements 中；Bundle ID 是否改过但漏改共享常量/entitlements；是否选择了“弹幕译屏幕共享”而非系统“屏幕录制”；iPhone 是否锁定。 |
| “请先点击启动翻译…” | 画中画还没激活。让主 App 保持前台，等小窗出现；或点“重新开启画中画”重试。 |
| 画中画未出现/提示尚未就绪 | 确认 iOS 的“设置 → 通用 → 画中画 → 自动开启画中画”已开启；退出低电量模式；让 App 在前台多停两秒，点“重新开启画中画”；检查音频会话是否被其他 App 抢占。 |
| 无译文，只显示原文/未确认 | 设置里是否配置了 API Key 并“连接测试”通过；Key 余额/限流；网络能否访问配置的 HTTPS 接口；是否触发了 1.5 s 超时；OCR 低置信时会先显示“未确认”。 |
| 翻译很慢或大量超时 | 网络抖动或接口延迟高；关闭其他占网络的应用；减少 ROI 面积和高峰弹幕密度。默认模型是 `deepseek-chat`，不建议把推理模型填到自用翻译。 |
| 重复字幕、译文被再次翻译 | 把画中画拖出 ROI；重新进入“调整识别区域”缩小框选范围，使其不覆盖 PiP 小窗。 |
| OCR 漏字/错字严重 | 扩大或重新对齐 ROI；只框固定弹幕带，排除输入栏/按钮；避免包含滚动很快或字号特别小的行；参考第 9 节做样本评估。 |
| Xcode 编译报错 | 确认使用 Xcode 15+、打开的是生成后的 `.xcodeproj`；若手工增删过源文件，运行 `node tools/generate-xcodeproj.mjs` 重新生成；把完整报错行发回来继续修。 |

## 9. 如何评估“精度高、延迟可接受”

当前版本内置统计卡（OCR 帧数、稳定候选、完成翻译、缓存命中、回退、丢弃等），可先做一轮真机基线，再调参数：

1. 固定网络（同一 Wi-Fi/蜂窝网络）、固定 iPhone、固定视频片段和 ROI。
2. 准备至少 30–50 条已知原文的弹幕（英语、日语、韩语、混合语言），覆盖短词、长句、emoji、@、URL 和网络梗；可以通过录屏或录屏回放让 TikTok 产生稳定弹幕。
3. 用屏幕录制保存每次输出，人工标注三条指标：
   - OCR 字符错误率（CER）：错误字符 ÷ 原文总字符；
   - 翻译可接受率：语义正确、无明显错译/截断的译文数 ÷ 已显示译文数；回退原文和“未确认”单独统计，不计入已显示译文；
   - 端到端延迟：从原文在 ROI 中稳定可见到译文出现，记录中位数与 P95。
4. 调整方向：漏字多 → 先查 ROI 和分辨率，再调 `TextTracker` 的稳定置信门槛；误识多 → 缩小 ROI，降低复杂背景，适当提高 `targetFrameWidth`（注意帧环/OCR 吞吐）；译文少 → 查网络、Key、1.5 s 截止时间、排队丢弃；错译多 → 收紧校验或在设置中改风格提示词，不建议直接放宽成不校验。
5. 每次只改一个参数（例如 `captureFPS` 或稳定帧数），用同一批样本复测，保留修改前后统计，避免“体感变好”但指标变差。

## 10. 参考

- [青译 qingyi](https://github.com/91vrvd/qingyi)：ReplayKit + 画中画字幕参考实现（MIT）。本工程参考其思路并独立整理，不包含第三方运行时依赖。
- Apple Developer Documentation：[ReplayKit](https://developer.apple.com/documentation/replaykit)、[RPBroadcastSampleHandler](https://developer.apple.com/documentation/replaykit/rpbroadcastsamplehandler)、[Vision 文本识别](https://developer.apple.com/documentation/vision/vnrecognizetextrequest)、[AVPictureInPictureController](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller)。
- [Apple 平台支持能力（iOS）](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)：App Groups 在免费 Apple Developer 账号列中可用；实际以 Apple 账号与 Xcode 显示为准。
- [DeepSeek API 文档](https://api-docs.deepseek.com/)：Chat Completion、JSON 输出、流式响应与思考模式。

## 11. Windows 无 Mac 最快安装路线（GitHub Actions + SideStore）

这条路线把“编译”放到 GitHub 的 macOS runner，Windows 只负责上传代码、下载 IPA 和安装：

- [build-ipa.yml](<.github/workflows/build-ipa.yml>)：构建 iOS App、嵌入广播扩展、对两个 target 做 ad-hoc 签名、检查 App Group 一致，并上传 IPA artifact。
- [set-identity.mjs](<tools/set-identity.mjs>)：一条命令同时改主 App ID、扩展 ID、App Group、entitlements 和 Xcode 工程，避免漏改。

1. Windows 安装 Node.js LTS 和 GitHub Desktop；把整个工程上传到一个公开的 GitHub 仓库，默认分支保持 `main`。
2. 在工程根目录的 PowerShell 里执行（前缀换成你自己的小写反向域名）：
   ```powershell
   node tools/set-identity.mjs com.yourname.danmu
   git add -A
   git commit -m "Set bundle identifiers and App Group"
   git push
   ```
   用 GitHub Desktop 提交推送也可以；不要再用网页手工替换 ID。
3. 打开仓库的 Actions → `Build DanmuTranslate IPA` → 等待绿色对勾 → 在该次运行底部下载 `DanmuTranslate-ipa` artifact，解压得到 `DanmuTranslate.ipa`。
4. iPhone 端按 SideStore 官方流程准备：Windows 用 [iloader](https://iloader.app) 通过 USB 安装 SideStore Stable；iPhone 安装 App Store 的 LocalDevVPN，信任开发者、在“设置 → 隐私与安全性 → 开发者模式”开启并重启，连接 LocalDevVPN 后登录 SideStore。
5. SideStore 首次进入 My Apps 时点 SideStore 右侧的 `7 DAYS` → `Refresh Now`；再把 `DanmuTranslate.ipa` 传到 iPhone（微信文件/网盘/邮件均可），用 SideStore 的 `+` 导入安装。免费 Apple 账号通常 7 天有效，到期前打开 SideStore 刷新；同一时间最多 3 个自签 App。
6. 打开“弹幕译”，配置 DeepSeek API Key，按第 5 节启动。若提示 App Group 不可用或屏幕共享面板没有“弹幕译屏幕共享”，先确认 SideStore 同时装上了主 App 和扩展（免费账号额度要算两个），再看 CI 日志里 `App App Groups` 与 `Extension App Groups` 是否一致。

免费账号 + 社区侧载路线依赖 SideStore 重签时保留 App Group 能力；CI 只能验证 IPA 内的 entitlement，不能代替真机验证。若 SideStore 无法保留 App Group，改用付费 Apple Developer Program：云 Mac 归档上传 App Store Connect，再通过 TestFlight 安装，稳定性更高。
