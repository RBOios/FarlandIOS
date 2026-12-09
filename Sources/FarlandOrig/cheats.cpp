#include "win32_env.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace ftorig {

// Original runtime unit table addresses in FT.EXE / FT2.EXE
// 50 slots, stride 0x7C (124 bytes):
//   +0x00 int16 unitId (0=empty)
//   +0x04 int16 level
//   +0x08 int32 tile_x
//   +0x0C int32 tile_y
//   +0x10 int16 status (0=normal, 1=dead)
//   +0x12 int16 team (0=player, 2/3/4/6=enemy, 7=object)
//   +0x24 int16 maxHp, +0x26 int16 curHp
//   +0x28 int16 maxMp, +0x2A int16 curMp
//   +0x2C int16 exp
//   +0x2E int16 atk, +0x30 def, +0x32 int, +0x34 mdef, +0x36 agi
//   +0x5C int32 moved (0=can move)
//   +0x60 int32 acted (0=can act)
static constexpr uint32_t UNIT_STRIDE = 0x7Cu;
static constexpr int      UNIT_SLOTS  = 50;

// Binary-verified runtime map / camera / battle state addresses in FT.EXE & FT2.EXE
struct MapAddrs {
    uint32_t units_va;
    uint32_t gold_va;
    uint32_t map_base_va;    // Pointer to loaded map data (0 when no map loaded)
    uint32_t grid_ptr_va;    // Pointer to uint16[dim * dim] 1-based tile index grid
    uint32_t off_tbl_va;     // Pointer to uint32[] byte offsets into map_base
    uint32_t map_w_va;       // int32 mapW
    uint32_t map_h_va;       // int32 mapH
    uint32_t orig_x_va;      // int32 map_origin_x
    uint32_t orig_y_va;      // int32 map_origin_y
    uint32_t cam_x_va;       // int32 cam_x
    uint32_t cam_y_va;       // int32 cam_y
    uint32_t map_pw_va;      // int32 map_pixel_w
    uint32_t map_ph_va;      // int32 map_pixel_h
    uint32_t phase_va;       // int32 battle_phase (0=free, 1=move/atk, 2=facing, 3=skill, 4=item, 5/6=busy)
    uint32_t active_unit_va; // Pointer to currently active/selected unit struct
    uint32_t debug_va;       // int32 original debugmode flag (controls 40020 stage clear & 40026 turn refresh)
    uint32_t fullscreen_va;  // int32 original fullscreen flag (controls 40030 DirectDraw fullscreen minimap!)
    uint32_t game_mode_va;   // uint16 game mode (4=event cutscene, 6=fullscreen minimap, 7=banner)
    uint32_t set_cam_center_va; // Native cdecl SetCameraCenter(wx, wy, out_cx, out_cy) -> clamps cam & resyncs ALL 50 unit sprites!
    uint32_t level_up_va;    // Native cdecl LevelUpUnit(Unit* u, int rand_growth, int show_msg) -> growth + heal + learn skills!
    uint32_t pending_lv_va;  // int32 pending level-ups during EXP bar animation (0 when EXP bar inactive)
};

static constexpr MapAddrs FT1_ADDRS = {
    0x00471E00u, 0x00453AF8u,
    0x00452F90u, 0x00452F94u, 0x00461348u,
    0x00452F60u, 0x00452F64u,
    0x004615E8u, 0x004615ECu,
    0x00461318u, 0x0046131Cu,
    0x00473638u, 0x0047363Cu,
    0x00452FC8u, 0x00461310u,
    0x00452FB8u, 0x00469CC8u,
    0x004548B4u,
    0x0041F97Du,
    0x0042B853u,
    0x004683E8u
};

static constexpr MapAddrs FT2_ADDRS = {
    0x00469670u, 0x00449628u,
    0x0044AA78u, 0x0044AA7Cu, 0x0045F014u,
    0x0044AA38u, 0x0044AA3Cu,
    0x0045F060u, 0x0045F064u,
    0x0045EFD0u, 0x0045EFD4u,
    0x00468E00u, 0x00468E04u,
    0x0044AAA8u, 0x0045EFC8u,
    0x0044AA98u, 0x0046AEB0u,
    0x00448484u,
    0x0042EA20u,
    0x0041DA90u,
    0x004553D0u
};

static inline const MapAddrs& get_addrs(bool is_ft2) {
    return is_ft2 ? FT2_ADDRS : FT1_ADDRS;
}

static inline uint16_t mem_r16(const X86Cpu& cpu, uint32_t a) {
    return uint16_t(cpu.mem[a]) | (uint16_t(cpu.mem[a + 1]) << 8);
}

static inline uint32_t mem_r32(const X86Cpu& cpu, uint32_t a) {
    return uint32_t(cpu.mem[a]) | (uint32_t(cpu.mem[a + 1]) << 8) |
           (uint32_t(cpu.mem[a + 2]) << 16) | (uint32_t(cpu.mem[a + 3]) << 24);
}

static bool map_get_dim(const X86Cpu& cpu, const MapAddrs& A, uint32_t& map_base,
                        uint32_t& grid_ptr, uint32_t& off_tbl, int& dim) {
    if (!cpu.valid_addr(A.map_base_va, 4) || !cpu.valid_addr(A.grid_ptr_va, 4) ||
        !cpu.valid_addr(A.off_tbl_va, 4) || !cpu.valid_addr(A.map_w_va, 4) ||
        !cpu.valid_addr(A.map_h_va, 4)) return false;
    map_base = mem_r32(cpu, A.map_base_va);
    grid_ptr = mem_r32(cpu, A.grid_ptr_va);
    off_tbl  = mem_r32(cpu, A.off_tbl_va);
    int mw = int32_t(mem_r32(cpu, A.map_w_va));
    int mh = int32_t(mem_r32(cpu, A.map_h_va));
    dim = mw + mh - 1;
    if (!map_base || !grid_ptr || !off_tbl || mw <= 0 || mh <= 0 || dim <= 0 || dim > 128) return false;
    if (!cpu.valid_addr(grid_ptr, uint32_t(dim * dim * 2))) return false;
    return true;
}

// Reads tile elevation and checks original FT1/FT2 selectability flags (tile_ptr[2] == 0 && tile_ptr[3] == 0)
static bool map_get_tile_height(const X86Cpu& cpu, const MapAddrs& A, int tx, int ty,
                                int& out_h, bool require_selectable) {
    uint32_t map_base = 0, grid_ptr = 0, off_tbl = 0;
    int dim = 0;
    if (!map_get_dim(cpu, A, map_base, grid_ptr, off_tbl, dim)) return false;
    if (tx < 0 || ty < 0 || tx >= dim || ty >= dim) return false;
    uint16_t raw_idx = mem_r16(cpu, grid_ptr + uint32_t((ty * dim + tx) * 2));
    if (raw_idx == 0) return false;
    uint32_t idx = uint32_t(raw_idx - 1);
    if (!cpu.valid_addr(off_tbl + idx * 4u, 4)) return false;
    uint32_t tile_off = mem_r32(cpu, off_tbl + idx * 4u);
    uint32_t tile_ptr = map_base + tile_off;
    if (!cpu.valid_addr(tile_ptr, 4)) return false;
    // Exact FT1/FT2 screen_to_tile check: skip non-selectable border/decor cells!
    if (require_selectable && (cpu.mem[tile_ptr + 2] != 0 || cpu.mem[tile_ptr + 3] != 0)) {
        return false;
    }
    out_h = int16_t(mem_r16(cpu, tile_ptr));
    return true;
}

static bool map_tile_to_world(const X86Cpu& cpu, const MapAddrs& A, int tx, int ty,
                              int& wx, int& wy, bool require_selectable = false) {
    int h = 0;
    if (!map_get_tile_height(cpu, A, tx, ty, h, require_selectable)) return false;
    int32_t ox = int32_t(mem_r32(cpu, A.orig_x_va));
    int32_t oy = int32_t(mem_r32(cpu, A.orig_y_va));
    wx = ((tx - ty) << 5) + ox;
    wy = ((tx + ty) << 4) + oy - (h << 3);
    return true;
}

