#include <metal_stdlib>
using namespace metal;

// The structs match the ones in PaywallArrivalBloom.swift.

struct Petal {
    float4 position;
    float4 rotation;
    float4 shape;
    float4 size;
    float4 look;
    float4 fold;
    float4 tint;
};

struct Mote {
    float4 position;
    float4 color;
};

struct Scene {
    float4 view;
    float4 stage;
    float4 light;
};

constant float3 keyLight = float3(-0.42, 0.62, 0.66);
constant int columns = 17;
constant int rows = 49;

// MARK: - Space

static float3 turn(float4 q, float3 v) {
    return v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

// Points at z = 0 land exactly where the drawn mark puts them.
static float4 project(float3 p, constant Scene &scene) {
    float w = max((scene.view.w - p.z) / scene.view.w, 0.05);
    float2 screen = scene.stage.xy + float2(p.x, -p.y) * scene.view.z / w;
    float2 clip = float2(screen.x / scene.view.x * 2 - 1, 1 - screen.y / scene.view.y * 2);
    return float4(clip * w, (0.5 - p.z * 0.1) * w, w);
}

static float4 projectLight(float3 p) {
    float3 forward = normalize(keyLight);
    float3 side = normalize(cross(float3(0, 1, 0), forward));
    float3 up = cross(forward, side);
    return float4(dot(p, side) / 1.9, dot(p, up) / 1.9, 0.5 - dot(p, forward) * 0.22, 1);
}

// MARK: - Petal shape

static float petalWidth(float v) {
    return pow(max(v, 0.0), 0.80) * pow(max(1 - v, 0.0), 0.42) * 2.13;
}

// A petal rises from the origin along +y (outward) and +z (the flower's axis), and is wide in x.
static float3 petalPoint(float2 uv, float4 shape, float4 size) {
    float u = uv.x;
    float v = uv.y;
    float seed = size.z * 6.2832;
    float x = u * size.y * petalWidth(v);

    float across = x / max(size.y, 0.001);

    // A shallow dip and an uneven edge, so no two tips match. They follow the width across, not
    // `u`, which gathers at the tip and would cut a slit there.
    float tip = v * v * v;
    float along = v - tip * (0.075 * size.w * exp(-across * across * 9)
        + 0.030 * sin(across * 4.2 + seed) + 0.014 * sin(across * 9.0 - seed * 1.7));

    float bend = abs(shape.y) < 0.001 ? 0.001 : shape.y;
    float angle = shape.x + bend * along;
    float outward = size.x * (cos(shape.x) - cos(angle)) / bend;
    float axial = size.x * (sin(angle) - sin(shape.x)) / bend;
    float2 inward = float2(-cos(angle), sin(angle));

    float lift = shape.z * size.y * across * across * (0.4 + 0.6 * v);
    lift += shape.w * size.x * v * v * (0.35 + 0.65 * across * across)
        * (0.060 * sin(across * 4.6 + seed) + 0.022 * sin(across * 9.0 + v * 4.0 + seed * 2.3));
    return float3(x, outward + inward.x * lift, axial + inward.y * lift);
}

struct PetalVertex {
    float4 clip [[position]];
    float3 world;
    float3 normal;
    float2 uv;
    float4 look [[flat]];
    float3 fill [[flat]];
    float seed [[flat]];
    float4 tint [[flat]];
    float fold;
};

static float3 foldedPoint(float3 flower, float3 flat, float fold, float swirl) {
    float3 p = mix(flower, flat, fold);
    float angle = swirl * sin(fold * M_PI_F);
    float s = sin(angle), c = cos(angle);
    return float3(p.x * c - p.y * s, p.x * s + p.y * c, p.z);
}

static float3 worldPoint(float2 uv, constant Petal &petal) {
    return petal.position.xyz + turn(petal.rotation, petalPoint(uv, petal.shape, petal.size)) * petal.position.w;
}

static float2 gridUV(uint id) {
    float2 share = float2(id % columns, id / columns) / float2(columns - 1, rows - 1);
    // Rows are closer together at the tip, where the outline turns fastest.
    return float2(share.x * 2 - 1, 1 - pow(1 - share.y, 1.7));
}

static float3 markPoint(uint id, constant Petal &petal, constant float2 *mark) {
    return float3(mark[uint(petal.fold.x) * columns * rows + id], 0);
}

vertex PetalVertex arrivalPetalVertex(
    uint id [[vertex_id]], uint instance [[instance_id]],
    constant Petal *petals [[buffer(0)]], constant Scene &scene [[buffer(1)]],
    constant float2 *mark [[buffer(2)]], constant float4 *fills [[buffer(3)]]
) {
    constant Petal &petal = petals[instance];
    float2 uv = gridUV(id);
    float3 p = worldPoint(uv, petal);
    float2 near = float2(uv.x, clamp(uv.y, 0.03, 0.96));
    float3 du = worldPoint(near + float2(0.03, 0), petal) - worldPoint(near - float2(0.03, 0), petal);
    float3 dv = worldPoint(near + float2(0, 0.02), petal) - worldPoint(near - float2(0, 0.02), petal);

    float fold = petal.fold.y;
    PetalVertex out;
    out.world = foldedPoint(p, markPoint(id, petal, mark), fold, petal.fold.z);
    out.normal = normalize(mix(normalize(cross(du, dv)), float3(0, 0, 1), fold));
    out.clip = project(out.world, scene);
    out.uv = uv;
    out.look = petal.look;
    out.fill = fills[uint(petal.fold.x)].rgb;
    out.seed = petal.size.z;
    out.tint = petal.tint;
    out.fold = fold;
    return out;
}

struct ShadowVertex {
    float4 clip [[position]];
};

vertex ShadowVertex arrivalShadowVertex(
    uint id [[vertex_id]], uint instance [[instance_id]],
    constant Petal *petals [[buffer(0)]], constant float2 *mark [[buffer(2)]]
) {
    constant Petal &petal = petals[instance];
    float3 p = foldedPoint(
        worldPoint(gridUV(id), petal), markPoint(id, petal, mark), petal.fold.y, petal.fold.z);
    ShadowVertex out;
    out.clip = petal.fold.w > 0 ? projectLight(p) : float4(2, 2, 2, 1);
    return out;
}

// MARK: - Petal color

// Shadows in a petal stay red, because the light that reaches them came through other petals.
constant float3 pinkStops[6] = {
    float3(0.27, 0.035, 0.15), float3(0.60, 0.085, 0.31), float3(0.875, 0.235, 0.50),
    float3(0.957, 0.475, 0.685), float3(0.980, 0.735, 0.850), float3(1.0, 0.925, 0.955)
};
// Lavender petals, and the green stem and sepals, are in the couple's own flower (`PeonyFlower.swift`).
constant float3 lavenderStops[6] = {
    float3(0.19, 0.045, 0.24), float3(0.36, 0.17, 0.53), float3(0.55, 0.38, 0.80),
    float3(0.725, 0.600, 0.940), float3(0.850, 0.775, 0.980), float3(0.955, 0.925, 1.0)
};
constant float3 greenStops[6] = {
    float3(0.075, 0.085, 0.075), float3(0.13, 0.22, 0.16), float3(0.24, 0.41, 0.28),
    float3(0.42, 0.61, 0.42), float3(0.64, 0.79, 0.59), float3(0.87, 0.94, 0.81)
};

static float3 petalRamp(float l, constant float3 *stops) {
    float x = clamp(l, 0.0, 1.0) * 5;
    int i = min(int(x), 4);
    return mix(stops[i], stops[i + 1], smoothstep(0.0, 1.0, x - i) * 0.5 + (x - i) * 0.5);
}

static float hash(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y);
}

