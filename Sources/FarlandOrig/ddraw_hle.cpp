#include <atomic>
#include <algorithm>
#include "win32_env.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace ftorig {

static constexpr uint32_t DD_OK = 0;
static constexpr uint32_t DDSD_CAPS            = 0x00000001u;
static constexpr uint32_t DDSD_HEIGHT          = 0x00000002u;
static constexpr uint32_t DDSD_WIDTH           = 0x00000004u;
static constexpr uint32_t DDSD_PITCH           = 0x00000008u;
static constexpr uint32_t DDSD_PIXELFORMAT     = 0x00001000u;
static constexpr uint32_t DDSCAPS_BACKBUFFER   = 0x00000004u;
static constexpr uint32_t DDSCAPS_COMPLEX      = 0x00000008u;
static constexpr uint32_t DDSCAPS_FLIP         = 0x00000010u;
static constexpr uint32_t DDSCAPS_PRIMARYSURFACE = 0x00000200u;
static constexpr uint32_t DDBLT_COLORFILL      = 0x00000400u;
static constexpr uint32_t DDBLT_DDFX           = 0x00000800u;
static constexpr uint32_t DDBLT_KEYSRC         = 0x00008000u;
static constexpr uint32_t DDBLT_KEYSRCOVERRIDE = 0x00010000u;
static constexpr uint32_t DDBLTFX_MIRRORLEFTRIGHT = 0x00000002u;
static constexpr uint32_t DDBLTFX_MIRRORUPDOWN    = 0x00000004u;
static constexpr uint32_t DDBLTFAST_SRCCOLORKEY = 0x00000001u;
static constexpr uint32_t DDCKEY_SRCBLT        = 0x00000008u;

void Win32Env::init_default_palette(DDrawPalette& pal) {
    for (int i = 0; i < 256; ++i) {
        uint8_t v = uint8_t(i);
        pal.entries[i] = 0xFF000000u | (uint32_t(v) << 16) | (uint32_t(v) << 8) | v;
        pal.raw_pe[i * 4 + 0] = v;
        pal.raw_pe[i * 4 + 1] = v;
        pal.raw_pe[i * 4 + 2] = v;
        pal.raw_pe[i * 4 + 3] = 0;
    }
    // Windows standard 16 system colors at 0..9 and 246..255
    static const uint32_t sys_lo[10] = {
        0xFF000000, 0xFF800000, 0xFF008000, 0xFF808000, 0xFF000080,
        0xFF800080, 0xFF008080, 0xFFC0C0C0, 0xFFC0DCC0, 0xFFA6CAF0
    };
    static const uint32_t sys_hi[10] = {
        0xFFFFFBF0, 0xFFA0A0A4, 0xFF808080, 0xFFFF0000, 0xFF00FF00,
        0xFFFFFF00, 0xFF0000FF, 0xFFFF00FF, 0xFF00FFFF, 0xFFFFFFFF
    };
    for (int i = 0; i < 10; ++i) {
        pal.entries[i] = sys_lo[i];
        pal.raw_pe[i * 4 + 0] = uint8_t((sys_lo[i] >> 16) & 0xFF);
        pal.raw_pe[i * 4 + 1] = uint8_t((sys_lo[i] >> 8) & 0xFF);
        pal.raw_pe[i * 4 + 2] = uint8_t(sys_lo[i] & 0xFF);
        int hi = 246 + i;
        pal.entries[hi] = sys_hi[i];
        pal.raw_pe[hi * 4 + 0] = uint8_t((sys_hi[i] >> 16) & 0xFF);
        pal.raw_pe[hi * 4 + 1] = uint8_t((sys_hi[i] >> 8) & 0xFF);
        pal.raw_pe[hi * 4 + 2] = uint8_t(sys_hi[i] & 0xFF);
    }
}

uint8_t Win32Env::nearest_palette_index(const DDrawPalette& pal, uint32_t colorref) {
    int r = int(colorref & 0xFFu);
    int g = int((colorref >> 8) & 0xFFu);
    int b = int((colorref >> 16) & 0xFFu);
    int best_i = 255;
    int best_d = 0x7FFFFFFF;
    for (int i = 0; i < 256; ++i) {
        uint32_t c = pal.entries[i];
        int pr = int((c >> 16) & 0xFFu);
        int pg = int((c >> 8) & 0xFFu);
        int pb = int(c & 0xFFu);
        int dr = r - pr, dg = g - pg, db = b - pb;
        int d = dr * dr + dg * dg + db * db;
        if (d < best_d) { best_d = d; best_i = i; if (d == 0) break; }
    }
    return uint8_t(best_i);
}

void Win32Env::composite_primary_to_rgba() {
    auto it = dd_surfaces.find(primary_surface_ptr);
    if (it == dd_surfaces.end()) return;
    const DDrawSurface& surf = it->second;
    if (!surf.pixels_va || !cpu.valid_addr(surf.pixels_va, uint32_t(surf.pitch * surf.height))) return;

    const DDrawPalette* pal = nullptr;
    if (surf.palette_ptr) {
        auto pit = dd_palettes.find(surf.palette_ptr);
        if (pit != dd_palettes.end()) pal = &pit->second;
    }
    if (!pal && !dd_palettes.empty()) {
        pal = &dd_palettes.begin()->second;
    }
    static DDrawPalette fallback_pal;
    static bool fallback_init = false;
    if (!fallback_init) { init_default_palette(fallback_pal); fallback_init = true; }
    if (!pal) pal = &fallback_pal;

    int w = std::min(SCREEN_W, surf.width);
    int h = std::min(SCREEN_H, surf.height);
    const uint8_t* src_base = cpu.mem + surf.pixels_va;
    for (int y = 0; y < h; ++y) {
        const uint8_t* row = src_base + y * surf.pitch;
        uint32_t* dst = framebuffer + y * SCREEN_W;
        for (int x = 0; x < w; ++x) {
            dst[x] = pal->entries[row[x]];
        }
    }
    fb_dirty = true;
    ++present_count;
}

