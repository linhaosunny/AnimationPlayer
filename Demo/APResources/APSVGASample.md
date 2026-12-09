# APSVGASample.svga 来源说明

- **来源**：为 Demo 原创生成。位图由 Core Graphics 绘制，动画数据编码为 protobuf。
- **格式**：SVGA 2.1.0，ZIP 容器（stored 条目），`movie.binary` protobuf；viewBox 300×300，20 fps，40 帧，时长 2.0 s。
- **内容构成**（用于覆盖解析/渲染的关键路径）：
  - `bg.vector`：全屏圆角矩形矢量底板（rect shape + fill，前 4 帧透明度渐入）；
  - `orbit`：80×80 PNG 位图（星球+光环，含透明打孔），逐帧 transform 绕画面中心公转；
  - `ring.vector`：贝塞尔路径描边圆环，逐帧缩放/透明度呼吸动画，第 18–26 帧使用 `keep` 帧类型（校验 keep 帧缓存）；
  - `window.matte` + `comet.vector`：一对 matte 遮罩精灵，彗星仅显示在窗口矩形区域内；
  - `stripes.vector`：三色条纹组，`clipPath` 使用 SVG 弧线命令（A），校验圆形裁剪路径解析。
