# 青苔

特效里的「青苔」是一丛丛苔藓贴图，由 `MossLayer` 沿着笔画的上沿种下去。贴图是 Blender 里一株一株、
一片叶一片叶搭出来再渲染的，光从左上来，和 App 里其他东西一致。

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/moss/render.py
```

脚本覆盖 [`MossAtlas`](../../apps/ios/Hanmo/Assets.xcassets/MossAtlas.imageset)，用 GPU 渲染，约半分钟。
`TILES=8,9` 只渲染其中几格（其余留空，试样用），`OUT=<目录>` 写到别处。

图集横四格、竖四格：第一行是贴地的矮苔，第二行是隆起的苔丘，第三行依次是孢蒴两种、小苗、带花的苔丘（现在没有用到），
第四行是单独的小花：白、紫、黄、雏菊，种在苔的后面，关掉「小花」就不画。
格子的个数和苔脚的高度（`FOOT`）在 `Moss.metal` 里也有一份，要一起改；哪一格什么时候用，在 `MossLayer.plant` 里。

## 蝴蝶

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python design/moss/butterflies.py
```

脚本覆盖 [`ButterflyAtlas`](../../apps/ios/Hanmo/Assets.xcassets/ButterflyAtlas.imageset)：三种蝴蝶（粉蝶、黄粉蝶、灰蝶）的右翅，和一个共用的身体。
左翅是右翅的镜像，扇动在 `Moss.metal` 的 `wing_vert` 里，飞和停在 `ButterflyLayer` 里。

## 露水和雪

露水没有贴图，是 `Moss.metal` 的 `dew_frag` 画的。下雪时苔上的薄雪也在着色器里：`SheetEffects` 把积雪的深浅告诉
`MossLayer.frost`，雪落在苔的上缘和叶尖，花上只落一点。