// Draws a crisp 2px blinking yellow isometric diamond outline directly on the 640x480 ground backbuffer
// at the EXACT (dx0, dy0) where FT.EXE (Blt) / FT2.EXE (BltFast) renders the hovered tile cursor.
// Because FT1/FT2 render the tile cursor BEFORE drawing character sprites & foreground cliffs/trees,
// the yellow outline naturally appears BEHIND characters and can NEVER drift from the game's tile coordinates!
static void draw_ground_hover_diamond(Win32Env& env, DDrawSurface& dst, int dx0, int dy0) {
    if (dst.is_primary || dst.width != SCREEN_W || dst.height != SCREEN_H) return;
    const DDrawPalette* pal = nullptr;
    if (dst.palette_ptr && env.dd_palettes.count(dst.palette_ptr)) {
        pal = &env.dd_palettes[dst.palette_ptr];
    } else if (env.primary_surface_ptr && env.dd_surfaces.count(env.primary_surface_ptr) &&
               env.dd_surfaces[env.primary_surface_ptr].palette_ptr &&
               env.dd_palettes.count(env.dd_surfaces[env.primary_surface_ptr].palette_ptr)) {
        pal = &env.dd_palettes[env.dd_surfaces[env.primary_surface_ptr].palette_ptr];
    } else if (!env.dd_palettes.empty()) {
        pal = &env.dd_palettes.begin()->second;
    }
    if (!pal) return;

    // Smooth ~260ms blink between vivid neon yellow and bright cream-yellow in the active 256-color palette
    bool bright = ((uint64_t(env.virtual_ms) / 260ULL) & 1ULL) == 0;
    int tr = 255, tg = 255, tb = bright ? 56 : 210;
    uint8_t col_idx = 0;
    int best_d = 0x7FFFFFFF;
    for (int i = 0; i < 256; ++i) {
        uint32_t e = pal->entries[i];
        int dr = int((e >> 16) & 0xFF) - tr;
        int dg = int((e >> 8) & 0xFF) - tg;
        int db = int(e & 0xFF) - tb;
        int d = dr * dr + dg * dg + db * db;
        if (d < best_d) { best_d = d; col_idx = uint8_t(i); }
    }

    uint8_t* dbase = env.cpu.mem + dst.pixels_va;
    auto put_px = [&](int x, int y) {
        if (x >= 0 && x < dst.width && y >= 0 && y < dst.height) {
            dbase[y * dst.pitch + x] = col_idx;
        }
    };
    // Crisp 2px-wide isometric diamond perimeter for 64x32 tile at (dx0, dy0), center (dx0+32, dy0+16)
    for (int row = 0; row < 32; ++row) {
        int y = dy0 + row;
        if (y < 0 || y >= dst.height) continue;
        int dy = (row < 16) ? (15 - row) : (row - 16);
        int span = 31 - dy * 2; // 1, 3, 5, ..., 31, 31, ..., 1
        int xl = dx0 + 32 - span - 1;
        int xr = dx0 + 32 + span;
        put_px(xl, y);
        put_px(xl + 1, y);
        put_px(xr - 1, y);
        put_px(xr, y);
        if (row == 0 || row == 31) {
            put_px(dx0 + 31, y);
            put_px(dx0 + 32, y);
        }
    }
}

static bool is_hover_tile_cursor_blit(const DDrawSurface& src, const DDrawSurface& dst,
                                      bool use_ck, uint32_t ck_lo, int sx0, int sy0, int sw, int sh) {
    return !dst.is_primary && dst.width == SCREEN_W && dst.height == SCREEN_H &&
           src.width == 552 && src.height == 128 && use_ck && ck_lo == 249u &&
           sx0 == 64 && sy0 == 32 && sw == 64 && sh == 32;
}

static uint32_t create_surface_com(Win32Env& env, int w, int h, uint32_t caps, bool is_primary, bool is_back);

