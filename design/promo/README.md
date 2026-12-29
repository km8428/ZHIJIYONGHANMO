# 版本更新宣传片

6 秒、16:9、4K 60fps。版式照 App Store 的「现已推出」竖版宣传片，图标的出场换成了我们自己的：
侧光扫亮空砚，墨倒进来涨满，毛笔沿砚沿扫出一笔，最后定格成 App 图标。

## 出片

```sh
design/promo/make.sh "1.4 版本更新" ~/Downloads/翰墨-1.4.mp4
```

第一次要渲染场景，在 M 系列 Mac（18 核）上约 10 分钟。帧缓存在 `.build/frames`（约 1.3 GB，git 忽略，可以随时删），
之后只换标题的话约 25 秒。不写输出路径就放在 `.build/promo.mp4`；第三个参数可以换副标题。

需要 Xcode 命令行工具、python3、`rsvg-convert`、带 libx265 的 ffmpeg、node、Playwright、Microsoft Edge
和 SF Pro 字体。Playwright 和浏览器的路径用 `PLAYWRIGHT_DIR`、`BROWSER` 改，和
[`marketing/appstore/tools`](../../marketing/appstore/README.md) 一样。

成片是 10 位 HEVC，没有声音。平台不收 HEVC 时转一份 H.264：

```sh
ffmpeg -i 输入.mp4 -c:v libx264 -crf 14 -preset slow -pix_fmt yuv420p -movflags +faststart 输出.mp4
```

## 文件

| 文件 | 内容 |
| --- | --- |
| `make.sh` | 入口，按需重渲场景，再合成 |
| `scene.swift` | 砚台、墨流、毛笔的渲染器，每帧输出 16 位 RGB |
| `compose.py` | 放进图标轮廓，加光晕、边缘光、标题，编码 |
| `title.html`、`title.mjs` | 标题、副标题和 App Store 徽章 |
| `light.npz` | 从官方宣传片末帧拟合的图标轮廓、色调和光晕 |

## 改动画

时间轴都在 `scene.swift` 的 `setFrame(t)` 里，`t` 是秒：

| 时间 | 动作 | 变量 |
| --- | --- | --- |
| 0–4.6 | 主光从右侧绕到左上，由低变高；镜头由近景拉到图标的机位 | `L`、`KEY`、`cam`、`LENS` |
| 1.1–2.4 | 墨流落下、收细、断开 | `ZBOT`、`ZTOP`、`FLOW` |
| 1.2–2.6 | 墨铺满池底再涨到池边 | `RP`、`LV` |
| 2.4–4.4 | 毛笔入镜、按下、扫过、提走，墨痕跟着笔 | `th`、`press`、`inn`、`out`、`BRA` |
| 2.4–4.6 | 实拍的光过渡到图标原来的光 | `RAKE` |

- 主光的走法在 `compose.py` 的 `light_angle` 里还有一份，边缘光和光晕靠它对上方向，要一起改。
- 看小样不用渲整段：编译后直接跑 `.build/scene .build/paper.png .build/inkmask.png <目录> 400 8 60 120 180`，
  只出指定的帧，边长 400。`compose.py still` 可以把 867 的帧合成单张 PNG。
- 砚台的几何和材质是从 [`design/icon/render.swift`](../icon/render.swift) 改来的，图标改了要同步过来，
  否则结尾和 App 图标对不上。
