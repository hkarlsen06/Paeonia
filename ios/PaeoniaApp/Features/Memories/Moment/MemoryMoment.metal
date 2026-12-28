#include <metal_stdlib>
using namespace metal;

// The moment a memory is saved: a page that turns, and a photo or words that come up out of the paper.

static half4 grained(half4 paper, texture2d<half> grain, float2 at, float2 size) {
    constexpr sampler repeating(address::repeat, filter::linear);
    half4 speck = grain.sample(repeating, at / size);
    return half4(speck.rgb + paper.rgb * (1 - speck.a), 1);
}

static float roundedBox(float2 p, float2 size, float corner) {
    float2 q = abs(p - size / 2) - size / 2 + corner;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - corner;
}

static float hash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

static float cloud(float2 p) {
    float sum = 0, size = 0.5;
    for (int octave = 0; octave < 5; octave++) {
        sum += size * noise(p);
        p = float2x2(0.8, 0.6, -0.6, 0.8) * p * 2.03;
        size *= 0.5;
    }
    return sum;
}

static half4 printed(texture2d<half> form, float2 p, float2 size) {
    constexpr sampler smoothly(address::clamp_to_edge, filter::linear);
    return half4(form.sample(smoothly, p / size).rgb, 1);
}

// The back of the page: the letters' paper with its fibers, and a trace of what is printed on the other side.
static half4 fibrous(half4 paper, texture2d<half> form, float2 p, float2 size) {
    float fiber = (cloud(p * 0.045) - 0.5) * 0.050 + (noise(p * 0.9) - 0.5) * 0.030;
    half through = dot(printed(form, p, size).rgb, half3(0.3, 0.5, 0.2));
    half3 sheet = paper.rgb * half(1.0 + fiber) - (0.5h - through) * 0.030h;
    return half4(sheet, 1);
}

// The sheet rolls over a cylinder whose line of contact runs from the bottom trailing corner to the leading edge.
// Everything past the line is up on the cylinder, or over it and lying upside down on the sheet.
[[ stitchable ]] half4 memoryPageTurn(
    float2 position, half4 color, float4 page, float corner, float turn, float radius,
    half4 paper, half4 shade, texture2d<half> form
) {
    float2 size = page.zw;
    float2 p = position - page.xy;

    // A corner is picked up at a slant, and the page straightens as it comes over.
    float slant = mix(0.62, 0.05, smoothstep(0.0, 0.62, turn));
    float2 along = float2(cos(slant), sin(slant));
    float farthest = dot(size, along);
    float roll = radius * mix(0.45, 1.0, smoothstep(0.0, 0.35, turn));
    float line = mix(farthest, -roll * 1.3, turn);
    float at = dot(p, along);
    float x = at - line;

    float flatBack = line + M_PI_F * roll - x;
    float2 overP = p + along * (flatBack - at);

    half4 front = half4(0);
    if (x <= 0) {
        if (roundedBox(p, size, corner) < 0.5) front = printed(form, p, size);
        // The part lying over throws a soft shadow just outside its edge.
        float over = roundedBox(overP, size, corner);
        float shadow = 0.42 * exp(-max(over, 0.0) / 22.0) * smoothstep(0.0, 0.06, turn);
        half4 result = half4(mix(front.rgb, shade.rgb * front.a, half(shadow)), front.a);
        float cover = 1 - smoothstep(-0.7, 0.7, over);
        if (cover > 0) {
            half4 back = fibrous(paper, form, overP, size);
            // The curve rises towards the line, and its light falls off down onto the flat part.
            float slope = exp(x / (roll * 0.9));
            back.rgb *= half(1.0 - 0.10 * slope);
            result = mix(result, back, half(cover));
        }
        return result;
    }

    if (x < roll) {
        float angle = asin(clamp(x / roll, 0.0, 1.0));
        float2 backP = p + along * (line + (M_PI_F - angle) * roll - at);
        float2 frontP = p + along * (line + angle * roll - at);
        half4 result = half4(0);
        if (roundedBox(frontP, size, corner) < 0.5) {
            result = printed(form, frontP, size);
            result.rgb = mix(result.rgb, shade.rgb * result.a, half(0.55 * pow(x / roll, 1.6)));
        }
        float cover = 1 - smoothstep(-0.7, 0.7, roundedBox(backP, size, corner));
        if (cover > 0) {
            half4 back = fibrous(paper, form, backP, size);
            float turnAway = x / roll;
            float light = 0.90 + 0.10 * sin(turnAway * M_PI_F) - 0.38 * pow(turnAway, 3.2);
            back.rgb *= half(light);
            result = mix(result, back, half(cover));
        }
        if (result.a > 0.99) return result;
        if (result.a > 0) return result;
    }

    // What the roll throws on the page behind.
    float2 edgeP = p + along * (line + M_PI_F * 0.5 * roll - at);
    float inside = 1 - smoothstep(-20.0, 26.0, roundedBox(edgeP, size, corner));
    float reach = roll * 1.5;
    float fall = exp(-max(x - roll * 0.55, 0.0) / reach);
    float dark = 0.5 * fall * inside * smoothstep(0.0, 0.08, turn);
    return half4(shade.rgb * half(dark), half(dark));
}

