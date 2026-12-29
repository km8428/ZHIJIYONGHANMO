// The new-sheet effect: the old sheet torn off by its top left corner, over the new one.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// How far `p` is outside a sheet of `size`; less than nothing inside it.
static float outside(float2 p, float2 size) {
    float2 d = abs(p - size * 0.5) - size * 0.5;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

/// The place on the sheet that lies face down over `p`, `x` past the crease (before it, less
/// than nothing), once it has gone over a cylinder of radius `r`.
static float2 turnedOver(float2 p, float x, float2 dir, float r) {
    if (x > 0.0) return p - dir * (2.0 * x + M_PI_F * r);
    return p + dir * (-x - r * (M_PI_F - asin(clamp(-x / r, 0.0, 1.0))));
}

/// `sheet` is where the old sheet lay (x, y, width, height) and `page` its picture. The crease
/// runs square to `dir`, `fold` from the top left corner; what is past it still lies flat, what
/// is before it has gone up round a cylinder of radius `r` and lies back, face down, on the rest.
/// Seen from straight above. Clear where the new sheet and the desk show.
[[ stitchable ]] half4 sheetTurn(float2 position, half4 color, float4 sheet, float2 dir, float fold, float r,
                                 float3 tint, texture2d<half> page) {
    constexpr sampler linear(address::clamp_to_edge, filter::linear);
    float2 size = sheet.zw, p = position - sheet.xy;
    float x = dot(p, dir) - fold;
    half4 seen = half4(0.0);

    if (x > -r - 1.0) {
        // Its back, the writing showing through a little, as it does on thin paper.
        float2 q = turnedOver(p, x, dir, r);
        float on = saturate(0.5 - outside(q, size)) * saturate(x + r + 0.5);
        if (on > 0.0) {
            half4 c = page.sample(linear, q / size);
            // Light on the bend shows on dark paper too, where shading it alone would not.
            float light, glint = 0.03;
            if (x > 0.0) {
                light = 0.93 + 0.05 * (1.0 - exp(-x / (r * 1.5)));
            } else {
                float angle = asin(clamp(-x / r, 0.0, 1.0));
                light = 0.68 + 0.25 * cos(angle) + 0.12 * exp(-pow((angle - 0.7) * 3.0, 2.0));
                glint = 0.03 + 0.17 * exp(-pow((angle - 0.6) * 2.6, 2.0));
            }
            glint *= 1.0 - dot(tint, float3(0.3, 0.59, 0.11));
            half3 back = mix(half3(tint), c.rgb / max(c.a, 0.01h), 0.2h) * half(light) + half(glint);
            seen = half4(back, 1.0) * c.a * half(on);
        }
        // Under that, its face where it turns up off the desk.
        if (x <= 0.0 && seen.a < 1.0) {
            float angle = asin(clamp(-x / r, 0.0, 1.0));
            float2 low = p + dir * (-x - r * angle);
            float face = saturate(0.5 - outside(low, size)) * saturate(x + r + 0.5);
            half4 c = page.sample(linear, low / size);
            c.rgb *= half(1.0 - 0.45 * angle / (M_PI_F * 0.5));
            seen += c * half(face) * (1.0h - seen.a);
        }
    }

    // The shade of what is up, thrown down and to the right by the light from the top left.
    float2 s = p - r * float2(0.3, 0.5);
    float sx = dot(s, dir) - fold;
    float blur = r * 0.9 + 1.0;
    float over = smoothstep(blur, -blur, outside(turnedOver(s, max(sx, -r), dir, r), size));
    over *= 1.0 - smoothstep(0.0, blur * 1.6, -sx - r);
    seen.a += half(0.3 * over * saturate(fold / 12.0)) * (1.0h - seen.a);

    // What has not come up yet.
    if (x > 0.0) {
        half4 c = page.sample(linear, p / size) * half(saturate(0.5 - outside(p, size)));
        seen += c * (1.0h - seen.a);
    }
    return seen;
}

// A ripple crossing the Pro card in Settings, as on still ink touched at `origin`: the card
// is seen through the moving surface, lighter on the near face of each ring and darker on
// the far one. `t` is seconds since the touch.
[[ stitchable ]] half4 inkRipple(float2 pos, SwiftUI::Layer layer, float2 size, float2 origin, float t,
                                 float amplitude, float frequency, float decay, float speed) {
    float2 d = pos - origin;
    float dist = length(d);
    // The ring reaches a point later the further out it is, then rings down there.
    float local = max(0.0, t - dist / speed);
    float amount = amplitude * sin(frequency * local) * exp(-decay * local);
    float2 n = dist > 0.001 ? d / dist : float2(0.0);
    // Never past the card's own edge, where there is nothing to see.
    float2 at = clamp(pos + amount * n, float2(0.5), size - 0.5);
    half4 c = layer.sample(at);
    c.rgb += half(0.22 * amount / max(amplitude, 0.001)) * c.a;
    return c;
}