static uint32_t ensure_ddsurface_vtbl(Win32Env& env) {
    if (env.ddsurface_vtbl_va) return env.ddsurface_vtbl_va;

    std::vector<std::function<void(X86Cpu&)>> vt(36);
    for (int i = 0; i < 36; ++i) {
        // Methods without a real implementation: logged once so a missing feature is visible in the log.
        vt[i] = [i](X86Cpu& c) {
            log_limited("com", "DDSurface.vt" + std::to_string(i), 2, LOG_WARN,
                        "미구현 DirectDrawSurface 메서드 vtable[" + std::to_string(i) + "] 호출 this=" + std::to_string(c.arg(0)) + " (DD_OK 반환)");
            c.ret_stdcall(DD_OK, 1);
        };
    }
    // 0: QueryInterface(this, riid, ppv)
    vt[0] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0), ppv = c.arg(2);
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end()) it->second.ref_count++;
        if (ppv) c.write32(ppv, self);
        c.ret_stdcall(DD_OK, 3);
    };
    // 1: AddRef(this)
    vt[1] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0);
        uint32_t rc = 2;
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end()) rc = uint32_t(++it->second.ref_count);
        c.ret_stdcall(rc, 1);
    };
    // 2: Release(this) — frees pixel RAM & recycles COM pointer so long sessions never exhaust stubs/COM/heap!
    vt[2] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0);
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end()) {
            int32_t rc = --it->second.ref_count;
            if (rc > 0) {
                c.ret_stdcall(uint32_t(rc), 1);
                return;
            }
            if (!it->second.is_primary && !it->second.is_backbuffer) {
                if (it->second.active_dc) {
                    env.gdi_dcs.erase(it->second.active_dc);
                }
                if (it->second.pixels_va) {
                    env.guest_free(it->second.pixels_va);
                }
                env.dd_surfaces.erase(it);
                env.free_dds_ptrs.push_back(self);
            } else {
                // Keep primary/backbuffer alive if guest releases a duplicate handle
                it->second.ref_count = 1;
            }
        }
        c.ret_stdcall(0, 1);
    };
    // 3: AddAttachedSurface(this, surf)
    vt[3] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end()) it->second.attached_back = c.arg(1);
        c.ret_stdcall(DD_OK, 2);
    };
    // 5: Blt(this, lpDestRect, lpDDSrcSurface, lpSrcRect, dwFlags, lpDDBltFx)
    vt[5] = [&env](X86Cpu& c) {
        uint32_t dst_ptr = c.arg(0);
        uint32_t dst_rc_va = c.arg(1);
        uint32_t src_ptr = c.arg(2);
        uint32_t src_rc_va = c.arg(3);
        uint32_t flags = c.arg(4);
        uint32_t fx_va = c.arg(5);

        auto dit = env.dd_surfaces.find(dst_ptr);
        if (dit == env.dd_surfaces.end()) { c.ret_stdcall(DD_OK, 6); return; }
        DDrawSurface& dst = dit->second;

        int dx0 = 0, dy0 = 0, dx1 = dst.width, dy1 = dst.height;
        if (dst_rc_va) {
            dx0 = int32_t(c.read32(dst_rc_va + 0));
            dy0 = int32_t(c.read32(dst_rc_va + 4));
            dx1 = int32_t(c.read32(dst_rc_va + 8));
            dy1 = int32_t(c.read32(dst_rc_va + 12));
        }
        int dw = dx1 - dx0, dh = dy1 - dy0;

        if (flags & DDBLT_COLORFILL) {
            uint8_t fill = fx_va ? uint8_t(c.read32(fx_va + 0x50) & 0xFFu) : 0;
            int cx0 = std::max(0, dx0), cy0 = std::max(0, dy0);
            int cx1 = std::min(dst.width, dx1), cy1 = std::min(dst.height, dy1);
            for (int y = cy0; y < cy1; ++y) {
                if (cx1 > cx0) {
                    std::memset(c.mem + dst.pixels_va + y * dst.pitch + cx0, fill, size_t(cx1 - cx0));
                }
            }
            if (dst.is_primary) env.composite_primary_to_rgba();
            c.ret_stdcall(DD_OK, 6);
            return;
        }

        auto sit = env.dd_surfaces.find(src_ptr);
        if (sit == env.dd_surfaces.end() || dw <= 0 || dh <= 0) {
            c.ret_stdcall(DD_OK, 6);
            return;
        }
        const DDrawSurface& src = sit->second;
        int sx0 = 0, sy0 = 0, sx1 = src.width, sy1 = src.height;
        if (src_rc_va) {
            sx0 = int32_t(c.read32(src_rc_va + 0));
            sy0 = int32_t(c.read32(src_rc_va + 4));
            sx1 = int32_t(c.read32(src_rc_va + 8));
            sy1 = int32_t(c.read32(src_rc_va + 12));
        }
        int sw = sx1 - sx0, sh = sy1 - sy0;
        if (sw <= 0 || sh <= 0) { c.ret_stdcall(DD_OK, 6); return; }

        bool use_ck = false;
        uint32_t ck_lo = 0, ck_hi = 0;
        if ((flags & DDBLT_KEYSRC) && src.has_src_ckey) {
            use_ck = true; ck_lo = src.src_ckey_lo; ck_hi = src.src_ckey_hi;
        } else if ((flags & DDBLT_KEYSRCOVERRIDE) && fx_va) {
            use_ck = true;
            ck_lo = c.read32(fx_va + 0x5C);
            ck_hi = c.read32(fx_va + 0x60);
        }

        uint32_t ddfx = ((flags & DDBLT_DDFX) && fx_va) ? c.read32(fx_va + 0x04) : 0;
        bool mirror_lr = (ddfx & DDBLTFX_MIRRORLEFTRIGHT) != 0;
        bool mirror_ud = (ddfx & DDBLTFX_MIRRORUPDOWN) != 0;

        uint8_t* dbase = c.mem + dst.pixels_va;
        const uint8_t* sbase = c.mem + src.pixels_va;

        if (dw == sw && dh == sh && !mirror_lr && !mirror_ud) {
            // 1:1 non-mirrored blit (fast path)
            int x0 = std::max(0, dx0), y0 = std::max(0, dy0);
            int x1 = std::min(dst.width, dx1), y1 = std::min(dst.height, dy1);
            int ox = sx0 - dx0, oy = sy0 - dy0;
            if (x0 + ox < 0) x0 = -ox;
            if (y0 + oy < 0) y0 = -oy;
            if (x1 + ox > src.width) x1 = src.width - ox;
            if (y1 + oy > src.height) y1 = src.height - oy;
            if (x1 > x0 && y1 > y0) {
                bool rev_y = (src_ptr == dst_ptr && oy < 0);
                int y_start = rev_y ? (y1 - 1) : y0;
                int y_end   = rev_y ? (y0 - 1) : y1;
                int y_step  = rev_y ? -1 : 1;
                for (int y = y_start; y != y_end; y += y_step) {
                    uint8_t* drow = dbase + y * dst.pitch + x0;
                    const uint8_t* srow = sbase + (y + oy) * src.pitch + (x0 + ox);
                    int len = x1 - x0;
                    if (!use_ck) {
                        std::memmove(drow, srow, size_t(len));
                    } else {
                        for (int i = 0; i < len; ++i) {
                            uint8_t px = srow[i];
                            if (px < ck_lo || px > ck_hi) drow[i] = px;
                        }
                    }
                }
            }
            if (is_hover_tile_cursor_blit(src, dst, use_ck, ck_lo, sx0, sy0, sw, sh)) {
                draw_ground_hover_diamond(env, dst, dx0, dy0);
            }
        } else {
            // General blit supporting horizontal/vertical mirror (DDBLTFX_MIRRORLEFTRIGHT/UPDOWN) & scaling
            int y0 = std::max(0, dy0), y1 = std::min(dst.height, dy1);
            int x0 = std::max(0, dx0), x1 = std::min(dst.width, dx1);
            for (int y = y0; y < y1; ++y) {
                int rel_y = ((y - dy0) * sh) / dh;
                int sy = mirror_ud ? (sy1 - 1 - rel_y) : (sy0 + rel_y);
                if (sy < 0 || sy >= src.height) continue;
                uint8_t* drow = dbase + y * dst.pitch;
                const uint8_t* srow = sbase + sy * src.pitch;
                for (int x = x0; x < x1; ++x) {
                    int rel_x = ((x - dx0) * sw) / dw;
                    int sx = mirror_lr ? (sx1 - 1 - rel_x) : (sx0 + rel_x);
                    if (sx < 0 || sx >= src.width) continue;
                    uint8_t px = srow[sx];
                    if (!use_ck || px < ck_lo || px > ck_hi) drow[x] = px;
                }
            }
        }
        if (dst.is_primary) env.composite_primary_to_rgba();
        c.ret_stdcall(DD_OK, 6);
    };
    // 7: BltFast(this, dwX, dwY, lpDDSrcSurface, lpSrcRect, dwTrans)
    vt[7] = [&env](X86Cpu& c) {
        uint32_t dst_ptr = c.arg(0);
        int dx = int32_t(c.arg(1));
        int dy = int32_t(c.arg(2));
        uint32_t src_ptr = c.arg(3);
        uint32_t src_rc_va = c.arg(4);
        uint32_t trans = c.arg(5);

        auto dit = env.dd_surfaces.find(dst_ptr);
        auto sit = env.dd_surfaces.find(src_ptr);
        if (dit == env.dd_surfaces.end() || sit == env.dd_surfaces.end()) {
            c.ret_stdcall(DD_OK, 6); return;
        }
        DDrawSurface& dst = dit->second;
        const DDrawSurface& src = sit->second;
        int sx0 = 0, sy0 = 0, sx1 = src.width, sy1 = src.height;
        if (src_rc_va) {
            sx0 = int32_t(c.read32(src_rc_va + 0));
            sy0 = int32_t(c.read32(src_rc_va + 4));
            sx1 = int32_t(c.read32(src_rc_va + 8));
            sy1 = int32_t(c.read32(src_rc_va + 12));
        }
        int sw = sx1 - sx0, sh = sy1 - sy0;
        bool use_ck = (trans & DDBLTFAST_SRCCOLORKEY) && src.has_src_ckey;
        uint8_t* dbase = c.mem + dst.pixels_va;
        const uint8_t* sbase = c.mem + src.pixels_va;
        for (int row = 0; row < sh; ++row) {
            int y = dy + row, sy = sy0 + row;
            if (y < 0 || y >= dst.height || sy < 0 || sy >= src.height) continue;
            for (int col = 0; col < sw; ++col) {
                int x = dx + col, sx = sx0 + col;
                if (x < 0 || x >= dst.width || sx < 0 || sx >= src.width) continue;
                uint8_t px = sbase[sy * src.pitch + sx];
                if (!use_ck || px < src.src_ckey_lo || px > src.src_ckey_hi) {
                    dbase[y * dst.pitch + x] = px;
                }
            }
        }
        if (is_hover_tile_cursor_blit(src, dst, use_ck, src.src_ckey_lo, sx0, sy0, sw, sh)) {
            draw_ground_hover_diamond(env, dst, dx, dy);
        }
        if (dst.is_primary) env.composite_primary_to_rgba();
        c.ret_stdcall(DD_OK, 6);
    };
    // 11: Flip(this, lpOverride, dwFlags)
    vt[11] = [&env](X86Cpu& c) {
        auto dit = env.dd_surfaces.find(c.arg(0));
        if (dit != env.dd_surfaces.end() && dit->second.attached_back) {
            auto bit = env.dd_surfaces.find(dit->second.attached_back);
            if (bit != env.dd_surfaces.end()) {
                // Swap pixel buffers between primary and backbuffer
                std::swap(dit->second.pixels_va, bit->second.pixels_va);
                env.composite_primary_to_rgba();
            }
        }
        c.ret_stdcall(DD_OK, 3);
    };
    // 12: GetAttachedSurface(this, lpDDSCaps, lplpDDAttachedSurface)
    vt[12] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0), out_pp = c.arg(2);
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end() && out_pp) {
            if (!it->second.attached_back) {
                it->second.attached_back = create_surface_com(env, it->second.width, it->second.height,
                                                              DDSCAPS_BACKBUFFER, false, true);
            }
            c.write32(out_pp, it->second.attached_back);
        }
        c.ret_stdcall(DD_OK, 3);
    };
    // 13: GetBltStatus(this, flags)
    vt[13] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 2); };
    // 14: GetCaps(this, lpCaps)
    vt[14] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end() && c.arg(1)) c.write32(c.arg(1), it->second.caps);
        c.ret_stdcall(DD_OK, 2);
    };
    // 15: GetClipper(this, lplpClipper)
    vt[15] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end() && c.arg(1)) c.write32(c.arg(1), it->second.clipper_ptr);
        c.ret_stdcall(DD_OK, 2);
    };
    // 17: GetDC(this, lphDC)
    vt[17] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0), out_hdc = c.arg(1);
        uint32_t hdc = env.alloc_handle();
        GdiDC dc;
        dc.hdc = hdc;
        dc.surface_ptr = self;
        env.gdi_dcs[hdc] = dc;
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end()) it->second.active_dc = hdc;
        if (out_hdc) c.write32(out_hdc, hdc);
        c.ret_stdcall(DD_OK, 2);
    };
    // 18: GetFlipStatus(this, flags)
    vt[18] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 2); };
    // 20: GetPalette(this, lplpPal)
    vt[20] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end() && c.arg(1)) c.write32(c.arg(1), it->second.palette_ptr);
        c.ret_stdcall(DD_OK, 2);
    };
    // 21: GetPixelFormat(this, lpDDPF)
    vt[21] = [](X86Cpu& c) {
        uint32_t pf = c.arg(1);
        if (pf) {
            c.write32(pf + 0, 32);
            c.write32(pf + 4, 0x60u); // DDPF_RGB | DDPF_PALETTEINDEXED8
            c.write32(pf + 8, 0);
            c.write32(pf + 12, 8);
        }
        c.ret_stdcall(DD_OK, 2);
    };
    // 22: GetSurfaceDesc(this, lpDesc)
    vt[22] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        uint32_t desc = c.arg(1);
        if (it != env.dd_surfaces.end() && desc) {
            const DDrawSurface& s = it->second;
            c.write32(desc + 0x00, 108);
            c.write32(desc + 0x04, DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PITCH | DDSD_PIXELFORMAT);
            c.write32(desc + 0x08, uint32_t(s.height));
            c.write32(desc + 0x0C, uint32_t(s.width));
            c.write32(desc + 0x10, uint32_t(s.pitch));
            c.write32(desc + 0x24, s.pixels_va);
            c.write32(desc + 0x48, 32);
            c.write32(desc + 0x4C, 0x60u);
            c.write32(desc + 0x54, 8);
            c.write32(desc + 0x68, s.caps);
        }
        c.ret_stdcall(DD_OK, 2);
    };
    // 24: IsLost(this)
    vt[24] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); };
    // 25: Lock(this, lpDestRect, lpDDSurfaceDesc, dwFlags, hEvent)
    vt[25] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        uint32_t rc_va = c.arg(1);
        uint32_t desc = c.arg(2);
        if (it != env.dd_surfaces.end() && desc) {
            const DDrawSurface& s = it->second;
            uint32_t ptr = s.pixels_va;
            if (rc_va) {
                int x = int32_t(c.read32(rc_va + 0));
                int y = int32_t(c.read32(rc_va + 4));
                if (x >= 0 && y >= 0 && x < s.width && y < s.height) {
                    ptr += uint32_t(y * s.pitch + x);
                }
            }
            c.write32(desc + 0x04, DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PITCH | DDSD_PIXELFORMAT);
            c.write32(desc + 0x08, uint32_t(s.height));
            c.write32(desc + 0x0C, uint32_t(s.width));
            c.write32(desc + 0x10, uint32_t(s.pitch));
            c.write32(desc + 0x24, ptr);
            c.write32(desc + 0x48, 32);
            c.write32(desc + 0x4C, 0x60u);
            c.write32(desc + 0x54, 8);
            c.write32(desc + 0x68, s.caps);
        }
        c.ret_stdcall(DD_OK, 5);
    };
    // 26: ReleaseDC(this, hDC)
    vt[26] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0), hdc = c.arg(1);
        env.gdi_dcs.erase(hdc);
        auto it = env.dd_surfaces.find(self);
        if (it != env.dd_surfaces.end()) {
            it->second.active_dc = 0;
            if (it->second.is_primary) env.composite_primary_to_rgba();
        }
        c.ret_stdcall(DD_OK, 2);
    };
    // 27: Restore(this)
    vt[27] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); };
    // 28: SetClipper(this, lpClipper)
    vt[28] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end()) it->second.clipper_ptr = c.arg(1);
        c.ret_stdcall(DD_OK, 2);
    };
    // 29: SetColorKey(this, dwFlags, lpDDColorKey)
    vt[29] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        uint32_t flags = c.arg(1);
        uint32_t ck_va = c.arg(2);
        if (it != env.dd_surfaces.end() && (flags & DDCKEY_SRCBLT)) {
            if (ck_va) {
                it->second.has_src_ckey = true;
                it->second.src_ckey_lo = c.read32(ck_va);
                it->second.src_ckey_hi = c.read32(ck_va + 4);
            } else {
                it->second.has_src_ckey = false;
            }
        }
        c.ret_stdcall(DD_OK, 3);
    };
    // 31: SetPalette(this, lpPalette)
    vt[31] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end()) {
            it->second.palette_ptr = c.arg(1);
            if (it->second.is_primary) env.composite_primary_to_rgba();
        }
        c.ret_stdcall(DD_OK, 2);
    };
    // 32: Unlock(this, lpSurfaceData)
    vt[32] = [&env](X86Cpu& c) {
        auto it = env.dd_surfaces.find(c.arg(0));
        if (it != env.dd_surfaces.end() && it->second.is_primary) {
            env.composite_primary_to_rgba();
        }
        c.ret_stdcall(DD_OK, 2);
    };

    // Allocate shared IDirectDrawSurface vtable & 36 stubs ONCE!
    uint32_t proto = env.alloc_com_object(vt);
    env.ddsurface_vtbl_va = env.cpu.read32(proto);
    return env.ddsurface_vtbl_va;
}

