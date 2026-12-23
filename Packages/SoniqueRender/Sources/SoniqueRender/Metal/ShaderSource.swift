/// Metal Shading Language source for the timeline, compiled at runtime.
///
/// SwiftPM command-line builds do not compile `.metal` files into a default library, so the
/// source lives in this string and `RenderPipelines` compiles it once, asynchronously, with
/// `MTLDevice.makeLibrary(source:options:)`, caching the library and pipeline states per device.
/// Output is premultiplied alpha; all anti-aliasing is analytic (signed distances in pixels).
enum ShaderSource {
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;

    struct Viewport { float4 data; };  // size.xy (pt), scale, time

    constant float2 kCorners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };

    static float4 toClip(float2 p, constant Viewport& vp) {
        return float4(p.x / vp.data.x * 2.0 - 1.0, 1.0 - p.y / vp.data.y * 2.0, 0.0, 1.0);
    }

    // Signed distance to a rounded rect; radii = (tl, tr, br, bl), y grows downward.
    static float sdRoundRect(float2 p, float4 rect, float4 radii) {
        float2 h = rect.zw * 0.5;
        float2 q = p - (rect.xy + h);
        float r = q.x < 0.0 ? (q.y < 0.0 ? radii.x : radii.w) : (q.y < 0.0 ? radii.y : radii.z);
        r = min(r, min(h.x, h.y));
        float2 d = abs(q) - h + r;
        return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
    }

    static float clipCoverage(float2 p, float4 clip, float radius, float scale) {
        if (clip.z <= 0.0) { return 1.0; }
        return saturate(0.5 - sdRoundRect(p, clip, float4(radius)) * scale);
    }

    // ---------------------------------------------------------------- rects
    struct RectInstance { float4 rect; float4 color; float4 radii; float4 params; float4 clip; };
    struct RectOut {
        float4 position [[position]];
        float2 p;
        float4 rect [[flat]]; float4 color [[flat]]; float4 radii [[flat]]; float4 params [[flat]]; float4 clip [[flat]];
    };

    vertex RectOut rectVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                              const device RectInstance* inst [[buffer(0)]], constant Viewport& vp [[buffer(1)]]) {
        RectInstance r = inst[iid];
        float outset = r.params.y + 1.0 / vp.data.z;
        float2 lo = r.rect.xy - outset;
        float2 hi = r.rect.xy + r.rect.zw + outset;
        float2 p = mix(lo, hi, kCorners[vid]);
        RectOut o;
        o.position = toClip(p, vp);
        o.p = p; o.rect = r.rect; o.color = r.color; o.radii = r.radii; o.params = r.params; o.clip = r.clip;
        return o;
    }

    fragment float4 rectFragment(RectOut in [[stage_in]], constant Viewport& vp [[buffer(0)]]) {
        float s = vp.data.z;
        float d = sdRoundRect(in.p, in.rect, in.radii);
        int kind = int(in.params.x + 0.5);
        float a;
        if (kind == 1) {
            float w = in.params.z;
            a = saturate(0.5 - (d - w) * s) * saturate(0.5 + d * s);
        } else if (kind == 2) {
            float blur = max(in.params.z, 0.5);
            a = 1.0 - smoothstep(-blur * 0.5, blur, d);
            a *= a;
        } else {
            a = saturate(0.5 - d * s);
        }
        if (kind == 3) {
            float phase = fract((in.p.x + in.p.y * 0.6) / 180.0 - vp.data.w * 0.55);
            float x = (phase - 0.5) / 0.11;
            a *= exp(-x * x);
        }
        a *= in.color.a * clipCoverage(in.p, in.clip, in.params.w, s);
        return float4(in.color.rgb * a, a);
    }

    // ---------------------------------------------------------------- segments
    struct SegmentInstance { float4 ends; float4 color; float4 params; float4 clip; };
    struct SegOut {
        float4 position [[position]];
        float2 p;
        float4 ends [[flat]]; float4 color [[flat]]; float4 params [[flat]]; float4 clip [[flat]];
    };

    vertex SegOut segmentVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                const device SegmentInstance* inst [[buffer(0)]], constant Viewport& vp [[buffer(1)]]) {
        SegmentInstance g = inst[iid];
        float2 a = g.ends.xy, b = g.ends.zw;
        float2 dir = b - a;
        float len = length(dir);
        dir = len > 1e-6 ? dir / len : float2(1.0, 0.0);
        float2 n = float2(-dir.y, dir.x);
        float hw = g.params.x * 0.5 + 1.0 / vp.data.z;
        float2 c = kCorners[vid];
        float2 p = mix(a - dir * hw, b + dir * hw, c.x) + n * hw * (c.y * 2.0 - 1.0);
        SegOut o;
        o.position = toClip(p, vp);
        o.p = p; o.ends = g.ends; o.color = g.color; o.params = g.params; o.clip = g.clip;
        return o;
    }

    fragment float4 segmentFragment(SegOut in [[stage_in]], constant Viewport& vp [[buffer(0)]]) {
        float2 a = in.ends.xy, b = in.ends.zw;
        float2 pa = in.p - a, ba = b - a;
        float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-9));
        float d = length(pa - ba * h) - in.params.x * 0.5;
        float s = vp.data.z;
        float cov = saturate(0.5 - d * s) * in.color.a * clipCoverage(in.p, in.clip, in.params.y, s);
        return float4(in.color.rgb * cov, cov);
    }

    // ---------------------------------------------------------------- waveform columns
    struct WaveDraw { float4 geom; float4 scale; float4 color; float4 rmsColor; float4 clip; float4 extra; };
    struct WaveOut {
        float4 position [[position]];
        float2 p;
        float4 band [[flat]];   // top, bottom, rmsTop, rmsBottom (points)
    };

    static float mapAmp(float v, float4 sc) {
        float n = v;
        if (sc.x > 0.5) {
            float m = abs(v);
            float db = m > 0.0 ? 20.0 * log10(m) : -1.0e30;
            n = sign(v) * max(0.0, (db + sc.y) / sc.y);
        }
        return n / sc.z;
    }

    vertex WaveOut waveVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                              const device float4* cols [[buffer(0)]], constant WaveDraw& d [[buffer(1)]],
                              constant Viewport& vp [[buffer(2)]]) {
        float4 c = cols[iid];
        float top = d.geom.z, height = d.geom.w;
        float bottom = top + height, centre = top + height * 0.5;
        float px = 1.0 / vp.data.z;
        float y0, y1, r0, r1;
        if (d.scale.w > 0.5) {
            float amp = saturate(max(abs(mapAmp(c.x, d.scale)), abs(mapAmp(c.y, d.scale))));
            y0 = bottom - amp * height; y1 = bottom;
            r0 = bottom - saturate(abs(mapAmp(c.z, d.scale))) * height; r1 = bottom;
        } else {
            y0 = centre - clamp(mapAmp(c.y, d.scale), -1.0, 1.0) * height * 0.5;
            y1 = centre - clamp(mapAmp(c.x, d.scale), -1.0, 1.0) * height * 0.5;
            float r = saturate(mapAmp(c.z, d.scale)) * height * 0.5;
            r0 = max(y0, centre - r); r1 = min(y1, centre + r);
        }
        if (y1 - y0 < px) { float m = (y0 + y1) * 0.5; y0 = m - px * 0.5; y1 = m + px * 0.5; }
        float x0 = d.geom.x + float(iid) * d.geom.y;
        float2 cr = kCorners[vid];
        float2 p = float2(x0 + cr.x * d.geom.y, mix(y0 - px, y1 + px, cr.y));
        if (c.w >= 1.0) { p = float2(x0, y0); }  // empty column: degenerate quad
        WaveOut o;
        o.position = toClip(p, vp);
        o.p = p;
        o.band = float4(y0, y1, r0, r1);
        return o;
    }

    fragment float4 waveFragment(WaveOut in [[stage_in]], constant WaveDraw& d [[buffer(0)]], constant Viewport& vp [[buffer(1)]]) {
        float s = vp.data.z;
        float cov = saturate((in.p.y - in.band.x) * s + 0.5) * saturate((in.band.y - in.p.y) * s + 0.5);
        float4 col = d.color;
        if (d.extra.y > 0.5 && in.band.w > in.band.z) {
            float t = saturate(min(in.p.y - in.band.z, in.band.w - in.p.y) * s + 0.5);
            col = mix(col, d.rmsColor, t);
        }
        float a = cov * col.a * clipCoverage(in.p, d.clip, d.extra.x, s);
        return float4(col.rgb * a, a);
    }

    // ---------------------------------------------------------------- spectrogram tiles
    struct SpectrogramDraw { float4 rect; float4 clip; float4 freq; float4 tone; float4 tex; };
    struct SpecOut { float4 position [[position]]; float2 p; };

    static float warpHz(float f, int k) {
        switch (k) {
            case 0: return f;
            case 1: return log(max(f, 1.0e-6));
            case 2: return 2595.0 * log10(1.0 + f / 700.0);
            case 3: return 26.81 * f / (1960.0 + f) - 0.53;
            case 4: return 21.4 * log10(1.0 + 0.00437 * f);
            default: return -1.0 / max(f, 1.0e-6);
        }
    }

    static float unwarpHz(float v, int k) {
        switch (k) {
            case 0: return v;
            case 1: return exp(v);
            case 2: return 700.0 * (pow(10.0, v / 2595.0) - 1.0);
            case 3: return 1960.0 * (v + 0.53) / (26.28 - v);
            case 4: return (pow(10.0, v / 21.4) - 1.0) / 0.00437;
            default: return -1.0 / min(v, -1.0e-12);
        }
    }

    vertex SpecOut spectrogramVertex(uint vid [[vertex_id]], constant SpectrogramDraw& d [[buffer(0)]],
                                     constant Viewport& vp [[buffer(1)]]) {
        float2 p = d.rect.xy + d.rect.zw * kCorners[vid];
        SpecOut o;
        o.position = toClip(p, vp);
        o.p = p;
        return o;
    }

    fragment float4 spectrogramFragment(SpecOut in [[stage_in]], constant SpectrogramDraw& d [[buffer(0)]],
                                        constant Viewport& vp [[buffer(1)]],
                                        texture2d<float> tile [[texture(0)]], texture2d<float> lut [[texture(1)]]) {
        constexpr sampler lin(filter::linear, address::clamp_to_edge);
        int kind = int(d.freq.x + 0.5);
        float u = (in.p.x - d.rect.x) / d.rect.z;
        float pos = 1.0 - (in.p.y - d.rect.y) / d.rect.w;
        float w0 = warpHz(d.freq.y, kind), w1 = warpHz(d.freq.z, kind);
        float hz = unwarpHz(w0 + pos * (w1 - w0), kind);
        float bin = hz / d.freq.w;
        float v = (bin + 0.5) / (d.tex.x * d.tex.y);
        float db = (v > 1.0 || v < 0.0) ? -200.0 : tile.sample(lin, float2(u, v)).r;
        float boost = d.tone.z * log10(max(hz, 1.0) / 1000.0);
        float t = saturate((db + d.tone.x + boost + d.tone.y) / max(d.tone.y, 1.0));
        float4 c = lut.sample(lin, float2(t * (255.0 / 256.0) + 0.5 / 256.0, d.tone.w));
        float a = d.tex.w * clipCoverage(in.p, d.clip, d.tex.z, vp.data.z);
        return float4(c.rgb * a, a);
    }
    """
}
