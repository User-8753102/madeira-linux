// Test hors écran du compositeur wsd-ios (macOS) : une fenêtre 64x48 en (10, 20) d'un bureau 100x100.
// Les quadrants de sa texture ont chacun une couleur ; on relit les quatre coins de la fenêtre et deux
// points hors fenêtre. Échoue si un coin manque (moitié de quad) ou si l'image est retournée.
//   clang -fobjc-arc -framework Metal -framework Foundation -I../App wsd-compose-test.m -o wsd-compose-test
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "WsdCompose.h"

int main(void) {
  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:kWsdComposeShader options:nil error:&err];
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"vmain"];
    pd.fragmentFunction = [lib newFunctionWithName:@"fmain"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> pipe = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!pipe) { printf("pipeline : %s\n", err.localizedDescription.UTF8String); return 1; }

    const int W = 64, H = 48, DW = 100, DH = 100, X = 10, Y = 20;
    uint32_t px[W * H];
    for (int y = 0; y < H; y++)
      for (int x = 0; x < W; x++) /* BGRA : haut-gauche rouge, haut-droit vert, bas-gauche bleu, bas-droit blanc */
        px[y * W + x] = y < H / 2 ? (x < W / 2 ? 0xffff0000 : 0xff00ff00) : (x < W / 2 ? 0xff0000ff : 0xffffffff);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:W height:H mipmapped:NO];
    id<MTLTexture> win = [dev newTextureWithDescriptor:td];
    [win replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
    MTLTextureDescriptor *od = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:DW height:DH mipmapped:NO];
    od.usage = MTLTextureUsageRenderTarget;
    od.storageMode = MTLStorageModeShared;
    id<MTLTexture> out = [dev newTextureWithDescriptor:od];

    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = out;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
    [enc setRenderPipelineState:pipe];
    wsd_compose_quad(enc, win, X, Y, W, H, DW, DH);
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];

    uint32_t got[DW * DH];
    [out getBytes:got bytesPerRow:DW * 4 fromRegion:MTLRegionMake2D(0, 0, DW, DH) mipmapLevel:0];
    struct { const char *name; int x, y; uint32_t want; } checks[] = {
      {"coin haut-gauche", X + 1, Y + 1, 0xffff0000},
      {"coin haut-droit", X + W - 2, Y + 1, 0xff00ff00},
      {"coin bas-gauche", X + 1, Y + H - 2, 0xff0000ff},
      {"coin bas-droit", X + W - 2, Y + H - 2, 0xffffffff},
      {"hors fenêtre, à gauche", X - 2, Y + H / 2, 0xff000000},
      {"hors fenêtre, en dessous", X + W / 2, Y + H + 2, 0xff000000},
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof checks / sizeof *checks; i++) {
      uint32_t v = got[checks[i].y * DW + checks[i].x];
      int ok = v == checks[i].want;
      bad += !ok;
      printf("%-26s (%3d, %3d) : %08x %s\n", checks[i].name, checks[i].x, checks[i].y, v, ok ? "OK" : "ÉCHEC");
    }
    printf("%s\n", bad ? "ÉCHEC" : "compositeur OK");
    return bad ? 1 : 0;
  }
}
