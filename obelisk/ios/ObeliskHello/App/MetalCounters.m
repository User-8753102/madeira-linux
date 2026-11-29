// Compteurs de compilation Metal pour le journal à 1 Hz : bibliothèques (shaders convertis par DXMT) et
// pipelines créés. Les méthodes de création du MTLDevice sont remplacées par des versions qui comptent,
// puis appellent l'implémentation d'origine. Rien n'est modifié dans DXMT ni dans le jeu.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <stdint.h>

static _Atomic uint64_t g_libraries, g_pipelines;

static void count(Class cls, NSString *name, _Atomic uint64_t *counter) {
  SEL sel = NSSelectorFromString(name);
  Method m = class_getInstanceMethod(cls, sel);
  if (!m) return;
  IMP original = method_getImplementation(m);
  const char *types = method_getTypeEncoding(m);
  // Toutes ces méthodes prennent au plus quatre arguments objets ou entiers : on les relaie tels quels.
  IMP counted = imp_implementationWithBlock(^id(id self, void *a, void *b, void *c, void *d) {
    atomic_fetch_add(counter, 1);
    return ((id(*)(id, SEL, void *, void *, void *, void *))original)(self, sel, a, b, c, d);
  });
  if (!class_addMethod(cls, sel, counted, types)) method_setImplementation(m, counted);
}

void obh_metal_counters_install(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return;
    Class cls = [(NSObject *)device class];
    for (NSString *s in @[ @"newLibraryWithData:error:", @"newLibraryWithSource:options:error:",
                           @"newLibraryWithSource:options:completionHandler:", @"newLibraryWithURL:error:" ])
      count(cls, s, &g_libraries);
    for (NSString *s in @[ @"newRenderPipelineStateWithDescriptor:error:",
                           @"newRenderPipelineStateWithDescriptor:options:reflection:error:",
                           @"newRenderPipelineStateWithMeshDescriptor:options:reflection:error:",
                           @"newRenderPipelineStateWithTileDescriptor:options:reflection:error:",
                           @"newRenderPipelineStateWithDescriptor:completionHandler:",
                           @"newRenderPipelineStateWithDescriptor:options:completionHandler:",
                           @"newComputePipelineStateWithFunction:error:",
                           @"newComputePipelineStateWithFunction:options:reflection:error:",
                           @"newComputePipelineStateWithFunction:completionHandler:",
                           @"newComputePipelineStateWithDescriptor:options:reflection:error:",
                           @"newComputePipelineStateWithDescriptor:options:completionHandler:" ])
      count(cls, s, &g_pipelines);
  });
}

void obh_metal_counters(uint64_t *libraries, uint64_t *pipelines) {
  *libraries = atomic_load(&g_libraries);
  *pipelines = atomic_load(&g_pipelines);
}