static bool map_tile_to_screen(const X86Cpu& cpu, const MapAddrs& A, int tx, int ty,
                               int& sx, int& sy, bool require_selectable = false) {
    int wx = 0, wy = 0;
    if (!map_tile_to_world(cpu, A, tx, ty, wx, wy, require_selectable)) return false;
    int32_t cx = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cy = int32_t(mem_r32(cpu, A.cam_y_va));
    sx = wx - cx;
    sy = wy - cy;
    return true;
}

// Exact bit-for-bit replica of FT1 (0x41fb40) & FT2 (0x42ebb0) screen_to_tile (using <= 32 and tx-asc/ty-desc order!)
static bool map_orig_screen_to_tile_exact(const X86Cpu& cpu, const MapAddrs& A, int sx, int sy,
                                          int& out_tx, int& out_ty) {
    uint32_t map_base = 0, grid_ptr = 0, off_tbl = 0;
    int dim = 0;
    if (!map_get_dim(cpu, A, map_base, grid_ptr, off_tbl, dim)) return false;
    int32_t ox = int32_t(mem_r32(cpu, A.orig_x_va));
    int32_t oy = int32_t(mem_r32(cpu, A.orig_y_va));
    int32_t cam_x = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cam_y = int32_t(mem_r32(cpu, A.cam_y_va));

    for (int sum = (dim - 1) * 2; sum >= 0; --sum) {
        int tx_min = std::max(0, sum - (dim - 1));
        int tx_max = std::min(dim - 1, sum);
        for (int tx = tx_min; tx <= tx_max; ++tx) {
            int ty = sum - tx;
            uint16_t raw_idx = mem_r16(cpu, grid_ptr + uint32_t((ty * dim + tx) * 2));
            if (raw_idx == 0) continue;
            uint32_t idx = uint32_t(raw_idx - 1);
            if (!cpu.valid_addr(off_tbl + idx * 4u, 4)) continue;
            uint32_t tile_ptr = map_base + mem_r32(cpu, off_tbl + idx * 4u);
            if (!cpu.valid_addr(tile_ptr, 4)) continue;
            if (cpu.mem[tile_ptr + 2] != 0 || cpu.mem[tile_ptr + 3] != 0) continue;
            int h = int16_t(mem_r16(cpu, tile_ptr));
            int tsx = ((tx - ty) << 5) + ox - cam_x;
            int tsy = ((tx + ty) << 4) + oy - (h << 3) - cam_y;
            if (std::abs(sx - tsx) + std::abs(sy - tsy) * 2 <= 32) {
                out_tx = tx; out_ty = ty;
                return true;
            }
        }
    }
    return false;
}

// Finds a pixel strictly inside tile (tx, ty)'s diamond where original FT1/FT2 screen_to_tile
// is 100% GUARANTEED to pick (tx, ty) even when a 2- or 3-tier cliff sits directly in front!
static void map_find_exact_hit_pixel(const X86Cpu& cpu, const MapAddrs& A, int tx, int ty,
                                     int cx, int cy, int& out_px, int& out_py) {
    static const int OFFSETS[][2] = {
        {0, 0}, {0, -3}, {0, -6}, {0, -9}, {0, -12},
        {4, 0}, {-4, 0}, {0, 3}, {8, 0}, {-8, 0}, {0, 6}, {0, 9},
        {6, -4}, {-6, -4}, {12, -4}, {-12, -4}, {6, -8}, {-6, -8},
        {12, 0}, {-12, 0}, {16, 0}, {-16, 0}, {22, 0}, {-22, 0},
        {6, 4}, {-6, 4}, {10, -6}, {-10, -6}, {10, 6}, {-10, 6},
        {14, -6}, {-14, -6}, {14, 6}, {-14, 6}
    };
    for (const auto& o : OFFSETS) {
        int px = std::max(24, std::min(SCREEN_W - 25, cx + o[0]));
        int py = std::max(24, std::min(SCREEN_H - 25, cy + o[1]));
        int htx = -1, hty = -1;
        if (map_orig_screen_to_tile_exact(cpu, A, px, py, htx, hty) && htx == tx && hty == ty) {
            out_px = px;
            out_py = py;
            return;
        }
    }
    out_px = std::max(24, std::min(SCREEN_W - 25, cx));
    out_py = std::max(24, std::min(SCREEN_H - 25, cy));
}

// Exact mirror of original FT1 (0x41fb40) & FT2 (0x42ebb0) screen_to_tile with selectability flags!
static bool map_screen_to_tile(const X86Cpu& cpu, const MapAddrs& A, int sx, int sy,
                               int& out_tx, int& out_ty, int& out_sx, int& out_sy) {
    uint32_t map_base = 0, grid_ptr = 0, off_tbl = 0;
    int dim = 0;
    if (!map_get_dim(cpu, A, map_base, grid_ptr, off_tbl, dim)) return false;
    int32_t ox = int32_t(mem_r32(cpu, A.orig_x_va));
    int32_t oy = int32_t(mem_r32(cpu, A.orig_y_va));
    int32_t cam_x = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cam_y = int32_t(mem_r32(cpu, A.cam_y_va));

    int best_score = 999999;
    int best_depth = -999999;
    bool found = false;

    for (int sum = (dim - 1) * 2; sum >= 0; --sum) {
        int ty_min = std::max(0, sum - (dim - 1));
        int ty_max = std::min(dim - 1, sum);
        for (int ty = ty_min; ty <= ty_max; ++ty) {
            int tx = sum - ty;
            uint16_t raw_idx = mem_r16(cpu, grid_ptr + uint32_t((ty * dim + tx) * 2));
            if (raw_idx == 0) continue;
            uint32_t idx = uint32_t(raw_idx - 1);
            if (!cpu.valid_addr(off_tbl + idx * 4u, 4)) continue;
            uint32_t tile_ptr = map_base + mem_r32(cpu, off_tbl + idx * 4u);
            if (!cpu.valid_addr(tile_ptr, 4)) continue;
            if (cpu.mem[tile_ptr + 2] != 0 || cpu.mem[tile_ptr + 3] != 0) continue;

            int h = int16_t(mem_r16(cpu, tile_ptr));
            int tsx = ((tx - ty) << 5) + ox - cam_x;
            int tsy = ((tx + ty) << 4) + oy - (h << 3) - cam_y;
            int adx = std::abs(sx - tsx);
            int ady = std::abs(sy - tsy);
            // Strict interior diamond (< 32) so neighboring tile corner tips don't hijack center!
            if (adx + ady * 2 < 32) {
                out_tx = tx; out_ty = ty; out_sx = tsx; out_sy = tsy;
                return true;
            }
            int dist = adx + ady * 2;
            if (dist < best_score || (dist == best_score && sum > best_depth)) {
                best_score = dist;
                best_depth = sum;
                out_tx = tx; out_ty = ty; out_sx = tsx; out_sy = tsy;
                found = true;
            }
        }
    }
    return found && best_score <= 36;
}