static uint32_t create_surface_com(Win32Env& env, int w, int h, uint32_t caps, bool is_primary, bool is_back) {
    int pitch = (w + 3) & ~3;
    uint32_t pix_va = env.guest_alloc(uint32_t(pitch * h), true);
    uint32_t vtbl_va = ensure_ddsurface_vtbl(env);
    uint32_t ptr = 0;
    if (!env.free_dds_ptrs.empty()) {
        ptr = env.free_dds_ptrs.back();
        env.free_dds_ptrs.pop_back();
    } else {
        ptr = env.next_com_addr;
        env.next_com_addr += 16u;
    }
    env.cpu.write32(ptr, vtbl_va);

    DDrawSurface s;
    s.com_ptr = ptr;
    s.ref_count = 1;
    s.width = w;
    s.height = h;
    s.pitch = pitch;
    s.bpp = 8;
    s.caps = caps;
    s.pixels_va = pix_va;
    s.is_primary = is_primary;
    s.is_backbuffer = is_back;
    env.dd_surfaces[ptr] = s;
    if (is_primary) env.primary_surface_ptr = ptr;
    return ptr;
}

static uint32_t ensure_ddpalette_vtbl(Win32Env& env) {
    if (env.ddpalette_vtbl_va) return env.ddpalette_vtbl_va;

    std::vector<std::function<void(X86Cpu&)>> vt(7);
    vt[0] = [&env](X86Cpu& c) {
        auto it = env.dd_palettes.find(c.arg(0));
        if (it != env.dd_palettes.end()) it->second.ref_count++;
        if (c.arg(2)) c.write32(c.arg(2), c.arg(0));
        c.ret_stdcall(DD_OK, 3);
    };
    vt[1] = [&env](X86Cpu& c) {
        uint32_t rc = 2;
        auto it = env.dd_palettes.find(c.arg(0));
        if (it != env.dd_palettes.end()) rc = uint32_t(++it->second.ref_count);
        c.ret_stdcall(rc, 1);
    };
    vt[2] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0);
        auto it = env.dd_palettes.find(self);
        if (it != env.dd_palettes.end()) {
            int32_t rc = --it->second.ref_count;
            if (rc > 0) { c.ret_stdcall(uint32_t(rc), 1); return; }
            bool attached_primary = (env.primary_surface_ptr && env.dd_surfaces.count(env.primary_surface_ptr) &&
                                     env.dd_surfaces[env.primary_surface_ptr].palette_ptr == self);
            if (!attached_primary) {
                env.dd_palettes.erase(it);
                env.free_ddp_ptrs.push_back(self);
            } else {
                it->second.ref_count = 1;
            }
        }
        c.ret_stdcall(0, 1);
    };
    vt[3] = [](X86Cpu& c) { if (c.arg(1)) c.write32(c.arg(1), 0x04u); c.ret_stdcall(DD_OK, 2); }; // DDPCAPS_8BIT
    // 4: GetEntries(this, dwFlags, dwBase, dwNumEntries, lpEntries)
    vt[4] = [&env](X86Cpu& c) {
        auto it = env.dd_palettes.find(c.arg(0));
        uint32_t base = c.arg(2), num = c.arg(3), dst = c.arg(4);
        if (it != env.dd_palettes.end() && dst) {
            for (uint32_t i = 0; i < num && base + i < 256; ++i) {
                const uint8_t* pe = it->second.raw_pe + (base + i) * 4;
                c.write8(dst + i * 4 + 0, pe[0]);
                c.write8(dst + i * 4 + 1, pe[1]);
                c.write8(dst + i * 4 + 2, pe[2]);
                c.write8(dst + i * 4 + 3, pe[3]);
            }
        }
        c.ret_stdcall(DD_OK, 5);
    };
    vt[5] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 4); };
    // 6: SetEntries(this, dwFlags, dwStart, dwCount, lpEntries)
    vt[6] = [&env](X86Cpu& c) {
        auto it = env.dd_palettes.find(c.arg(0));
        uint32_t start = c.arg(2), count = c.arg(3), src = c.arg(4);
        if (it != env.dd_palettes.end() && src) {
            for (uint32_t i = 0; i < count && start + i < 256; ++i) {
                uint8_t r = c.read8(src + i * 4 + 0);
                uint8_t g = c.read8(src + i * 4 + 1);
                uint8_t b = c.read8(src + i * 4 + 2);
                uint8_t fl = c.read8(src + i * 4 + 3);
                it->second.raw_pe[(start + i) * 4 + 0] = r;
                it->second.raw_pe[(start + i) * 4 + 1] = g;
                it->second.raw_pe[(start + i) * 4 + 2] = b;
                it->second.raw_pe[(start + i) * 4 + 3] = fl;
                it->second.entries[start + i] = 0xFF000000u | (uint32_t(r) << 16) | (uint32_t(g) << 8) | b;
            }
            env.composite_primary_to_rgba();
        }
        c.ret_stdcall(DD_OK, 5);
    };

    uint32_t proto = env.alloc_com_object(vt);
    env.ddpalette_vtbl_va = env.cpu.read32(proto);
    return env.ddpalette_vtbl_va;
}

