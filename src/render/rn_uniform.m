// Uniform buffers and views.
//
// A uniform buffer is constants (an MTLBuffer) and a resource table: the textures, views and samplers its layout
// names, read out of the contents the engine passes. A shader's resource table (rn_shader.m) then says which of
// them go to which of its registers (rn_draw.m).
#import <Metal/Metal.h>
#include <pthread.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <time.h>
#include "rn.h"

// FRHIUniformBufferLayout after FRHIResource (0x10 bytes in this class, read from live objects): FString Name, TArray Resources (FRHIUniformBufferResource:
// uint16 MemberOffset, uint8 MemberType), five more arrays, uint32 Hash, uint32 ConstantBufferSize
enum { UBL_NAME = 0x10, UBL_RESOURCES = 0x20, UBL_HASH = 0x80, UBL_CONSTANT_SIZE = 0x84, UBL_STATIC_SLOT = 0x8a };
enum { UBMT_TEXTURE = 5, UBMT_SRV, UBMT_UAV, UBMT_SAMPLER, UBMT_RDG_TEXTURE, UBMT_RDG_TEXTURE_ACCESS, UBMT_RDG_TEXTURE_ACCESS_ARRAY,
       UBMT_RDG_TEXTURE_SRV, UBMT_RDG_TEXTURE_UAV, UBMT_RDG_BUFFER_ACCESS, UBMT_RDG_BUFFER_ACCESS_ARRAY, UBMT_RDG_BUFFER_SRV,
       UBMT_RDG_BUFFER_UAV, UBMT_RDG_UNIFORM_BUFFER };
enum { RDG_RESOURCE_RHI = 0x10 };   // FRDGResource: vtable, Name, ResourceRHI

static _Atomic uint64_t nubs, nupdates, nrdg, nrdg_known;
void rn_uniform_stats(uint64_t s[4]) { s[0] = nubs; s[1] = nupdates; s[2] = nrdg; s[3] = nrdg_known; }