static void map_pan_camera_for_tile(X86Cpu& cpu, const MapAddrs& A, int tx, int ty, bool force_center) {
    int wx = 0, wy = 0;
    if (!map_tile_to_world(cpu, A, tx, ty, wx, wy, false)) return;
    int32_t cam_x = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cam_y = int32_t(mem_r32(cpu, A.cam_y_va));
    int32_t pw = int32_t(mem_r32(cpu, A.map_pw_va));
    int32_t ph = int32_t(mem_r32(cpu, A.map_ph_va));
    int32_t max_cx = std::max<int32_t>(0, pw - SCREEN_W);
    int32_t max_cy = std::max<int32_t>(0, ph - SCREEN_H);

    int sx = wx - cam_x;
    int sy = wy - cam_y;
    int32_t ncx = cam_x;
    int32_t ncy = cam_y;
    if (force_center) {
        ncx = wx - SCREEN_W / 2;
        ncy = wy - SCREEN_H / 2;
    } else {
        if (sx < 112) ncx = wx - 160;
        else if (sx > SCREEN_W - 112) ncx = wx - (SCREEN_W - 160);
        if (sy < 96) ncy = wy - 140;
        else if (sy > SCREEN_H - 96) ncy = wy - (SCREEN_H - 140);
    }
    ncx = std::max<int32_t>(0, std::min(max_cx, ncx));
    ncy = std::max<int32_t>(0, std::min(max_cy, ncy));
    if (ncx != cam_x || ncy != cam_y) {
        // CRITICAL: Never write cam_x/cam_y directly without resyncing cached unit sprites!
        // Invoke FT.EXE 0x41F97D / FT2.EXE 0x42EA20 SetCameraCenter(cx+320, cy+240, 0, 0) which updates
        // cam_x/cam_y, hides stale cursor sprite, AND calls SyncUnits (0x42C7AD / 0x41E3E0) to reposition
        // EVERY unit's cached sprite handles (+0x70/+0x74/+0x78) so map & characters NEVER shift apart!
        if (A.set_cam_center_va && !cpu.faulted && !cpu.halted) {
            cpu.call_cdecl(A.set_cam_center_va, {
                uint32_t(ncx + SCREEN_W / 2),
                uint32_t(ncy + SCREEN_H / 2),
                0u, 0u
            }, 500000ULL);
        } else {
            cpu.write32(A.cam_x_va, uint32_t(ncx));
            cpu.write32(A.cam_y_va, uint32_t(ncy));
        }
    }
}

void Win32Env::pan_camera_by(int dx, int dy) {
    if (dx == 0 && dy == 0) return;
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    if (!map_get_dim(cpu, A, mb, gp, ot, dim)) return;
    if (cpu.valid_addr(A.game_mode_va, 2)) {
        uint16_t gm = mem_r16(cpu, A.game_mode_va);
        // Never pan during cutscenes (4), minimap (6), modal banners (7), or FT2 Town Hub (9)
        if (gm == 4 || gm == 6 || gm == 7 || (is_ft2 && gm == 9)) return;
    }
    int32_t cam_x = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cam_y = int32_t(mem_r32(cpu, A.cam_y_va));
    int32_t pw = int32_t(mem_r32(cpu, A.map_pw_va));
    int32_t ph = int32_t(mem_r32(cpu, A.map_ph_va));
    int32_t max_cx = std::max<int32_t>(0, pw - SCREEN_W);
    int32_t max_cy = std::max<int32_t>(0, ph - SCREEN_H);
    int32_t ncx = std::max<int32_t>(0, std::min(max_cx, cam_x + dx));
    int32_t ncy = std::max<int32_t>(0, std::min(max_cy, cam_y + dy));
    if (ncx == cam_x && ncy == cam_y) return;
    grid_cursor_active = false;
    if (A.set_cam_center_va && !cpu.faulted && !cpu.halted) {
        cpu.call_cdecl(A.set_cam_center_va, {
            uint32_t(ncx + SCREEN_W / 2),
            uint32_t(ncy + SCREEN_H / 2),
            0u, 0u
        }, 500000ULL);
    } else {
        cpu.write32(A.cam_x_va, uint32_t(ncx));
        cpu.write32(A.cam_y_va, uint32_t(ncy));
    }
}

static int16_t s_prev_exp[UNIT_SLOTS];
static bool s_prev_exp_valid[UNIT_SLOTS];
static int s_exp_unchanged_ticks[UNIT_SLOTS];

static void native_apply_level_up(X86Cpu& cpu, const MapAddrs& A, uint32_t u) {
    int16_t lv = int16_t(cpu.read16(u + 0x04));
    if (lv <= 0 || lv >= 99) return;
    cpu.write16(u + 0x04, uint16_t(lv + 1));
    int16_t min_exp = int16_t(lv * 100);
    int16_t cur_exp = int16_t(cpu.read16(u + 0x2C));
    if (cur_exp < min_exp) cpu.write16(u + 0x2C, uint16_t(min_exp));
    if (A.level_up_va && !cpu.faulted && !cpu.halted) {
        // Native cdecl LevelUpUnit(Unit* u, int apply_rand_growth=1, int show_msg=0):
        // computes class stat growth, heals HP/MP to full, AND learns all skills unlocked at u->level!
        cpu.call_cdecl(A.level_up_va, {u, 1u, 0u}, 2000000ULL);
    } else {
        cpu.write16(u + 0x24, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x24)) + 8)));
        cpu.write16(u + 0x26, cpu.read16(u + 0x24));
        cpu.write16(u + 0x28, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x28)) + 4)));
        cpu.write16(u + 0x2A, cpu.read16(u + 0x28));
    }
}

void Win32Env::apply_cheats_tick() {
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t base = A.units_va;
    if (!cpu.valid_addr(base, UNIT_STRIDE * UNIT_SLOTS)) return;

    // Safe game modes for committing settled overflowed EXP (battle map=1, event/cutscene=4, title/idle=0, FT2 town=9).
    // NOTE (v1.0.11): Never gate on pending_lv == 0 or phase == 0! FT.EXE (0x43c887) & FT2.EXE (0x40ea85) leave
    // pending_lv >= 1 after a level-up until the next EXP bar starts, and phase can be non-zero with infinite_actions!
    // Waiting until a unit's EXP has stopped changing for >= 10 ticks guarantees the native EXP bar has finished!
    uint16_t gmode = cpu.valid_addr(A.game_mode_va, 2) ? mem_r16(cpu, A.game_mode_va) : 0;
    bool safe_mode = (gmode == 0 || gmode == 1 || gmode == 4 || (is_ft2 && gmode == 9));

    for (int i = 0; i < UNIT_SLOTS; ++i) {
        uint32_t u = base + uint32_t(i) * UNIT_STRIDE;
        int16_t uid = int16_t(cpu.read16(u + 0x00));
        if (uid <= 0) {
            s_prev_exp_valid[i] = false;
            s_exp_unchanged_ticks[i] = 0;
            continue;
        }
        int16_t team = int16_t(cpu.read16(u + 0x12));
        int16_t max_hp = int16_t(cpu.read16(u + 0x24));
        int16_t cur_hp = int16_t(cpu.read16(u + 0x26));
        int16_t max_mp = int16_t(cpu.read16(u + 0x28));

        if (max_hp <= 0 || max_hp > 9999) continue;

        if (team == 0) {
            if (cheats.god_mode) {
                if (cur_hp < max_hp) cpu.write16(u + 0x26, uint16_t(max_hp));
                if (max_mp > 0) cpu.write16(u + 0x2A, uint16_t(max_mp));
                int16_t st = int16_t(cpu.read16(u + 0x10));
                if (st != 0) cpu.write16(u + 0x10, 0);
            }
            if (cheats.infinite_actions) {
                cpu.write32(u + 0x5C, 0);
                cpu.write32(u + 0x60, 0);
            }

            // Track cumulative EXP (u+0x2C: 0..9899 = 0x26AB in FT1/FT2)
            int16_t cur_exp = int16_t(cpu.read16(u + 0x2C));
            if (s_prev_exp_valid[i] && cur_exp != s_prev_exp[i]) {
                if (cheats.exp_5x && cur_exp > s_prev_exp[i] && (cur_exp - s_prev_exp[i]) <= 250) {
                    int delta = cur_exp - s_prev_exp[i];
                    int boosted = std::min(9899, int(cur_exp) + delta * 4);
                    cpu.write16(u + 0x2C, uint16_t(boosted));
                    cur_exp = int16_t(boosted);
                }
                s_prev_exp[i] = cur_exp;
                s_exp_unchanged_ticks[i] = 0;
            } else {
                s_prev_exp[i] = cur_exp;
                s_prev_exp_valid[i] = true;
                if (safe_mode) {
                    if (s_exp_unchanged_ticks[i] < 60) ++s_exp_unchanged_ticks[i];
                } else {
                    s_exp_unchanged_ticks[i] = 0;
                }
            }

            // Commit any overflowed EXP (>= lv * 100) once EXP bar has settled (both cheats ON and final-boss safeguard!)
            int settle_threshold = cheats.exp_5x ? 8 : 16;
            if (safe_mode && s_exp_unchanged_ticks[i] >= settle_threshold) {
                int16_t lv = int16_t(cpu.read16(u + 0x04));
                if (lv > 0 && lv < 99 && cur_exp >= lv * 100) {
                    int safety = 0;
                    while (lv < 99 && cur_exp >= lv * 100 && safety++ < 15) {
                        native_apply_level_up(cpu, A, u);
                        lv = int16_t(cpu.read16(u + 0x04));
                        cur_exp = int16_t(cpu.read16(u + 0x2C));
                    }
                    s_prev_exp[i] = cur_exp;
                    if (cpu.valid_addr(A.pending_lv_va, 4)) cpu.write32(A.pending_lv_va, 0u);
                }
            }
        } else if (team >= 2 && team <= 6) {
            if (cheats.one_hit_kill && cur_hp > 1) {
                cpu.write16(u + 0x26, 1);
            }
        }
    }
}

