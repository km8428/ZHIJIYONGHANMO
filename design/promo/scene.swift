// 翰墨宣传片的场景渲染器：把 App 图标里的那只砚台拍成一段 6 秒的产品片，逐帧输出。
//
// 几何、材质和最后一帧的光与 design/icon/render.swift 相同（从它改来，改图标时两边要一起改），
// 多出来的是：
//   setFrame(t)   整段动画的时间轴：主光绕行、运镜、倒墨、涨池、毛笔扫过，都在这一个函数里
//   墨流和毛笔    有向距离场，自己有影子，也会映进墨池
//   RAKE          1 是实拍的光（柔光箱、半影、距离衰减、纸纹），收尾时降到 0，回到图标原来的打光
//   每帧多次采样  每次采样取不同的快门时刻和镜头位置，得到运动模糊和景深
// 坐标：x 向右，y 向前（朝观者），z 向上；x/y 与图标的 1024 画布坐标一致。
//
// 用法：scene paper.png inkmask.png <输出目录> <边长> <每帧采样数> <帧号...>
// 每帧写成 <帧号>.rgb：16 位小端 RGB，没有文件头。60fps，4.65 秒之后画面不再有模糊，只采 4 次抗锯齿。

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias V3 = SIMD3<Float>

@inline(__always) func dot(_ a: V3, _ b: V3) -> Float { (a * b).sum() }
@inline(__always) func norm(_ a: V3) -> V3 { a / sqrt(dot(a, a)) }
@inline(__always) func mix(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
@inline(__always) func clamp01(_ x: Float) -> Float { min(1, max(0, x)) }
@inline(__always) func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp01((x - e0) / (e1 - e0)); return t * t * (3 - 2 * t)
}
@inline(__always) func cross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inline(__always) func reflect(_ i: V3, _ n: V3) -> V3 { i - 2 * dot(i, n) * n }
func hex(_ s: String) -> V3 {
    let v = UInt32(s.dropFirst(), radix: 16)!
    return V3(Float((v >> 16) & 255), Float((v >> 8) & 255), Float(v & 255)) / 255
}

// ---- 图像读写 ----------------------------------------------------------------

struct Image {
    let n: Int
    var rgba: [Float]
    init(path: String, size n: Int) {
        let url = URL(fileURLWithPath: path) as CFURL
        let src = CGImageSourceCreateWithURL(url, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        self.n = n
        rgba = bytes.map { Float($0) / 255 }
    }
    // 双线性采样，坐标是 1024 画布坐标
    func sample(_ x: Float, _ y: Float, _ c: Int, mirror: Bool = false) -> Float {
        var x = x, y = y
        if mirror {
            func m(_ v: Float) -> Float { let t = v.truncatingRemainder(dividingBy: 2048); let u = t < 0 ? t + 2048 : t; return u < 1024 ? u : 2048 - u }
            x = m(x); y = m(y)
        }
        let s = Float(n) / 1024
        let fx = min(max(x * s - 0.5, 0), Float(n - 2)), fy = min(max(y * s - 0.5, 0), Float(n - 2))
        let ix = Int(fx), iy = Int(fy), tx = fx - Float(ix), ty = fy - Float(iy)
        func at(_ i: Int, _ j: Int) -> Float { rgba[(j * n + i) * 4 + c] }
        let a = at(ix, iy) + (at(ix + 1, iy) - at(ix, iy)) * tx
        let b = at(ix, iy + 1) + (at(ix + 1, iy + 1) - at(ix, iy + 1)) * tx
        return a + (b - a) * ty
    }
}

func savePNG(_ px: [UInt8], _ n: Int, _ path: String) {
    var px = px
    let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let img = ctx.makeImage()!
    let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, img, nil)
    CGImageDestinationFinalize(dst)
}

// ---- 噪声 --------------------------------------------------------------------

@inline(__always) func hash(_ x: Int32, _ y: Int32) -> Float {
    var h = UInt32(bitPattern: x &* 374761393 &+ y &* 668265263)
    h = (h ^ (h >> 13)) &* 1274126177
    return Float((h ^ (h >> 16)) & 0xffff) / 65535
}
func vnoise(_ x: Float, _ y: Float) -> Float {
    let ix = Int32(floor(x)), iy = Int32(floor(y))
    var fx = x - floor(x), fy = y - floor(y)
    fx = fx * fx * (3 - 2 * fx); fy = fy * fy * (3 - 2 * fy)
    let a = hash(ix, iy), b = hash(ix + 1, iy), c = hash(ix, iy + 1), d = hash(ix + 1, iy + 1)
    return (a + (b - a) * fx) + ((c + (d - c) * fx) - (a + (b - a) * fx)) * fy
}
func fbm(_ x: Float, _ y: Float, _ oct: Int = 4) -> Float {
    var s: Float = 0, a: Float = 0.5, f: Float = 1, nrm: Float = 0
    for _ in 0..<oct { s += a * vnoise(x * f, y * f); nrm += a; a *= 0.5; f *= 2.03 }
    return s / nrm
}

// ---- 场景 --------------------------------------------------------------------

let args = CommandLine.arguments
let N = Int(args[4])!
let SQUARE = false
// ---- 每帧状态 ----
func ez(_ a: Float, _ b: Float, _ t: Float) -> Float { let u = clamp01((t - a) / (b - a)); return u * u * u * (u * (6 * u - 15) + 10) }
func eo(_ a: Float, _ b: Float, _ t: Float, _ p: Float = 3) -> Float { 1 - pow(1 - clamp01((t - a) / (b - a)), p) }
nonisolated(unsafe) var LV: Float = 0
nonisolated(unsafe) var T: Float = 9, KEY: Float = 1, AMB: Float = 1, ENV: Float = 1, RP: Float = 0.56 * 340, WOB: Float = 0, BRA: Float = 9, WPH: Float = 0, WAMP: Float = 1
let SX: Float = 528, SY: Float = 486                       // 墨流落点
nonisolated(unsafe) var FLOWR: Float = 0, FLOW: Float = 0, ZTOP: Float = 0, ZBOT: Float = 0, STREAM = false, BRUSH = false, OBJ = false
nonisolated(unsafe) var HP = [V3](repeating: V3(0, 0, 0), count: 7), HR = [Float](repeating: 1, count: 7), BD = V3(0, 0, 1), BROOT = V3(0, 0, 0)
struct Drop { let x: Float, y: Float, t0: Float, r: Float, amp: Float }
let drops: [Drop] = [Drop(x: SX, y: SY, t0: 2.50, r: 8, amp: 0.55)]
nonisolated(unsafe) var RAKE: Float = 0, LPOS = V3(0, 0, 0), LENS: Float = 0, FOC: Float = 4200
func dropZ(_ d: Drop) -> Float { let k = d.t0 - T; return k < 0 ? -999 : LIQ_LEVEL + d.r + 8000 * k * k }