static uint32_t create_palette_com(Win32Env& env, uint32_t init_entries_va) {
    uint32_t vtbl_va = ensure_ddpalette_vtbl(env);
    uint32_t ptr = 0;
    if (!env.free_ddp_ptrs.empty()) {
        ptr = env.free_ddp_ptrs.back();
        env.free_ddp_ptrs.pop_back();
    } else {
        ptr = env.next_com_addr;
        env.next_com_addr += 16u;
    }
    env.cpu.write32(ptr, vtbl_va);

    DDrawPalette pal;
    pal.com_ptr = ptr;
    pal.ref_count = 1;
    env.init_default_palette(pal);
    if (init_entries_va) {
        for (int i = 0; i < 256; ++i) {
            uint8_t r = env.cpu.read8(init_entries_va + i * 4 + 0);
            uint8_t g = env.cpu.read8(init_entries_va + i * 4 + 1);
            uint8_t b = env.cpu.read8(init_entries_va + i * 4 + 2);
            uint8_t fl = env.cpu.read8(init_entries_va + i * 4 + 3);
            pal.raw_pe[i * 4 + 0] = r;
            pal.raw_pe[i * 4 + 1] = g;
            pal.raw_pe[i * 4 + 2] = b;
            pal.raw_pe[i * 4 + 3] = fl;
            pal.entries[i] = 0xFF000000u | (uint32_t(r) << 16) | (uint32_t(g) << 8) | b;
        }
    }
    env.dd_palettes[ptr] = pal;
    return ptr;
}