void Win32Env::cheat_heal_all() {
    uint32_t base = get_addrs(is_ft2).units_va;
    if (!cpu.valid_addr(base, UNIT_STRIDE * UNIT_SLOTS)) return;
    for (int i = 0; i < UNIT_SLOTS; ++i) {
        uint32_t u = base + uint32_t(i) * UNIT_STRIDE;
        int16_t uid = int16_t(cpu.read16(u + 0x00));
        int16_t team = int16_t(cpu.read16(u + 0x12));
        int16_t max_hp = int16_t(cpu.read16(u + 0x24));
        int16_t max_mp = int16_t(cpu.read16(u + 0x28));
        if (uid > 0 && team == 0 && max_hp > 0 && max_hp <= 9999) {
            cpu.write16(u + 0x26, uint16_t(max_hp));
            cpu.write16(u + 0x2A, uint16_t(max_mp));
            cpu.write16(u + 0x10, 0);
            cpu.write32(u + 0x5C, 0);
            cpu.write32(u + 0x60, 0);
        }
    }
}

// The game's own level-up routine (cdecl): (unit*, randomize_growth, announce). It adds the race growth to the stats, refills HP/MP and
// teaches every skill whose learn level has been reached. Found by following the "...(으)로 올랐다!" message in FT.EXE / FT2.EXE:
//   FT2: 0x41DA90   (caller: inc word [unit+4]; push 0 ; push 1 ; push unit ; call)
//   FT1: 0x42B853
// Writing the stats by hand (the old cheat) skipped the skill learning, so a cheat level-up never gave new skills.
static constexpr uint32_t FT1_LEVELUP_FN = 0x0042B853u;
static constexpr uint32_t FT2_LEVELUP_FN = 0x0041DA90u;

void Win32Env::cheat_level_up_all() {
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t base = A.units_va;
    if (!cpu.valid_addr(base, UNIT_STRIDE * UNIT_SLOTS)) return;
    const uint32_t fn = is_ft2 ? FT2_LEVELUP_FN : FT1_LEVELUP_FN;
    const bool can_call = cpu.valid_addr(fn, 16) && !cpu.faulted && !cpu.halted;
    for (int i = 0; i < UNIT_SLOTS; ++i) {
        uint32_t u = base + uint32_t(i) * UNIT_STRIDE;
        int16_t uid = int16_t(cpu.read16(u + 0x00));
        int16_t team = int16_t(cpu.read16(u + 0x12));
        int16_t lv = int16_t(cpu.read16(u + 0x04));
        if (!(uid > 0 && team == 0 && lv > 0 && lv < 99)) continue;
        cpu.write16(u + 0x04, uint16_t(lv + 1));
        if (can_call) {
            // cdecl: the callee leaves its arguments on the guest stack, so restore ESP ourselves.
            uint32_t saved_esp = cpu.regs[REG_ESP];
            cpu.call_stdcall(fn, {u, 1u, 0u}, 2000000ULL);
            cpu.regs[REG_ESP] = saved_esp;
        } else {
            cpu.write16(u + 0x24, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x24)) + 8)));
            cpu.write16(u + 0x26, cpu.read16(u + 0x24));
            cpu.write16(u + 0x28, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x28)) + 4)));
            cpu.write16(u + 0x2A, cpu.read16(u + 0x28));
            cpu.write16(u + 0x2E, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x2E)) + 3)));
            cpu.write16(u + 0x30, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x30)) + 2)));
            cpu.write16(u + 0x32, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x32)) + 2)));
            cpu.write16(u + 0x34, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x34)) + 2)));
            cpu.write16(u + 0x36, uint16_t(std::min<int>(999, int(cpu.read16(u + 0x36)) + 2)));
        }
    }
}

void Win32Env::cheat_add_gold(int amount) {
    uint32_t gva = get_addrs(is_ft2).gold_va;
    if (cpu.valid_addr(gva, 4)) {
        int32_t g = int32_t(cpu.read32(gva));
        // Original FT1/FT2 gold cap is 999,999 (0xF423F)
        g = std::min<int32_t>(999999, std::max<int32_t>(0, g + amount));
        cpu.write32(gva, uint32_t(g));
    }
}

void Win32Env::safe_inject_menu_command(uint16_t cmd_id, bool needs_debug) {
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    bool in_map = map_get_dim(cpu, A, mb, gp, ot, dim);
    int32_t phase = (in_map && cpu.valid_addr(A.phase_va, 4)) ? int32_t(mem_r32(cpu, A.phase_va)) : 0;

    // If an ally's move/facing/skill/item range is open (phase 1/2/3/4), cancel it first so original FT1/FT2
    // does NOT silently ignore F2/F3/F5/F10/ClearCondition/StageClear/TurnRefresh!
    if (in_map && (phase == 1 || phase == 2 || phase == 3 || phase == 4)) {
        pending_menu_cmd = cmd_id;
        pending_menu_cmd_needs_debug = needs_debug;
        pending_menu_cmd_frames = 12;
        inject_mouse_button(1, true, cursor_x, cursor_y);
        inject_mouse_button(1, false, cursor_x, cursor_y);
        return;
    }

    if (needs_debug && cpu.valid_addr(A.debug_va, 4)) {
        if (restore_debug_flag_frames == 0) {
            saved_debug_flag_val = cpu.read32(A.debug_va);
        }
        cpu.write32(A.debug_va, 1u);
        restore_debug_flag_frames = 6;
    }
    // 40030 (F3 전체 지도) & 40010 (F2 유니트 일람): use fullscreen modal path so Unit List & Minimap ALWAYS open reliably!
    if ((cmd_id == 40030 || cmd_id == 40010) && cpu.valid_addr(A.fullscreen_va, 4)) {
        if (restore_fs_flag_frames == 0) {
            saved_fs_flag_val = cpu.read32(A.fullscreen_va);
        }
        cpu.write32(A.fullscreen_va, 1u);
        restore_fs_flag_frames = 6;
    }
    inject_menu_command(cmd_id);
}

