#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// What scrolls goes out of focus toward the foot of what it scrolls in: sharp above `from`, and
/// from there to `to` blurred more and more, up to `radius`, and a little paler. One pass blurs
/// along `way`: across and then down, the two make a round blur, as smooth as it is wide.
[[ stitchable ]] half4 footBlur(float2 pos, SwiftUI::Layer layer, float2 way, float from, float to, float radius, float pale) {
    float t = saturate((pos.y - from) / max(to - from, 1.0));
    // Slow to begin: a point or two is all it takes to lose the weave of a cloth, and that lost
    // within a few points of height is seen as a line across it.
    float r = radius * t * t * t;
    half4 sum = layer.sample(pos);
    if (r >= 0.05) {
        // A gaussian, out to two and a half times its deviation.
        constexpr int side = 16;
        half all = 1;
        for (int i = 1; i <= side; i++) {
            float d = float(i) / float(side);
            half w = half(exp(-3.125 * d * d));
            sum += (layer.sample(pos + way * d * r) + layer.sample(pos - way * d * r)) * w;
            all += 2 * w;
        }
        sum /= all;
    }
    return sum * half(1.0 - pale * t * t);
}
