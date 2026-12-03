#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Gebürstetes Aluminium, pro Pixel beleuchtet (`AluSurface` in NordicCobalt.swift).
// Schliff = Rillen entlang x (Zeilen à 0,5 pt) als Normalen-Störung; Glanz per anisotropem Ward-BRDF
// (rau quer zu den Rillen, glatt längs), dazu eine stark verwischte Umgebung (Himmel, Horizont, Boden),
// mit der Grundfarbe getönter Glanz, minimales Fresnel und Dithering gegen Banding.

static float hsh(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return float(x) * (1.0 / 4294967295.0);
}
static float h2(int a, int b, uint s) { return hsh(uint(a) * 73856093u ^ uint(b) * 19349663u ^ s * 83492791u); }

// Glattes Rauschen entlang x (0…1): wirkt wie waagerecht verwischt, nie wie Pixelrauschen.
static float vnoise(float x, int row, uint s) {
    float i = floor(x), f = x - i;
    return mix(h2(int(i), row, s), h2(int(i) + 1, row, s), f * f * (3 - 2 * f));
}

[[ stitchable ]] half4 aluBrushed(float2 pos, half4 color, float2 size, float c, float3 tone,
                                  float gloss, float brushing, float curvature, float seed) {
    uint s = uint(seed);
    float W = max(size.x, 1.0), H = max(size.y, 1.0);

    // Schliff: Zeilenhelligkeit (Nachbarzeilen leicht korreliert), langsame Welle je Zeile, feines Korn
    int r = int(floor(pos.y * 2));
    float row = 0.8 * (h2(r, 0, s) * 2 - 1) + 0.3 * (h2(r - 1, 0, s) * 2 - 1);
    float l1 = 30 + 220 * h2(r, 1, s), l2 = 30 + 220 * h2(r, 2, s);
    float slow = 0.5 * (vnoise(pos.x / l1, r, s + 3) * 2 - 1) + 0.35 * (vnoise(pos.x / l2, r, s + 4) * 2 - 1);
    float grain = vnoise(pos.x / 2.5, r, s + 5) * 2 - 1;
    float n = clamp(0.55 * row + 0.45 * slow + 0.18 * grain, -1.0, 1.0) * brushing;
    // Selten: längere, etwas tiefere Kratzer (eine Zeile, weiche Enden)
    float scratch = 0;
    if (h2(r, 6, s) < 0.008 * brushing) {
        float x0 = (h2(r, 7, s) * 1.4 - 0.2) * 600, len = 30 + 150 * h2(r, 8, s);
        float t = (pos.x - x0) / len;
        scratch = (0.4 + 0.6 * h2(r, 9, s)) * smoothstep(0.0, 0.3, t) * (1 - smoothstep(0.7, 1.0, t));
    }

    // Geometrie: y nach oben, Betrachter mittig davor, Licht oben; Streifen liegt bei x = c·W
    float D = 1.2 * max(W, 0.6 * H);
    float yUp = H - pos.y;
    float3 P = float3(pos.x, yUp, 0);
    float3 V = normalize(float3(0.5 * W, 0.5 * H, D) - P);
    float3 L = normalize(float3(2 * c * W - 0.5 * W, 1.3 * H, D) - P);
    // Normale: Wölbung über die Höhe + Rillen (quer gekippt, minimal verdreht → Glanz zerfällt in Zeilen)
    float yN = yUp / H * 2 - 1;
    float3 N = normalize(float3(0.01 * n + 0.004 * scratch, curvature * yN + 0.06 * n + 0.04 * scratch, 1));
    float3 T = normalize(float3(1, 0, 0) - N * N.x), B = cross(N, T);
    float3 Hv = normalize(L + V);
    float NH = max(dot(N, Hv), 1e-3), NL = max(dot(N, L), 0.0), NV = max(dot(N, V), 1e-3);
    float hT = dot(Hv, T), hB = dot(Hv, B);
    // Ward, anisotrop: längs glatt (0,05), quer rau (0,7)
    float ward = exp(-((hT / 0.05) * (hT / 0.05) + (hB / 0.7) * (hB / 0.7)) / (NH * NH)) * NL;
    float sheen = exp(-((hT / 0.3) * (hT / 0.3) + (hB / 1.2) * (hB / 1.2)) / (NH * NH)) * NL;

    // Umgebung, stark verwischt: Himmel oben hell, Horizont dunkler, Boden leicht heller; wandert mit dem Licht
    float3 R = reflect(-V, N);
    float e = R.y + 0.12 * (c - 0.38);
    float sky = smoothstep(-0.05, 0.7, e);
    float hz = (e + 0.1) / 0.16, horizon = exp(-hz * hz);
    float ground = 1 - smoothstep(-0.9, -0.25, e);
    float side = (R.x - 1.6 * (c - 0.5)) / 0.5;
    float env = 1 + gloss * (0.16 * sky - 0.14 * horizon + 0.05 * ground - 0.03 + 0.05 * exp(-side * side));
    float3 col = tone * env * (1 + 0.09 * n - 0.05 * scratch);

    // Metallischer Glanz: mit der Grundfarbe getönt, Zeile für Zeile leicht verschieden hell
    float3 hi = mix(tone, float3(1), 0.8);
    float spec = clamp(gloss * (0.7 * ward * (0.78 + 0.22 * n) + 0.15 * sheen), 0.0, 1.0);
    col = mix(col, hi, spec);
    // Fresnel: zu flachen Winkeln minimal heller
    col += (1 - tone) * pow(1 - NV, 5.0) * 0.5;
    // Dithering gegen Banding
    col += (hsh(uint(pos.x * 2) * 1973u ^ uint(pos.y * 2) * 9277u ^ s) - 0.5) / 255.0;
    return half4(half3(saturate(col)) * color.a, color.a);
}