void Win32Env::tick_deferred_commands() {
    const MapAddrs& A = get_addrs(is_ft2);
    if (restore_debug_flag_frames > 0) {
        --restore_debug_flag_frames;
        if (restore_debug_flag_frames == 0 && cpu.valid_addr(A.debug_va, 4)) {
            cpu.write32(A.debug_va, saved_debug_flag_val);
        }
    }
    if (restore_fs_flag_frames > 0) {
        uint16_t gm = cpu.valid_addr(A.game_mode_va, 2) ? mem_r16(cpu, A.game_mode_va) : 0;
        if (gm == 6) {
            // Stay in fullscreen mode while the built-in tactical minimap (game_mode == 6) is open!
            restore_fs_flag_frames = 2;
        } else {
            --restore_fs_flag_frames;
            if (restore_fs_flag_frames == 0 && cpu.valid_addr(A.fullscreen_va, 4)) {
                cpu.write32(A.fullscreen_va, saved_fs_flag_val);
            }
        }
    }
    if (pending_jump_unacted_frames > 0) {
        --pending_jump_unacted_frames;
        if (cpu.valid_addr(A.phase_va, 4) && cpu.read32(A.phase_va) == 0) {
            cheat_jump_next_unacted_ally();
        } else if (pending_jump_unacted_frames == 0) {
            pending_jump_from_tx = -1;
            pending_jump_from_ty = -1;
        }
    }
    if (pending_menu_cmd_frames > 0 && pending_menu_cmd != 0) {
        --pending_menu_cmd_frames;
        if (cpu.valid_addr(A.phase_va, 4) && cpu.read32(A.phase_va) == 0) {
            uint16_t cmd = pending_menu_cmd;
            bool nd = pending_menu_cmd_needs_debug;
            pending_menu_cmd = 0;
            pending_menu_cmd_frames = 0;
            pending_menu_cmd_needs_debug = false;
            safe_inject_menu_command(cmd, nd);
        } else if (pending_menu_cmd_frames == 0) {
            pending_menu_cmd = 0;
            pending_menu_cmd_needs_debug = false;
        }
    }
    sync_grid_cursor_to_mouse(false);
}

void Win32Env::sync_grid_cursor_to_mouse(bool force) {
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    // The town check must run before map_get_dim: the town has no battle map loaded, so returning early there
    // skipped the entry auto-focus and pad A on an un-hovered town toggled 40035 (장소 표시) instead of entering.
    if (cpu.valid_addr(A.game_mode_va, 2)) {
        uint16_t gm = mem_r16(cpu, A.game_mode_va);
        // FT2 Town Hub (gm == 9): auto-focus first selectable town location on entry if nothing hovered yet!
        if (is_ft2 && gm == 9) {
            if (last_sync_phase != -9) {
                last_sync_phase = -9;
                grid_cursor_active = false;
                if (cpu.valid_addr(0x00449BC8u, 64) && cpu.valid_addr(0x00449C28u, 16 * 0x28u)) {
                    int32_t cur_hov = cpu.valid_addr(0x00449EB4u, 4) ? int32_t(mem_r32(cpu, 0x00449EB4u)) : -1;
                    if (cur_hov < 0) {
                        for (int i = 0; i < 16; ++i) {
                            uint32_t rva = 0x00449C28u + uint32_t(i) * 0x28u;
                            int32_t l = int32_t(mem_r32(cpu, rva + 0));
                            int32_t t = int32_t(mem_r32(cpu, rva + 4));
                            int32_t r = int32_t(mem_r32(cpu, rva + 8));
                            int32_t b = int32_t(mem_r32(cpu, rva + 12));
                            if (b == 0) break;
                            if (mem_r32(cpu, 0x00449BC8u + uint32_t(i) * 4u) != 0 && r > l && b > t) {
                                inject_mouse_move((l + r) / 2, (t + b) / 2);
                                ++guest_cursor_seq;
                                break;
                            }
                        }
                    }
                }
            }
            return;
        }
        if (gm == 4 || gm == 6 || gm == 7) {
            last_sync_phase = -1;
            return;
        }
    }
    if (!map_get_dim(cpu, A, mb, gp, ot, dim)) return;
    int32_t cam_x = int32_t(mem_r32(cpu, A.cam_x_va));
    int32_t cam_y = int32_t(mem_r32(cpu, A.cam_y_va));
    int32_t phase = int32_t(mem_r32(cpu, A.phase_va));

    // When entering facing selection (phase == 2) right after moving, lock last_grid_tx/ty to the unit's NEW tile
    // so once facing finishes (phase 2 -> 0), cursor snaps cleanly back onto the unit instead of the +-60px arrow offset!
    if (phase == 2 && grid_cursor_active) {
        uint32_t au = mem_r32(cpu, A.active_unit_va);
        if (au && cpu.valid_addr(au, UNIT_STRIDE)) {
            int utx = int32_t(mem_r32(cpu, au + 0x08));
            int uty = int32_t(mem_r32(cpu, au + 0x0C));
            if (utx >= 0 && uty >= 0 && utx < dim && uty < dim) {
                last_grid_tx = utx;
                last_grid_ty = uty;
            }
        }
        last_sync_cam_x = cam_x;
        last_sync_cam_y = cam_y;
        last_sync_phase = phase;
        return;
    }

    bool interactive = (phase == 0 || phase == 1 || phase == 3 || phase == 4);
    bool cam_changed = (cam_x != last_sync_cam_x || cam_y != last_sync_cam_y);
    bool returned_from_busy = interactive && (last_sync_phase == 2 || last_sync_phase >= 5 || last_sync_phase < 0);

    if (grid_cursor_active && interactive && last_grid_tx >= 0 && last_grid_ty >= 0) {
        bool need_resync = force || cam_changed || returned_from_busy;
        if (!need_resync) {
            // Only verify hit-test lock when standing on a selectable tile (never snap backwards off a tree/water tile!)
            int th = 0;
            if (map_get_tile_height(cpu, A, last_grid_tx, last_grid_ty, th, true)) {
                int htx = -1, hty = -1;
                if (!map_orig_screen_to_tile_exact(cpu, A, cursor_x, cursor_y, htx, hty) ||
                    htx != last_grid_tx || hty != last_grid_ty) {
                    need_resync = true;
                }
            }
        }
        if (need_resync) {
            int sx = 320, sy = 240;
            if (map_tile_to_screen(cpu, A, last_grid_tx, last_grid_ty, sx, sy, false) &&
                sx >= 24 && sx <= SCREEN_W - 25 && sy >= 24 && sy <= SCREEN_H - 25) {
                int px = sx, py = sy;
                map_find_exact_hit_pixel(cpu, A, last_grid_tx, last_grid_ty, sx, sy, px, py);
                if (px != cursor_x || py != cursor_y || returned_from_busy) {
                    inject_mouse_move(px, py);
                    ++guest_cursor_seq;
                }
            } else if (cam_changed || returned_from_busy) {
                // Previous grid tile scrolled off-screen (e.g. enemy turn or minimap pan): re-anchor to visible tile!
                int htx = -1, hty = -1;
                if (map_orig_screen_to_tile_exact(cpu, A, cursor_x, cursor_y, htx, hty) ||
                    map_orig_screen_to_tile_exact(cpu, A, SCREEN_W / 2, SCREEN_H / 2, htx, hty)) {
                    last_grid_tx = htx;
                    last_grid_ty = hty;
                    if (map_tile_to_screen(cpu, A, htx, hty, sx, sy, false)) {
                        int px = sx, py = sy;
                        map_find_exact_hit_pixel(cpu, A, htx, hty, sx, sy, px, py);
                        inject_mouse_move(px, py);
                        ++guest_cursor_seq;
                    }
                }
            }
        }
    }

    last_sync_cam_x = cam_x;
    last_sync_cam_y = cam_y;
    last_sync_phase = phase;
}

void Win32Env::sync_grid_cursor_to_unit_ptr(uint32_t unit_va) {
    const MapAddrs& A = get_addrs(is_ft2);
    if (!unit_va || !cpu.valid_addr(unit_va, UNIT_STRIDE)) return;
    int tx = int32_t(mem_r32(cpu, unit_va + 0x08));
    int ty = int32_t(mem_r32(cpu, unit_va + 0x0C));
    map_pan_camera_for_tile(cpu, A, tx, ty, true);
    int sx = 320, sy = 240;
    if (map_tile_to_screen(cpu, A, tx, ty, sx, sy, false)) {
        last_grid_tx = tx;
        last_grid_ty = ty;
        grid_cursor_active = true;
        int px = sx, py = sy;
        map_find_exact_hit_pixel(cpu, A, tx, ty, sx, sy, px, py);
        inject_mouse_move(px, py);
        ++guest_cursor_seq;
    }
}

