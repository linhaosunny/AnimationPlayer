# AnimationPlayer 架构与播放流程

AnimationPlayer 是面向 iOS 15 及以上版本的 Swift Package。宿主通过同一套 UIKit API 播放 PAG、VAP、SVGA 和 GIF。场景管理请求与并发，格式模块负责解码与渲染。SwiftUI Demo 引用根目录的同一份 Swift Package。

- [宿主接入示例](../README.md#宿主接入)
- [适配器接口](APAdapterContract.md)
- [Demo 与验收步骤](APValidation.md)
- [第三方组件与素材](../Vendor/APThirdParty.md)

## 模块结构

```mermaid
flowchart TB
    Host[宿主 App / SwiftUI Demo] --> API[AnimationPlayer 默认适配器入口]
    API --> PAG[APPAG]
    API --> VAP[APVAP]
    API --> SVGA[APSVGA]
    API --> GIF[APGIF]
    API --> Core[APCore]
    PAG --> Core
    VAP --> Core
    SVGA --> Core
    GIF --> Core
    PAG --> LibPAG[libpag XCFramework]
    Core --> Scene[APPlaybackScene 与 APPlayerView]
    Core --> Asset[APAssetStore]
    Core --> Clock[APDisplayClock]
```

| 模块 | 职责 |
| --- | --- |
| `AnimationPlayer` | 导出核心 API，提供 `APPlaybackScene.standard(configuration:)` 并注册四种内置适配器。 |
| `APCore` | 定义请求、事件和适配器协议，管理场景调度、视图与素材文件生命周期。 |
| `APPAG`、`APVAP`、`APSVGA`、`APGIF` | 实现各自的格式解析、渲染、循环和资源替换。适配器只依赖核心协议，`APPAG` 额外依赖 libpag。 |
| `Demo` | 将 `APPlayerView` 嵌入 SwiftUI，演示单格式、四种格式混播和同源多实例。 |

## 播放流程

```mermaid
sequenceDiagram
    participant H as 宿主 / APPlayerView
    participant S as APPlaybackScene
    participant A as APAssetStore
    participant F as 格式适配器
    participant R as APRenderer
    H->>S: play(APPlaybackRequest)
    S-->>H: queued
    Note over S: 可见且有准备名额
    S-->>H: preparing
    S->>A: 解析文件 URL 或下载 HTTP(S) 素材
    A-->>S: 可供本次播放使用的本地文件
    S->>F: prepare(fileURL, request)
    F-->>S: 单次消费的 renderer
    S-->>H: ready
    Note over S: 可见且有足够的渲染预算
    S->>R: 挂载视图并 start
    R-->>S: firstFrame
    S-->>H: firstFrame
    R-->>S: finished
    S-->>H: finished(.completed)
```

1. 宿主为同一页面创建一个 `APPlaybackScene`，为每个播放位置创建一个 `APPlayerView`。`APPlaybackRequest` 携带 URL、格式、替换资源、循环次数、缩放模式、静音及优先级。未指定格式时按 URL 路径扩展名推断，`.mp4` 对应 VAP。无扩展名的 URL 可显式指定 `format`。
2. 场景根据格式查找适配器，校验循环次数、场景请求上限和单实例成本。通过后，请求进入队列，等待可见性和准备名额。
3. 素材层统一交付本地文件。适配器使用该文件和本次请求创建渲染器。可并行的解析与解码由各适配器安排后台执行，视图和播放控制由主线程管理。
4. 场景在 `.ready` 后等待渲染预算，再挂载渲染视图并启动播放。收到真实首帧后才发出 `.firstFrame`。首帧超时或渲染器在首帧前结束均返回失败。
5. 每个请求产生一次 `.finished`，结果为 `.completed`、`.stopped`、`.replaced` 或 `.failed`。终态会取消该请求的准备与计时，停止渲染器、移除视图并释放文件引用，再调度后续请求。无效请求可直接进入 `.failed`。

## 素材与多实例

- **本地文件**由 `APAssetStore` 检查可用性与大小。系统文件选择器返回的安全作用域 URL 会随素材对象保持访问权限，直至相关播放释放它。
- **网络文件**通过 HTTP(S) 下载，检查响应状态和文件大小。缓存键按完整 URL 计算，包含查询参数。同一 URL 的并行读取共享传输，订阅者单独取消，最后一个订阅者离开时才取消传输。远程素材在播放期间通过临时文件引用保留，缓存清理后仍可继续读取。明文 HTTP 受宿主的 App Transport Security 设置约束。
- **容量**当前每个素材限 96 MiB，磁盘缓存按最近使用时间清理至 192 MiB 与 256 个文件以内。场景为每个播放请求创建独立的渲染器，播放进度和替换值随实例保存。

## 调度与生命周期

| 场景配置 | 准备与已就绪名额 | 渲染预算 | 请求上限 |
| --- | ---: | ---: | ---: |
| `.standard` | 2 | 8 | 24 |
| `.constrained` | 1 | 4 | 12 |

- **预算**按适配器的 `renderCost` 计算。PAG 为 3，VAP 和 SVGA 各为 2，GIF 为 1。四种格式各一路恰好占用标准档的 8 点预算，低负载档会让暂时放不下的请求等待。
- **顺序**按优先级和提交顺序挑选当前可见、能满足预算的请求。准备超时与首帧超时默认分别为 60 秒和 8 秒。准备取消后还在收尾的工作仍计入实际并发控制，过期结果会被丢弃并清理。
- **可见性**由播放视图、宿主的 `setVisible(_:)` 和 `UIWindowScene` 状态共同决定。隐藏时，正在播放的实例暂停并归还渲染预算，准备中或尚未播放的实例回到队列。再次可见时重新申请预算。宿主离开页面或复用视图时可主动调用 `stopAll()` 或 `stop()`。
- **观测**通过 `snapshot` 读取待播放、准备中和播放中数量。低负载档可用于压低同屏工作量，具体素材的并发上限还需根据目标真机的首帧时延、掉帧和内存数据调整。

## 各格式的处理方式

| 格式 | 处理路径 | 可替换资源 |
| --- | --- | --- |
| PAG | libpag 异步加载 `PAGFile`，由 `PAGImageView` 绘制。 | 素材定义的文本和图片槽位，分别使用 `.textIndex` 和 `.imageIndex`。 |
| VAP | 读取 MP4 中的 `vapc` 配置，由 AVFoundation 取帧，Core Image / Metal 合成彩色、透明度和融合遮罩。 | 使用 `.tag` 传入素材声明的图片或文本。支持开源 VAP 格式，VAP Pro 打孔合成待接入。 |
| SVGA | 解析 1.x JSON 或 2.x protobuf 素材，由 Core Animation 图层绘制位图、矢量与遮罩，音频按帧窗口调度。 | 位图槽支持按图片索引或资源名替换。Effects 扩展待接入。 |
| GIF | ImageIO 读取帧时间轴并按需解码，按显示时钟更新画面。 | 无替换槽位。 |

GIF 和 SVGA 订阅共享的 `APDisplayClock`。PAG 与 VAP 保留各自渲染路径的时钟。图文替换在渲染器初始化前应用，可用于同源模板的多实例个性化。

## 扩展格式

为新格式定义 `APFormat`，实现 `APFormatAdapter` 与 `APRenderer`，再通过 `APPlaybackScene(adapters:configuration:)` 注册。内置适配器可和自定义适配器放入同一数组。Lottie 可沿此路径接入。适配器应使用素材层交付的 `fileURL`、配合取消，并在渲染器停止时撤销时钟与回调。接口定义和事件约定见[适配器接口](APAdapterContract.md)。

## 开发与验证流程

1. 修改格式实现时，在对应的 `AP` 模块复现素材和错误分支。涉及资源共享、可见性或播放事件时，在 `APCore` 侧验证多个实例共用一个场景的行为。
2. 运行 Swift Package 测试，再以 Demo 检查单播、混播、替换、同源请求、停止与恢复。Debug 版支持 `-ap-smoke`，输出四种格式的首帧和结束状态、峰值并发以及结束后的活动数。
3. 使用 generic iOS Release 构建检查 arm64。真机阶段使用宿主自己的开发签名，记录设备、系统版本、素材和并发档位，观察首帧、持续播放及退出场景后的资源回收。[验收命令与范围](APValidation.md)