func toLinear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
// 纸纹是 sRGB 的，转成线性再参与打光
let paper: Image = {
    var p = Image(path: args[1], size: 2048)
    for i in 0..<p.rgba.count where i % 4 != 3 { p.rgba[i] = toLinear(p.rgba[i]) }
    return p
}()
let mask = Image(path: args[2], size: 2048)

let CX: Float = 512, CY: Float = 512
let R: Float = 340                // 外径
let BEVEL: Float = 16             // 外缘圆角半径
let SIDE: Float = 5               // 外侧壁（近乎竖直）的水平宽度
let RIM: Float = 70               // 瓷沿高度
let R_IN: Float = 0.74 * R        // 瓷沿与内壁交线
let R_BOT: Float = 0.40 * R       // 内壁到底
let R_POOL: Float = 0.56 * R      // 液面与内壁交线
let WALL_BOTTOM: Float = 4

func wallH(_ r: Float) -> Float {
    // 余弦形的凹面：两头切线都是平的，瓷沿到内壁是圆滑过渡
    let t = clamp01((r - R_BOT) / (R_IN - R_BOT))
    return WALL_BOTTOM + (RIM - WALL_BOTTOM) * (0.5 - 0.5 * cos(Float.pi * t))
}
let LIQ = wallH(R_POOL)

// 瓷的高度（不含液面）；砚台外是 0
func porcelainH(_ r: Float) -> Float {
    if r >= R + SIDE { return 0 }
    if r > R {
        // 外侧壁：几乎竖直，底部收一点圆
        let u = (r - R) / SIDE
        return (RIM - BEVEL) * (1 - u * u)
    }
    if r > R - BEVEL {
        // 瓷沿外缘四分之一圆角
        let u = r - (R - BEVEL)
        return RIM - BEVEL + sqrt(max(0, BEVEL * BEVEL - u * u))
    }
    if r > R_IN {
        // 瓷沿的截面是微微拱起的，光在上面才有过渡；内缘留一道清楚的棱
        let rc = (R_IN + R - BEVEL) / 2, hw = (R - BEVEL - R_IN) / 2
        let q = (r - rc) / hw
        return RIM + 5 - 5 * q * q
    }
    return wallH(r)
}
// ---- 方形墨盘 ----------------------------------------------------------------
// 外形是圆角方，比图标的圆角蒙版略大，裁掉后只看得到盘子本身。
// 用「离外缘往里有多远」s 来描述截面：外缘圆角 → 宽而平的盘沿 → 陡的内壁 → 墨面
let SQ_A: Float = 540          // 外形半边长（比画布略大）
let SQ_RC: Float = 250         // 外形圆角
let SQ_BEV: Float = 22         // 外缘圆角
let SQ_IN: Float = 124         // 盘沿内缘离外缘的距离
let SQ_WALL: Float = 40        // 内壁的水平宽度（越小越陡）
let SQ_DEPTH: Float = 78       // 最深处（墨池底）的深度
let SQ_RIM: Float = 70         // 盘沿高度

func sqS(_ x: Float, _ y: Float) -> Float {
    let px = abs(x - CX) - (SQ_A - SQ_RC), py = abs(y - CY) - (SQ_A - SQ_RC)
    return -(hypot(max(px, 0), max(py, 0)) + min(max(px, py), 0) - SQ_RC)
}
// 盘沿和内壁（只和离外缘的距离 s 有关）
func sqWall(_ s: Float) -> Float {
    if s <= 0 { return 0 }
    if s < SQ_BEV {
        let u = SQ_BEV - s
        return SQ_RIM - SQ_BEV + sqrt(max(0, SQ_BEV * SQ_BEV - u * u))
    }
    if s < SQ_IN {
        // 盘沿微微拱起
        let q = (s - (SQ_BEV + SQ_IN) / 2) / ((SQ_IN - SQ_BEV) / 2)
        return SQ_RIM + 3 - 3 * q * q
    }
    let t = clamp01((s - SQ_IN) / SQ_WALL)
    // 内缘收一个小圆角，往下是陡壁，底部再圆一下
    let k = t < 0.2 ? 2.5 * t * t : (t < 0.8 ? 0.1 + (t - 0.2) * 1.333 : 1 - 2.5 * (1 - t) * (1 - t))
    return SQ_RIM - SQ_DEPTH * k
}
// 砚底：上方是深的墨池（月池），往下抬成浅浅的砚堂；池边线中间往下弯
func sqFloor(_ x: Float, _ y: Float) -> Float {
    let half = SQ_A - SQ_IN
    var v = (y - (CY - half)) / (2 * half)
    let xx = (x - CX) / half
    v -= 0.20 * (1 - xx * xx)
    let deep = 1 - smooth(0.26, 0.66, v)
    // 砚堂本身也是一个很浅的凹面
    let dish = 4 * (1 - xx * xx) * smooth(0.5, 0.9, v) * (1 - smooth(0.9, 1.1, v))
    return SQ_RIM - SQ_SHALLOW - (SQ_DEPTH - SQ_SHALLOW) * deep - dish
}
@inline(__always) func smax(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = clamp01(0.5 + 0.5 * (a - b) / k)
    return b + (a - b) * h + k * h * (1 - h)
}
func sqH(_ x: Float, _ y: Float) -> Float {
    let s = sqS(x, y)
    if s < SQ_IN { return sqWall(s) }
    return smax(sqWall(s), sqFloor(x, y), 7)
}
let SQ_SHALLOW: Float = 13     // 砚堂比盘沿低多少
let SQ_LIQ = SQ_RIM - 50
// 砚堂（不上釉的研墨面）占多少
func sqBiscuit(_ x: Float, _ y: Float) -> Float {
    smooth(SQ_IN + SQ_WALL * 0.55, SQ_IN + SQ_WALL * 1.1, sqS(x, y))
}