// layout hash -> static slot, for the layouts that have one: shaders name their uniform buffers' layouts by hash
static _Atomic uint64_t statics[512];
static void static_note(uint32_t hash, unsigned slot) {
    uint64_t v = (uint64_t)hash << 8 | slot | 1ull << 40;
    for (unsigned i = hash % 512, n = 0; n < 512; i = (i + 1) % 512, n++) {
        uint64_t cur = statics[i];
        if (cur == v) return;
        if (!cur && atomic_compare_exchange_strong(&statics[i], &cur, v)) return;
        if (cur == v) return;
    }
}
unsigned rn_static_slot(uint32_t hash) {
    for (unsigned i = hash % 512, n = 0; n < 512; i = (i + 1) % 512, n++) {
        uint64_t cur = statics[i];
        if (!cur) break;
        if ((uint32_t)(cur >> 8) == hash) return cur & 0xff;
    }
    return 255;
}
// power-of-two shared buffer pool (256 B .. 256 KB): eliminates millions of per-frame kernel allocations
enum { UB_MIN_SHIFT = 8, UB_BUCKETS = 11 };
typedef struct { void *obj; uint64_t seq; } UbRetired;
typedef struct {
    pthread_mutex_t mu;
    void **free_bufs;
    size_t free_n, free_cap, max_free;
    UbRetired *ret;
    size_t ret_head, ret_tail, ret_cap;
} UbBucket;
static UbBucket ub_pool[UB_BUCKETS] = {
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 2048 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 2048 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 2048 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 1024 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 1024 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 512 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 256 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 128 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 64 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 32 },
    { .mu = PTHREAD_MUTEX_INITIALIZER, .max_free = 16 },
};
static int ub_bucket(uint32_t size, uint32_t *out_cap) {
    if (!size || size > (1u << (UB_MIN_SHIFT + UB_BUCKETS - 1))) return -1;
    for (int b = 0; b < UB_BUCKETS; b++) {
        uint32_t c = 1u << (UB_MIN_SHIFT + b);
        if (size <= c) { if (out_cap) *out_cap = c; return b; }
    }
    return -1;
}
static void ub_drain_locked(int b) {
    UbBucket *bk = &ub_pool[b];
    while (bk->ret_head < bk->ret_tail && rn_cmd_done(bk->ret[bk->ret_head].seq)) {
        void *obj = bk->ret[bk->ret_head++].obj;
        if (bk->free_n < bk->max_free) {
            if (bk->free_n == bk->free_cap) {
                bk->free_cap = bk->free_cap ? bk->free_cap * 2 : 128;
                bk->free_bufs = realloc(bk->free_bufs, bk->free_cap * sizeof *bk->free_bufs);
            }
            bk->free_bufs[bk->free_n++] = obj;
        } else {
            CFRelease(obj);
        }
    }
    if (bk->ret_head == bk->ret_tail) { bk->ret_head = bk->ret_tail = 0; }
    else if (bk->ret_head > 4096) {
        size_t live = bk->ret_tail - bk->ret_head;
        memmove(bk->ret, bk->ret + bk->ret_head, live * sizeof *bk->ret);
        bk->ret_head = 0; bk->ret_tail = live;
    }
}
void *rn_buf_pool_alloc(uint32_t size, uint32_t *out_cap) {
    uint32_t cap = 0;
    int b = ub_bucket(size, &cap);
    if (b >= 0) {
        UbBucket *bk = &ub_pool[b];
        pthread_mutex_lock(&bk->mu);
        if (!bk->free_n) ub_drain_locked(b);
        if (bk->free_n > 0) {
            void *obj = bk->free_bufs[--bk->free_n];
            pthread_mutex_unlock(&bk->mu);
            *out_cap = cap;
            return obj;
        }
        pthread_mutex_unlock(&bk->mu);
    }
    id<MTLBuffer> buf = [(__bridge id<MTLDevice>)rn_gpu.mtl newBufferWithLength:b >= 0 ? cap : size options:MTLResourceStorageModeShared];
    rn_track((__bridge void *)buf, 2);
    *out_cap = b >= 0 ? cap : 0;
    return (void *)CFBridgingRetain(buf);
}
void rn_buf_pool_release(void *obj, uint32_t cap) {
    if (!obj) return;
    uint32_t bcap = 0;
    int b = ub_bucket(cap, &bcap);
    if (b < 0 || bcap != cap) { rn_release_later(obj); return; }
    UbBucket *bk = &ub_pool[b];
    pthread_mutex_lock(&bk->mu);
    uint64_t seq = rn_cmd_retire_seq();
    if (bk->ret_tail - bk->ret_head > 64) ub_drain_locked(b);
    if (bk->ret_tail == bk->ret_cap) {
        if (bk->ret_head > 0) {
            size_t live = bk->ret_tail - bk->ret_head;
            memmove(bk->ret, bk->ret + bk->ret_head, live * sizeof *bk->ret);
            bk->ret_head = 0; bk->ret_tail = live;
        }
        if (bk->ret_tail == bk->ret_cap) {
            bk->ret_cap = bk->ret_cap ? bk->ret_cap * 2 : 256;
            bk->ret = realloc(bk->ret, bk->ret_cap * sizeof *bk->ret);
        }
    }
    bk->ret[bk->ret_tail++] = (UbRetired){ obj, seq };
    pthread_mutex_unlock(&bk->mu);
}
void rn_uniform_release(void *obj, uint32_t cap) { rn_buf_pool_release(obj, cap); }
// Exact-size renamed buffer cache (<= 4 MB): guarantees mb.length == size for buffer views & stream sources.
// Bounded at 64 MB total with 5 s idle eviction so transient buffers return cleanly to macOS VM.
enum { EXACT_MAX = 128, EXACT_MAX_BYTES = 4u << 20 };
static const uint64_t EXACT_MAX_TOTAL = 64u << 20;
static const uint64_t EXACT_IDLE_NS = 5000000000ull;
static struct { void *obj; uint64_t size, seq, at_ns; } exact_pool[EXACT_MAX];
static uint64_t exact_total;
static pthread_mutex_t exact_mu = PTHREAD_MUTEX_INITIALIZER;
static void exact_evict_locked(uint64_t now, uint64_t need_room) {
    for (int i = 0; i < EXACT_MAX; i++) {
        if (exact_pool[i].obj && rn_cmd_done(exact_pool[i].seq) && now - exact_pool[i].at_ns >= EXACT_IDLE_NS) {
            CFRelease(exact_pool[i].obj);
            exact_total -= exact_pool[i].size;
            exact_pool[i].obj = NULL;
        }
    }
    while (exact_total + need_room > EXACT_MAX_TOTAL) {
        int oldest = -1;
        for (int i = 0; i < EXACT_MAX; i++) {
            if (exact_pool[i].obj && rn_cmd_done(exact_pool[i].seq) &&
                (oldest < 0 || exact_pool[i].at_ns < exact_pool[oldest].at_ns))
                oldest = i;
        }
        if (oldest < 0) break;
        CFRelease(exact_pool[oldest].obj);
        exact_total -= exact_pool[oldest].size;
        exact_pool[oldest].obj = NULL;
    }
}
void rn_uniform_drain(void) {
    for (int b = 0; b < UB_BUCKETS; b++) {
        pthread_mutex_lock(&ub_pool[b].mu);
        ub_drain_locked(b);
        pthread_mutex_unlock(&ub_pool[b].mu);
    }
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    pthread_mutex_lock(&exact_mu);
    exact_evict_locked(now, 0);
    pthread_mutex_unlock(&exact_mu);
}
void *rn_buf_exact_alloc(uint64_t size) {
    if (!size || size > EXACT_MAX_BYTES) return NULL;
    pthread_mutex_lock(&exact_mu);
    for (int i = 0; i < EXACT_MAX; i++) {
        if (exact_pool[i].obj && exact_pool[i].size == size && rn_cmd_done(exact_pool[i].seq)) {
            void *obj = exact_pool[i].obj;
            exact_pool[i].obj = NULL;
            exact_total -= size;
            pthread_mutex_unlock(&exact_mu);
            return obj;
        }
    }
    pthread_mutex_unlock(&exact_mu);
    return NULL;
}
void rn_buf_exact_release(void *obj, uint64_t size) {
    if (!obj) return;
    if (!size || size > EXACT_MAX_BYTES) { rn_release_later(obj); return; }
    uint64_t seq = rn_cmd_retire_seq();
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    pthread_mutex_lock(&exact_mu);
    exact_evict_locked(now, size);
    if (exact_total + size > EXACT_MAX_TOTAL) {
        pthread_mutex_unlock(&exact_mu);
        rn_release_later(obj);
        return;
    }
    int empty = -1, oldest_done = -1;
    for (int i = 0; i < EXACT_MAX; i++) {
        if (!exact_pool[i].obj) { empty = i; break; }
        if (rn_cmd_done(exact_pool[i].seq) && (oldest_done < 0 || exact_pool[i].seq < exact_pool[oldest_done].seq))
            oldest_done = i;
    }
    int dst = empty >= 0 ? empty : oldest_done;
    if (dst >= 0) {
        if (exact_pool[dst].obj) {
            CFRelease(exact_pool[dst].obj);
            exact_total -= exact_pool[dst].size;
        }
        exact_pool[dst].obj = obj;
        exact_pool[dst].size = size;
        exact_pool[dst].seq = seq;
        exact_pool[dst].at_ns = now;
        exact_total += size;
        pthread_mutex_unlock(&exact_mu);
        return;
    }
    pthread_mutex_unlock(&exact_mu);
    rn_release_later(obj);
}

