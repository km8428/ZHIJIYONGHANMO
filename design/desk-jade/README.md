# 玉石桌面与托盘

八种玉的石纹取自真玉器的照片，抛光的高光用 Blender 渲染，不用着色器画纹理。App 里
`polishedJadeFragment`（`Surfaces.metal`）把两者合在一起，尺寸或材质变了才重画一次。

## 照片

都来自克利夫兰美术馆的开放馆藏，CC0，可以商用。不放进仓库，要重做时下载原图（`_print.jpg`）：
`https://openaccess-cdn.clevelandart.org/<馆藏号>/<馆藏号>_print.jpg`

| 馆藏号 | 器物 | 用在 |
|---|---|---|
| `1947.534.a` | 翡翠鼻烟壶 | 翡翠、墨玉 |
| `1947.537.2` | 飘花玉碗 | 羊脂白玉、青白玉、紫罗兰翡翠、岫玉 |
| `1989.324.1` | 碧玉碗 | 碧玉、糖玉 |

翡翠大体保留原色，其余几种只取石纹，颜色是调出来的。

## 重新生成

在仓库根目录执行（需要 numpy 和 Pillow，约 20 秒）：

```sh
python design/desk-jade/make.py <照片所在文件夹>
blender -b --python design/desk-jade/light.py
```

`make.py` 去掉照片里的明暗，把石面一块块拼成四边相接的 2048 像素方图，再上色，写成
`Jade-*` 和样块 `Jade-*-swatch`，并打印每种玉的平均色。改了颜色要把它抄进
[`DeskMaterial.swift`](../../apps/ios/Hanmo/Desk/DeskMaterial.swift) 的 `jades`，文字深浅按它定。
加第二个参数（一个文件夹）只在那里出图看效果，不动资源目录。

`light.py` 渲染窗光在抛光玉面上的倒影，写成 `Jade-gloss`。玉托盘的边框 `Tray-rim-jade`
由 [`design/desk-tools/tray.py`](../desk-tools/tray.py) 和木托盘的一起渲染。