void Win32Env::cheat_refresh_allies() {
    uint32_t base = get_addrs(is_ft2).units_va;
    if (!cpu.valid_addr(base, UNIT_STRIDE * UNIT_SLOTS)) return;
    for (int i = 0; i < UNIT_SLOTS; ++i) {
        uint32_t u = base + uint32_t(i) * UNIT_STRIDE;
        int16_t uid = int16_t(cpu.read16(u + 0x00));
        int16_t team = int16_t(cpu.read16(u + 0x12));
        int16_t status = int16_t(cpu.read16(u + 0x10));
        int16_t max_hp = int16_t(cpu.read16(u + 0x24));
        int16_t cur_hp = int16_t(cpu.read16(u + 0x26));
        if (uid > 0 && team == 0 && status == 0 && max_hp > 0 && max_hp <= 9999 && cur_hp > 0) {
            cpu.write32(u + 0x5C, 0);
            cpu.write32(u + 0x60, 0);
        }
    }
}

static constexpr int PARTY_SLOTS = 10; // Exact FT1 (0x4222cd +0x4D8) & FT2 (0x4306e2 +0x4D8) party slot count!

static inline bool is_party_unit_living(const X86Cpu& cpu, uint32_t u, bool is_ft2) {
    int16_t uid = int16_t(mem_r16(cpu, u + 0x00));
    if (uid <= 0) return false;
    int16_t team = int16_t(mem_r16(cpu, u + 0x12));
    if (team != 0) return false;
    int16_t max_hp = int16_t(mem_r16(cpu, u + 0x24));
    int16_t cur_hp = int16_t(mem_r16(cpu, u + 0x26));
    if (max_hp <= 0 || max_hp > 9999 || cur_hp <= 0) return false;
    // Exact original FT1/FT2 immobile/dead/absent status skips (allows Poison=2, Silence=6, etc.!)
    int16_t st = int16_t(mem_r16(cpu, u + 0x10));
    if (st == 1 || st == 3 || st == 4 || st == 5 || st == 8) return false;
    if (is_ft2 && st == 9) return false;
    return true;
}

static inline bool is_party_unit_unacted(const X86Cpu& cpu, uint32_t u, bool is_ft2) {
    if (!is_party_unit_living(cpu, u, is_ft2)) return false;
    // Exact original FT1 (0x42234f) & FT2 (0x43071b) check: unacted if moved==0 OR acted==0!
    return (mem_r32(cpu, u + 0x5C) == 0 || mem_r32(cpu, u + 0x60) == 0);
}

int Win32Env::get_unacted_ally_count() const {
    const MapAddrs& A = get_addrs(is_ft2);
    if (!cpu.valid_addr(A.units_va, UNIT_STRIDE * PARTY_SLOTS)) return -1;
    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    if (!map_get_dim(cpu, A, mb, gp, ot, dim)) return -1;
    int total_allies = 0;
    int unacted = 0;
    for (int i = 0; i < PARTY_SLOTS; ++i) {
        uint32_t u = A.units_va + uint32_t(i) * UNIT_STRIDE;
        if (is_party_unit_living(cpu, u, is_ft2)) {
            ++total_allies;
            if (mem_r32(cpu, u + 0x5C) == 0 || mem_r32(cpu, u + 0x60) == 0) ++unacted;
        }
    }
    return (total_allies > 0) ? unacted : -1;
}

TacticalOverlayInfo Win32Env::get_tactical_overlay_info() const {
    TacticalOverlayInfo info;
    const MapAddrs& A = get_addrs(is_ft2);

    // FT2 Town Hub (game_mode == 9): report currently selected/hovered town building rect (valid = 2)
    // so Android draws a crisp golden selection frame & bouncing pointer on the chosen building!
    if (is_ft2 && cpu.valid_addr(A.game_mode_va, 2) && mem_r16(cpu, A.game_mode_va) == 9 &&
        cpu.valid_addr(0x00449BC8u, 64) && cpu.valid_addr(0x00449C28u, 16 * 0x28u)) {
        int32_t cur_hov = cpu.valid_addr(0x00449EB4u, 4) ? int32_t(mem_r32(cpu, 0x00449EB4u)) : -1;
        if (cur_hov >= 0 && cur_hov < 16 && mem_r32(cpu, 0x00449BC8u + uint32_t(cur_hov) * 4u) != 0) {
            uint32_t rva = 0x00449C28u + uint32_t(cur_hov) * 0x28u;
            // Use label_rect (+0x10..+0x1C) so the golden highlight neatly frames the speech-bubble tag ("길드", "여관", etc.)!
            int32_t ll = int32_t(mem_r32(cpu, rva + 0x10));
            int32_t lt = int32_t(mem_r32(cpu, rva + 0x14));
            int32_t lr = int32_t(mem_r32(cpu, rva + 0x18));
            int32_t lb = int32_t(mem_r32(cpu, rva + 0x1C));
            if (lr <= ll || lb <= lt) {
                ll = int32_t(mem_r32(cpu, rva + 0x00));
                lt = int32_t(mem_r32(cpu, rva + 0x04));
                lr = int32_t(mem_r32(cpu, rva + 0x08));
                lb = int32_t(mem_r32(cpu, rva + 0x0C));
            }
            info.valid = 2; // Town Hub location highlight mode!
            info.tile_tx = ll;
            info.tile_ty = lt;
            info.tile_sx = lr;
            info.tile_sy = lb;
            return info;
        }
        return info;
    }

    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    if (!map_get_dim(cpu, A, mb, gp, ot, dim)) return info;
    if (cpu.valid_addr(A.game_mode_va, 2)) {
        uint16_t gm = mem_r16(cpu, A.game_mode_va);
        // Hide battle tile outline during cutscenes (4), fullscreen minimap (6), or modal banners (7)
        if (gm == 4 || gm == 6 || gm == 7) return info;
    }

    int32_t phase = int32_t(mem_r32(cpu, A.phase_va));
    info.valid = 1;
    info.battle_phase = phase;

    if (phase == 2) {
        uint32_t au = mem_r32(cpu, A.active_unit_va);
        if (au && cpu.valid_addr(au, UNIT_STRIDE)) {
            int utx = int32_t(mem_r32(cpu, au + 0x08));
            int uty = int32_t(mem_r32(cpu, au + 0x0C));
            int usx = 320, usy = 240;
            if (map_tile_to_screen(cpu, A, utx, uty, usx, usy)) {
                info.tile_tx = utx;
                info.tile_ty = uty;
                info.tile_sx = usx;
                info.tile_sy = usy;
                info.facing_cx = usx;
                info.facing_cy = usy - 48;
            }
        }
        return info;
    }

    // In D-Pad/Gamepad mode (grid_cursor_active == true), project (last_grid_tx, last_grid_ty) directly
    // (kept 100% locked to cursor_x/y by sync_grid_cursor_to_mouse!).
    // In Mouse/Touch mode (grid_cursor_active == false), use the EXACT bit-for-bit FT1/FT2 screen_to_tile (<= 32)
    // so the blinking yellow diamond NEVER disagrees with the tile the original binary selects!
    int tx = -1, ty = -1, tsx = cursor_x, tsy = cursor_y;
    bool got = false;
    if (grid_cursor_active && last_grid_tx >= 0 && last_grid_ty >= 0) {
        if (map_tile_to_screen(cpu, A, last_grid_tx, last_grid_ty, tsx, tsy, false) &&
            tsx >= -32 && tsx <= SCREEN_W + 32 && tsy >= -16 && tsy <= SCREEN_H + 16) {
            tx = last_grid_tx;
            ty = last_grid_ty;
            got = true;
        }
    }
    if (!got) {
        if (map_orig_screen_to_tile_exact(cpu, A, cursor_x, cursor_y, tx, ty) &&
            map_tile_to_screen(cpu, A, tx, ty, tsx, tsy, false)) {
            got = true;
        }
    }
    if (got) {
        info.tile_tx = tx;
        info.tile_ty = ty;
        info.tile_sx = tsx;
        info.tile_sy = tsy;

        if (cpu.valid_addr(A.units_va, UNIT_STRIDE * UNIT_SLOTS)) {
            for (int i = 0; i < UNIT_SLOTS; ++i) {
                uint32_t u = A.units_va + uint32_t(i) * UNIT_STRIDE;
                int16_t uid = int16_t(mem_r16(cpu, u + 0x00));
                if (uid <= 0) continue;
                int16_t status = int16_t(mem_r16(cpu, u + 0x10));
                int16_t max_hp = int16_t(mem_r16(cpu, u + 0x24));
                int16_t cur_hp = int16_t(mem_r16(cpu, u + 0x26));
                if (status == 1 || max_hp <= 0 || max_hp > 9999 || cur_hp <= 0) continue;
                int utx = int32_t(mem_r32(cpu, u + 0x08));
                int uty = int32_t(mem_r32(cpu, u + 0x0C));
                if (utx == tx && uty == ty) {
                    info.hover_unit_id = uid;
                    info.hover_team = int16_t(mem_r16(cpu, u + 0x12));
                    info.hover_lv = int16_t(mem_r16(cpu, u + 0x04));
                    info.hover_hp = cur_hp;
                    info.hover_max_hp = max_hp;
                    info.hover_mp = int16_t(mem_r16(cpu, u + 0x2A));
                    info.hover_max_mp = int16_t(mem_r16(cpu, u + 0x28));
                    info.hover_acted = (mem_r32(cpu, u + 0x5C) != 0 && mem_r32(cpu, u + 0x60) != 0) ? 1 : 0;
                    break;
                }
            }
        }
    }
    return info;
}

