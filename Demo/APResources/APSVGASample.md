# APSVGASample.svga 来源说明

- **来源**：原创生成（CHAR-27 任务）。未使用任何第三方版权素材；位图与矢量内容均由本任务编写的生成脚本以 CoreGraphics/原始 protobuf 编码产出。
- **格式**：SVGA 2.1.0，ZIP 容器（stored 条目），`movie.binary` protobuf；viewBox 300×300，20 fps，40 帧，时长 2.0 s。
- **内容构成**（用于覆盖解析/渲染的关键路径）：
  - `bg.vector`：全屏圆角矩形矢量底板（rect shape + fill，前 4 帧透明度渐入）；
  - `orbit`：80×80 PNG 位图（星球+光环，含透明打孔），逐帧 transform 绕画面中心公转；
  - `ring.vector`：贝塞尔路径描边圆环，逐帧缩放/透明度呼吸动画，第 18–26 帧使用 `keep` 帧类型（校验 keep 帧缓存）；
  - `window.matte` + `comet.vector`：一对 matte 遮罩精灵，彗星仅显示在窗口矩形区域内；
  - `stripes.vector`：三色条纹组，`clipPath` 使用 SVG 弧线命令（A），校验圆形裁剪路径解析。
- **再生成**：`swift verify/svga_gen.swift Demo/Resources/APSVGASample.svga`（生成脚本随验证工程保留在任务工作目录，非交付物）。