// 各区域的判断，两种器形共用一套着色
func poolR(_ x: Float, _ y: Float) -> Float {
    if WOB < 0.001 { return RP }
    let a = atan2(y - CY, x - CX)
    return RP * (1 + WOB * (vnoise(cos(a) * 1.3 + 5, sin(a) * 1.3 + 9) + 0.35 * vnoise(cos(a) * 2.9 + 3, sin(a) * 2.9 + 2) - 0.67))
}
func inPool(_ x: Float, _ y: Float) -> Bool {
    poolR(x, y) > hypot(x - CX, y - CY)
}
func onGround(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? sqS(x, y) <= 0 : hypot(x - CX, y - CY) >= R + SIDE
}
func onOuterSide(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? sqS(x, y) < SQ_BEV * 0.5 : hypot(x - CX, y - CY) > R
}
func inkAllowed(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? (sqS(x, y) > SQ_BEV * 0.6 && sqS(x, y) < SQ_IN + 2) : hypot(x - CX, y - CY) < R - BEVEL * 0.5
}
// 内壁下段釉积得厚的程度
func glazePool(_ x: Float, _ y: Float) -> Float {
    SQUARE ? smooth(SQ_IN + 2, SQ_IN + SQ_WALL, sqS(x, y)) * (1 - sqBiscuit(x, y)) : smooth(R_IN - 4, R_POOL + 2, hypot(x - CX, y - CY))
}
// 到池边的距离（弯月面用）
func poolEdgeDist(_ x: Float, _ y: Float) -> Float {
    SQUARE ? (SQ_LIQ - sqH(x, y)) * 2.5 : poolR(x, y) - hypot(x - CX, y - CY)
}
var LIQ_LEVEL: Float { wallH(max(RP, 1)) + (RP < R_POOL - 1 ? 3 * (1 - smooth(R_BOT, R_POOL, RP)) : 0) }
let TOP_H: Float = SQUARE ? SQ_RIM + 3 : RIM + 5

// 用来算遮挡的表面：墨池处是平液面
func occH(_ x: Float, _ y: Float) -> Float {
    if SQUARE { return inPool(x, y) ? SQ_LIQ : sqH(x, y) }
    let r = hypot(x - CX, y - CY)
    return r < poolR(x, y) ? LV : porcelainH(r)
}

// 墨膜：薄薄一层，取 mask 的 alpha；求法线时用稍微模糊过的值
@inline(__always) func inkFilm(_ x: Float, _ y: Float) -> Float {
    if BRA < -1.6 { return 0 }
    let m = mask.sample(x, y, 3)
    if BRA > 2 || m < 0.002 { return m }
    let a = atan2(y - CY, x - CX), rr = hypot(x - CX, y - CY)
    let q = (rr - 0.865 * R) / 42
    let head = BRA - 0.05 * q * q - 0.05 * vnoise(rr * 0.35, 3) - 0.02 * vnoise(rr * 1.1, 8)
    return m * smooth(head, head - 0.05, a)
}
// 墨里顺着笔势的细丝纹：沿圆周方向拉长的噪声，让刮出来的墨不是一块平的漆
func inkStreak(_ x: Float, _ y: Float) -> Float {
    if SQUARE { return fbm(x * 0.55, y * 0.02, 3) }   // 方盘：墨沿右侧盘沿竖着刮
    let r = hypot(x - CX, y - CY), a = atan2(y - CY, x - CX)
    return fbm(r * 0.55, a * 6, 3)
}
func inkH(_ x: Float, _ y: Float) -> Float {
    var s: Float = 0
    let o: Float = 1.6
    s += inkFilm(x, y) * 2
    s += inkFilm(x + o, y) + inkFilm(x - o, y) + inkFilm(x, y + o) + inkFilm(x, y - o)
    let m = s / 6
    return m * (2.0 + 0.9 * inkStreak(x, y))
}

// 涟漪：几组从某处荡开的波包，叠一点细碎的水纹
struct Wave { let cx: Float, cy: Float, amp: Float, front: Float, width: Float, len: Float }
let pr = R_POOL
let waves: [Wave] = SQUARE ? [
    // 笔刚在右边盘沿上刮过，墨顺着右壁流下来，从右侧荡开
    Wave(cx: 860, cy: 250, amp: 0.24, front: 105, width: 58, len: 24),
    Wave(cx: 640, cy: 380, amp: 0.05, front: 170, width: 45, len: 34),
] : [
    // 细流淌进墨池的地方（右上），一圈圈荡开
    Wave(cx: CX + pr * cos(-0.66), cy: CY + pr * sin(-0.66), amp: 0.22, front: 80, width: 46, len: 24),
    // 笔刚在右边刮过，靠右的一组更宽的波
    Wave(cx: CX + pr * 1.02, cy: CY + 18, amp: 0.14, front: 135, width: 40, len: 34),
]
func liquidH(_ x: Float, _ y: Float) -> Float {
    var h = LV
    for w in waves {
        let d = hypot(x - w.cx, y - w.cy)
        let env = exp(-pow((d - w.front) / w.width, 2)) * (w.front / max(d, 20)).squareRoot()
        h += WAMP * w.amp * env * sin(2 * Float.pi * (d - w.front) / w.len + WPH)
    }
    if FLOWR > 0.001 {
        let d = hypot(x - SX, y - SY)
        h += FLOWR * (1.0 * exp(-d / 46) * sin(d / 3.6 - T * 46) + 0.7 * exp(-d / 95) * (vnoise(x * 0.045 + T * 3, y * 0.045 - T * 2) - 0.5) * 2)
        h += FLOWR * 7 * exp(-d * d / 190)
    }
    for q in drops where T > q.t0 {
        let dt = T - q.t0, d = hypot(x - q.x, y - q.y), front = 175 * dt + 6
        if d > front + 40 { continue }
        let u = d / front, ph = 2 * Float.pi * (d - front) / (15 + 26 * (1 - min(u, 1)))
        let env = exp(-pow((d - front * 0.72) / (0.30 * front + 9), 2)) * exp(-1.5 * dt) * smooth(0, 0.05, dt)
        h += 1.15 * q.amp * env * cos(ph) / (1 + front * 0.012)
    }
    h += 0.025 * (fbm(x * 0.03, y * 0.03, 3) - 0.5)
    // 液面贴着瓷壁处往上爬一点（弯月面）
    let ed = poolEdgeDist(x, y)
    let up = smooth(R_BOT - 12, R_BOT + 20, RP)
    h += 2.2 * exp(-ed / 4.5) * up - (1 - up) * 3 * exp(-ed / 7)   // 池底铺开时边缘是圆的
    return h
}

func surfaceH(_ x: Float, _ y: Float) -> Float {
    if SQUARE {
        if inPool(x, y) { return liquidH(x, y) }
        return sqH(x, y) + (inkAllowed(x, y) ? inkH(x, y) : 0)
    }
    let r = hypot(x - CX, y - CY)
    if r < poolR(x, y) { return liquidH(x, y) }
    return porcelainH(r) + (r < R - BEVEL * 0.5 ? inkH(x, y) : 0)
}

func normalAt(_ x: Float, _ y: Float, _ e: Float = 0.6) -> V3 {
    let hx = surfaceH(x + e, y) - surfaceH(x - e, y)
    let hy = surfaceH(x, y + e) - surfaceH(x, y - e)
    // 画布 y 朝下；世界里 y 也朝下，z 朝上，法线 = (-dh/dx, -dh/dy, 1)
    return norm(V3(-hx / (2 * e), -hy / (2 * e), 1))
}