// Remaster-exact R1 Next Unacted Ally Jump:
// - Uses exact FT1/FT2 10-slot party table, original status mask, and (moved==0 || acted==0) check
// - Ignores facing (phase==2) and enemy/busy animations (phase>=5) so camera is never hijacked mid-action
// - Cleanly cancels phase 1/3/4 first and jumps on the next frame (never races right-click vs camera pan!)
// - Cycles based on current cursor tile (always advances cleanly without stale index bugs!)
void Win32Env::cheat_jump_next_unacted_ally() {
    const MapAddrs& A = get_addrs(is_ft2);
    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    if (!map_get_dim(cpu, A, mb, gp, ot, dim) || !cpu.valid_addr(A.units_va, UNIT_STRIDE * PARTY_SLOTS)) {
        pending_jump_unacted_frames = 0;
        return;
    }

    int32_t phase = int32_t(mem_r32(cpu, A.phase_va));
    // Never disrupt facing selection (phase==2) or enemy turn / animations (phase>=5)
    if (phase == 2 || phase >= 5) {
        pending_jump_unacted_frames = 0;
        return;
    }
    // If an ally's move/skill/item range is open (phase 1/3/4), cancel it cleanly FIRST, then jump on next frame!
    if (phase == 1 || phase == 3 || phase == 4) {
        if (pending_jump_unacted_frames == 0) {
            pending_jump_from_tx = -1;
            pending_jump_from_ty = -1;
            uint32_t au = mem_r32(cpu, A.active_unit_va);
            if (au && cpu.valid_addr(au, UNIT_STRIDE)) {
                pending_jump_from_tx = int32_t(mem_r32(cpu, au + 0x08));
                pending_jump_from_ty = int32_t(mem_r32(cpu, au + 0x0C));
            }
            inject_mouse_button(1, true, cursor_x, cursor_y);
            inject_mouse_button(1, false, cursor_x, cursor_y);
            pending_jump_unacted_frames = 12;
        }
        return;
    }

    // phase == 0: safe to jump immediately!
    int from_tx = -1, from_ty = -1;
    if (pending_jump_unacted_frames > 0 || pending_jump_from_tx >= 0) {
        from_tx = pending_jump_from_tx;
        from_ty = pending_jump_from_ty;
    } else if (grid_cursor_active && last_grid_tx >= 0 && last_grid_ty >= 0) {
        from_tx = last_grid_tx;
        from_ty = last_grid_ty;
    } else {
        int htx = -1, hty = -1, dsx = 0, dsy = 0;
        if (map_screen_to_tile(cpu, A, cursor_x, cursor_y, htx, hty, dsx, dsy)) {
            from_tx = htx;
            from_ty = hty;
        }
    }
    pending_jump_unacted_frames = 0;
    pending_jump_from_tx = -1;
    pending_jump_from_ty = -1;

    std::vector<int> unacted_slots;
    int total_living = 0;
    for (int i = 0; i < PARTY_SLOTS; ++i) {
        uint32_t u = A.units_va + uint32_t(i) * UNIT_STRIDE;
        if (is_party_unit_living(cpu, u, is_ft2)) {
            ++total_living;
            if (is_party_unit_unacted(cpu, u, is_ft2)) {
                unacted_slots.push_back(i);
            }
        }
    }
    if (total_living == 0) return;
    if (unacted_slots.empty()) {
        inject_menu_command(40009); // Safe F10 End Turn only when phase==0 and 0 unacted allies remain!
        return;
    }

    int cur_idx = -1;
    for (int idx = 0; idx < int(unacted_slots.size()); ++idx) {
        uint32_t u = A.units_va + uint32_t(unacted_slots[idx]) * UNIT_STRIDE;
        int utx = int32_t(mem_r32(cpu, u + 0x08));
        int uty = int32_t(mem_r32(cpu, u + 0x0C));
        if (utx == from_tx && uty == from_ty) {
            cur_idx = idx;
            break;
        }
    }
    int pick = (cur_idx >= 0)
            ? unacted_slots[(cur_idx + 1) % int(unacted_slots.size())]
            : unacted_slots[0];
    last_unacted_ally_idx = pick;

    uint32_t u = A.units_va + uint32_t(pick) * UNIT_STRIDE;
    int tx = int32_t(mem_r32(cpu, u + 0x08));
    int ty = int32_t(mem_r32(cpu, u + 0x0C));
    map_pan_camera_for_tile(cpu, A, tx, ty, true);

    int sx = 320, sy = 240;
    if (map_tile_to_screen(cpu, A, tx, ty, sx, sy, false)) {
        last_grid_tx = tx;
        last_grid_ty = ty;
        grid_cursor_active = true;
        int px = sx, py = sy;
        map_find_exact_hit_pixel(cpu, A, tx, ty, sx, sy, px, py);
        inject_mouse_move(px, py);
        ++guest_cursor_seq;
    }
}

