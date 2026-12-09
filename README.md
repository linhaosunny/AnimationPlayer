# AnimationPlayer

AnimationPlayer 是 iOS 的 Swift Package，提供 PAG、VAP、SVGA、GIF 统一的 UIKit 播放入口。最低支持 iOS 15。

## 运行 Demo

打开 `Demo/AnimationPlayerDemo.xcodeproj`，选择 `AnimationPlayerDemo` scheme。Demo 通过本地引用接入仓库根目录的 Swift Package。模拟器可直接运行。真机在 Xcode 中选择自己的 Apple Developer Team、设定当前账号可签名的 Bundle Identifier，并选中已配对的 iPhone。

内置样例覆盖各格式。PAG 示例使用文本槽 0 与图片槽 0，VAP 示例使用 `text` 与 `icon` 资源 tag。网络请求按 URL 获取文件，无扩展名的地址可显式选择格式。应用的 App Transport Security 策略决定是否允许明文 HTTP。

## 宿主接入

将仓库作为 Swift Package 加入 Xcode，选择 `AnimationPlayer` product。同一个页面的实例共享一个 `APPlaybackScene`。

```swift
import AnimationPlayer
import UIKit

@MainActor
func addPlayer(to container: UIView, file: URL, avatar: UIImage) -> APPlaybackScene {
    let scene = APPlaybackScene.standard(configuration: .constrained)
    let player = APPlayerView(scene: scene)
    player.frame = container.bounds
    player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.addSubview(player)
    player.play(APPlaybackRequest(
        url: file,
        format: .pag,
        replacements: [.textIndex(0): .text("Hello"), .imageIndex(0): .image(avatar)],
        repeatMode: .count(1)
    )) { event in
        if case .finished(let result) = event {
            print(result)
        }
    }
    return scene
}
```

使用 `setVisible(false)` 标记场景内遮挡，恢复可见时播放器重新申请预算。离开场景时调用 `stopAll()`。队列按优先级和先后顺序挑选能进入当前预算的请求，每个请求产生一次终态。`snapshot` 可查看待处理、准备及播放实例数量。默认档和低负载档是起始设置，低端真机的多路流畅度需以实际素材和设备测量。

可按需依赖 `APCore` 加单格式 product。扩展格式时实现 `APFormatAdapter` 和 `APRenderer`，用 `APPlaybackScene(adapters:configuration:)` 注册。扩展名和替换槽定义由适配器处理。

- [架构与播放流程](Docs/APArchitecture.md)
- [适配器接口](Docs/APAdapterContract.md)
- [第三方依赖与素材](Vendor/APThirdParty.md)
- [运行与验收说明](Docs/APValidation.md)
