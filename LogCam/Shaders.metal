#include <metal_stdlib>
using namespace metal;

struct Params {
    int profile;
    float gain;
};

constant float kScale = 65535.0 / 64.0;

static float hlgToScene(float e) {
    e = clamp(e, 0.0, 1.0);
    const float a = 0.17883277;
    const float b = 0.28466892;
    const float c = 0.55991073;
    return e <= 0.5 ? (e * e) / 3.0 : (exp((e - c) / a) + b) / 12.0;
}

static float slog3(float x) {
    if (x >= 0.01125) {
        return (420.0 + log10((x + 0.01) / 0.19) * 261.5) / 1023.0;
    }
    return (x * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0;
}

static float vlog(float x) {
    if (x < 0.01) {
        return 5.6 * x + 0.125;
    }
    return 0.241514 * log10(x + 0.00873) + 0.598206;
}

static float applelog(float x) {
    const float rt = 0.01;
    const float r0 = -0.05641088;
    const float c = 47.28711236;
    const float beta = 0.00964052;
    const float gamma = 0.08550479;
    const float delta = 0.69336945;
    if (x >= rt) {
        return gamma * log2(x + beta) + delta;
    }
    if (x >= r0) {
        float d = x - r0;
        return c * d * d;
    }
    return 0.0;
}

static float encode(float x, int profile) {
    if (profile == 0) return slog3(x);
    if (profile == 1) return vlog(x);
    return applelog(x);
}

kernel void logConvert(texture2d<float, access::read> inY [[texture(0)]],
                       texture2d<float, access::read> inC [[texture(1)]],
                       texture2d<float, access::write> outY [[texture(2)]],
                       texture2d<float, access::write> outC [[texture(3)]],
                       constant Params &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= inC.get_width() || gid.y >= inC.get_height()) return;

    float2 cc = inC.read(gid).rg * kScale;
    float cb = (cc.x - 512.0) / 896.0;
    float cr = (cc.y - 512.0) / 896.0;
    float sumCb = 0.0;
    float sumCr = 0.0;

    for (uint i = 0; i < 4; i++) {
        uint2 pos = gid * 2 + uint2(i & 1, i >> 1);
        float y = (inY.read(pos).r * kScale - 64.0) / 876.0;
        float3 e;
        e.r = y + 1.4746 * cr;
        e.b = y + 1.8814 * cb;
        e.g = (y - 0.2627 * e.r - 0.0593 * e.b) / 0.6780;

        float3 o = e;
        if (p.profile != 3) {
            float3 s = float3(hlgToScene(e.r), hlgToScene(e.g), hlgToScene(e.b)) * 3.77 * p.gain;
            o = float3(encode(s.r, p.profile), encode(s.g, p.profile), encode(s.b, p.profile));
        }
        o = clamp(o, 0.0, 1.0);

        float yo = 0.2627 * o.r + 0.6780 * o.g + 0.0593 * o.b;
        sumCb += (o.b - yo) / 1.8814;
        sumCr += (o.r - yo) / 1.4746;
        outY.write(float4((yo * 876.0 + 64.0) / kScale, 0.0, 0.0, 1.0), pos);
    }

    float cbo = sumCb * 0.25;
    float cro = sumCr * 0.25;
    outC.write(float4((cbo * 896.0 + 512.0) / kScale, (cro * 896.0 + 512.0) / kScale, 0.0, 1.0), gid);
}