// Exact 3D height-aware 1-tile isometric D-Pad navigation + 4-way facing + FT2 Town Hub selectable hotspot snap!
void Win32Env::cheat_move_cursor_tile(int dx, int dy) {
    const MapAddrs& A = get_addrs(is_ft2);

    // ---- Case 0: FT2 Town Hub (game_mode == 9: 길드/상점/여관/교회/카페/항구/묘지/거리 밖으로) ----
    // Reads FT2's exact enabled array (0x449BC8) & hotspot rects (0x449C28, stride 0x28) so D-Pad ONLY selects
    // currently enterable town locations!
    if (is_ft2 && cpu.valid_addr(A.game_mode_va, 2) && mem_r16(cpu, A.game_mode_va) == 9 &&
        cpu.valid_addr(0x00449BC8u, 64) && cpu.valid_addr(0x00449C28u, 16 * 0x28u)) {
        struct TownSpot { int idx; int cx; int cy; };
        std::vector<TownSpot> spots;
        for (int i = 0; i < 16; ++i) {
            uint32_t rva = 0x00449C28u + uint32_t(i) * 0x28u;
            int32_t l = int32_t(mem_r32(cpu, rva + 0));
            int32_t t = int32_t(mem_r32(cpu, rva + 4));
            int32_t r = int32_t(mem_r32(cpu, rva + 8));
            int32_t b = int32_t(mem_r32(cpu, rva + 12));
            if (b == 0) break;
            if (mem_r32(cpu, 0x00449BC8u + uint32_t(i) * 4u) != 0 && r > l && b > t) {
                spots.push_back({i, (l + r) / 2, (t + b) / 2});
            }
        }
        if (!spots.empty()) {
            int32_t cur_hov = cpu.valid_addr(0x00449EB4u, 4) ? int32_t(mem_r32(cpu, 0x00449EB4u)) : -1;
            int cur_pos = -1;
            for (int k = 0; k < int(spots.size()); ++k) {
                if (spots[k].idx == cur_hov) { cur_pos = k; break; }
            }
            if (cur_pos < 0) {
                // Not currently on any selectable spot: snap to nearest selectable spot to cursor!
                int best = 0;
                int best_d2 = 99999999;
                for (int k = 0; k < int(spots.size()); ++k) {
                    int d2 = (spots[k].cx - cursor_x) * (spots[k].cx - cursor_x) +
                             (spots[k].cy - cursor_y) * (spots[k].cy - cursor_y);
                    if (d2 < best_d2) { best_d2 = d2; best = k; }
                }
                grid_cursor_active = false;
                inject_mouse_move(spots[best].cx, spots[best].cy);
                ++guest_cursor_seq;
                return;
            }
            // Directional jump in pressed screen direction (dx, dy), with clean wrap-around across all selectable spots!
            int best = -1;
            double best_score = 1e18;
            int ox = spots[cur_pos].cx, oy = spots[cur_pos].cy;
            for (int k = 0; k < int(spots.size()); ++k) {
                if (k == cur_pos) continue;
                int vx = spots[k].cx - ox;
                int vy = spots[k].cy - oy;
                int along = vx * dx + vy * dy;
                if (along <= 8) continue;
                int perp = std::abs(vx * dy - vy * dx);
                double score = double(along) + double(perp) * 2.2;
                if (score < best_score) {
                    best_score = score;
                    best = k;
                }
            }
            if (best < 0 && spots.size() > 1) {
                // No spot strictly in that direction: wrap smoothly in left-to-right (or top-to-bottom) sorted order!
                std::vector<int> order(spots.size());
                for (size_t k = 0; k < spots.size(); ++k) order[k] = int(k);
                std::sort(order.begin(), order.end(), [&](int a, int b) {
                    if (dx != 0) return (spots[a].cx != spots[b].cx) ? (spots[a].cx < spots[b].cx) : (spots[a].cy < spots[b].cy);
                    return (spots[a].cy != spots[b].cy) ? (spots[a].cy < spots[b].cy) : (spots[a].cx < spots[b].cx);
                });
                int ord_pos = 0;
                for (int k = 0; k < int(order.size()); ++k) {
                    if (order[k] == cur_pos) { ord_pos = k; break; }
                }
                int step = (dx > 0 || dy > 0) ? 1 : -1;
                best = order[(ord_pos + step + int(order.size())) % int(order.size())];
            }
            if (best >= 0) {
                grid_cursor_active = false;
                inject_mouse_move(spots[best].cx, spots[best].cy);
                ++guest_cursor_seq;
            }
            return;
        }
    }

    uint32_t mb = 0, gp = 0, ot = 0; int dim = 0;
    if (map_get_dim(cpu, A, mb, gp, ot, dim)) {
        int32_t phase = int32_t(mem_r32(cpu, A.phase_va));

        // ---- Case A: Facing Direction Selection (phase == 2) ----
        if (phase == 2) {
            int cx = 320, cy = 240;
            uint32_t au = mem_r32(cpu, A.active_unit_va);
            if (au && cpu.valid_addr(au, UNIT_STRIDE)) {
                int utx = int32_t(mem_r32(cpu, au + 0x08));
                int uty = int32_t(mem_r32(cpu, au + 0x0C));
                int usx = 320, usy = 240;
                if (map_tile_to_screen(cpu, A, utx, uty, usx, usy, false)) {
                    cx = usx;
                    cy = usy - 48;
                }
            }
            int qx = 0, qy = 0;
            if (dy < 0)      { qx = +60; qy = -40; } // UP -> NE
            else if (dx > 0) { qx = +60; qy = +40; } // RIGHT -> SE
            else if (dy > 0) { qx = -60; qy = +40; } // DOWN -> SW
            else if (dx < 0) { qx = -60; qy = -40; } // LEFT -> NW
            int nx = std::max(24, std::min(SCREEN_W - 25, cx + qx));
            int ny = std::max(24, std::min(SCREEN_H - 25, cy + qy));
            inject_mouse_move(nx, ny);
            ++guest_cursor_seq;
            return;
        }

        // ---- Case B: Exact 1-Tile Map Grid Navigation (Single Source of Truth!) ----
        int tx = last_grid_tx, ty = last_grid_ty;
        // Only initialize from screen_to_tile if grid cursor wasn't already active (e.g. first press after mouse/touch)
        if (!grid_cursor_active || tx < 0 || ty < 0) {
            int hit_tx = -1, hit_ty = -1, dummy_x = 0, dummy_y = 0;
            if (map_screen_to_tile(cpu, A, cursor_x, cursor_y, hit_tx, hit_ty, dummy_x, dummy_y)) {
                tx = hit_tx;
                ty = hit_ty;
            } else {
                // Fall back to active unit or first alive ally
                uint32_t au = mem_r32(cpu, A.active_unit_va);
                if (au && cpu.valid_addr(au, UNIT_STRIDE)) {
                    tx = int32_t(mem_r32(cpu, au + 0x08));
                    ty = int32_t(mem_r32(cpu, au + 0x0C));
                } else if (cpu.valid_addr(A.units_va, UNIT_STRIDE * UNIT_SLOTS)) {
                    for (int i = 0; i < UNIT_SLOTS; ++i) {
                        uint32_t u = A.units_va + uint32_t(i) * UNIT_STRIDE;
                        if (int16_t(mem_r16(cpu, u)) > 0 && int16_t(mem_r16(cpu, u + 0x12)) == 0) {
                            tx = int32_t(mem_r32(cpu, u + 0x08));
                            ty = int32_t(mem_r32(cpu, u + 0x0C));
                            break;
                        }
                    }
                }
            }
        }

        if (tx >= 0 && ty >= 0) {
            int ntx = tx + dx;
            int nty = ty + dy;
            int h = 0;
            // Allow 1-tile step onto ANY existing map tile (including trees/rocks/water/cliffs) so D-pad
            // NEVER freezes or "evaporates" when crossing a tree cluster or river!
            bool valid = map_get_tile_height(cpu, A, ntx, nty, h, false);
            if (!valid) {
                // If off-map void (narrow chasm/bridge gap), scan up to 4 tiles ahead for next valid map tile!
                for (int step = 2; step <= 4; ++step) {
                    if (map_get_tile_height(cpu, A, tx + dx * step, ty + dy * step, h, false)) {
                        ntx = tx + dx * step;
                        nty = ty + dy * step;
                        valid = true;
                        break;
                    }
                }
            }
            if (valid) {
                map_pan_camera_for_tile(cpu, A, ntx, nty, false);
                int sx = 320, sy = 240;
                if (map_tile_to_screen(cpu, A, ntx, nty, sx, sy, false)) {
                    last_grid_tx = ntx;
                    last_grid_ty = nty;
                    grid_cursor_active = true;
                    int px = std::max(24, std::min(SCREEN_W - 25, sx));
                    int py = std::max(24, std::min(SCREEN_H - 25, sy));
                    if (map_get_tile_height(cpu, A, ntx, nty, h, true)) {
                        map_find_exact_hit_pixel(cpu, A, ntx, nty, sx, sy, px, py);
                    }
                    inject_mouse_move(px, py);
                    ++guest_cursor_seq;
                }
            } else {
                // Hit true map boundary cleanly: keep grid cursor locked in place without drifting!
                last_grid_tx = tx;
                last_grid_ty = ty;
                grid_cursor_active = true;
            }
            return;
        }
    }

    // Fallback when no battle map is loaded (title / menu screen)
    int sx = (dx - dy) * 32;
    int sy = (dx + dy) * 16;
    int nx = std::max(24, std::min(SCREEN_W - 25, cursor_x + sx));
    int ny = std::max(24, std::min(SCREEN_H - 25, cursor_y + sy));
    inject_mouse_move(nx, ny);
    ++guest_cursor_seq;
}

} // namespace ftorig
