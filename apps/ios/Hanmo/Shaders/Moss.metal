#include <metal_stdlib>
using namespace metal;

// 特效：青苔. Tufts of moss, each a picture out of `MossAtlas` standing on the edge of a stroke.
// A layer of its own over the finished picture, as the snow is.

struct MossU {
    float4 rect;   // the sheet in target pixels: origin, size
    float4 view;   // target size, opacity, 1 for the shadows
    float4 sheet;  // sheet size in sheet pixels, snow on the moss 0…1, seconds
};

// Layout must match `MossLayer.Blade`.
struct Blade {
    float4 a;   // foot x, y, width of the tile (sheet pixels), how far it has grown 0…1
    float4 b;   // tile, lean (radians), mirrored −1 / 1, opacity
    float4 c;   // tint
};

struct BladeV {
    float4 pos [[position]];
    float2 uv;
    float up;
    float3 tint [[flat]];
    float alpha [[flat]];
};

constant float2 MOSS_TILES = float2(4.0, 4.0);
// How far up a tile the tuft stands, see design/moss/render.py.
constant float MOSS_FOOT = 0.3;

vertex BladeV moss_vert(uint vid [[vertex_id]], uint iid [[instance_id]],
                        const device Blade *blades [[buffer(0)]], constant MossU &u [[buffer(1)]]) {
    Blade s = blades[iid];
    float2 corner = float2(vid & 1, vid >> 1);
    float grown = s.a.w;
    // It spreads before it stands up.
    float2 q = float2((corner.x - 0.5) * s.b.z, corner.y - (1.0 - MOSS_FOOT)) * s.a.z
             * float2(0.25 + 0.75 * sqrt(grown), 0.12 + 0.88 * grown);
    float c = cos(s.b.y), n = sin(s.b.y);
    q = float2(q.x * c - q.y * n, q.x * n + q.y * c);
    // The shadow falls down and to the right, a little way off.
    if (u.view.w > 0.5) q += float2(0.035, 0.06) * s.a.z * grown;
    float2 p = u.rect.xy + (s.a.xy + q) * u.rect.zw / u.sheet.xy;
    float tile = s.b.x;
    BladeV o;
    o.pos = float4(p.x / u.view.x * 2.0 - 1.0, 1.0 - p.y / u.view.y * 2.0, 0.0, 1.0);
    o.uv = (float2(fmod(tile, MOSS_TILES.x), floor(tile / MOSS_TILES.x)) + corner) / MOSS_TILES;
    o.up = corner.y;
    o.tint = s.c.rgb;
    o.alpha = s.b.w * smoothstep(0.0, 0.12, grown) * u.view.z;
    return o;
}

fragment float4 moss_frag(BladeV in [[stage_in]], texture2d<float> atlas [[texture(0)]], sampler smp [[sampler(0)]],
                          constant MossU &u [[buffer(1)]]) {
    // Premultiplied. A little sharper than the smaller pictures of it are: moss is all edges.
    float4 c = atlas.sample(smp, in.uv, bias(-0.6));
    float3 col = min(c.rgb * in.tint, c.a);
    float frost = u.sheet.z;
    if (frost > 0.0 && c.a > 0.01) {
        // A dusting of snow: on what has open sky just over it, and on the tips of the leaves
        // towards the top, which are the light ones. The green goes on showing through.
        float over = atlas.sample(smp, in.uv - float2(0.0, 0.028 / MOSS_TILES.y), bias(0.5)).a;
        float light = dot(c.rgb / c.a, float3(0.3, 0.6, 0.1));
        float tips = smoothstep(0.34, 0.62, light + 0.12 * (1.0 - in.up)) * smoothstep(0.86, 0.5, in.up);
        // Flowers, the last row, hold only a little: they keep their colours.
        float holds = in.uv.y > (MOSS_TILES.y - 1.0) / MOSS_TILES.y ? 0.3 : 1.0;
        float lies = frost * holds * saturate(0.72 * (1.0 - smoothstep(0.3, 0.9, over)) + 0.46 * tips);
        col = mix(col, mix(float3(0.78, 0.85, 0.95), float3(1.0), saturate(light * 1.6)) * c.a, lies);
    }
    return float4(col, c.a) * in.alpha;
}