// ---- 光 ----------------------------------------------------------------------

// 主光从左上（左后上方）；方盘正俯视时压得更低，让上、左两面内壁落进阴影、盘沿在墨面上投下影子
nonisolated(unsafe) var L = SQUARE ? norm(V3(-0.62, -0.72, 0.78)) : norm(V3(-0.60, -0.78, 0.80))
let lightCol0 = V3(1.00, 0.965, 0.91) * 1.05     // 暖
nonisolated(unsafe) var lightCol = lightCol0
let LZ0: Float = norm(V3(-0.60, -0.78, 0.80)).z
let skyCol0 = V3(0.80, 0.84, 0.90)               // 天光偏冷
nonisolated(unsafe) var skyCol = skyCol0
let TILT: Float = SQUARE ? 0 : 36 * Float.pi / 180
// 方盘用近一点的相机：透视让四面内壁都露出一点
let CAM_D: Float = SQUARE ? 1900 : 4200
nonisolated(unsafe) var target = SQUARE ? V3(CX, CY, SQ_RIM) : V3(CX, CY + 10, 20)
nonisolated(unsafe) var cam = target + V3(0, sin(TILT), cos(TILT)) * CAM_D
nonisolated(unsafe) var fwd = norm(target - cam)
nonisolated(unsafe) var right = SQUARE ? V3(1, 0, 0) : norm(cross(V3(0, 0, 1), fwd))
nonisolated(unsafe) var screenUp = SQUARE ? V3(0, -1, 0) : cross(fwd, right)
nonisolated(unsafe) var HALF: Float = (SQUARE ? 512 : 480) / CAM_D
// 窗在观者对面的上方：平静液面的倒影落在墨池靠后的位置，涟漪会把它打碎
let windowDir = SQUARE ? norm(V3(-0.13, -0.12, 1)) : norm(V3(0.10, -0.60, 0.80))

func env(_ d: V3) -> V3 { env0(d) * ENV }
func env0(_ d: V3) -> V3 {
    // 天顶暗、往四周亮（四周是白瓷和明亮的屋子），加一扇窗
    let c = d.z
    var e: V3
    if SQUARE {
        // 正俯视：天顶暗，往四周亮；左上亮右下暗的一层柔光
        e = mix(V3(0.85, 0.83, 0.80), V3(0.035, 0.037, 0.04), smooth(0.82, 0.996, c))
        let g = clamp01(0.5 - (d.x * 0.8 + d.y * 0.9) * 4.5)
        e += V3(0.30, 0.30, 0.31) * g * g * smooth(0.90, 1.0, c)
    } else {
        // 屋子整体偏暗，越近地平线越亮（远处的白墙、桌面）
        e = mix(V3(0.80, 0.78, 0.75), V3(0.035, 0.037, 0.04), smooth(0.12, 0.55, c))
        // 左边亮、右边暗的一层柔光，涟漪稍一倾斜就能映出明暗
        let g = clamp01(0.5 - d.x * 2.2)
        e += V3(0.26, 0.26, 0.27) * g * g * smooth(0.35, 0.8, c)
    }
    // 窗周围的漫射光晕
    let wd = acos(min(1, dot(d, windowDir)))
    e += V3(1.1, 1.08, 1.0) * exp(-pow(wd / 0.05, 2))
    let w = dot(d, windowDir)
    // 窗框是方的：用两个方向的角距离做一个圆角矩形
    let side = norm(V3(1, 0, 0)), up = SQUARE ? norm(V3(0, 1, 0.075)) : norm(V3(0, 0.80, 0.60))
    let a = abs(dot(d - windowDir * w, side)), b = abs(dot(d - windowDir * w, up))
    let win = SQUARE ? (1 - smooth(0.012, 0.027, a)) * (1 - smooth(0.026, 0.050, b)) * 0.40
                     : (1 - smooth(0.012, 0.0145, a)) * (1 - smooth(0.017, 0.0195, b))
    // 窗棂：一横一竖
    let bar: Float = SQUARE ? 1 : 1 - 0.85 * max(1 - smooth(0.0012, 0.0026, abs(dot(d - windowDir * w, side))),
                                                 1 - smooth(0.0012, 0.0026, abs(dot(d - windowDir * w, up))))
    e += V3(14, 14, 13.4) * win * bar * smooth(0.98, 1.0, w)
    return e
}

func softShadow(_ p: V3, k: Float) -> Float {
    let old = RAKE < 0.999 ? softShadow0(p, k: k) : 0
    if RAKE < 0.001 { return old }
    let w: Float = 0.075
    var vis: Float = 1, t: Float = 2.5
    for _ in 0..<64 {
        let q = p + L * t
        vis = min(vis, 0.5 + 0.5 * (q.z - occH(q.x, q.y)) / t / w)
        if vis <= 0 { vis = 0; break }
        t += 3 + t * 0.045
        if q.z > TOP_H + 1 + w * t { break }
    }
    vis = clamp01(vis); vis = vis * vis * (3 - 2 * vis)
    return old + (vis - old) * RAKE
}
func softShadow0(_ p: V3, k: Float) -> Float {
    var res: Float = 1
    var t: Float = 3
    for _ in 0..<56 {
        let q = p + L * t
        let h = occH(q.x, q.y)
        let dz = q.z - h
        if dz < 0 { return 0 }
        res = min(res, k * dz / t)
        t += 4 + t * 0.035
        if q.z > TOP_H + 1 { break }
    }
    return clamp01(res)
}

func ao(_ p: V3, _ n: V3) -> Float {
    // 相对切平面算遮挡：凸面（外缘倒角）不会把自己当成遮挡物
    var occ: Float = 0
    for i in 0..<10 {
        let a = Float(i) / 10 * 2 * Float.pi + 0.3
        for rad in [Float(7), 20, 48] {
            let dx = cos(a) * rad, dy = sin(a) * rad
            let plane = p.z - (n.x * dx + n.y * dy) / max(n.z, 0.2)
            let h = occH(p.x + dx, p.y + dy)
            occ += max(0, (h - max(plane, p.z - rad * 0.3)) / rad) / (1 + rad * 0.02)
        }
    }
    return clamp01(1 - occ / 30 * 1.6)
}

@inline(__always) func fresnel(_ cosT: Float, _ f0: Float) -> Float { f0 + (1 - f0) * pow(1 - cosT, 5) }

// ---- 着色 --------------------------------------------------------------------

let porcelainAlb = hex("#ece8e1")
let inkAlb = V3(0.010, 0.009, 0.009)