static uint32_t ensure_ddclipper_vtbl(Win32Env& env) {
    if (env.ddclipper_vtbl_va) return env.ddclipper_vtbl_va;

    std::vector<std::function<void(X86Cpu&)>> vt(9);
    for (int i = 0; i < 9; ++i) vt[i] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); };
    vt[0] = [&env](X86Cpu& c) {
        auto it = env.dd_clippers.find(c.arg(0));
        if (it != env.dd_clippers.end()) it->second.ref_count++;
        if (c.arg(2)) c.write32(c.arg(2), c.arg(0));
        c.ret_stdcall(DD_OK, 3);
    };
    vt[1] = [&env](X86Cpu& c) {
        uint32_t rc = 2;
        auto it = env.dd_clippers.find(c.arg(0));
        if (it != env.dd_clippers.end()) rc = uint32_t(++it->second.ref_count);
        c.ret_stdcall(rc, 1);
    };
    vt[2] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0);
        auto it = env.dd_clippers.find(self);
        if (it != env.dd_clippers.end()) {
            int32_t rc = --it->second.ref_count;
            if (rc > 0) { c.ret_stdcall(uint32_t(rc), 1); return; }
            env.dd_clippers.erase(it);
            env.free_ddc_ptrs.push_back(self);
        }
        c.ret_stdcall(0, 1);
    };
    vt[4] = [&env](X86Cpu& c) {
        auto it = env.dd_clippers.find(c.arg(0));
        if (it != env.dd_clippers.end() && c.arg(1)) c.write32(c.arg(1), it->second.hwnd);
        c.ret_stdcall(DD_OK, 2);
    };
    vt[8] = [&env](X86Cpu& c) {
        auto it = env.dd_clippers.find(c.arg(0));
        if (it != env.dd_clippers.end()) it->second.hwnd = c.arg(2);
        c.ret_stdcall(DD_OK, 3);
    };

    uint32_t proto = env.alloc_com_object(vt);
    env.ddclipper_vtbl_va = env.cpu.read32(proto);
    return env.ddclipper_vtbl_va;
}

static uint32_t create_clipper_com(Win32Env& env) {
    uint32_t vtbl_va = ensure_ddclipper_vtbl(env);
    uint32_t ptr = 0;
    if (!env.free_ddc_ptrs.empty()) {
        ptr = env.free_ddc_ptrs.back();
        env.free_ddc_ptrs.pop_back();
    } else {
        ptr = env.next_com_addr;
        env.next_com_addr += 16u;
    }
    env.cpu.write32(ptr, vtbl_va);

    DDrawClipper cl;
    cl.com_ptr = ptr;
    cl.ref_count = 1;
    env.dd_clippers[ptr] = cl;
    return ptr;
}

void Win32Env::create_ddraw_object(uint32_t out_pp_va) {
    std::vector<std::function<void(X86Cpu&)>> vt(23);
    for (int i = 0; i < 23; ++i) vt[i] = [i](X86Cpu& c) {
        log_limited("com", "DirectDraw.vt" + std::to_string(i), 2, LOG_WARN, "미구현 DirectDraw 메서드 vtable[" + std::to_string(i) + "] 호출 (DD_OK 반환)");
        c.ret_stdcall(DD_OK, 1);
    };
    vt[0] = [](X86Cpu& c) { if (c.arg(2)) c.write32(c.arg(2), c.arg(0)); c.ret_stdcall(DD_OK, 3); };
    vt[1] = [](X86Cpu& c) { c.ret_stdcall(2, 1); };
    vt[2] = [](X86Cpu& c) { c.ret_stdcall(0, 1); };
    vt[3] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); }; // Compact
    // 4: CreateClipper(this, dwFlags, lplpClipper, pUnkOuter)
    vt[4] = [this](X86Cpu& c) {
        uint32_t cl = create_clipper_com(*this);
        if (c.arg(2)) c.write32(c.arg(2), cl);
        c.ret_stdcall(DD_OK, 4);
    };
    // 5: CreatePalette(this, dwFlags, lpColorTable, lplpDDPalette, pUnkOuter)
    vt[5] = [this](X86Cpu& c) {
        uint32_t pal = create_palette_com(*this, c.arg(2));
        log_line(LOG_DEBUG, "ddraw", "CreatePalette -> 0x%08X (palettes=%zu)", pal, dd_palettes.size());
        if (c.arg(3)) c.write32(c.arg(3), pal);
        c.ret_stdcall(DD_OK, 5);
    };
    // 6: CreateSurface(this, lpDDSurfaceDesc, lplpDDSurface, pUnkOuter)
    vt[6] = [this](X86Cpu& c) {
        uint32_t desc = c.arg(1), out_pp = c.arg(2);
        uint32_t flags = desc ? c.read32(desc + 0x04) : 0;
        int h = (flags & DDSD_HEIGHT) ? int(c.read32(desc + 0x08)) : SCREEN_H;
        int w = (flags & DDSD_WIDTH) ? int(c.read32(desc + 0x0C)) : SCREEN_W;
        uint32_t caps = (flags & DDSD_CAPS) ? c.read32(desc + 0x68) : 0;
        bool is_prim = (caps & DDSCAPS_PRIMARYSURFACE) != 0;
        if (is_prim) { w = SCREEN_W; h = SCREEN_H; }
        if (w <= 0) w = SCREEN_W;
        if (h <= 0) h = SCREEN_H;
        uint32_t surf = create_surface_com(*this, w, h, caps, is_prim, false);
        if (is_prim && (caps & (DDSCAPS_COMPLEX | DDSCAPS_FLIP))) {
            uint32_t back = create_surface_com(*this, w, h, DDSCAPS_BACKBUFFER, false, true);
            dd_surfaces[surf].attached_back = back;
        }
        if (out_pp) c.write32(out_pp, surf);
        log_line(LOG_DEBUG, "ddraw", "CreateSurface %dx%d caps=0x%X primary=%d -> 0x%08X (surfaces=%zu)", w, h, caps, is_prim ? 1 : 0, surf, dd_surfaces.size());
        c.ret_stdcall(DD_OK, 4);
    };
    // 10: FlipToGDISurface(this)
    vt[10] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); };
    // 11: GetCaps(this, lpDDDriverCaps, lpDDHELCaps)
    vt[11] = [](X86Cpu& c) {
        uint32_t d1 = c.arg(1), d2 = c.arg(2);
        if (d1) { c.write32(d1 + 4, 0x00000041u); c.write32(d1 + 44, 16 * 1024 * 1024); c.write32(d1 + 48, 16 * 1024 * 1024); }
        if (d2) { c.write32(d2 + 4, 0x00000041u); c.write32(d2 + 44, 16 * 1024 * 1024); c.write32(d2 + 48, 16 * 1024 * 1024); }
        c.ret_stdcall(DD_OK, 3);
    };
    // 12: GetDisplayMode(this, lpDesc)
    vt[12] = [](X86Cpu& c) {
        uint32_t desc = c.arg(1);
        if (desc) {
            c.write32(desc + 0x04, DDSD_WIDTH | DDSD_HEIGHT | DDSD_PIXELFORMAT);
            c.write32(desc + 0x08, SCREEN_H);
            c.write32(desc + 0x0C, SCREEN_W);
            c.write32(desc + 0x48, 32);
            c.write32(desc + 0x4C, 0x60u);
            c.write32(desc + 0x54, 8);
        }
        c.ret_stdcall(DD_OK, 2);
    };
    // 17: GetVerticalBlankStatus(this, lpbIsInVB)
    vt[17] = [](X86Cpu& c) { if (c.arg(1)) c.write32(c.arg(1), 1); c.ret_stdcall(DD_OK, 2); };
    // 19: RestoreDisplayMode(this)
    vt[19] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 1); };
    // 20: SetCooperativeLevel(this, hWnd, dwFlags)
    vt[20] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 3); };
    // 21: SetDisplayMode(this, w, h, bpp)
    vt[21] = [](X86Cpu& c) {
        log_line(LOG_INFO, "ddraw", "SetDisplayMode %ux%u bpp=%u", c.arg(1), c.arg(2), c.arg(3));
        c.ret_stdcall(DD_OK, 4);
    };
    // 22: WaitForVerticalBlank(this, dwFlags, hEvent)
    vt[22] = [](X86Cpu& c) { c.ret_stdcall(DD_OK, 3); };

    ddraw_obj_ptr = alloc_com_object(vt);
    // Pre-allocate all shared DirectDraw COM vtables at deterministic addresses right at startup!
    ensure_ddsurface_vtbl(*this);
    ensure_ddpalette_vtbl(*this);
    ensure_ddclipper_vtbl(*this);
    if (out_pp_va) cpu.write32(out_pp_va, ddraw_obj_ptr);
}

