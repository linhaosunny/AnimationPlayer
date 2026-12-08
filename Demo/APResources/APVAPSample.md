# APVAPSample.mp4 说明

- **来源**：本文件由本仓库任务 CHAR-23 用脚本原创生成（AVFoundation `AVAssetWriter` H.264 编码 + 手写 `vapc` box），未使用任何第三方版权素材，可公开再分发。
- **生成方式**：720×640@20fps、80 帧（4 秒）。帧布局为 VAP 开源格式水平布局：
  - `rgbFrame = [0, 0, 360, 640]`（左半，动画彩色内容）
  - `aFrame = [360, 0, 90, 160]`（右上，1/4 缩放灰度 alpha 区，白=不透明）
  - 剩余区域存放融合遮罩（白=显示融合内容）：圆形遮罩 `[480, 100, 100, 100]`，圆角矩形遮罩 `[480, 260, 200, 80]`，遮罩内容逐帧动画（淡入淡出/擦入）。
- **融合 tag（vapc `src` 声明）**：
  - `icon`（`srcType: img`，`fitType: fitXY`）：图片融合槽，圆形遮罩，Demo 中建议放头像/图标，约 100×100。
  - `text`（`srcType: txt`，`style: b`，`fitType: fitXY`）：文字融合槽，圆角矩形遮罩，建议短文本（例如 "AnimationPlayer"），约 200×80。
- **动画内容**：中心星体脉冲 + 12 个轨道粒子 + 上升光带；icon 融合层沿轨道环绕运动并脉冲缩放，text 融合层自下方浮起。
- **播放要求**：任何按 VAP 开源 `vapc` 约定实现的播放器均可还原透明动画；`vapc` JSON 位于文件末尾的顶层 `vapc` box（UTF-8 JSON）。

Demo（CHAR-22）接入示例（Swift）：

```swift
APPlaybackRequest(
    url: sampleURL, format: .vap,
    replacements: [
        .tag("icon"): .image(avatarImage),
        .tag("text"): .text("AnimationPlayer"),
    ]
)
```
