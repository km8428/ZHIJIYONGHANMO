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
        // A gaussian, out to two and a half times its deviation: exp(-3.125 * (i / 16)^2).
        constexpr int side = 16;
        constexpr half weights[side] = {
            0.987867h, 0.952345h, 0.895957h, 0.822578h,
            0.736994h, 0.644389h, 0.549831h, 0.457833h,
            0.372034h, 0.295023h, 0.228310h, 0.172422h,
            0.127074h, 0.091394h, 0.064147h, 0.043937h
        };
        half all = 1;
        for (int i = 1; i <= side; i++) {
            float d = float(i) / float(side);
            half w = weights[i - 1];
            sum += (layer.sample(pos + way * d * r) + layer.sample(pos - way * d * r)) * w;
            all += 2 * w;
        }
        sum /= all;
    }
    return sum * half(1.0 - pale * t * t);
}