fragment float4 moss_shadow_frag(BladeV in [[stage_in]], texture2d<float> atlas [[texture(0)]], sampler smp [[sampler(0)]]) {
    return float4(0.0, 0.0, 0.0, atlas.sample(smp, in.uv, bias(2.0)).a * 0.1 * in.alpha);
}

// 露珠. A drop of clear water: it takes no colour of its own, but bends what is behind it, dark
// where the light comes in and bright where it gathers on the far side, with the window in it.
struct DewV {
    float4 pos [[position]];
    float2 q;
    float px;
    float alpha [[flat]];
    float seed [[flat]];
};

constant float DEW_REACH = 3.0;

vertex DewV dew_vert(uint vid [[vertex_id]], uint iid [[instance_id]],
                     const device Blade *blades [[buffer(0)]], constant MossU &u [[buffer(1)]]) {
    Blade s = blades[iid];
    float2 q = (float2(vid & 1, vid >> 1) * 2.0 - 1.0) * DEW_REACH;
    float k = u.rect.z / u.sheet.x;
    // Never too small to be told for a drop.
    float r = max(s.a.z * k, 1.6) * (0.35 + 0.65 * s.a.w);
    float2 p = u.rect.xy + s.a.xy * k + q * r;
    DewV o;
    o.pos = float4(p.x / u.view.x * 2.0 - 1.0, 1.0 - p.y / u.view.y * 2.0, 0.0, 1.0);
    o.q = q;
    o.px = 1.0 / r;
    // Snow hides most of it.
    o.alpha = s.a.w * u.view.z * (1.0 - 0.75 * u.sheet.z);
    o.seed = s.b.x;
    return o;
}

fragment float4 dew_frag(DewV in [[stage_in]], constant MossU &u [[buffer(1)]]) {
    // A little heavier below.
    float2 q = in.q * float2(1.0, in.q.y < 0.0 ? 1.1 : 0.97);
    float r = length(q);
    float2 light = normalize(float2(-0.6, -0.8));
    float a = 1.0 - smoothstep(1.0 - in.px, 1.0 + in.px, r);
    float along = dot(q, light);
    float rim = smoothstep(0.55, 1.0, r);

    // What is behind, upside down: paler below, where the sky is.
    float3 col = mix(float3(0.10, 0.34, 0.14), float3(0.72, 0.95, 0.70), smoothstep(0.55, -0.85, along));
    float body = 0.10 + 0.46 * rim * rim;
    // The light gathered on the far side.
    float pool = smoothstep(0.15, 0.85, -along) * (1.0 - smoothstep(0.82, 1.0, r));
    col = mix(col, float3(0.97, 1.0, 0.92), pool * 0.85);
    body = max(body, 0.62 * pool);
    // The window, small and sharp, and the sky along the lower rim.
    float window = 1.0 - smoothstep(0.25 - in.px, 0.25 + in.px, length((q - light * 0.48) * float2(1.0, 1.25)));
    float line = smoothstep(0.80, 0.90, r) * (1.0 - smoothstep(0.92, 1.0, r)) * smoothstep(0.3, 0.9, -along);
    float shine = saturate(window + 0.6 * line);
    col = mix(col, float3(1.0), shine);
    body = max(body, shine);
    float4 c = float4(col * body, body) * a;

    // Its shadow, down and to the right, with the light it lets through in the middle.
    float sr = length(in.q + light * 0.32);
    float shadow = 0.30 * (1.0 - smoothstep(0.55, 1.35, sr)) * (1.0 - a);
    c.a += shadow;

    // Now and then one catches the sun.
    float t = u.sheet.w;
    float wave = t > 0.0 ? sin(t * (0.55 + 0.5 * in.seed) + in.seed * 57.0) : in.seed * 1.03;
    float glint = smoothstep(0.965, 1.0, wave);
    if (glint > 0.0) {
        float2 g = in.q - light * 0.48;
        float2 d = abs(g);
        float fade = 1.0 - smoothstep(0.6, DEW_REACH - 0.6, length(g));
        float star = exp(-d.x * 14.0) * exp(-d.y * 1.5) + exp(-d.y * 14.0) * exp(-d.x * 1.5) + 0.5 * exp(-dot(g, g) * 3.0);
        float s = saturate(star * fade) * glint;
        c = c * (1.0 - s) + float4(s);
    }
    return c * in.alpha;
}

