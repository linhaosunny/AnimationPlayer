# AnimationPlayer 架构与交付设计

## 范围

Swift UIKit 播放库，最低 iOS 15。根目录提供 Swift Package，`Demo/AnimationPlayerDemo.xcodeproj` 本地引用同一包。PAG、VAP、SVGA、GIF 有独立适配模块。这里将需求中的 GIFT 解释为 GIF。实现参考 om-ios 架构分析中按格式选择渲染器、复用资源和按可见性管理播放的思想。采用独立的 Swift 接口、调度与资源实现。Demo 样例来自公开上游或原创生成。

## 依赖方向

```mermaid
flowchart TB
    Demo[Demo / 宿主 App] --> Facade[AnimationPlayer 默认适配器集合]
    Demo --> Core[APCore · APPlaybackScene / APPlayerView]
    Facade --> Adapters[APPAG / APVAP / APSVGA / APGIF]
    Adapters --> Core
    Core --> Assets[文件、HTTP(S)、缓存与取消]
    Core --> Schedule[准备与渲染配额、生命周期]
    Adapters --> Render[格式解析、解码与呈现]
```

`APPlaybackScene` 在主线程管理同一 UI 场景的多个播放器。通过 `APPlayerView.play(_:onEvent:)` 提交请求，使用本地文件 URL 或 HTTP(S) URL，可显式指定格式来处理无扩展名、`.mp4` 或查询参数传输。停止、替换、加载失败和屏幕离开都走一次终态。播放许可按成本和优先级分配，准备并发有独立上限，许可不足进入有界等待。宿主可调用 `setVisible(_:)` 处理覆盖层，`stopAll()` 处理离场。

`APAssetStore` 按完整 URL 去重下载，以独立订阅生命周期交付。缓存采用有容量的磁盘目录。各播放器拥有独立的播放进度和替换资源。PAG 的槽用可编辑文本或图片下标，VAP 用素材声明的 tag，替换值由宿主提供为 UIImage 或字符串。公开协议允许外部模块为自定义扩展名注册适配器，可依此接入 Lottie。

`APFormatAdapter.prepare(fileURL:request:)` 从已就绪的文件创建单次消费的 `APRenderer`。耗时解码应在后台或分帧处理。核心负责挂载 view、分配许可和吞掉过期回调。驱动的呈现视图必须支持 UIView 内容缩放约定，并在 stop 后撤销时钟与异步回调。长循环、失焦与隐身通过场景生命周期管理。

## 交付验收

| 检查 | 通过条件 |
| --- | --- |
| SPM 与 Demo | iOS Simulator 和 generic iOS 均构建。模拟器能安装、启动并实际播放。真机用开发签名运行 |
| 四种格式 | 每种有本地可重现素材。验证 HTTPS 输入、错误资源、停止和下一次播放 |
| 动态替换 | PAG 同模板独立替换图片和文本。VAP 用带融合配置素材验证 tag 与对应图层 |
| 并发 | 同源下载复用。取消一个订阅，其余照常。混播、同格式并发以及低档等候均检查许可与终态 |
| 生命周期 | 反复开始、停止、遮挡和前后台切换。退出场景时资源与活跃播放回到零 |
| 低端真机 | 记录具体设备、Release 构建、样例与并发档。以首帧、hitch ratio、内存和交互响应测量结果判定流畅度 |
