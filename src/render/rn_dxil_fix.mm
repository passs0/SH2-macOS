// Some of the game's compute shaders carry [WaveSize(64)] (Apple GPUs have waves of 32, and Metal Shader Converter
// refuses the shader), most of them without using any wave operation. For those the attribute is taken off: the DXIL
// is disassembled, the entry point's WaveSize property (tag 11) removed, and the text assembled again, with the
// DirectX Shader Compiler's library: the app's own copy (Contents/Frameworks/libdxcompiler.dylib), else the one the
// build was made with (the Makefile's DXC). A shader that does use wave operations is left alone: with waves of 32
// it would compute something else.
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>
#include "dxc/dxcapi.h"
static DxcCreateInstanceProc dxc_create(void) {
    // C++11 thread-safe static initialization: UE5 creates shaders across worker threads simultaneously at startup,
    // so a plain `tried` flag would let sibling threads see `create == NULL` while dlopen() is still running.
    static DxcCreateInstanceProc create = []() -> DxcCreateInstanceProc {
        char own[4096], path[4200] = ""; uint32_t n = sizeof own; void *h = NULL;
        if (!_NSGetExecutablePath(own, &n)) { char *e = strrchr(own, '/'); if (e) { *e = 0; snprintf(path, sizeof path, "%s/../Frameworks/libdxcompiler.dylib", own); h = dlopen(path, RTLD_NOW | RTLD_LOCAL); } }
#ifdef RN_DXC_LIB
        if (!h) { snprintf(path, sizeof path, "%s", RN_DXC_LIB); h = dlopen(path, RTLD_NOW | RTLD_LOCAL); }
#endif
        DxcCreateInstanceProc fn = h ? (DxcCreateInstanceProc)dlsym(h, "DxcCreateInstance") : NULL;
        if (fn) fprintf(stderr, "[rn] DirectX Shader Compiler: %s\n", path);
        else fprintf(stderr, "[rn] DirectX Shader Compiler: libdxcompiler.dylib NOT FOUND: shaders that carry a wave size other than 32 will not convert, and what they draw will be missing\n");
        return fn;
    }();
    return create;
}

struct DxcCtx {
    IDxcLibrary *lib;
    IDxcCompiler *comp;
    IDxcAssembler *as;
};
static pthread_key_t dxc_key;
static pthread_once_t dxc_key_once = PTHREAD_ONCE_INIT;
static void dxc_ctx_free(void *p) {
    DxcCtx *ctx = (DxcCtx *)p;
    if (!ctx) return;
    if (ctx->as) ctx->as->Release();
    if (ctx->comp) ctx->comp->Release();
    if (ctx->lib) ctx->lib->Release();
    delete ctx;
}
static void dxc_key_init(void) { pthread_key_create(&dxc_key, dxc_ctx_free); }
static DxcCtx *dxc_thread_ctx(void) {
    pthread_once(&dxc_key_once, dxc_key_init);
    DxcCtx *ctx = (DxcCtx *)pthread_getspecific(dxc_key);
    if (ctx) return ctx;
    DxcCreateInstanceProc create = dxc_create();
    if (!create) return NULL;
    IDxcLibrary *lib = NULL; IDxcCompiler *comp = NULL; IDxcAssembler *as = NULL;
    if (create(CLSID_DxcLibrary, __uuidof(IDxcLibrary), (void **)&lib) < 0
        || create(CLSID_DxcCompiler, __uuidof(IDxcCompiler), (void **)&comp) < 0
        || create(CLSID_DxcAssembler, __uuidof(IDxcAssembler), (void **)&as) < 0) {
        if (as) as->Release(); if (comp) comp->Release(); if (lib) lib->Release();
        return NULL;
    }
    ctx = new DxcCtx{lib, comp, as};
    pthread_setspecific(dxc_key, ctx);
    return ctx;
}

static bool find_wave_size_attr(std::string_view sv, size_t *out_lo, size_t *out_hi) {
    static constexpr std::string_view kPat = ", i32 11, !";
    size_t pos = 0;
    while ((pos = sv.find(kPat, pos)) != std::string_view::npos) {
        size_t d = pos + kPat.size();
        if (d < sv.size() && sv[d] >= '0' && sv[d] <= '9') {
            while (d < sv.size() && sv[d] >= '0' && sv[d] <= '9') d++;
            *out_lo = pos;
            *out_hi = d;
            return true;
        }
        pos += kPat.size();
    }
    return false;
}