func falloff(_ p: V3) -> Float {
    let d = LPOS - p, d0 = LPOS - V3(CX, CY, 40)
    let f = pow(dot(d0, d0) / dot(d, d), 1.15)
    return 1 + (min(f, 1.55) - 1) * RAKE
}
// 柔光箱在釉面、墨面里的倒影
func softbox(_ d: V3) -> Float {
    let c = dot(d, L); if c <= 0 { return 0 }
    let sx = norm(cross(V3(0, 0, 1), L)), sy = cross(L, sx)
    let a = abs(dot(d, sx)), b = abs(dot(d, sy))
    return (1 - smooth(0.26, 0.40, a)) * (1 - smooth(0.13, 0.24, b))
}
func shade(_ x: Float, _ y: Float) -> V3 {
    let h = surfaceH(x, y)
    let p = V3(x, y, h)
    var n = normalAt(x, y)
    let lightCol = lightCol * falloff(p)
    let v = norm(cam - p)
    let ndv = max(0.001, dot(n, v))
    let hv = norm(L + v)

    if RAKE > 0.001 && !inPool(x, y) {
        // 侧光下才看得出来的纸纤维和釉面起伏
        let g = onGround(x, y), e: Float = 1.2, am: Float = (g ? 0.62 : 0.07) * RAKE
        func b(_ x: Float, _ y: Float) -> Float { g ? 0.65 * fbm(x * 0.05, y * 0.16, 4) * 3 + 0.5 * vnoise(x * 0.45, y * 0.45) : 6 * fbm(x * 0.03, y * 0.03, 2) }
        n = norm(n + V3(b(x - e, y) - b(x + e, y), b(x, y - e) - b(x, y + e), 0) * am / (2 * e))
    }
    let ndl = max(0, dot(n, L))
    if onGround(x, y) {
        // 宣纸：受砚台的投影，近处有接触暗
        let sh = softShadow(p + V3(0, 0, 0.5), k: 1.3) * objShadow(p)
        // 接触暗是渐变的，不要一道死黑的线
        let a = 0.45 + 0.55 * ao(p, n)
        let tex = V3(paper.sample(x, y, 0, mirror: true), paper.sample(x, y, 1, mirror: true), paper.sample(x, y, 2, mirror: true))
        let lit = 0.50 * a * skyCol / skyCol0.max() + 0.52 * sh * lightCol * ndl / LZ0
        return tex * lit / 0.86   // 纸不吃曝光压暗，保持原来的纸色
    }

    let refl = reflect(-v, n)
    let sh = softShadow(p + n * 2.5, k: 9) * objShadow(p + n * 2.5)
    let sb = softbox(refl) * RAKE * (0.15 + 0.85 * sh), ph = 1 - 0.85 * RAKE
    // 外侧壁朝外，环境光基本只被桌面挡一点
    let a = onOuterSide(x, y) ? max(ao(p, n), 0.62) : ao(p, n)
    // 桌面（宣纸）反上来的光，照亮朝外、朝下的坡面
    let bounce = V3(0.95, 0.92, 0.86) * 0.22 * AMB * clamp01(1 - n.z) * (0.6 + 0.4 * clamp01(-dot(V3(n.x, n.y, 0), V3(L.x, L.y, 0)) * 3))

    if inPool(x, y) {
        // 墨池：几乎全靠反射。液面被瓷沿遮住的一侧，反射里看到的是背光的内壁，所以更暗
        let F = fresnel(ndv, 0.045)
        var e = env(refl), blk: Float = 1
        if OBJ, let (t, id) = objMarch(p + n * 1.5 + refl * 1.5, refl, 900, 28) { e = objShade(p + n * 1.5 + refl * (t + 1.5), refl, id); blk = 0 }
        let rim = smooth(26, 0, poolEdgeDist(x, y))     // 靠边处能映出一圈亮的瓷壁
        var c = inkAlb * (0.35 * a + 0.8 * ndl * sh)
        c += e * F * (0.45 + 0.55 * sh) * a
        c += V3(0.62, 0.60, 0.57) * AMB * rim * 0.035 * (0.3 + 0.7 * sh)
        c += lightCol * sb * F * 5 * blk
        c += lightCol * pow(max(0, dot(n, hv)), 900) * 2.2 * ph * sh
        return c
    }

    // 瓷：釉下有极淡的斑驳
    var alb = porcelainAlb * (1 - 0.035 * (fbm(x * 0.018, y * 0.018) - 0.5) - 0.02 * (fbm(x * 0.2, y * 0.2, 2) - 0.5))
    // 釉在内壁下半段积得厚，透出一点青白
    alb = mix(alb, hex("#d3e3dc"), glazePool(x, y) * 0.55)

    let F = fresnel(ndv, 0.04)
    var c = alb * (0.42 * a * skyCol + 0.74 * ndl * sh * lightCol + bounce)
    let envClamped = pointwiseMin(env(refl), V3(repeating: 0.9))
    c += envClamped * (F * 0.55 * a)
    c += lightCol * pow(max(0, dot(n, hv)), 140) * 0.30 * ph * sh
    c += lightCol * pow(max(0, dot(n, hv)), 16) * 0.10 * ph * sh       // 大面积的柔和釉光
    c += lightCol * pow(max(0, dot(n, hv)), 70) * 0.35 * ph * sh       // 拱起的瓷沿上一条亮带

    c += lightCol * sb * F * 3.2
    // 砚堂：不上釉，哑光、有颗粒，被墨染得发灰；靠近墨池边还是湿的
    var wet: Float = 0
    if SQUARE {
        let bis = sqBiscuit(x, y)
        if bis > 0 {
            let grain = fbm(x * 0.35, y * 0.35, 3)
            let stainN = fbm(x * 0.009 + 7, y * 0.014, 5)
            let above = sqH(x, y) - SQ_LIQ
            // 研墨留下的墨渍：离墨池越远越淡，带一点打圈的纹理
            let ring = 0.5 + 0.5 * sin(hypot(x - 520, y - 690) * 0.07 + 9 * fbm(x * 0.008, y * 0.008))
            let swirl = smooth(300, 120, hypot((x - 520) * 0.85, y - 690))   // 研墨打圈的地方墨渍最重
            let stain = clamp01((0.85 - above / 40) * 0.8 + 0.35 * swirl + 0.55 * (stainN - 0.5) + 0.07 * (ring - 0.5) * swirl) * bis
            var balb = mix(hex("#ddd7cc") * (0.92 + 0.12 * grain), hex("#3a3633"), stain * 0.75)
            balb = mix(alb, balb, bis)
            var cb = balb * (0.42 * a * skyCol + 0.74 * ndl * sh * lightCol + bounce)
            cb += lightCol * pow(max(0, dot(n, hv)), 8) * 0.03 * sh
            c = mix(c, cb, bis)
            wet = clamp01(1.2 - above / 4 + 0.6 * (stainN - 0.5)) * bis
        }
    }
    if wet > 0.01 {
        let Fi = fresnel(ndv, 0.05)
        var ci = inkAlb * (0.4 * a + 0.8 * ndl * sh)
        ci += env(refl) * Fi * 0.6 * a
        ci += lightCol * pow(max(0, dot(n, hv)), 500) * 2.5 * sh
        c = mix(c, ci, wet)
    }

    // 墨膜：黑、亮，边缘的坡面会吃光
    let m = inkFilm(x, y)
    if m > 0.002 {
        let Fi = fresnel(ndv, 0.05)
        // 柔光箱倒影用更平滑的法线, 否则细丝纹会闪
        let nI = RAKE > 0.001 ? normalAt(x, y, 5) : n
        let sbI = RAKE > 0.001 ? softbox(reflect(-v, nI)) * RAKE * (0.15 + 0.85 * sh) : 0, FiI = fresnel(max(0.001, dot(nI, v)), 0.05)
        var ci = inkAlb * (0.4 * a + 0.8 * ndl * sh)
        ci += env(refl) * Fi * 0.30 * a
        ci += lightCol * pow(max(0, dot(n, hv)), 600) * 3.0 * ph * sh
        ci += lightCol * pow(max(0, dot(n, hv)), 60) * 0.10 * ph * sh
        ci += lightCol * sbI * FiI * 4.5
        c = mix(c, ci, min(1, m * 1.05))
    }
    return c
}

