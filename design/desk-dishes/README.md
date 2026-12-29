# 托盘上的盘子

墨盘、清水盘、印泥盘用的是同一套 18 款盘体贴图，各自单独选。贴图不用着色器画，
从效果图里抠出来：`source/` 里的三张图各有六只盘子，俯拍，光从左上来。iOS 只用
[`DeskDishes` 资源目录](../../apps/ios/Hanmo/Assets.xcassets/DeskDishes)里处理好的 JPEG。

| 图 | 左 | 中 | 右 |
|---|---|---|---|
| `sheet-1` 上 | 象牙白瓷 `ivory` | 开片青瓷 `crackle` | 天目釉 `tenmoku` |
| `sheet-1` 下 | 紫砂 `zisha` | 青黑石 `bluestone` | 青花竹纹瓷 `bamboo` |
| `sheet-2` 上 | 汝窑天青 `ru` | 柿红釉 `persimmon` | 钧瓷窑变 `jun` |
| `sheet-2` 下 | 龙泉梅子青 `longquan` | 银兔毫 `hare` | 志野釉 `shino` |
| `sheet-3` 上 | 羊脂白玉 `jade` | 洮河青石 `taohe` | 黄金段泥 `duanni` |
| `sheet-3` 下 | 釉彩红梅 `plum` | 青花山水 `landscape` | 描金游鱼 `goldfish` |

## 重新生成

在仓库根目录执行（需要 numpy、scipy 和 Pillow）：

```sh
python design/desk-dishes/make.py
```

脚本沿盘沿把每只盘子裁下来，拉成正圆，盘沿正好落在 512 像素方图的边上，不带背景和投影
（投影由 App 画）。盘沿从没有投影的左上半边找；找不准的两只（兔毫、天目）在 `BY_HAND`
里手工给了位置。脚本还会从 `Seals/paste-box.png` 里单独取出印泥，写成 `Seals/paste.png`，
铺在选中的印泥盘里。

## 新增一款

把图放进 `source/`，在 `make.py` 的 `DISHES` 里加一行，再在
[`DeskMaterial.swift`](../../apps/ios/Hanmo/Desk/DeskMaterial.swift) 的 `Dish.presets` 里加一项。
`pool` 是墨、水、印泥铺到的位置占盘子半径的比例，取池底边缘再往盘壁上一点；凹坑明显不在盘子正中的，用 `well` 给出它的偏移（占盘子半径的比例，向右、向下为正）；着色器
（`Inkstone.metal` 的 `u.dish`）按它缩放取景，所以不同盘型在托盘上一样大。名字要在
`Localizable.xcstrings` 里补上各语言。盘子必须是圆的，光从左上来。