// reads constants and resource table out of the engine's contents
static void fill(RnRes *r, uint64_t layout, uint64_t contents) {
    RnUB *u = r->data;
    uint32_t size = rd32(layout + UBL_CONSTANT_SIZE);
    if (size) {
        // pooled storage per update: draws already encoded this frame still read the old contents
        uint32_t new_cap = 0;
        void *new_obj = rn_buf_pool_alloc(size, &new_cap);
        memcpy(((__bridge id<MTLBuffer>)new_obj).contents, PTR(contents), size);
        void *old_obj = r->obj;
        uint32_t old_cap = u->cap;
        r->obj = new_obj;
        r->size = size;
        u->cap = new_cap;
        if (old_obj) rn_uniform_release(old_obj, old_cap);
    }
    uint64_t res = rd64(layout + UBL_RESOURCES);
    for (uint32_t i = 0; i < u->nres; i++) {
        unsigned off = rd16(res + 4 * i), type = rd8(res + 4 * i + 2);
        uint64_t p = rd64(contents + off);
        if (type >= UBMT_RDG_TEXTURE && type <= UBMT_RDG_BUFFER_UAV) {   // an FRDGResource: its RHI object
            p = p ? rd64(p + RDG_RESOURCE_RHI) : 0;
            if (p) { nrdg++; if (rn_res_find(p)) nrdg_known++; }
        }
        else if (type < UBMT_TEXTURE || type > UBMT_SAMPLER) p = 0;
        u->res[i] = p;
    }
}
// FUniformBufferRHIRef RHICreateUniformBuffer(const void *Contents, const FRHIUniformBufferLayout *Layout,
//                                             EUniformBufferUsage, EUniformBufferValidation)
static void rhi_CreateUniformBuffer(CPU *c) {
    uint64_t out = A1, contents = A2, layout = A3;
    rn_null_call(c, 37);
    uint32_t n = rd32(layout + UBL_RESOURCES + 8);
    static _Atomic int probe;
    if (probe++ < 6) {
        char name[64] = ""; uint64_t np = rd64(layout + UBL_NAME); uint32_t nl = rd32(layout + UBL_NAME + 8);
        for (uint32_t i = 0; np && i < nl && i < 63; i++) name[i] = (char)rd16(np + 2 * i);
        RN_LOG("uniform buffer layout \"%s\": %u resources, %u bytes of constants\n", name, n, rd32(layout + UBL_CONSTANT_SIZE));
    }
    RnRes *r = rn_res_attach(rd64(out), RN_RES_UNIFORM, NULL);
    RnUB *u = calloc(1, sizeof *u + 8 * (size_t)n);
    u->nres = n; u->layout = layout; u->static_slot = rd8(layout + UBL_STATIC_SLOT); r->data = u;
    if (u->static_slot != 255) static_note(rd32(layout + UBL_HASH), u->static_slot);
    if (contents) fill(r, layout, contents);
    nubs++;
}
// void RHIUpdateUniformBuffer(FRHICommandListBase &, FRHIUniformBuffer *, const void *Contents)
static void rhi_UpdateUniformBuffer(CPU *c) {
    RnRes *r = rn_res_find(A2);
    if (r && r->kind == RN_RES_UNIFORM) { fill(r, ((RnUB *)r->data)->layout, A3); nupdates++; }
}