bool Win32Env::dispatch_ddraw_api(const ImportEntry& ie) {
    if (ie.name == "DirectDrawCreate") {
        log_line(LOG_INFO, "ddraw", "DirectDrawCreate");
        uint32_t out_pp = cpu.arg(1);
        create_ddraw_object(out_pp);
        cpu.ret_stdcall(DD_OK, 3);
        return true;
    }
    return false;
}

void Win32Env::handle_gdi_extent(uint32_t hdc, const uint8_t* str, int len, int& w, int& h) {
    int font_px = 14;
    bool bold = false;
    auto dcit = gdi_dcs.find(hdc);
    if (dcit != gdi_dcs.end()) {
        auto fit = gdi_fonts.find(dcit->second.selected_font);
        if (fit != gdi_fonts.end()) {
            font_px = std::max(8, std::abs(fit->second.height));
            bold = fit->second.weight >= 600;
        }
    }
    if (host.rasterize_text) {
        host.rasterize_text(str, size_t(std::max(0, len)), font_px, bold, w, h, nullptr);
        return;
    }
    // Fallback heuristic: CP949 lead bytes count as 1 full-width char (2 bytes = font_px wide), ASCII = font_px/2
    int px = 0;
    for (int i = 0; i < len; ++i) {
        if (str[i] >= 0x81 && i + 1 < len) { px += font_px; ++i; }
        else { px += std::max(6, font_px / 2); }
    }
    w = px;
    h = font_px;
}

void Win32Env::handle_gdi_textout(uint32_t hdc, int x, int y, const uint8_t* str, int len) {
    if (len <= 0) return;
    auto dcit = gdi_dcs.find(hdc);
    if (dcit == gdi_dcs.end()) return;
    GdiDC& dc = dcit->second;

    // Text-capture mode for WM_DRAWITEM owner-drawn listboxes (works even via offscreen DirectDraw surface DCs!)
    if (capturing_drawitem || dc.capture_text) {
        drawitem_texts.emplace_back(x, std::string(reinterpret_cast<const char*>(str), size_t(len)));
        return;
    }

    uint32_t surf_ptr = dc.surface_ptr ? dc.surface_ptr : primary_surface_ptr;
    auto sit = dd_surfaces.find(surf_ptr);
    if (sit == dd_surfaces.end()) return;
    DDrawSurface& surf = sit->second;

    const DDrawPalette* pal = nullptr;
    if (surf.palette_ptr && dd_palettes.count(surf.palette_ptr)) pal = &dd_palettes[surf.palette_ptr];
    else if (primary_surface_ptr && dd_surfaces.count(primary_surface_ptr) &&
             dd_surfaces[primary_surface_ptr].palette_ptr &&
             dd_palettes.count(dd_surfaces[primary_surface_ptr].palette_ptr)) {
        pal = &dd_palettes[dd_surfaces[primary_surface_ptr].palette_ptr];
    } else if (!dd_palettes.empty()) {
        pal = &dd_palettes.begin()->second;
    }
    static DDrawPalette def_pal;
    static bool def_init = false;
    if (!def_init) { init_default_palette(def_pal); def_init = true; }
    if (!pal) pal = &def_pal;

    uint8_t fg_idx = nearest_palette_index(*pal, dc.text_color);
    uint8_t bg_idx = nearest_palette_index(*pal, dc.bk_color);

    int font_px = 14;
    bool bold = false;
    auto fit = gdi_fonts.find(dc.selected_font);
    if (fit != gdi_fonts.end()) {
        font_px = std::max(8, std::abs(fit->second.height));
        bold = fit->second.weight >= 600;
    }

    int tw = 0, th = 0;
    std::vector<uint8_t> alpha;
    if (host.rasterize_text) {
        host.rasterize_text(str, size_t(len), font_px, bold, tw, th, &alpha);
    } else {
        handle_gdi_extent(hdc, str, len, tw, th);
    }

    uint8_t* dst = cpu.mem + surf.pixels_va;
    if (dc.bk_mode == 2 && tw > 0 && th > 0) { // OPAQUE
        for (int py = 0; py < th; ++py) {
            int dy = y + py;
            if (dy < 0 || dy >= surf.height) continue;
            for (int px = 0; px < tw; ++px) {
                int dx = x + px;
                if (dx < 0 || dx >= surf.width) continue;
                dst[dy * surf.pitch + dx] = bg_idx;
            }
        }
    }

    if (!alpha.empty() && tw > 0 && th > 0) {
        for (int py = 0; py < th; ++py) {
            int dy = y + py;
            if (dy < 0 || dy >= surf.height) continue;
            for (int px = 0; px < tw; ++px) {
                int dx = x + px;
                if (dx < 0 || dx >= surf.width) continue;
                if (alpha[size_t(py * tw + px)] >= 112) {
                    dst[dy * surf.pitch + dx] = fg_idx;
                }
            }
        }
    }

    if (surf.is_primary) composite_primary_to_rgba();
}