static bool needs_nan_guard(std::string_view sv) {
    return sv.find("@dx.op.unary.f32(") != std::string_view::npos
        || sv.find("@dx.op.unary.f16(") != std::string_view::npos
        || sv.find("@dx.op.storeOutput.f32(") != std::string_view::npos
        || sv.find("@dx.op.storeOutput.f16(") != std::string_view::npos
        || sv.find("@dx.op.textureStore.f32(") != std::string_view::npos
        || sv.find("@dx.op.textureStore.f16(") != std::string_view::npos;
}

static void *assemble_ll(DxcCtx *ctx, const char *data, size_t len, const char *tag, size_t *out_size) {
    IDxcBlobEncoding *ll = NULL; IDxcOperationResult *r = NULL; IDxcBlob *out = NULL;
    void *result = NULL;
    HRESULT st = -1;
    if (ctx->lib->CreateBlobWithEncodingOnHeapCopy(data, (UINT32)len, 65001, &ll) >= 0
        && ctx->as->AssembleToContainer(ll, &r) >= 0 && r
        && r->GetStatus(&st) >= 0 && st >= 0 && r->GetResult(&out) >= 0 && out) {
        *out_size = out->GetBufferSize();
        result = malloc(*out_size);
        if (result) memcpy(result, out->GetBufferPointer(), *out_size);
    } else if (tag) {
        static std::atomic<int> err_logged{0};
        if (err_logged.fetch_add(1, std::memory_order_relaxed) < 5) {
            IDxcBlobEncoding *eb = NULL;
            if (r && r->GetErrorBuffer(&eb) >= 0 && eb) {
                fprintf(stderr, "[rn] %s assemble failed (st=0x%x): %.*s\n", tag, (unsigned)st, (int)eb->GetBufferSize(), (const char *)eb->GetBufferPointer());
                eb->Release();
            } else {
                fprintf(stderr, "[rn] %s assemble failed (st=0x%x)\n", tag, (unsigned)st);
            }
        }
    }
    if (out) out->Release(); if (r) r->Release(); if (ll) ll->Release();
    return result;
}

