# AnimationPlayer 独立研发审查

工单 CHAR-29，对应总任务 CHAR-19。结论为 **CHANGES_REQUESTED / NOT_READY**。本轮交付为研发审查，完整候选的研发验收和测试移交待完成。

2026-12-08 以只读方式复制并检查主工程的 Docs、Package、APCore、APGIF、APPAG、APVAP、默认入口、Demo 和原有测试。Git 基线为 `7f0206c`，实现文件来自并行开发中的工作树。后续快照的 manifest SHA-256 为 `b9599ab23c53ef7ece9e96282539012bfb5ffbd9496b5141b53ed75feeac543d`。所有构建和探针均在独立副本运行，主工程未修改。环境为 Xcode 27.2（27B52）、Swift 6.4.2、iOS 27.2 模拟器（iPhone 18 Pro，arm64）。

## 必须修复

### AP-R01 · BLOCKER · APSVGA 源码缺口阻断整个 Swift Package

`Package.swift:14`、`Package.swift:37`、`Sources/AnimationPlayer/APStandardScene.swift:4`。首份工作树快照和包含 Demo 工程的后续快照均注册、导入了 APSVGA，但没有 `Sources/APSVGA` 实现。两次包解析均失败，Demo 的模拟器构建也停在依赖解析，错误为 `target 'APSVGA' referenced in product 'APSVGA' is empty`。因此连独立选择 APCore product 的宿主也会先遇到包图错误。初份快照中的 VAP `CIContext(mtlContext:options:)` 编译错误已由并行开发更新修正为 `mtlDevice`，后续测试可编译 VAP。

集成 APSVGA 实现及样例后，用同一固定版本执行根包解析、默认 product 和 Demo 的模拟器及 generic iOS 构建，并验证 Demo 的四格式入口。

### AP-R02 · BLOCKER · Demo 调用了高于最低系统版本的 SwiftUI API

`Demo/Sources/APDemoScreen.swift:123` 和 `:132` 的 `Label.fontWeight` 在当前 SDK 上要求 iOS 16。将缺失的 APSVGA 暂时从探针副本排除后，以工程设定的 iOS 15 构建，编译器报 `'fontWeight' is only available in iOS 16.0 or newer`。命令行临时将探针 Demo 的最低版本覆写为 iOS 16 后构建通过。

使用 iOS 15 支持的字体设定，例如将字重放在传入 `.font` 的 `Font` 上，并按工程的 iOS 15 设置重新构建 Demo。

### AP-R03 · BLOCKER · GIF 内置样例在元数据校验时被拒绝

`Sources/APGIF/APGIFFrameSource.swift:20` 至 `:32`。以仓库的 `APGIFSample.gif` 通过公开播放入口提交，收到 `finished(.failed(invalidGIF))`。同一文件在 iOS 27.2 的 ImageIO 中识别为 `com.compuserve.gif`、36 帧，能解码首帧。容器属性中的宽高为空，帧 0 属性为 160 × 160。实现强制要求容器属性给出宽高，Demo 的默认 GIF 入口使用的正是该样例。

从可信的画布元数据读取尺寸，并为此类合法 GIF 提供首帧属性回退，保留原有尺寸上限。用仓库样例验证一次首帧和一次完成，同时覆盖无效和超限文件。

### AP-R04 · MAJOR · 替换回调中调用 stop 会让预算队列挂起

`Sources/APCore/APPlayerView.swift:33` 至 `:48`、`Sources/APCore/APPlaybackScene.swift:122` 至 `:133`。模拟器探针让 A 占满预算、让 B 处于 ready 等待。在 A 的 `.finished(.replaced)` 回调内调用同一视图的 `stop()`。新 ID 尚未入队，`stop()` 清除 ID 后找不到对应条目。外层 `play` 提前返回，B 随后保持 `pending=1, playing=0`，直到另一次操作触发调度。被取消的替代请求同时收到 `.replaced`。