std::atomic<bool> g_unit_sprite_zoom{true};

void Win32Env::handle_gdi_stretchblt(uint32_t dst_hdc, int dx, int dy, int dw, int dh,
                                     uint32_t src_hdc, int sx, int sy, int sw, int sh) {
    auto dcit = gdi_dcs.find(dst_hdc);
    auto scit = gdi_dcs.find(src_hdc);
    if (dcit == gdi_dcs.end() || scit == gdi_dcs.end()) return;
    uint32_t sp = scit->second.surface_ptr ? scit->second.surface_ptr : primary_surface_ptr;
    if (dcit->second.capture_img) {
        // WM_DRAWITEM picture capture: resolve the 8-bit source through the screen palette into the ARGB buffer.
        auto sit = dd_surfaces.find(sp);
        if (sit == dd_surfaces.end() || dw <= 0 || dh <= 0 || sw <= 0 || sh <= 0) return;
        const DDrawSurface& src = sit->second;
        const DDrawPalette* pal = nullptr;
        auto pit = dd_surfaces.find(primary_surface_ptr);
        if (pit != dd_surfaces.end() && pit->second.palette_ptr && dd_palettes.count(pit->second.palette_ptr))
            pal = &dd_palettes[pit->second.palette_ptr];
        if (!pal && src.palette_ptr && dd_palettes.count(src.palette_ptr)) pal = &dd_palettes[src.palette_ptr];
        if (!pal && !dd_palettes.empty()) pal = &dd_palettes.begin()->second;
        if (!pal || !src.pixels_va || src.bpp != 8) return;
        std::vector<uint32_t>& img = *dcit->second.capture_img;
        int cw = dcit->second.cap_w, ch = dcit->second.cap_h;
        const uint8_t* sbase = cpu.mem + src.pixels_va;
        if (g_unit_sprite_zoom.load() && sw >= dw * 2 && sh >= dh * 2 && cw > 0 && ch > 0) {
            // Port display option (유니트 상세 정보): FT2 shrinks its whole 640x480 work surface into the 70x100 picture,
            // so a unit without a face (enemies, monsters) becomes a smudge of a few pixels. When the source holds only
            // a small sprite on a plain background, copy that sprite's own pixels, scaled by a whole number, instead.
            int cnt[256] = {0};
            for (int row = 0; row < sh; ++row) {
                int ry = sy + row;
                if (ry < 0 || ry >= src.height) continue;
                for (int col = 0; col < sw; ++col) {
                    int rx = sx + col;
                    if (rx >= 0 && rx < src.width) ++cnt[sbase[ry * src.pitch + rx]];
                }
            }
            int bg = 0;
            for (int i = 1; i < 256; ++i) if (cnt[i] > cnt[bg]) bg = i;
            int x0 = sw, y0 = sh, x1 = -1, y1 = -1;
            for (int row = 0; row < sh; ++row) {
                int ry = sy + row;
                if (ry < 0 || ry >= src.height) continue;
                for (int col = 0; col < sw; ++col) {
                    int rx = sx + col;
                    if (rx < 0 || rx >= src.width || sbase[ry * src.pitch + rx] == bg) continue;
                    x0 = std::min(x0, col); x1 = std::max(x1, col);
                    y0 = std::min(y0, row); y1 = std::max(y1, row);
                }
            }
            int bw = x1 - x0 + 1, bh = y1 - y0 + 1;
            // FT2 DLG 144 draws 71x63 Vikings and 87x91 Demons into a 70x100
            // control. Give the capture more pixels at the same 7:10 aspect
            // ratio, so neither the edges nor thin weapon pixels are lost.
            // Limit this to isolated sprites, never a full scene or a face.
            bool isolated = x1 >= 0 && cnt[bg] * 10 >= sw * sh * 6;
            if (isolated && is_ft2 && cw == 70 && ch == 100 &&
                    sw == 640 && sh == 480 && (bw > cw || bh > ch) &&
                    bw <= 2 * cw && bh <= 2 * ch) {
                int units = std::max((bw + 6) / 7, (bh + 9) / 10);
                dcit->second.cap_w = cw = units * 7;
                dcit->second.cap_h = ch = units * 10;
                img.resize(size_t(cw) * ch);
            }
            if (isolated && bw <= cw && bh <= ch) {
                int k = std::max(1, std::min(cw / bw, ch / bh));
                uint32_t bgc = 0xFF000000u | (pal->entries[bg] & 0x00FFFFFFu);
                std::fill(img.begin(), img.end(), bgc);
                int ox = (cw - bw * k) / 2, oy = (ch - bh * k) / 2;
                for (int y = 0; y < bh * k; ++y) {
                    int ry = sy + y0 + y / k;
                    for (int x = 0; x < bw * k; ++x) {
                        int rx = sx + x0 + x / k;
                        uint8_t v = sbase[ry * src.pitch + rx];
                        if (v == bg) continue;
                        img[size_t(oy + y) * cw + size_t(ox + x)] = 0xFF000000u | (pal->entries[v] & 0x00FFFFFFu);
                    }
                }
                return;
            }
        }
        for (int row = 0; row < dh; ++row) {
            int ty = dy + row, ry = sy + (row * sh) / dh;
            if (ty < 0 || ty >= ch || ry < 0 || ry >= src.height) continue;
            for (int col = 0; col < dw; ++col) {
                int tx = dx + col, rx = sx + (col * sw) / dw;
                if (tx < 0 || tx >= cw || rx < 0 || rx >= src.width) continue;
                img[size_t(ty) * cw + tx] = 0xFF000000u | (pal->entries[sbase[ry * src.pitch + rx]] & 0x00FFFFFFu);
            }
        }
        return;
    }
    uint32_t dp = dcit->second.surface_ptr ? dcit->second.surface_ptr : primary_surface_ptr;
    auto dit = dd_surfaces.find(dp);
    auto sit = dd_surfaces.find(sp);
    if (dit == dd_surfaces.end() || sit == dd_surfaces.end() || dw <= 0 || dh <= 0 || sw <= 0 || sh <= 0) return;

    DDrawSurface& dst = dit->second;
    const DDrawSurface& src = sit->second;
    uint8_t* dbase = cpu.mem + dst.pixels_va;
    const uint8_t* sbase = cpu.mem + src.pixels_va;
    for (int row = 0; row < dh; ++row) {
        int ty = dy + row;
        int ry = sy + (row * sh) / dh;
        if (ty < 0 || ty >= dst.height || ry < 0 || ry >= src.height) continue;
        for (int col = 0; col < dw; ++col) {
            int tx = dx + col;
            int rx = sx + (col * sw) / dw;
            if (tx < 0 || tx >= dst.width || rx < 0 || rx >= src.width) continue;
            dbase[ty * dst.pitch + tx] = sbase[ry * src.pitch + rx];
        }
    }
    if (dst.is_primary) composite_primary_to_rgba();
}

} // namespace ftorig