// White outlines along dark edges & HDR blowout/streaks: sharpening or temporal ringing takes a pixel next to pure black
// below zero, log()/pow()/sqrt()/rsqrt() of that is NaN, and Metal turns NaN UV lookups and NaN/±Inf stores into bright
// white/colored blowouts (D3D gives black/zero). Guards applied to pixel & compute shaders:
//   - log() (23) and rsqrt() (25) inputs clamped via FMax(x, FLT_MIN / HALF_MIN)
//   - sqrt() (24) inputs clamped via FMax(x, 0.0)
//   - every pixel shader storeOutput.{f32,f16} and compute textureStore.{f32,f16} value goes through
//     select(isnan(v) || isinf(v), 0, v) using `fcmp ugt v, MAX | fcmp ult v, -MAX`
//     (cannot be folded away like fsub v, v, and leaves all finite values intact)
// When FMax is inserted into a module that does not already declare @dx.op.binary.{f32,f16}, the declaration is
// added so DXC assembly never fails silently. (Metal Shader Converter also keeps NaN semantics and clamps NaN
// sample coordinates to 0 via IRCompatibilityFlagDisableNanInfOptimization | IRCompatibilityFlagSampleNanToZero.)
// NULL: nothing to modify (or shader uses wave ops / DXC unavailable).
extern "C" void *rn_dxil_fix(const void *dxil, size_t size, int strip_wave, int nan_guard, size_t *out_size) {
    DxcCtx *ctx = dxc_thread_ctx();
    if (!ctx) return NULL;
    void *result = NULL;
    IDxcBlobEncoding *in = NULL, *text = NULL;
    if (ctx->lib->CreateBlobWithEncodingFromPinned(dxil, (UINT32)size, 0, &in) >= 0
        && ctx->comp->Disassemble(in, &text) >= 0 && text) {
        std::string_view sv((const char *)text->GetBufferPointer(), text->GetBufferSize());
        while (!sv.empty() && sv.back() == 0) sv.remove_suffix(1);

        std::string stripped;
        if (strip_wave) {
            if (sv.find("dx.op.wave") != std::string_view::npos) goto done;
            size_t wlo = 0, whi = 0;
            if (!find_wave_size_attr(sv, &wlo, &whi)) goto done;
            stripped.reserve(sv.size() - (whi - wlo));
            stripped.append(sv.substr(0, wlo));
            stripped.append(sv.substr(whi));
            if (!nan_guard || !needs_nan_guard(stripped)) {
                result = assemble_ll(ctx, stripped.data(), stripped.size(), NULL, out_size);
                goto done;
            }
            sv = stripped;
        } else if (!nan_guard || !needs_nan_guard(sv)) {
            goto done;
        }

        {
            std::string t;
            t.reserve(sv.size() + 4096);
            int k = 0;
            bool has_bin_f32 = false, has_bin_f16 = false;
            bool used_bin_f32 = false, used_bin_f16 = false;
            std::string mod_line;
            size_t pos = 0;
            while (pos < sv.size()) {
                size_t e = sv.find('\n', pos);
                if (e == std::string_view::npos) e = sv.size();
                std::string_view line = sv.substr(pos, e - pos);
                pos = e + 1;
                if (line.find("declare ") != std::string_view::npos) {
                    if (line.find("@dx.op.binary.f32(") != std::string_view::npos) has_bin_f32 = true;
                    if (line.find("@dx.op.binary.f16(") != std::string_view::npos) has_bin_f16 = true;
                    t.append(line); t.push_back('\n');
                    continue;
                }
                bool modified = false;
                auto ensure_mod = [&]() -> std::string & {
                    if (!modified) { mod_line.assign(line); modified = true; }
                    return mod_line;
                };
                std::string_view cur = line;
                // Clamp domain-restricted unary f32 ops: Log (23) -> FLT_MIN, Sqrt (24) -> 0.0, Rsqrt (25) -> FLT_MIN.
                // Match @dx.op.unary.f32( directly so fast-math flags between 'call' and the symbol are not missed.
                size_t u32 = cur.find("@dx.op.unary.f32(");
                if (u32 != std::string_view::npos) {
                    size_t p = u32 + 17;
                    const char *min_lit = NULL;
                    if (cur.compare(p, 14, "i32 23, float ") == 0)      { min_lit = "0x3810000000000000"; p += 14; }
                    else if (cur.compare(p, 14, "i32 24, float ") == 0) { min_lit = "0.000000e+00";       p += 14; }
                    else if (cur.compare(p, 14, "i32 25, float ") == 0) { min_lit = "0x3810000000000000"; p += 14; }
                    if (min_lit) {
                        size_t cl = cur.find(')', p);
                        if (cl != std::string_view::npos && p < cl && cur[p] == '%') {
                            std::string_view v = cur.substr(p, cl - p);
                            char nm[48]; snprintf(nm, sizeof nm, "%%rnlg%d", k++);
                            t.append("  "); t.append(nm);
                            t.append(" = call float @dx.op.binary.f32(i32 35, float ");
                            t.append(v); t.append(", float "); t.append(min_lit); t.append(")\n");
                            ensure_mod().replace(p, cl - p, nm);
                            cur = mod_line;
                            used_bin_f32 = true;
                        }
                    }
                }
                // Clamp domain-restricted unary f16 ops: Log (23) -> HALF_MIN, Sqrt (24) -> 0.0h, Rsqrt (25) -> HALF_MIN.
                size_t u16 = cur.find("@dx.op.unary.f16(");
                if (u16 != std::string_view::npos) {
                    size_t p = u16 + 17;
                    const char *min_lit = NULL;
                    if (cur.compare(p, 13, "i32 23, half ") == 0)      { min_lit = "0xH0400"; p += 13; }
                    else if (cur.compare(p, 13, "i32 24, half ") == 0) { min_lit = "0xH0000"; p += 13; }
                    else if (cur.compare(p, 13, "i32 25, half ") == 0) { min_lit = "0xH0400"; p += 13; }
                    if (min_lit) {
                        size_t cl = cur.find(')', p);
                        if (cl != std::string_view::npos && p < cl && cur[p] == '%') {
                            std::string_view v = cur.substr(p, cl - p);
                            char nm[48]; snprintf(nm, sizeof nm, "%%rnlg%d", k++);
                            t.append("  "); t.append(nm);
                            t.append(" = call half @dx.op.binary.f16(i32 35, half ");
                            t.append(v); t.append(", half "); t.append(min_lit); t.append(")\n");
                            ensure_mod().replace(p, cl - p, nm);
                            cur = mod_line;
                            used_bin_f16 = true;
                        }
                    }
                }
                auto emit_finite_guard = [&](std::string_view v, bool is_f16) -> std::string {
                    char nm[48]; snprintf(nm, sizeof nm, "%%rnnan%d", k++);
                    const char *ty = is_f16 ? "half" : "float";
                    const char *max_lit = is_f16 ? "0xH7BFF" : "0x47EFFFFFE0000000";
                    const char *min_lit = is_f16 ? "0xHFBFF" : "0xC7EFFFFFE0000000";
                    const char *zero = is_f16 ? "0xH0000" : "0.000000e+00";
                    t.append("  "); t.append(nm); t.append("a = fcmp ugt "); t.append(ty); t.push_back(' '); t.append(v); t.append(", "); t.append(max_lit); t.push_back('\n');
                    t.append("  "); t.append(nm); t.append("b = fcmp ult "); t.append(ty); t.push_back(' '); t.append(v); t.append(", "); t.append(min_lit); t.push_back('\n');
                    t.append("  "); t.append(nm); t.append(" = or i1 "); t.append(nm); t.append("a, "); t.append(nm); t.append("b\n");
                    t.append("  "); t.append(nm); t.append("v = select i1 "); t.append(nm); t.append(", "); t.append(ty); t.push_back(' '); t.append(zero); t.append(", "); t.append(ty); t.push_back(' '); t.append(v); t.push_back('\n');
                    std::string rep(nm); rep.push_back('v');
                    return rep;
                };
                size_t a = cur.find("@dx.op.storeOutput.f32(");
                if (a != std::string_view::npos) {
                    size_t close = cur.find(')', a), f = close == std::string_view::npos ? std::string_view::npos : cur.rfind("float ", close);
                    if (f != std::string_view::npos && f + 6 < close && cur[f + 6] == '%') {
                        std::string v(cur.substr(f + 6, close - f - 6));
                        std::string rep = emit_finite_guard(v, false);
                        ensure_mod().replace(f + 6, close - (f + 6), rep);
                        cur = mod_line;
                    }
                }
                size_t a16 = cur.find("@dx.op.storeOutput.f16(");
                if (a16 != std::string_view::npos) {
                    size_t close = cur.find(')', a16), f = close == std::string_view::npos ? std::string_view::npos : cur.rfind("half ", close);
                    if (f != std::string_view::npos && f + 5 < close && cur[f + 5] == '%') {
                        std::string v(cur.substr(f + 5, close - f - 5));
                        std::string rep = emit_finite_guard(v, true);
                        ensure_mod().replace(f + 5, close - (f + 5), rep);
                        cur = mod_line;
                    }
                }
                auto guard_tex_store = [&](std::string_view op, std::string_view tok, bool is_f16) {
                    size_t ts = cur.find(op);
                    if (ts == std::string_view::npos) return;
                    size_t close = cur.find(')', ts);
                    if (close == std::string_view::npos) return;
                    // Collect all `float %...` / `half %...` value args and replace right-to-left so offsets stay valid.
                    size_t spans[4][2]; int nsp = 0;
                    size_t scan = ts + op.size();
                    while (nsp < 4) {
                        size_t p = cur.find(tok, scan);
                        if (p == std::string_view::npos || p >= close) break;
                        size_t vs = p + tok.size();
                        if (vs < close && cur[vs] == '%') {
                            size_t ve = cur.find_first_of(",)", vs);
                            if (ve != std::string_view::npos && ve <= close) {
                                spans[nsp][0] = vs; spans[nsp][1] = ve - vs; nsp++;
                            }
                        }
                        scan = vs;
                    }
                    for (int i = nsp - 1; i >= 0; i--) {
                        std::string v(cur.substr(spans[i][0], spans[i][1]));
                        std::string rep = emit_finite_guard(v, is_f16);
                        ensure_mod().replace(spans[i][0], spans[i][1], rep);
                        cur = mod_line;
                    }
                };
                guard_tex_store("@dx.op.textureStore.f32(", ", float ", false);
                guard_tex_store("@dx.op.textureStore.f16(", ", half ", true);
                t.append(cur); t.push_back('\n');
            }
            if (k) {
                std::string decls;
                if (used_bin_f32 && !has_bin_f32) decls += "declare float @dx.op.binary.f32(i32, float, float) nounwind readnone\n";
                if (used_bin_f16 && !has_bin_f16) decls += "declare half @dx.op.binary.f16(i32, half, half) nounwind readnone\n";
                if (!decls.empty()) {
                    size_t ins = t.find("\nattributes #");
                    if (ins == std::string::npos) ins = t.find("\n!llvm.");
                    if (ins == std::string::npos) ins = t.find("\n!dx.");
                    if (ins != std::string::npos) t.insert(ins + 1, decls);
                    else { t.push_back('\n'); t.append(decls); }
                }
                result = assemble_ll(ctx, t.data(), t.size(), "rn_dxil_nan_guard", out_size);
            } else if (strip_wave) {
                result = assemble_ll(ctx, stripped.data(), stripped.size(), NULL, out_size);
            }
        }
    }
done:
    if (text) text->Release();
    if (in) in->Release();
    return result;
}

extern "C" void *rn_dxil_without_wave_size(const void *dxil, size_t size, size_t *out_size) {
    return rn_dxil_fix(dxil, size, 1, 0, out_size);
}

extern "C" void *rn_dxil_nan_guard(const void *dxil, size_t size, size_t *out_size) {
    return rn_dxil_fix(dxil, size, 0, 1, out_size);
}