让已释放许可的替换路径在回调重入、提前返回时也能调度，明确提交中请求被停止时的终态。回归断言 B 自动开始，且每个请求只发一次匹配原因的终态。

### AP-R05 · MAJOR · VAP 用原始 URL 播放，绕过已准备文件

`Sources/APVAP/APVAPPlayer.swift:15` 至 `:24` 使用解析后的本地 `fileURL` 读取 `vapc` 配置。`Sources/APVAP/APVAPRenderer.swift:37` 至 `:40` 却用 `request.url` 创建 `AVPlayerItem`。用仓库 MP4 作为已准备文件、把原始请求设为本机未监听的 URL，准备成功，播放返回 `NSURLErrorDomain -1004`。同源下载去重之后仍会走 AVFoundation 的网络读取，播放可能因第二次取源失败。本地文件通常仍可播放，因为两条 URL 指向同一文件。

将 `fileURL` 传入 renderer 并用于构造 `AVPlayerItem`，由 Scene 持有文件租约直到 stop 或终态。用只能下载一次的 HTTP 测试地址验证同源多实例、取消一个订阅和缓存命中。

### AP-R06 · MAJOR · 调度依据进程可见性，无法跟随所属 UIWindowScene

`Sources/APCore/APPlaybackScene.swift:49` 至 `:58`、`:136` 至 `:154`、`Sources/APCore/APPlayerView.swift:28` 至 `:31` 和 `:56`。调度监听 `UIApplication` 级前后台事件，播放器判断只要求视图仍挂在 window。两个 WindowGroup 实例可独立切换，一个进入后台时另一个仍可活跃，隐藏窗口的播放器可能继续占用准备或渲染许可。仅仅仍在 window 上也无法识别 scene 失活。Demo 草稿具备 SwiftUI `WindowGroup` 和生成 scene manifest、launch screen 的构建设置，见 `Demo/Sources/APDemoApp.swift:3`、`Demo/AnimationPlayerDemo.xcodeproj/project.pbxproj:173` 至 `:178`。此项为代码及 UIKit 契约对照，双窗口运行未完成验证，补充的隔离 Demo 安装受下表记录的模拟器问题阻断。 [Apple 场景生命周期迁移指南](https://developer.apple.com/documentation/uikit/transitioning-to-the-uikit-scene-based-life-cycle?changes=_4) · [iOS 27 发布说明](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes)

按播放器所属 `windowScene` 跟踪 activation state，并处理激活、失活、后台及断开。测试场景 A 失活或离场时 A 释放许可，场景 B 不受影响，A 恢复后重新排队。

### AP-R07 · MAJOR · 准备超时发出终态后仍可永久占用准备配额

`Sources/APCore/APPlaybackScene.swift:122` 至 `:133`、`:182` 至 `:204`、`:262` 至 `:269`。`finish` 取消 Task，但调度仍计入 `preparations`，只有实际任务返回才减少。在 `preparationLimit=1` 时，用一个暂不响应取消的 adapter 探针，超时后确认 `preparing=1, waiting=1, adapterCalls=1`。释放探针 continuation 之后后续任务才开始。PAG 的 `loadAsync` 包装在收到 SDK 回调后才检查取消，VAP 等待的 detached Task 也未接收父任务取消，见 `Sources/APPAG/APPAGPlayer.swift:27` 至 `:33`、`Sources/APVAP/APVAPPlayer.swift:15` 至 `:22`。探针复现的是占槽机制，未观测到真实 SDK 永久挂起。

在 adapter 合约中明确取消和收尾责任。为自有适配器把取消传入真实工作，对无法中止的 SDK 调用隔离并限制残留负载。验证取消与超时后的队列可恢复，同时保持真实准备并发上限。

### AP-R08 · MAJOR · PAG 无画面时仍可返回播放成功

`Sources/APPAG/APPAGPlayer.swift:125` 至 `:141`、`Sources/APCore/APPlaybackScene.swift:246` 至 `:258`。iOS 27.2 XCTest 探针加载仓库 PAG 样例并替换文本槽 0 和图片槽 0，SDK 输出 `PAGDecoder::renderFrame() Failed to create a CompositionReader!`，收到的唯一播放结果为 `completed`，未收到首帧。结束回调即使 `currentImage()` 为空也发送 `.finished`，核心直接记作完成并撤销首帧超时。SDK 失败的具体成因仍待在宿主 App 确认。PAG 公开 listener 在该版本有主线程契约，上游 PAGImageView 也将 listener 派发到主线程。 [libpag v4.5.106 源码](https://github.com/Tencent/libpag/blob/v4.5.106/src/platform/ios/PAGImageView.mm#L551-L582)

适配器在始终无画面时报告渲染失败，并让核心拒绝未上屏即完成的成功结果。用可渲染和无首帧两种样例检查事件顺序，再验证替换后的画面。

## 检查证据

| 命令或探针 | 结果 |
| --- | --- |
| 完整快照中 `swift package describe`、`xcodebuild -list`，以及 `xcodebuild -project Demo/AnimationPlayerDemo.xcodeproj -scheme AnimationPlayerDemo … build` | APSVGA 为空，Package 和 Demo 均在依赖解析失败。 |
| 探针副本中 `xcodebuild -scheme AnimationPlayer-Package -only-testing:APCoreTests … test` | 原有 4 项通过，覆盖普通停止、替换后的过期准备、遮挡释放及恢复、首帧超时释放。 |
| 隔离 Demo 构建及安装尝试 | 暂时排除 SVGA 后，原 iOS 15 构建因两处 SwiftUI API 失败。命令行以 `IPHONEOS_DEPLOYMENT_TARGET=16.0` 覆写后，Xcode 本地签名构建通过，产物含 `UIApplicationSceneManifest`、`UILaunchScreen` 和 `CFBundleIdentifier=com.animationplayer.demo`。该模拟器仍以 `IXErrorDomain 13 (Missing bundle ID)` 拒绝 `simctl install`，宿主启动和生命周期运行证据未取得。 |
| `APReviewProbes` 与本地延迟 HTTP 端点 | 同一 URL 两个订阅，取消其中一个得到 `CancellationError`，另一个取得有效文件，服务端计数为 1 次 GET。代码确认最后一个订阅取消时撤销传输，传输 UUID 防止旧完成覆盖新请求，这两条分支需要补运行回归。 |
| `APReviewProbes` 状态与格式探针 | 重入停止后 `pending=1, playing=0`；准备超时占槽直到真实工作返回；VAP 错误 `-1004`；GIF 在源级属性宽高为空时被拒绝；PAG 单测只收到 `completed`。 |
| `plutil -p Vendor/libpag.xcframework/Info.plist`、`xcrun lipo -archs`、`xcodebuild -scheme APPAG -destination 'generic/platform=iOS' … CODE_SIGNING_ALLOWED=NO build` | SDK 为 v4.5.106 静态 XCFramework，设备切片 arm64，模拟器切片 arm64 / x86_64。APPAG generic iOS 构建通过，SDK 有 OpenGLES 弃用及 umbrella header 警告；独立模拟器测试 bundle 成功链接并调用 SDK。 [libpag v4.5.106 发行页](https://github.com/Tencent/libpag/releases/tag/v4.5.106) |

XCTest 副本中排除了缺失的 SVGA 和依赖它的 façade，另添加了测试 target 依赖及测试素材。VAP 探针采用已修正 `CIContext` 参数的并行更新。隔离 Demo 仅排除了 SVGA product、注册及混播入口，第二次构建使用命令行部署版本覆写。播放器和核心的其余代码来自快照。

## 提测状态

独立测试移交待固定集成候选及上述问题修复。覆盖四格式本地和 HTTPS、PAG 双实例独立图文替换、VAP 图文遮罩逐帧画面、同源取消与重试、混播预算、多窗口失活与恢复、签名真机，以及低端设备性能。x86_64 模拟器目前只核对了切片，运行验证待补。