[[ stitchable ]] half4 memoryDevelop(
    float2 position, half4 photo, float2 size, float progress,
    half4 paper, half4 mine, half4 theirs, float2 grainSize, texture2d<half> grain
) {
    half4 sheet = grained(paper, grain, position, grainSize);
    float2 p = position / size.x;
    float2 end = size / size.x;

    // Two pools soak outwards from opposite sides, with the uneven edge ink has in paper.
    float uneven = (cloud(p * 3.6) - 0.5) * 0.36 + (cloud(p * 11.0 + 9.0) - 0.5) * 0.10;
    // The fibers draw the last bit of the color along.
    float fibers = (cloud(p * float2(46.0, 60.0) + 3.0) - 0.5) * 0.020;
    float fromMine = distance(p, float2(-0.05, end.y * 0.80)) + uneven;
    float fromTheirs = distance(p, float2(1.05, end.y * 0.20)) - uneven * 0.8;
    float reach = progress * 2.02 - 0.08;
    float mineAge = reach - fromMine;
    float theirsAge = reach - fromTheirs;
    float age = max(mineAge, theirsAge);

    float share = smoothstep(-0.16, 0.16, theirsAge - mineAge);
    half3 dye = mix(mine.rgb, theirs.rgb, half(share));

    float light = dot(float3(photo.rgb), float3(0.2126, 0.7152, 0.0722));
    // The dye takes the picture's darks first, then the picture's own colors come through it.
    half3 dyed = mix(dye * half(0.30), sheet.rgb, half(smoothstep(0.02, 0.92, light)));
    // Damp paper first, then a clear edge where the color gathers, then a thinner wash behind it.
    float front = age + fibers;
    float damp = smoothstep(-0.09, 0.0, front) * 0.10;
    float inside = smoothstep(-0.010, 0.030, front);
    float edge = exp(-pow((front - 0.034) / 0.032, 2.0)) * 0.14;
    float strength = damp + inside * (0.30 + edge) * (1 - smoothstep(0.12, 0.50, age));
    half3 wash = sheet.rgb * mix(half3(1), dye, half(strength));

    half3 result = mix(wash, dyed, half(smoothstep(0.03, 0.42, age)));
    result = mix(result, photo.rgb, half(smoothstep(0.30, 0.95, age)));
    return half4(result, 1);
}

// The same two pools for words. `part` 0 is how much of a word has come up, and 1 is the dye it still has.
[[ stitchable ]] half4 memoryInk(
    float2 position, half4 color, float2 origin, float2 size, float progress, half4 mine, half4 theirs, float part
) {
    float2 p = (position + origin) / size.x;
    float2 end = size / size.x;
    float uneven = (cloud(p * 4.0) - 0.5) * 0.30 + (cloud(p * 16.0 + 9.0) - 0.5) * 0.06;
    float reach = progress * 1.75 - 0.10;
    float mineAge = reach - distance(p, float2(-0.05, end.y * 0.9)) - uneven;
    float theirsAge = reach - distance(p, float2(1.05, end.y * 0.1)) + uneven * 0.8;
    float age = max(mineAge, theirsAge);
    if (part < 0.5) return half4(half(smoothstep(-0.02, 0.22, age)));
    half3 dye = mix(mine.rgb, theirs.rgb, half(smoothstep(-0.16, 0.16, theirsAge - mineAge)));
    half left = half(smoothstep(-0.02, 0.22, age) * (1 - smoothstep(0.25, 0.80, age)));
    return half4(dye * left, left);
}
