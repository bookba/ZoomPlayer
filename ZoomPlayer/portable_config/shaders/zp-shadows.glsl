// ZoomPlayer: open up shadows (and tame highlights) locally, so detail inside dark areas becomes visible.
// Brightness is measured over the surrounding area on a small copy of the frame (edge-aware blur),
// and the picture is brightened by how dark that area is. Detail inside a dark area keeps its
// contrast and is lifted with it, while areas that are already bright stay as they are.
// All passes are skipped (cost nothing) while both strengths are 0.

//!PARAM shadows
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM highlights
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!HOOK MAIN
//!BIND HOOKED
//!SAVE ZPLUM
//!WIDTH 256
//!HEIGHT 256 HOOKED.h * HOOKED.w /
//!COMPONENTS 1
//!WHEN shadows highlights + 0 >
//!DESC ZoomPlayer shadows: area brightness

vec4 hook() {
    vec2 st = HOOKED_size / target_size;
    float acc = 0.0;
    for (int i = 0; i < 4; i++) {
        for (int j = 0; j < 4; j++) {
            vec2 o = (vec2(float(i), float(j)) - 1.5) * 0.25 * st;
            vec3 c = HOOKED_texOff(o).rgb;
            acc += dot(c, vec3(0.2126, 0.7152, 0.0722));
        }
    }
    return vec4(acc / 16.0);
}

//!HOOK MAIN
//!BIND ZPLUM
//!SAVE ZPLUM2
//!WIDTH ZPLUM.w
//!HEIGHT ZPLUM.h
//!COMPONENTS 1
//!WHEN shadows highlights + 0 >
//!DESC ZoomPlayer shadows: blur across

vec4 hook() {
    float c = ZPLUM_texOff(vec2(0.0)).x;
    float acc = c, ws = 1.0;
    for (int i = 1; i <= 6; i++) {
        float fi = float(i);
        float gw = exp(-fi * fi / 18.0);
        float p = ZPLUM_texOff(vec2(fi, 0.0)).x, n = ZPLUM_texOff(vec2(-fi, 0.0)).x;
        float wp = gw * exp(-(p - c) * (p - c) / 0.03), wn = gw * exp(-(n - c) * (n - c) / 0.03);
        acc += wp * p + wn * n;
        ws += wp + wn;
    }
    return vec4(acc / ws);
}

//!HOOK MAIN
//!BIND ZPLUM2
//!SAVE ZPLUM3
//!WIDTH ZPLUM2.w
//!HEIGHT ZPLUM2.h
//!COMPONENTS 1
//!WHEN shadows highlights + 0 >
//!DESC ZoomPlayer shadows: blur down

vec4 hook() {
    float c = ZPLUM2_texOff(vec2(0.0)).x;
    float acc = c, ws = 1.0;
    for (int i = 1; i <= 6; i++) {
        float fi = float(i);
        float gw = exp(-fi * fi / 18.0);
        float p = ZPLUM2_texOff(vec2(0.0, fi)).x, n = ZPLUM2_texOff(vec2(0.0, -fi)).x;
        float wp = gw * exp(-(p - c) * (p - c) / 0.03), wn = gw * exp(-(n - c) * (n - c) / 0.03);
        acc += wp * p + wn * n;
        ws += wp + wn;
    }
    return vec4(acc / ws);
}

//!HOOK MAIN
//!BIND HOOKED
//!BIND ZPLUM3
//!WHEN shadows highlights + 0 >
//!DESC ZoomPlayer shadows: lift

vec4 hook() {
    vec4 col = HOOKED_tex(HOOKED_pos);
    vec3 src = max(col.rgb, 0.0);
    float own = dot(src, vec3(0.2126, 0.7152, 0.0722));
    float area = clamp(ZPLUM3_tex(ZPLUM3_pos).x, 0.0, 1.0);

    // new brightness of the surrounding area: a toe curve that lifts dark areas a lot,
    // mid tones a little and leaves bright areas alone (always rising, so order is kept)
    float t = area + 7.0 * shadows * area * exp(-area / 0.14);
    if (highlights > 0.0)
        t *= 1.0 - 0.42 * highlights * smoothstep(0.5, 1.0, area);

    // detail = how the pixel differs from its area; it is scaled up with the area (and a bit more
    // in the dark), so texture inside a lifted shadow stays visible instead of turning to fog
    float g = clamp(t / max(area, 0.003), 1.0, 1.0 + 4.0 * shadows);
    g *= 1.0 + 0.35 * shadows * (1.0 - smoothstep(0.2, 0.6, area));
    float target = max(t + (own - area) * g, 0.0);

    // apply as a brightness ratio so colours keep their hue; near-black pixels get the rest as grey
    float ratio = min(target / max(own, 0.003), 12.0);
    vec3 o = src * ratio;
    float got = dot(o, vec3(0.2126, 0.7152, 0.0722));
    o += vec3(max(target - got, 0.0));

    // soft knee on the brightest channel, so lifted colours roll off instead of clipping (hue is kept);
    // it only takes back what the lift added, so untouched bright parts stay exactly as they were
    float m = max(max(o.r, o.g), o.b);
    float m0 = max(max(src.r, src.g), src.b);
    float knee = 0.82;
    if (m > knee && m > m0) {
        float r = knee + (1.0 - knee) * (1.0 - exp(-(m - knee) / (1.0 - knee)));
        o *= max(r, m0) / m;
    }
    col.rgb = o;
    return col;
}
