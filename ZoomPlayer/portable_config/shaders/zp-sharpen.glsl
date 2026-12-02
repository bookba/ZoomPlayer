// ZoomPlayer: artifact reduction, then a two-scale unsharp mask on luma with a noise gate and an anti-halo clamp.
// deblock = smooth small blotches, blocks and mosquito noise while keeping real edges (edge-preserving average).
// sharp   = fine detail (1 px), deblur = wider detail at `radius` px (undo soft focus / motion blur),
// noise   = differences smaller than this are left alone so grain is not amplified.
// area    = 1: sharpen/deblur only inside the box rx0..rx1 / ry0..ry1 (0..1 of the frame), with a soft edge.
// adapt   = 1: measure blur at each spot and restore only where the picture is soft,
//           leaving parts that are already sharp untouched.
// The whole pass is skipped (costs nothing) while every strength is 0.

//!PARAM sharp
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 4.0
0.0

//!PARAM deblur
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 4.0
0.0

//!PARAM radius
//!TYPE float
//!MINIMUM 1.0
//!MAXIMUM 6.0
2.0

//!PARAM noise
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.2
0.01

//!PARAM deblock
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM area
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM rx0
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM ry0
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM rx1
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
1.0

//!PARAM ry1
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
1.0

//!PARAM adapt
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM viz
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!HOOK LUMA
//!BIND HOOKED
//!WHEN sharp deblur + deblock + viz + 0 >
//!DESC ZoomPlayer clean, sharpen and deblur

float zpL(vec2 o) { return HOOKED_texOff(o).x; }

// steepness along the ray from the centre at point q (change across 2 px in direction n)
float zpRay(vec2 q, vec2 n) { return abs(zpL(q + n) - zpL(q - n)); }

float zpGate(float d, float t) { return sign(d) * max(abs(d) - t, 0.0); }

float zpW(float n, float c0, float t) { float w = clamp(1.0 - abs(n - c0) / t, 0.0, 1.0); return w * w; }

vec4 hook() {
    vec4 col = HOOKED_texOff(vec2(0.0));
    float c0 = col.x;

    // ring at 1 px: exact neighbours on the axes, interpolated ones on the diagonals
    float a = zpL(vec2(1.0, 0.0)), b = zpL(vec2(-1.0, 0.0));
    float c = zpL(vec2(0.0, 1.0)), d = zpL(vec2(0.0, -1.0));
    float e = zpL(vec2(0.7071, 0.7071)), f = zpL(vec2(-0.7071, 0.7071));
    float g = zpL(vec2(0.7071, -0.7071)), h = zpL(vec2(-0.7071, -0.7071));
    float mn = min(min(min(a, b), min(c, d)), c0);
    float mx = max(max(max(a, b), max(c, d)), c0);
    float blur1 = (4.0 * c0 + 2.0 * (a + b + c + d) + e + f + g + h) / 16.0;

    // artifact reduction: average only with neighbours that are nearly the same brightness,
    // so flat areas lose their blocks and speckles while edges and texture stay put
    float base = c0;
    if (deblock > 0.0) {
        float t = 0.010 + 0.045 * deblock;
        float a2 = zpL(vec2(2.0, 0.0)), b2 = zpL(vec2(-2.0, 0.0));
        float c2 = zpL(vec2(0.0, 2.0)), d2 = zpL(vec2(0.0, -2.0));
        float wa = zpW(a, c0, t), wb = zpW(b, c0, t), wc = zpW(c, c0, t), wd = zpW(d, c0, t);
        float we = zpW(e, c0, t), wf = zpW(f, c0, t), wg = zpW(g, c0, t), wh = zpW(h, c0, t);
        float wa2 = 0.6 * zpW(a2, c0, t), wb2 = 0.6 * zpW(b2, c0, t), wc2 = 0.6 * zpW(c2, c0, t), wd2 = 0.6 * zpW(d2, c0, t);
        float sum = c0 + wa * a + wb * b + wc * c + wd * d + we * e + wf * f + wg * g + wh * h
                  + wa2 * a2 + wb2 * b2 + wc2 * c2 + wd2 * d2;
        float ws = 1.0 + wa + wb + wc + wd + we + wf + wg + wh + wa2 + wb2 + wc2 + wd2;
        base = mix(c0, sum / ws, clamp(deblock * 1.5, 0.0, 1.0));
    }

    // where to sharpen: whole frame, or a box with a soft edge
    float w = 1.0;
    if (area > 0.5) {
        vec2 p = HOOKED_pos * HOOKED_size;
        vec2 lo = vec2(rx0, ry0) * HOOKED_size;
        vec2 hi = vec2(rx1, ry1) * HOOKED_size;
        float inside = min(min(p.x - lo.x, hi.x - p.x), min(p.y - lo.y, hi.y - p.y));
        float feather = max(4.0, 0.08 * min(hi.x - lo.x, hi.y - lo.y));
        w = smoothstep(0.0, feather, inside);
    }
    if (sharp <= 0.0 && deblur <= 0.0 && viz < 0.5) w = 0.0;
    if (w <= 0.0 && viz < 0.5) {
        col.x = base;
        return col;
    }

    // ring at the deblur radius
    float r = radius;
    float q = r * 0.7071;
    float A = zpL(vec2(r, 0.0)), B = zpL(vec2(-r, 0.0));
    float C = zpL(vec2(0.0, r)), D = zpL(vec2(0.0, -r));
    float E = zpL(vec2(q, q)), F = zpL(vec2(-q, q));
    float G = zpL(vec2(q, -q)), H = zpL(vec2(-q, -q));
    float mn2 = min(min(min(A, B), min(C, D)), mn);
    float mx2 = max(max(max(A, B), max(C, D)), mx);
    float blur2 = (4.0 * c0 + 2.0 * (A + B + C + D) + E + F + G + H) / 16.0;

    float d1 = zpGate(base - blur1, noise);
    // grain is a 1-px thing and mostly averages out at the wider radius, so the gate there is lighter
    float d2 = zpGate(base - blur2, noise * 0.35);

    if (adapt > 0.5) {
        // A sharp edge anywhere nearby shows up as a steep step over 2 px. A blurred edge has the
        // same overall contrast but no steep step, so steepest / contrast stays low.
        float steep = max(abs(a - b), abs(c - d));
        steep = max(steep, max(max(zpRay(vec2(r, 0.0), vec2(1.0, 0.0)), zpRay(vec2(-r, 0.0), vec2(1.0, 0.0))),
                               max(zpRay(vec2(0.0, r), vec2(0.0, 1.0)), zpRay(vec2(0.0, -r), vec2(0.0, 1.0)))));
        steep = max(steep, max(max(zpRay(vec2(q, q), vec2(0.7071, 0.7071)), zpRay(vec2(-q, -q), vec2(0.7071, 0.7071))),
                               max(zpRay(vec2(-q, q), vec2(-0.7071, 0.7071)), zpRay(vec2(q, -q), vec2(-0.7071, 0.7071)))));
        float range = mx2 - mn2;
        float ratio = steep / (range + 1e-4);
        float soft = 1.0 - smoothstep(0.62, 0.86, ratio);
        float structure = smoothstep(noise, noise + 0.04, range);
        w *= soft * structure;
    }

    if (viz > 0.5) {
        // show where restoration is applied: untouched parts are dimmed
        col.x = base * (0.3 + 0.7 * w);
        return col;
    }

    float s = base + w * (sharp * 1.6 * d1 + deblur * 1.4 * d2);
    col.x = clamp(s, mn2 - 0.06, mx2 + 0.06);
    return col;
}