static float litShare(float3 world, float3 normal, depth2d<float> shadow) {
    constexpr sampler compare(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float4 p = projectLight(world + normal * 0.022);
    float2 uv = float2(p.x, -p.y) * 0.5 + 0.5;
    float lit = 0;
    const float reach = 5.0 / 1024;
    for (int i = 0; i < 16; i++) {
        float angle = i * 2.39996;
        float2 offset = float2(cos(angle), sin(angle)) * sqrt((i + 0.5) / 16) * reach * 1.6;
        lit += shadow.sample_compare(compare, uv + offset, p.z - 0.0022);
    }
    return lit / 16;
}

fragment float4 arrivalPetalFragment(
    PetalVertex in [[stage_in]], constant Scene &scene [[buffer(1)]],
    depth2d<float> shadow [[texture(0)]]
) {
    float u = in.uv.x, v = in.uv.y;
    float edge = min(min((1 - abs(u)) * petalWidth(v) * 0.8, (1 - v) * 1.6), v * 2.2);
    float soft = in.look.y;
    float alpha = in.look.z;
    if (soft > 0.01) {
        alpha *= smoothstep(0.0, soft, edge) * (1 - soft * 0.25);
    }

    float3 view = normalize(float3(0, 0, scene.view.w) - in.world);
    float3 normal = normalize(in.normal);
    normal = dot(normal, view) < 0 ? -normal : normal;
    float3 light = normalize(keyLight);

    float facing = dot(normal, light);
    float lit = mix(litShare(in.world, normal, shadow), 1.0, saturate(soft * 4));
    float front = smoothstep(-0.45, 1.0, facing) * mix(0.34, 1.0, lit);
    // Light from behind shows through a thin petal, most toward its edge.
    float through = saturate(-facing * 0.8 + 0.2) * (0.35 + 0.65 * v);
    float rim = pow(1 - saturate(dot(normal, view)), 3.0);

    float veins = noise(float2(u * 22 + in.seed * 40, v * 1.6)) * 0.65
        + noise(float2(u * 52 - in.seed * 17, v * 3)) * 0.35 - 0.5;
    // Deep at the base and where its neighbors stand over it, which sets each layer off the next.
    float shelter = mix(1.0, smoothstep(-0.05, 0.92, v), in.look.w);
    float paleEdge = 1 - smoothstep(0.0, 0.30, edge);

    float tone = in.look.x + 0.30 * (v - 0.5) + paleEdge * 0.10 * v + veins * 0.07 * (1 - 0.6 * v);
    float value = tone * (0.40 + 0.62 * front) + 0.16 * front + through * 0.14 + rim * 0.05;
    value *= mix(0.30, 1.0, shelter);
    value = value < 0.7 ? value : 0.7 + 0.27 * (1 - exp(-(value - 0.7) / 0.27));
    float3 color = petalRamp(value, pinkStops);
    bool isTinted = any(in.tint > 0);
    if (isTinted) {
        color = mix(color, petalRamp(value, lavenderStops), in.tint.x);
        color = mix(color, petalRamp(value, greenStops), in.tint.y);
    }

    // A soft satin sheen, and warmth where the light comes through.
    float3 halfway = normalize(light + view);
    color += float3(1.0, 0.80, 0.87) * pow(saturate(dot(normal, halfway)), 9) * 0.055 * lit * shelter;
    color += mix(float3(0.17, 0.02, 0.05), float3(0.08, 0.03, 0.16), in.tint.x) * (1 - in.tint.y) * through * shelter;
    float heart = 1 - smoothstep(0.0, 0.55, length(in.world.xy));
    color += float3(0.34, 0.15, 0.04) * scene.light.w * heart * in.look.w * 0.55;
    if (isTinted) {
        color = mix(color, float3(dot(color, float3(0.30, 0.59, 0.11))), in.tint.w);
        color = mix(color, color * 0.42 + float3(0.10, 0.03, 0.08) * (1 - in.tint.w), in.tint.z);
    }

    // Further away sinks into the plum.
    float far = saturate((-in.world.z - 0.7) * 0.28);
    color = mix(color, float3(0.30, 0.085, 0.20), far * 0.75);

    float flat = smoothstep(0.55, 1.0, in.fold);
    color = mix(saturate(color), in.fill, flat);
    return float4(color * alpha, alpha);
}

// MARK: - Light behind the flower

struct QuadVertex {
    float4 clip [[position]];
    float2 at;
    float4 color [[flat]];
};

vertex QuadVertex arrivalBackdropVertex(uint id [[vertex_id]], constant Scene &scene [[buffer(1)]]) {
    float2 corner = float2(id & 1, id >> 1);
    QuadVertex out;
    out.clip = float4(corner * 2 - 1, 1, 1);
    float2 points = float2(corner.x, 1 - corner.y) * scene.view.xy;
    out.at = float2(points.x - scene.stage.x, scene.stage.y - points.y) / scene.view.z;
    out.color = 0;
    return out;
}

fragment float4 arrivalBackdropFragment(QuadVertex in [[stage_in]], constant Scene &scene [[buffer(1)]]) {
    float wash = scene.light.x * smoothstep(0.3, 3.2, length(in.at * float2(1, 0.8)));
    float reach = length(in.at) / max(scene.light.z, 0.01);
    float glow = scene.light.y * (exp(-reach * reach * 3.2) * 0.75 + exp(-reach * reach * 0.9) * 0.25);
    float3 color = float3(0.078, 0.016, 0.051) * wash + float3(0.86, 0.23, 0.46) * glow * 0.55;
    // Without noise a glow this dim shows as rings.
    color += (hash(in.clip.xy) + hash(in.clip.yx + 7.7) - 1) / 255;
    return float4(max(color, 0.0), wash);
}

// MARK: - Pollen

vertex QuadVertex arrivalMoteVertex(
    uint id [[vertex_id]], uint instance [[instance_id]],
    constant Mote *motes [[buffer(0)]], constant Scene &scene [[buffer(1)]]
) {
    constant Mote &mote = motes[instance];
    float2 corner = float2(id & 1, id >> 1) * 2 - 1;
    QuadVertex out;
    out.clip = project(mote.position.xyz + float3(corner * mote.position.w, 0), scene);
    out.at = corner;
    out.color = mote.color;
    return out;
}

fragment float4 arrivalMoteFragment(QuadVertex in [[stage_in]]) {
    float reach = length(in.at);
    float shine = in.color.a * (exp(-reach * reach * 5) * 0.8 + 0.2 * (1 - smoothstep(0.55, 1.0, reach)));
    shine *= 1 - smoothstep(0.85, 1.0, reach);
    return float4(in.color.rgb * shine, 0);
}