// ---- views ----
// FRHITextureSRVCreateInfo: Format, MipLevel, NumMipLevels, SRGBOverride (bytes), FirstArraySlice, NumArraySlices (uint16)
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHITexture *, const FRHITextureSRVCreateInfo &)
static void rhi_CreateTextureSRV(CPU *c) {
    uint64_t out = A1, tex = A2, info = A3;
    RnRes *t = rn_res_find(tex);
    id<MTLTexture> view = nil;
    if (t && t->kind == RN_RES_TEXTURE && t->obj) {
        id<MTLTexture> mt = (__bridge id<MTLTexture>)t->obj;
        unsigned fmt = rd8(info), mip = rd8(info + 1), nmips = rd8(info + 2), srgb = rd8(info + 3), first = rd16(info + 4), nslices = rd16(info + 6);
        MTLPixelFormat pf = mt.pixelFormat;
        if (fmt && fmt != t->format) { MTLPixelFormat o = (MTLPixelFormat)rn_metal_format(fmt, 0); if (o) pf = o; }
        if (pf == MTLPixelFormatDepth32Float_Stencil8 && fmt && fmt != t->format) pf = MTLPixelFormatX32_Stencil8;   // PF_X24_G8: the stencil plane
        (void)srgb;
        NSUInteger levels = mt.mipmapLevelCount, faces = mt.textureType == MTLTextureTypeCube || mt.textureType == MTLTextureTypeCubeArray ? 6 : 1,
                   slices = mt.arrayLength * faces;
        if (mip >= levels) mip = 0;
        if (!nmips || mip + nmips > levels) nmips = (unsigned)(levels - mip);
        NSRange sl = NSMakeRange(0, slices);
        if (nslices && mt.arrayLength > 1 && (first + nslices) * faces <= slices) sl = NSMakeRange(first * faces, nslices * faces);
        if (mt.textureType == MTLTextureType2DMultisample || mt.textureType == MTLTextureType3D) view = mt;   // no sub-views of these
        // D3D's view of the stencil plane (X24_TYPELESS_G8_UINT) has the stencil in green, and the engine's shaders read
        // .g (STENCIL_COMPONENT_SWIZZLE); Metal's has it in red. Without this CopyStencilToLightingChannels read 0
        // everywhere: every pixel in lighting channel 0 only, so lights of the other channels (the ones on characters) lit nothing.
        else if (pf == MTLPixelFormatX32_Stencil8)
            view = [mt newTextureViewWithPixelFormat:pf textureType:mt.textureType levels:NSMakeRange(mip, nmips) slices:sl
                                             swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleZero, MTLTextureSwizzleZero)];
        else if (pf == mt.pixelFormat && mip == 0 && nmips == levels && sl.location == 0 && sl.length == slices) view = mt;
        else view = [mt newTextureViewWithPixelFormat:pf textureType:mt.textureType levels:NSMakeRange(mip, nmips) slices:sl];
        if (!view) view = mt;
    }
    rn_null_call(c, 53);
    if (view) rn_res_attach(rd64(out), RN_RES_SRV, (void *)CFBridgingRetain(view));
}
// a buffer view: the buffer, a range of it, and for typed buffers (Buffer<float4>...) the element format
static void buffer_view(uint64_t guest, int kind, uint64_t buffer, uint32_t offset, unsigned format) {
    RnRes *r = rn_res_attach(guest, kind, NULL);
    RnBufferView *v = calloc(1, sizeof *v);
    // A view of an index buffer made without a format reads its indices (D3D12View.cpp: R16_UINT or R32_UINT by the
    // buffer's stride). The skin cache's tangent pass reads triangles that way.
    if (!format && kind == RN_RES_SRV_BUFFER && (rd32(buffer + 0x28) & 1u << 15)) format = rd32(buffer + 0x24) == 2 ? 32 : 28;   // BUF_IndexBuffer; PF_R16_UINT, PF_R32_UINT
    v->buffer = buffer; v->offset = offset; v->format = format;
    r->data = v;
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(const FShaderResourceViewInitializer &): Buffer,
// StartOffsetBytes, NumElements, Format
static void rhi_CreateBufferSRV_Init(CPU *c) {
    uint64_t out = A1, init = A2, buffer = rd64(init); uint32_t off = rd32(init + 8); unsigned fmt = rd8(init + 0x10);
    rn_null_call(c, 54);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, off, fmt);
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHIBuffer *, uint32 Stride, uint8 Format)
static void rhi_CreateBufferSRV_Format(CPU *c) {
    uint64_t out = A1, buffer = A2; unsigned fmt = (uint8_t)AN(4);
    rn_null_call(c, 55);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, 0, fmt);
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHIBuffer *)
static void rhi_CreateBufferSRV(CPU *c) {
    uint64_t out = A1, buffer = A2;
    rn_null_call(c, 56);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, 0, 0);
}

