# 桌面和毛毡的实拍贴图

桌面的木纹和纸下的毛毡不用着色器画，用实拍的可平铺贴图。原图不进仓库，iOS 只用
[`DeskSurfaces` 资源目录](../../apps/ios/Hanmo/Assets.xcassets/DeskSurfaces)里处理好的 JPEG。

| App 里的材质 | 原图 | 来源 | 授权 |
|---|---|---|---|
| 胡桃木 `walnut` | `black_walnut_veneer_02_diff_4k.jpg` | [Poly Haven · Black Walnut Veneer 02](https://polyhaven.com/a/black_walnut_veneer_02) | CC0 |
| 浅枫木 `maple` | `white_maple_veneer_diff_4k.jpg` | [Poly Haven · White Maple Veneer](https://polyhaven.com/a/white_maple_veneer) | CC0 |
| 紫檀 `rosewood` | `rosewood_veneer_02_diff_4k.jpg` | [Poly Haven · Rosewood Veneer 02](https://polyhaven.com/a/rosewood_veneer_02) | CC0 |
| 老榆木 `elm` | `teak_veneer_diff_4k.jpg` | [Poly Haven · Teak Veneer](https://polyhaven.com/a/teak_veneer) | CC0 |
| 乌木 `ebony` | `smoke_speckled_veneer_diff_4k.jpg` | [Poly Haven · Smoke Speckled Veneer](https://polyhaven.com/a/smoke_speckled_veneer) | CC0 |
| 碳化竹 `bamboo` | `bamboo_veneer_diff_4k.jpg` | [Poly Haven · Bamboo Veneer](https://polyhaven.com/a/bamboo_veneer) | CC0 |
| 纯白、雾灰、哑光黑、默认 | `beige_wall_002_diff_2k.jpg` | [Poly Haven · Beige Wall 002](https://polyhaven.com/a/beige_wall_002) | CC0 |
| 金属托盘（银色、深空灰） | `Metal027_2K-JPG_Roughness.jpg` | [ambientCG · Metal 027](https://ambientcg.com/view?id=Metal027) | CC0 |
| 毛毡 | `source/felt.png`（在仓库里，不用下载） | 用 GPT 图像生成的压实羊毛毡俯拍图，`make.py` 把它接成可无缝平铺 | 自制 |
| 亚麻桌布 | `source/linen.png`（在仓库里，不用下载） | 照一张实拍的混纺亚麻用 GPT 图像生成的俯拍图（深浅两种纱线混织），`make.py` 按整数根纱线裁切后接成可无缝平铺 | 自制 |

老榆木和乌木在图库里没有同名的木头，用的是纹理最接近的柚木和烟熏木皮，再调成对应的颜色。

## 重新生成

从上表的页面下载原图（木纹取 4K 的 Diffuse JPG，毛毡取 2K-JPG 包里的 Color），放进同一个文件夹，
然后在仓库根目录执行（需要 numpy 和 Pillow）：

```sh
python design/desk-surfaces/make.py <放原图的文件夹>
```

木纹原图拍的是没上油的木皮，偏浅偏平。脚本里每种木头的 `gamma`、`colour`、`mean` 把它调成上过油的
成品色，改这三个数后重新执行即可。新增一种木头：在 `WOODS` 里加一行，再在
[`DeskMaterial.swift`](../../apps/ios/Hanmo/Desk/DeskMaterial.swift) 里给对应的预设填上 `picture`。

毛毡和素色桌面各只有一张灰度图，颜色由 App 乘上去（`FeltFill`、`WoodSurface`），所以换颜色不用重新生成。
素色桌面那张取 2K 的 Diffuse JPG；脚本会打印它的平均亮度，改了颗粒强弱后要把这个数填回 `WoodSurface.matteLight`。
