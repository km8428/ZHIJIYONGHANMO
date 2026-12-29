# 笔架上的毛笔和橡皮

在 Blender 5.1.1 里编辑这两个工程。Git LFS 保存 `.blend` 原件，iOS 只用
[`DeskTools` 资源目录](../../apps/ios/Hanmo/Assets.xcassets/DeskTools)里的透明 PNG。
构建 App 无需安装 Blender。

- `brushes.blend` 按 `BrushKind.id` 分成四个场景。小楷用 `xiaokai`，中楷用
  `zhongkai`，大楷用 `dakai`，斗笔用 `dou`。
- `eraser.blend` 的 `eraser` 场景包含橡皮和纸套。

毛笔材质里的 `Ink traces`、`Lacquer` 和 `Brass` 节点组分别控制笔毛残墨、漆面磨痕和铜箍氧化。
在着色器编辑器里调节各组的 `Wear`，设为 0 可还原该材质做旧前的外观。

## 重新渲染

在仓库根目录执行以下命令。若只检出了 LFS 指针，先运行
`git lfs pull --include="design/desk-tools/*.blend"`。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-tools/render.py
```

脚本用 Cycles 覆盖四对毛笔图和一张橡皮图。修改工程时，把受影响的 PNG 一起纳入版本控制。

## 取景和分层

笔尖朝左，笔杆和纸套延伸到画面右边缘。相机正交俯视，每个设计单位渲染为 6 像素。
笔架按 [`DeskObjects.swift`](../../apps/ios/Hanmo/Desk/DeskObjects.swift) 中的尺寸缩放图片，
并根据选中状态添加投影。不要把桌面或投影烘进图片。

每支笔的两个视图层共用相机。`Dry` 渲染整支干笔，`Ink` 用中性灰材质渲染湿笔毛，
并通过 `Handle` 集合的 Holdout 遮去笔斗和笔杆。两张图须保持像素对齐，不要单独裁切。
`BrushHead` 用湿笔毛的透明度限定着色范围，用强光混合保留笔毛的明暗，再根据含墨量从笔尖向笔根渐隐。

### 整支的图

脚本还会给每支笔和橡皮各渲染一套 `-whole` 的图（`Brush-<id>-whole`、`Brush-<id>-whole-ink`、`Eraser-whole`）：同一台相机，
把取景拉到工具的尾端，每单位的像素数不变。直板 iPhone 竖屏的托盘里工具整支横躺，不伸出托盘，用的是这一套；
各图的单位尺寸记在 `DeskObjects.swift` 的 `BrushHead.wholeUnits` 和 `RubberBlock.wholeUnits` 里，改了模型的长度要一起改。

## 托盘

`tray.py` 不依赖工程文件：它用脚本建一个带边沿的托盘，借 `brushes.blend` 里的灯光渲染成灰模，再换算成两张图放进
`DeskTools` 资源目录。`Tray-shade` 是托盘的明暗和它落在桌上的投影，`Tray-mask` 是托盘的轮廓。App 把选中的木纹
裁成轮廓的形状，再盖上明暗（`TraySurface`），所以换木头不用重新渲染；两张图都从中间拉伸，一次渲染适用于任何尺寸的托盘。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-tools/tray.py
```

脚本开头的尺寸（边沿宽、圆角、留给投影的边距）和 `Glass.swift` 里 `TraySurface` 的常量是同一组数，改一处要改另一处。

## 纸叠里的纸

`paper.py` 同样不依赖工程文件：脚本建三张带折痕、起伏和翘角的灰纸（纸边是手工纸的毛边，不是裁出来的直边），借 `brushes.blend` 的灯光渲染，换算成 `Sheet-N-shade`（明暗和投影）
与 `Sheet-N-mask`（轮廓）。App 把纸的颜色裁成轮廓的形状再盖上明暗（`PaperSheet`，`DeskObjects.swift`），两张图随纸叠的形状拉伸。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-tools/paper.py
```

## 毛毡的边

`felt.py` 也不依赖工程文件：脚本建一块几点厚的灰毡（边是手裁的、不齐，几处边和角翘离桌面），借 `brushes.blend` 的灯光渲染，
再把轮廓按纤维和绒簇的粗细裁出毛边，换算成 `Felt-shade`（明暗和投影）与 `Felt-mask`（轮廓）。App 用 `feltEdge`
（`Surfaces.metal`）把这两张图铺到任意大小的毛毡四周：四角原样，中间的边来回镜像重复（`FeltMat`，`DeskObjects.swift`）。
毛毡表面的纤维纹理另见 `design/desk-surfaces/make.py` 的 `felt()`。

设置页和书桌页垫的那张纸由 `page.py` 生成（借用 `felt.py` 的渲染）：`Page-shade` 与 `Page-mask` 是轻微撕毛的纸边
（`PagePaper`，`DeskObjects.swift`）。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/desk-tools/felt.py
```