// ---- unordered access views ----
static void texture_uav(CPU *c, int slot, uint64_t out, uint64_t tex, unsigned mip, unsigned fmt, unsigned first, unsigned nslices) {
    RnRes *t = rn_res_find(tex);
    id<MTLTexture> view = nil;
    if (t && t->kind == RN_RES_TEXTURE && t->obj) {
        id<MTLTexture> mt = (__bridge id<MTLTexture>)t->obj;
        MTLPixelFormat pf = mt.pixelFormat;
        if (fmt && fmt != t->format) { MTLPixelFormat o = (MTLPixelFormat)rn_metal_format(fmt, 0); if (o) pf = o; }
        NSUInteger faces = mt.textureType == MTLTextureTypeCube || mt.textureType == MTLTextureTypeCubeArray ? 6 : 1, slices = mt.arrayLength * faces;
        if (mip >= mt.mipmapLevelCount) mip = 0;
        NSRange sl = NSMakeRange(0, mt.textureType == MTLTextureType3D ? 1 : slices);
        MTLTextureType type = mt.textureType;
        if (faces == 6) type = MTLTextureType2DArray;       // written as an array of faces
        if (nslices && first + nslices <= slices && mt.textureType != MTLTextureType3D) sl = NSMakeRange(first, nslices);
        if (mip == 0 && pf == mt.pixelFormat && type == mt.textureType && sl.length == slices) view = mt;
        else view = [mt newTextureViewWithPixelFormat:pf textureType:type levels:NSMakeRange(mip, 1) slices:sl];
        if (!view) view = mt;
    }
    rn_null_call(c, slot);
    if (view) rn_res_attach(rd64(out), RN_RES_UAV, (void *)CFBridgingRetain(view));
}
// (FRHITexture *, uint32 MipLevel, uint8 Format, uint16 FirstArraySlice, uint16 NumArraySlices)
static void rhi_CreateTextureUAV_FormatSlices(CPU *c) { texture_uav(c, 48, A1, A2, (uint32_t)A3, (uint8_t)AN(4), (uint16_t)AN(5), (uint16_t)AN(6)); }
// (FRHITexture *, uint32 MipLevel, uint8 Format)
static void rhi_CreateTextureUAV_Format(CPU *c) { texture_uav(c, 49, A1, A2, (uint32_t)A3, (uint8_t)AN(4), 0, 0); }
// (FRHITexture *, uint32 MipLevel, uint16 FirstArraySlice, uint16 NumArraySlices)
static void rhi_CreateTextureUAV_Slices(CPU *c) { texture_uav(c, 50, A1, A2, (uint32_t)A3, 0, (uint16_t)AN(4), (uint16_t)AN(5)); }
// (FRHITexture *, uint32 MipLevel)
static void rhi_CreateTextureUAV(CPU *c) { texture_uav(c, 51, A1, A2, (uint32_t)A3, 0, 0, 0); }
// (FRHIBuffer *, uint8 Format)
static void rhi_CreateBufferUAV_Format(CPU *c) {
    uint64_t out = A1, buffer = A2; unsigned fmt = (uint8_t)A3;
    rn_null_call(c, 47);
    if (buffer) buffer_view(rd64(out), RN_RES_UAV_BUFFER, buffer, 0, fmt);
}
// (FRHIBuffer *, bool bUseUAVCounter, bool bAppendBuffer)
static void rhi_CreateBufferUAV(CPU *c) {
    uint64_t out = A1, buffer = A2;
    rn_null_call(c, 52);
    if (buffer) buffer_view(rd64(out), RN_RES_UAV_BUFFER, buffer, 0, 0);
}

void rn_uniform_build(void) {
    rn_rhi_set(47, rhi_CreateBufferUAV_Format); rn_rhi_set(52, rhi_CreateBufferUAV);
    rn_rhi_set(48, rhi_CreateTextureUAV_FormatSlices); rn_rhi_set(49, rhi_CreateTextureUAV_Format);
    rn_rhi_set(50, rhi_CreateTextureUAV_Slices); rn_rhi_set(51, rhi_CreateTextureUAV);
    rn_rhi_set(37, rhi_CreateUniformBuffer);
    rn_rhi_set(38, rhi_UpdateUniformBuffer);
    rn_rhi_set(53, rhi_CreateTextureSRV);
    rn_rhi_set(54, rhi_CreateBufferSRV_Init);
    rn_rhi_set(55, rhi_CreateBufferSRV_Format);
    rn_rhi_set(56, rhi_CreateBufferSRV);
}