// ---- 渲染 --------------------------------------------------------------------

func tonemap(_ c: Float) -> Float {
    let x = max(0, c) * 0.86
    let t = x < 0.82 ? x : 0.82 + 0.18 * tanh((x - 0.82) / 0.18)
    // 线性 → sRGB
    return t <= 0.0031308 ? 12.92 * t : 1.055 * pow(t, 1 / 2.4) - 0.055
}
// 沿视线步进，找到第一次落到高度场下面的位置，再二分细化
func trace(_ dir: V3, _ cam: V3) -> V3 {
    let top = TOP_H + 12
    var t = (cam.z - top) / -dir.z
    var prev = t
    let tMax = cam.z / -dir.z + 1
    while t < tMax {
        let p = cam + dir * t
        let dz = p.z - surfaceH(p.x, p.y)
        if dz < 0 { break }
        prev = t
        t += max(0.35, min(dz * 0.45, 12))
    }
    var lo = prev, hi = min(t, tMax)
    for _ in 0..<14 {
        let m = (lo + hi) / 2
        let p = cam + dir * m
        if p.z - surfaceH(p.x, p.y) < 0 { hi = m } else { lo = m }
    }
    return cam + dir * hi
}


func setFrame(_ t: Float) {
    T = t
    let sw = ez(0.0, 4.0, t) * 0.5 + eo(0.0, 4.2, t, 2.2) * 0.5
    let az = Float(-0.15) + (atan2(Float(-0.78), Float(-0.60)) + 0.15) * sw
    let el = 0.20 + (asin(LZ0) - 0.20) * ez(0.6, 4.2, t)
    L = norm(V3(cos(el) * cos(az), cos(el) * sin(az), sin(el)))
    RAKE = 1 - ez(2.4, 4.6, t)
    LPOS = V3(CX, CY, 30) + L * 900
    KEY = ez(0.05, 1.45, t) * (1 + 0.42 * (1 - ez(1.0, 3.8, t)))
    AMB = 0.012 + 0.988 * ez(1.5, 4.5, t)
    ENV = 0.02 + 0.98 * ez(0.6, 4.0, t)
    lightCol = mix(V3(1.10, 0.97, 0.83), lightCol0, ez(1.0, 4.0, t)) * KEY
    skyCol = skyCol0 * AMB
    let tH: Float = 1.16                                      // 墨头触底
    if t < tH { RP = -1; LV = WALL_BOTTOM } else {
        let a = R_BOT * 0.93 * pow(clamp01((t - tH) / 0.42), 0.55)                      // 铺满池底
        let b = (R_POOL - R_BOT * 0.93) * (0.45 * ez(1.40, 2.62, t) + 0.55 * eo(1.45, 2.62, t, 1.7))
        RP = a + b; LV = wallH(RP) + 3 * (1 - smooth(R_BOT * 0.9, R_POOL, RP))
        if t > 2.62 { RP = R_POOL; LV = LIQ }
    }
    WOB = 0.42 * (1 - ez(1.2, 1.75, t))
    // 墨流: 头先落下, 收的时候尾巴变细再断
    ZBOT = t < tH ? WALL_BOTTOM + 5200 * (tH - t) + 5000 * (tH - t) * (tH - t) : -50
    let tE: Float = 2.22
    ZTOP = t < tE ? 5000 : LV + 1500 - 3000 * (t - tE) - 7000 * (t - tE) * (t - tE)
    STREAM = t > 0.80 && ZTOP > LV + 4
    FLOW = STREAM ? 1 - 0.62 * ez(1.95, 2.36, t) : 0
    if t < tH { FLOW = 1 }
    let ripFlow = t < tH ? 0 : FLOW * smooth(tH, tH + 0.12, t) * (STREAM ? 1 : 0)
    FLOWR = max(ripFlow, 0.38 * exp(-(t - 2.40) * 7) * (t > 2.36 ? 1 : 0))
    // 毛笔: 入镜 → 按下 → 沿砚沿扫过 → 提笔
    let q = 0.55 * smooth(2.93, 3.92, t) + 0.45 * ez(2.86, 3.86, t)
    let th = Float(-1.30) + 2.72 * q
    let press = smooth(2.86, 3.04, t) * (1 - 0.86 * smooth(0.60, 1.42, th))
    let inn = 1 - eo(2.42, 2.94, t, 2.6), out = pow(clamp01((t - 3.80) / 0.62), 2.1)
    let tan = V3(-sin(th), cos(th), 0)
    BD = norm(V3(0.36 + 0.10 * sin(th), -0.34 + 0.10 * q, 0.86))
    let C = V3(CX + 0.865 * R * cos(th), CY + 0.865 * R * sin(th), RIM + 4) + V3(0, 0, 1) * (12 * (1 - press)) + BD * (inn * 1150 + out * 1500) + tan * out * 60
    let root = C + BD * (150 - 26 * press) + tan * (22 * press), tip = C - tan * (50 * press) + V3(0, 0, 1 + 3 * press), ctl = C + BD * (40 + 6 * press) + tan * 14 * press
    BROOT = root - BD * 3
    let rad: [Float] = [1.0, 8 + 15 * press, 18 + 20 * press, 27 + 13 * press, 33 + 3 * press, 30, 26]
    for i in 0..<7 { let u = Float(i) / 6; HP[i] = tip * ((1 - u) * (1 - u)) + ctl * (2 * u * (1 - u)) + root * (u * u); HR[i] = rad[i] }
    for i in 0..<5 { HP[i].z = max(HP[i].z, C.z + HR[i] * (0.30 + 0.70 * (1 - press)) * (i == 0 ? 0.3 : 1)) }
    BRUSH = t > 2.42 && t < 4.42
    OBJ = STREAM || BRUSH
    BRA = t < 2.90 ? -9 : (t > 4.0 ? 9 : th + 0.05 - 0.12 * (1 - smooth(2.90, 3.10, t)))
    WAMP = ez(3.0, 4.3, t)
    WPH = -7 * (1 - eo(2.6, 5.1, t, 2.2))
    let ca = 0.5 * ez(-1.2, 4.6, t) + 0.5 * eo(-0.6, 4.7, t, 2.4)
    let c0 = 0.5 * ez(-1.2, 4.6, 0) + 0.5 * eo(-0.6, 4.7, 0, 2.4), cc = (ca - c0) / (1 - c0)
    let tilt = (58 - 22 * cc) * Float.pi / 180, yaw = -0.42 * (1 - cc), dist: Float = 4200
    target = V3(CX + 40 * (1 - cc), CY + 10 + 30 * (1 - cc), 20)
    cam = target + V3(sin(yaw) * sin(tilt), cos(yaw) * sin(tilt), cos(tilt)) * dist
    fwd = norm(target - cam); right = norm(cross(V3(0, 0, 1), fwd)); screenUp = cross(fwd, right)
    HALF = (480 - 215 * (1 - cc)) / dist
    LENS = 34 * (1 - ez(4.1, 4.6, t)) + 116 * (1 - ez(0.7, 2.5, t))
    FOC = dist - 150 * (1 - ez(0.6, 2.9, t))      // 焦点先在前沿, 慢慢移到墨池
}
@inline(__always) func smin(_ a: Float, _ b: Float, _ k: Float) -> Float { let h = max(k - abs(a - b), 0) / k; return min(a, b) - h * h * k * 0.25 }
func streamD(_ p: V3) -> Float {
    let hz = p.z - LV
    let wob = min(hz, 200) * 0.006
    let cx = SX + wob * sin(p.z * 0.021 + T * 24), cy = SY + wob * cos(p.z * 0.017 + T * 19)
    var rad = 5.6 + 2.6 * smooth(40, 520, hz) + 0.5 * sin(p.z * 0.06 + T * 40)
    rad *= 0.35 + 0.65 * FLOW
    rad += 7 * exp(-max(hz, 0) / 5.5) * FLOW
    let d = hypot(p.x - cx, p.y - cy) - rad
    let cap = max(ZBOT - p.z, p.z - ZTOP)
    return (cap > 0 ? hypot(max(d + rad, 0), cap) - rad * 0.9 : d) * 0.8
}
func hairD(_ p: V3) -> Float {
    var d: Float = 1e9
    for i in 0..<6 {
        let a = HP[i], b = HP[i + 1], ab = b - a, h = clamp01(dot(p - a, ab) / max(dot(ab, ab), 1e-3))
        let q = p - a - ab * h
        d = smin(d, dot(q, q).squareRoot() - (HR[i] + (HR[i + 1] - HR[i]) * h), 5)
    }
    return d
}
func handleD(_ p: V3) -> (Float, Float) {       // 距离, 沿笔杆的位置
    let q = p - BROOT, u = dot(q, BD), e = q - BD * u, rr = dot(e, e).squareRoot()
    // 笔斗(深色牛角) → 竹竿
    let rad: Float = u < 46 ? 28.5 - 6 * smooth(20, 46, u) + 1.2 * exp(-pow((u - 4) / 4, 2)) : 18.5 + 0.9 * exp(-pow((u - 262) / 5, 2)) - 0.5 * smooth(46, 700, u)
    let dz = max(-u, u - 1500)
    let d = rr - rad
    return ((dz > 0 ? hypot(max(d, 0), dz) : d) * 0.85, u)
}
func objD(_ p: V3) -> (Float, Int) {
    var d: Float = 1e9, id = 0
    if STREAM { d = streamD(p); id = 1 }
    if BRUSH {
        let h = hairD(p); if h < d { d = h; id = 2 }
        let k = handleD(p).0; if k < d { d = k; id = 3 }
    }
    return (d, id)
}
func objMarch(_ o: V3, _ dir: V3, _ tMax: Float, _ steps: Int) -> (Float, Int)? {
    var t: Float = 0
    for _ in 0..<steps {
        let (d, id) = objD(o + dir * t)
        if d < 0.12 { return (t, id) }
        t += d
        if t > tMax { return nil }
    }
    return nil
}
func objShadow(_ p: V3) -> Float {
    if !OBJ { return 1 }
    var vis: Float = 1, t: Float = 3
    for _ in 0..<44 {
        let q = p + L * t, d = objD(q).0
        vis = min(vis, 0.5 + 0.5 * d / (t * 0.075 + 0.8))
        if vis <= 0 { return 0 }
        t += max(2.5, d * 0.8)
        if q.z > 1100 || t > 1500 { break }
    }
    vis = clamp01(vis); return vis * vis * (3 - 2 * vis)
}
func objShade(_ p: V3, _ dir: V3, _ id: Int) -> V3 {
    let e: Float = 0.5, d0 = objD(p).0
    var n = norm(V3(objD(p + V3(e, 0, 0)).0 - d0, objD(p + V3(0, e, 0)).0 - d0, objD(p + V3(0, 0, e)).0 - d0))
    let v = -dir, lc = lightCol * falloff(p)
    let below = softShadow0h(p + n * 3)
    if id == 1 {
        let ndv = max(0.001, dot(n, v)), F = fresnel(ndv, 0.045), rf = reflect(dir, n)
        var c = inkAlb * (0.35 * AMB + 0.8 * max(0, dot(n, L)) * lightCol)
        c += env(rf) * F * 0.55 + lc * softbox(rf) * F * 5 * below
        return c + V3(0.6, 0.58, 0.55) * F * 0.25 * AMB
    }
    var alb = V3(0, 0, 0), gl: Float = 0, f0: Float = 0.04
    if id == 2 {
        // 笔毛: 顺着毛的细丝; 下段吸饱了墨, 根部还看得出狼毫的褐色
        let u = dot(p - BROOT, BD), side = norm(cross(BD, V3(0.3, 0.9, 0.1))), oth = cross(BD, side), q = p - BROOT
        let an = atan2(dot(q, side), dot(q, oth))
        let fib = vnoise(an * 26 + 60, u * 0.02) * 0.65 + vnoise(an * 60 + 90, u * 0.03) * 0.35
        n = norm(n + (side * cos(an) - oth * sin(an)) * (fib - 0.5) * 0.55)
        let wet = smooth(-14, -52, u + 16 * (fib - 0.5))
        alb = mix(V3(0.30, 0.165, 0.075) * (0.55 + 0.75 * fib), V3(0.012, 0.011, 0.011), wet); gl = 0.35 + 0.5 * wet
    } else {
        let u = handleD(p).1
        if u < 46 { alb = V3(0.022, 0.016, 0.013); gl = 0.9 }
        else {
            let g = fbm(u * 0.012, (p.x + p.y) * 0.25, 3)
            alb = mix(V3(0.50, 0.30, 0.13), V3(0.36, 0.19, 0.075), g) * (1 - 0.35 * exp(-pow((u - 262) / 3, 2))); gl = 0.6
        }
    }
    let ndl = max(0, dot(n, L)), ndv = max(0.001, dot(n, v)), F = fresnel(ndv, f0), rf = reflect(dir, n)
    f0 = 0
    var c = alb * (0.42 * skyCol * (0.55 + 0.45 * n.z) + 0.80 * ndl * below * lc + V3(0.95, 0.92, 0.86) * 0.16 * AMB * clamp01(-n.z + 0.4))
    c += pointwiseMin(env(rf), V3(repeating: 0.9)) * F * (id == 2 ? 0.10 : 0.22) * gl + lc * softbox(rf) * F * (id == 2 ? 1.5 : 3.2) * gl * below
    return c
}
func softShadow0h(_ p: V3) -> Float {          // 只看砚台的遮挡
    if p.z > TOP_H + 30 { return 1 }
    var vis: Float = 1, t: Float = 3
    for _ in 0..<30 { let q = p + L * t; vis = min(vis, 0.5 + 0.5 * (q.z - occH(q.x, q.y)) / (t * 0.075)); if vis <= 0 { return 0 }; t += 4 + t * 0.06; if q.z > TOP_H + 1 { break } }
    return clamp01(vis)
}
func dropHit(_ dir: V3, _ cam: V3) -> V3? {
    for q in drops {
        let z = dropZ(q); if z < -900 { continue }
        let c = V3(q.x, q.y, z), oc = cam - c, st: Float = 1.25
        let k = V3(1, 1, 1 / st), o2 = oc * k, d2 = dir * k
        let A = dot(d2, d2), B = dot(o2, d2), C = dot(o2, o2) - q.r * q.r, D = B * B - A * C
        if D <= 0 { continue }
        let p = cam + dir * ((-B - D.squareRoot()) / A), n = norm((p - c) * k * k), v = -dir, hv = norm(L + v)
        var c3 = inkAlb + env(reflect(-v, n)) * fresnel(max(0.001, dot(n, v)), 0.04) * 0.18
        c3 += lightCol * pow(max(0, dot(n, hv)), 160) * 0.9
        c3 += lightCol * pow(1 - max(0, dot(n, v)), 3) * 0.05 * max(0, dot(n, L))
        return c3
    }
    return nil
}
_ = (paper.n, mask.n, windowDir)

