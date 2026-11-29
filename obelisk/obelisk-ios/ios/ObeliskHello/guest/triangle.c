/* triangle.exe : témoin Direct3D 11 pour ObeliskHello (affichage, étape 2).
 * Une fenêtre 640x480, une swapchain et un triangle animé sur fond bleu.
 * Après la première image, le rendu est recopié dans une texture STAGING : le pixel du centre (triangle)
 * et un coin (fond) sont relus et écrits sur stdout, ce qui valide le rendu sans capture d'écran.
 * Shaders compilés à l'exécution par D3DCompile (d3dcompiler_47 de Wine).
 *   x86_64-w64-mingw32-gcc -O2 -o triangle.exe triangle.c -ld3d11 -ldxgi -ld3dcompiler_47 -luuid -mconsole
 * Arguments : [secondes] (durée d'affichage, 30 par défaut ; 0 = jusqu'à la fermeture de la fenêtre). */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <stdlib.h>

static const char hlsl[] =
    "float4 vs_main(float2 p : POSITION) : SV_Position { return float4(p, 0, 1); }\n"
    "float4 ps_main() : SV_Target { return float4(1, 0, 0, 1); }\n";

static LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_DESTROY) { PostQuitMessage(0); return 0; }
    return DefWindowProcA(h, m, w, l);
}

#define CHECK(x, what) do { HRESULT hr_ = (x); if (FAILED(hr_)) { printf("triangle: %s a échoué (0x%08lx)\n", what, (unsigned long)hr_); fflush(stdout); return 2; } } while (0)

