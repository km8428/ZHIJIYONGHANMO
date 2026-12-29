# 书案上的光影

特效里的「光影」是两张灰度图：白的地方有阳光，灰的地方是影子，App 把它乘在整张书案上（`DeskLight`）。
图是 Blender 渲染的真实投影：窗格、竹枝摆在书案上方不同的高度，太阳有大小，所以离得远的影子虚、离得近的实。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-light/render.py
```

脚本覆盖 [`DeskLight` 资源目录](../../apps/ios/Hanmo/Assets.xcassets/DeskLight)里的 `Light-window`（窗影）和
`Light-leaves`（竹影）。新增一种光影：在脚本末尾加一次 `render(...)`，再在 `DeskObjects.swift` 的 `DeskLight.kinds` 里加一项。
