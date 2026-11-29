// Composition des fenêtres wsd-ios : shader et quad. Partagé par WsdServer.m et le test hors écran macOS
// (mac/wsd-compose-test.m), qui vérifie les quatre coins d'une fenêtre dessinée.
#pragma once
#import <Metal/Metal.h>

/* Un quad texturé placé par rect (NDC) : x0, y0, x1, y1, en bande de 4 sommets. Le triangle unique de wsd.m
 * couvre tout l'écran ; pour un rectangle il en faut deux (essai 1 sur iPhone : la moitié de notepad). */
static NSString *const kWsdComposeShader =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "struct VO { float4 pos [[position]]; float2 uv; };\n"
     "vertex VO vmain(uint vid [[vertex_id]], constant float4 &r [[buffer(0)]]) {\n"
     "  float2 p = float2(vid & 1, vid >> 1);\n"
     "  VO o; o.pos = float4(mix(r.x, r.z, p.x), mix(r.y, r.w, p.y), 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y); return o; }\n"
     "fragment float4 fmain(VO in [[stage_in]], texture2d<float> t [[texture(0)]]) {\n"
     "  constexpr sampler s(filter::linear, address::clamp_to_edge);\n"
     "  return float4(t.sample(s, in.uv).rgb, 1.0); }\n";

/* Une fenêtre de w x h pixels en (x, y) d'un bureau de dw x dh pixels, origine en haut à gauche. */
static inline void wsd_compose_quad(id<MTLRenderCommandEncoder> enc, id<MTLTexture> t, int x, int y, int w, int h,
                                    int dw, int dh) {
  float r[4] = {2.0f * x / dw - 1.0f, 1.0f - 2.0f * (y + h) / dh, 2.0f * (x + w) / dw - 1.0f, 1.0f - 2.0f * y / dh};
  [enc setVertexBytes:r length:sizeof r atIndex:0];
  [enc setFragmentTexture:t atIndex:0];
  [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}