int main(int argc, char **argv) {
    int seconds = argc > 1 ? atoi(argv[1]) : 30;
    setvbuf(stdout, NULL, _IONBF, 0);
    WNDCLASSA wc = {0};
    wc.lpfnWndProc = wndproc; wc.hInstance = GetModuleHandleA(NULL); wc.lpszClassName = "tri";
    RegisterClassA(&wc);
    RECT r = {0, 0, 640, 480};
    AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
    HWND hwnd = CreateWindowA("tri", "Triangle D3D11", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 40, 40, r.right - r.left,
                              r.bottom - r.top, NULL, NULL, wc.hInstance, NULL);
    if (!hwnd) { printf("triangle: CreateWindow a échoué\n"); return 2; }

    DXGI_SWAP_CHAIN_DESC sd = {0};
    sd.BufferCount = 2; sd.BufferDesc.Width = 640; sd.BufferDesc.Height = 480;
    sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM; sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.OutputWindow = hwnd; sd.SampleDesc.Count = 1; sd.Windowed = TRUE; sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
    ID3D11Device *dev; ID3D11DeviceContext *ctx; IDXGISwapChain *sc; D3D_FEATURE_LEVEL fl;
    CHECK(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &sd, &sc,
                                        &dev, &fl, &ctx), "D3D11CreateDeviceAndSwapChain");
    printf("triangle: périphérique D3D11, niveau 0x%x\n", (unsigned)fl);

    ID3DBlob *vsb, *psb, *err = NULL;
    CHECK(D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "vs_main", "vs_5_0", 0, 0, &vsb, &err), "D3DCompile vs");
    CHECK(D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "ps_main", "ps_5_0", 0, 0, &psb, &err), "D3DCompile ps");
    ID3D11VertexShader *vs; ID3D11PixelShader *ps; ID3D11InputLayout *il;
    CHECK(ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), NULL, &vs), "CreateVertexShader");
    CHECK(ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(psb), ID3D10Blob_GetBufferSize(psb), NULL, &ps), "CreatePixelShader");
    D3D11_INPUT_ELEMENT_DESC ie = {"POSITION", 0, DXGI_FORMAT_R32G32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0};
    CHECK(ID3D11Device_CreateInputLayout(dev, &ie, 1, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), &il), "CreateInputLayout");
    float verts[] = {0.0f, 0.6f, 0.6f, -0.6f, -0.6f, -0.6f};
    D3D11_BUFFER_DESC bd = {sizeof verts, D3D11_USAGE_DEFAULT, D3D11_BIND_VERTEX_BUFFER, 0, 0, 0};
    D3D11_SUBRESOURCE_DATA init = {verts, 0, 0};
    ID3D11Buffer *vb;
    CHECK(ID3D11Device_CreateBuffer(dev, &bd, &init, &vb), "CreateBuffer");

    ID3D11Texture2D *back; ID3D11RenderTargetView *rtv;
    CHECK(IDXGISwapChain_GetBuffer(sc, 0, &IID_ID3D11Texture2D, (void **)&back), "GetBuffer");
    CHECK(ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)back, NULL, &rtv), "CreateRenderTargetView");
    D3D11_TEXTURE2D_DESC td; ID3D11Texture2D_GetDesc(back, &td);
    td.Usage = D3D11_USAGE_STAGING; td.BindFlags = 0; td.CPUAccessFlags = D3D11_CPU_ACCESS_READ; td.MiscFlags = 0;
    ID3D11Texture2D *staging;
    CHECK(ID3D11Device_CreateTexture2D(dev, &td, NULL, &staging), "CreateTexture2D staging");

    D3D11_VIEWPORT vp = {0, 0, 640, 480, 0, 1};
    UINT stride = 8, offset = 0;
    DWORD start = GetTickCount();
    int frames = 0, checked = 0, valid_pixels = 0;
    MSG msg;
    for (;;) {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) goto done;
            TranslateMessage(&msg); DispatchMessageA(&msg);
        }
        float blue[4] = {0.0f, 0.2f, 0.6f, 1.0f};
        ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, blue);
        ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
        if (checked) {
            // Déplace le triangle en changeant le viewport sans modifier le shader.
            DWORD phase = (GetTickCount() - start) % 2000;
            vp.TopLeftX = (float)(phase < 1000 ? phase : 2000 - phase) / 10.0f;
            vp.Width = 540;
            ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
        }
        ID3D11DeviceContext_IASetInputLayout(ctx, il);
        ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ID3D11DeviceContext_IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &offset);
        ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
        ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
        ID3D11DeviceContext_Draw(ctx, 3, 0);
        if (!checked) {
            ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)staging, (ID3D11Resource *)back);
            D3D11_MAPPED_SUBRESOURCE m;
            if (SUCCEEDED(ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &m))) {
                const unsigned char *p = m.pData;
                const unsigned char *c = p + 240 * m.RowPitch + 320 * 4, *k = p + 5 * m.RowPitch + 5 * 4;
                valid_pixels = c[0] > 200 && c[1] < 40 && c[2] < 40 && k[0] < 40 && k[2] > 120;
                printf("triangle: pixel centre RGBA %u,%u,%u,%u ; coin %u,%u,%u,%u : %s\n", c[0], c[1], c[2], c[3], k[0], k[1],
                       k[2], k[3], valid_pixels ? "RENDU OK" : "RENDU INATTENDU");
                ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)staging, 0);
            } else {
                printf("triangle: Map de la texture de relecture a échoué\n");
            }
            if (!valid_pixels) return 4;
            checked = 1;
        }
        HRESULT hr = IDXGISwapChain_Present(sc, 1, 0);
        if (FAILED(hr)) { printf("triangle: Present a échoué (0x%08lx)\n", (unsigned long)hr); return 3; }
        frames++;
        DWORD el = GetTickCount() - start;
        if (frames == 1 || frames % 120 == 0) printf("triangle: %d images en %lu ms\n", frames, (unsigned long)el);
        if (seconds > 0 && el >= (DWORD)seconds * 1000) break;
    }
done:
    DWORD elapsed = GetTickCount() - start;
    printf("triangle: %d images en %lu ms, %.2f i/s\n", frames, (unsigned long)elapsed,
           elapsed ? frames * 1000.0 / elapsed : 0);
    return valid_pixels ? 0 : 4;
}
