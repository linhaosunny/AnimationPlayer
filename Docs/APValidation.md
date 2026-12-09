# AnimationPlayer 验收说明

## 运行方式

用 Xcode 打开 `Demo/AnimationPlayerDemo.xcodeproj` 并选择 `AnimationPlayerDemo` scheme。根目录的 Swift Package 是 Demo 使用的同一个库。

- 「单格式」可从内置素材、系统文件选择器或 HTTP(S) URL 读取动画。
- 「混合播放」同时提交四种内置素材。启用图文替换时，PAG 与 VAP 会显示同一组替换效果。
- 「同源多实例」提交四个相同资源请求。开启「低负载」可查看等待播放和许可释放行为。隐藏卡片会释放渲染许可，恢复时重新申请。

## 验收命令

在仓库根目录运行下列命令，把 `<SIMULATOR_UDID>` 替换为本机可用模拟器的 UDID。

```sh
xcodebuild -scheme AnimationPlayer-Package \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UDID>' test

xcodebuild -project Demo/AnimationPlayerDemo.xcodeproj \
  -scheme AnimationPlayerDemo -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Debug Demo 支持 `-ap-smoke` 启动参数。它运行一次四格式混播，并在 App 的 Documents 容器写入 `APSmokeResult.json`。检查每路的 `firstFrame`、`result`，以及 `peakConcurrent` 和 `activeAfter`。

## 格式和设备范围

| 格式 | 已接入能力 |
| --- | --- |
| PAG | 通过 libpag 播放，使用素材可编辑槽位替换文字与图片 |
| VAP | 支持携带 `vapc` 的开源 VAP MP4 及资源 tag 图文融合，VAP Pro 的打孔合成待接入 |
| SVGA | 支持 1.x `movie.spec` ZIP、2.x `movie.binary` ZIP 及 zlib protobuf，支持位图槽、常见矢量路径和遮罩。Effects 扩展待接入，音频按帧窗口调度 |
| GIF | ImageIO 解码，按素材时间轴播放 |
| Lottie | 可通过 `APFormatAdapter` 注册新的适配器 |

最低部署版本为 iOS 15。iPhone 18 Pro 模拟器实播证明四路播放和图文替换，iPhone SE 模拟器回归覆盖许可调度、可见性、超时和共享下载。generic iOS 构建验证 arm64 产物。实体 iPhone 签名安装与低端设备性能测量需要连接设备后完成。