// 蝴蝶. A wing is a flat picture hinged on the body; raised, it is seen the narrower, and moves up
// the view, which looks at the sheet a little from below.
struct Wing {
    float4 a;   // where the body is (sheet pixels), heading, length of a wing
    float4 b;   // side −1 / 1, or 0 for the body; how far raised (radians); tile; height 0…1
};

struct WingV {
    float4 pos [[position]];
    float2 uv;
    float shade [[flat]];
    float alpha [[flat]];
    float high [[flat]];
};

vertex WingV wing_vert(uint vid [[vertex_id]], uint iid [[instance_id]],
                       constant Wing *wings [[buffer(0)]], constant MossU &u [[buffer(1)]]) {
    Wing w = wings[iid];
    float2 corner = float2(vid & 1, vid >> 1);
    float side = w.b.x, raised = w.b.y, high = w.b.w;
    // As design/moss/butterflies.py lays a tile out.
    float2 local = float2(-0.04 + corner.x * 1.08, -(-0.52 + (1.0 - corner.y) * 1.08));
    float lift = 0.0;
    if (side == 0.0) {
        local.x = (corner.x - 0.5) * 1.08;
    } else {
        lift = max(local.x, 0.0) * sin(raised);
        local.x *= side * cos(raised);
    }
    float c = cos(w.a.z), n = sin(w.a.z);
    float2 q = float2(local.x * c - local.y * n, local.x * n + local.y * c);
    q += lift * float2(0.10, -0.42);
    bool shadow = u.view.w > 0.5;
    float2 at = w.a.xy;
    // It flies in front of the sheet: nearer, so larger, and its shadow the further from it.
    if (shadow) at += float2(0.12 + 0.75 * high, 0.18 + 1.25 * high) * w.a.w;
    else q *= 1.0 + 0.22 * high;
    float2 p = u.rect.xy + (at + q * w.a.w) * u.rect.zw / u.sheet.xy;
    WingV o;
    o.pos = float4(p.x / u.view.x * 2.0 - 1.0, 1.0 - p.y / u.view.y * 2.0, 0.0, 1.0);
    o.uv = float2((w.b.z + corner.x) / 4.0, corner.y);
    // The light comes from the upper left: raised, the right wing turns to it and the left away.
    o.shade = side == 0.0 ? 1.0 : 1.0 - 0.07 * sin(raised) + 0.09 * side * sin(raised);
    o.alpha = u.view.z;
    o.high = high;
    return o;
}

fragment float4 wing_frag(WingV in [[stage_in]], texture2d<float> atlas [[texture(0)]], sampler smp [[sampler(0)]]) {
    float4 c = atlas.sample(smp, in.uv, bias(-0.4));
    return float4(min(c.rgb * in.shade, c.a), c.a) * in.alpha;
}

fragment float4 wing_shadow_frag(WingV in [[stage_in]], texture2d<float> atlas [[texture(0)]], sampler smp [[sampler(0)]]) {
    return float4(0.0, 0.0, 0.0, atlas.sample(smp, in.uv, bias(1.5 + 2.0 * in.high)).a * mix(0.26, 0.10, in.high) * in.alpha);
}