let acc = UnsafeMutablePointer<Float>.allocate(capacity: N * N * 3)
let out16 = UnsafeMutablePointer<UInt16>.allocate(capacity: N * N * 3)
nonisolated(unsafe) let A = acc, O = out16
let SPP = Int(args[5])!
for a in args[6...] {
    let f = Int(a)!, t0 = Float(f) / 60, spp = t0 > 4.65 ? 4 : (t0 > 4.45 ? 8 : (t0 > 1.9 ? 10 : SPP))
    acc.initialize(repeating: 0, count: N * N * 3)
    for s in 0..<spp {
        setFrame(t0 + (t0 > 4.65 ? 0 : (Float(s) + 0.5) / Float(spp) - 0.5) * 0.0083)
        let ox: Float, oy: Float
        if spp == 4 { ox = s & 1 == 0 ? 0.25 : 0.75; oy = s < 2 ? 0.25 : 0.75 }
        else { ox = (0.5 + Float(s) * 0.7548777).truncatingRemainder(dividingBy: 1); oy = (0.5 + Float(s) * 0.5698403).truncatingRemainder(dividingBy: 1) }
        DispatchQueue.concurrentPerform(iterations: N) { j in
            for i in 0..<N {
                let u = (Float(i) + ox) / Float(N) * 2 - 1, v = 1 - (Float(j) + oy) / Float(N) * 2
                var dir = norm(fwd + right * (u * HALF) + screenUp * (v * HALF)), org = cam
                if LENS > 0.5 {
                    // 交错梯度噪声: 相邻像素错开, 颗粒细
                    let g = (52.9829189 * (0.06711056 * Float(i) + 0.00583715 * Float(j)).truncatingRemainder(dividingBy: 1)).truncatingRemainder(dividingBy: 1)
                    let rr = ((Float(s) + 0.5) / Float(spp)).squareRoot() * LENS, th = (Float(s) * 2.3999632 + g * 2 * Float.pi)
                    let fp = cam + dir * (FOC / dot(dir, fwd))
                    org = cam + (right * cos(th) + screenUp * sin(th)) * rr
                    dir = norm(fp - org)
                }
                let c: V3
                do {
                    let h = trace(dir, org)
                    var hit: V3? = nil
                    if OBJ {
                        let st = max(0, (org.z - 1500) / -dir.z), th = (org.z - h.z) / -dir.z
                        if let (t, id) = objMarch(org + dir * st, dir, th - st, 90) { hit = objShade(org + dir * (st + t), dir, id) }
                    }
                    c = hit ?? dropHit(dir, org) ?? shade(h.x, h.y)
                }
                let k = (j * N + i) * 3
                if spp == 4 { A[k] += tonemap(c.x); A[k + 1] += tonemap(c.y); A[k + 2] += tonemap(c.z) }
                else { let m = pointwiseMin(c, V3(repeating: 3)); A[k] += m.x; A[k + 1] += m.y; A[k + 2] += m.z }
            }
        }
    }
    for k in 0..<(N * N * 3) { let v = acc[k] / Float(spp); O[k] = UInt16(clamp01(spp == 4 ? v : tonemap(v)) * 65535 + 0.5) }
    try! Data(bytes: out16, count: N * N * 6).write(to: URL(fileURLWithPath: String(format: "%@/%03d.rgb", args[3], f)))
}
