#include <cmath>
#include "win32_env.h"
#include <chrono>
#include <algorithm>
#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <ctime>

namespace ftorig {

static std::string to_lower_str(std::string s) {
    for (char& c : s) if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
    return s;
}

// ---- Guest Heap Allocator ----
// First-fit over an address-sorted block list with splitting and coalescing (report 2026-12-08: in long FT2 sessions
// the old exact-ish reuse rule fragmented the 47 MB heap until a sprite sheet allocation returned 0, leaving story
// characters invisible while their SYSTEM.APD shadows, loaded at startup, still drew).
uint32_t Win32Env::guest_alloc(uint32_t size, bool zero) {
    if (size == 0) size = 16;
    size = (size + 15u) & ~15u;
    for (size_t i = 0; i < heap_blocks.size(); ++i) {
        HeapBlock& blk = heap_blocks[i];
        if (blk.in_use || blk.size < size) continue;
        uint32_t addr = blk.addr;
        if (blk.size - size >= 64u) {
            HeapBlock rest{blk.addr + size, blk.size - size, false};
            blk.size = size;
            blk.in_use = true;
            heap_blocks.insert(heap_blocks.begin() + long(i) + 1, rest);
        } else {
            blk.in_use = true;
        }
        if (zero && cpu.valid_addr(addr, size)) std::memset(cpu.mem + addr, 0, size);
        return addr;
    }
    // Grow at the top; a free block ending at the cursor is extended instead of leaving a gap.
    if (!heap_blocks.empty() && !heap_blocks.back().in_use
            && heap_blocks.back().addr + heap_blocks.back().size == heap_cursor
            && heap_blocks.back().addr + size < HEAP_LIMIT_ADDR) {
        HeapBlock& last = heap_blocks.back();
        heap_cursor = last.addr + size;
        last.size = size;
        last.in_use = true;
        if (zero && cpu.valid_addr(last.addr, size)) std::memset(cpu.mem + last.addr, 0, size);
        return last.addr;
    }
    if (heap_cursor + size >= HEAP_LIMIT_ADDR) return 0;
    uint32_t addr = heap_cursor;
    heap_cursor += size;
    if (zero && cpu.valid_addr(addr, size)) std::memset(cpu.mem + addr, 0, size);
    heap_blocks.push_back(HeapBlock{addr, size, true});
    return addr;
}

void Win32Env::guest_free(uint32_t addr) {
    if (!addr) return;
    // Binary search on the address-sorted list.
    size_t lo = 0, hi = heap_blocks.size();
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (heap_blocks[mid].addr < addr) lo = mid + 1; else hi = mid;
    }
    if (lo >= heap_blocks.size() || heap_blocks[lo].addr != addr || !heap_blocks[lo].in_use) return;
    heap_blocks[lo].in_use = false;
    // Coalesce with the next and previous free neighbours.
    if (lo + 1 < heap_blocks.size() && !heap_blocks[lo + 1].in_use
            && heap_blocks[lo].addr + heap_blocks[lo].size == heap_blocks[lo + 1].addr) {
        heap_blocks[lo].size += heap_blocks[lo + 1].size;
        heap_blocks.erase(heap_blocks.begin() + long(lo) + 1);
    }
    if (lo > 0 && !heap_blocks[lo - 1].in_use
            && heap_blocks[lo - 1].addr + heap_blocks[lo - 1].size == heap_blocks[lo].addr) {
        heap_blocks[lo - 1].size += heap_blocks[lo].size;
        heap_blocks.erase(heap_blocks.begin() + long(lo));
        --lo;
    }
    // Hand a free tail back to the cursor.
    if (lo + 1 == heap_blocks.size() && heap_blocks[lo].addr + heap_blocks[lo].size == heap_cursor) {
        heap_cursor = heap_blocks[lo].addr;
        heap_blocks.pop_back();
    }
}

uint32_t Win32Env::alloc_com_object(const std::vector<std::function<void(X86Cpu&)>>& vtable_methods) {
    uint32_t obj_va = next_com_addr;
    uint32_t vtbl_va = obj_va + 16u;
    uint32_t n = uint32_t(vtable_methods.size());
    next_com_addr = vtbl_va + n * 4u + 16u;
    cpu.write32(obj_va, vtbl_va);
    for (uint32_t i = 0; i < n; ++i) {
        uint32_t stub = next_stub_addr;
        next_stub_addr += 16u;
        cpu.write32(vtbl_va + i * 4u, stub);
        com_handlers[stub] = vtable_methods[i];
    }
    return obj_va;
}

// ---- Basic CP949 / UTF-8 Pass-through + Escaped tagging ----
// On Android/macOS, full CP949 decoding is handled by platformCharset (MS949 / CFString),
// and in C++ we pass raw bytes safely when ASCII or preserve UTF-8 strings from .rsrc.
std::string Win32Env::cp949_to_utf8(const uint8_t* data, size_t len) {
    // Check if pure ASCII or already valid UTF-8
    bool ascii = true;
    for (size_t i = 0; i < len; ++i) {
        if (data[i] >= 0x80) { ascii = false; break; }
    }
    if (ascii) return std::string(reinterpret_cast<const char*>(data), len);
    // Prefix with sentinel \x01CP949: hex or raw bytes so Java/macOS host can decode with Charset("MS949")
    // Actually: emit "\x01" + raw CP949 bytes so host UI trivially detects and decodes MS949!
    std::string out;
    out.reserve(len + 1);
    out.push_back('\x01');
    out.append(reinterpret_cast<const char*>(data), len);
    return out;
}

std::string Win32Env::utf8_to_cp949(const std::string& utf8) {
    if (!utf8.empty() && utf8[0] == '\x01') return utf8.substr(1);
    return utf8;
}

// ---- Lifecycle ----
bool Win32Env::load_game(const std::string& game_root, const std::string& save_root,
                         bool ft2, bool voice, bool hard_or_newdata, bool debug_mode,
                         std::string& err) {
    cpu.reset();
    heap_cursor = HEAP_BASE_ADDR;
    heap_blocks.clear();
    next_stub_addr = HLE_STUB_BASE;
    next_com_addr = COM_AREA_BASE;
    next_handle = 0x1000u;
    com_handlers.clear();
    open_files.clear();
    dd_palettes.clear();
    dd_surfaces.clear();
    dd_clippers.clear();
    ds_buffers.clear();
    gdi_fonts.clear();
    gdi_dcs.clear();
    wnd_classes.clear();
    windows.clear();
    menus.clear();
    accel_tables.clear();
    msg_queue.clear();
    timers.clear();
    api_counts.clear();
    missing_apis.clear();
    std::memset(framebuffer, 0, sizeof(framebuffer));
    std::memset(key_state, 0, sizeof(key_state));

    main_hwnd = 0;
    active_hwnd = 0;
    primary_surface_ptr = 0;
    ddraw_obj_ptr = 0;
    dsound_obj_ptr = 0;
    ddsurface_vtbl_va = 0;
    ddpalette_vtbl_va = 0;
    ddclipper_vtbl_va = 0;
    dsbuffer_vtbl_va = 0;
    free_dds_ptrs.clear();
    free_ddp_ptrs.clear();
    free_ddc_ptrs.clear();
    free_dsb_ptrs.clear();
    guest_cursor_seq = 0;
    last_grid_tx = -1;
    last_grid_ty = -1;
    grid_cursor_active = false;
    last_unacted_ally_idx = -1;
    virtual_ms = 1000.0;
    audio_clock_ms = 0.0;
    quit_posted = false;
    fb_dirty = false;
    present_count = 0;
    current_bgm_track = -1;
    bgm_volume_pct = 100;
    bgm_playing = false;

    vfs.set_roots(game_root, save_root);
    load_inmm_ini();

    std::string exe_name = ft2 ? "FT2.EXE" : "FT.EXE";
    std::vector<uint8_t> exe_bytes;
    if (!vfs.read_file(exe_name, exe_bytes, false)) {
        err = "Could not read " + exe_name + " from " + game_root;
        return false;
    }

    pe = PeImage{};
    if (!pe.load(cpu, exe_bytes, next_stub_addr, err)) {
        return false;
    }
    is_ft2 = ft2;
    // Pick ITEM.NDT only after identifying this game, even on a cold start.
    load_item_stat_tags(hard_or_newdata);
    apply_exe_timing_fixes();

    // Build Doogie-compatible command line
    cmd_line = ft2 ? "C:\\FT\\FT2.EXE" : "C:\\FT\\FT.EXE";
    if (voice) cmd_line += " voicemode";
    if (hard_or_newdata) cmd_line += (ft2 ? " newdata" : " hardmode");
    if (debug_mode) cmd_line += " debugmode";

    cmdline_va = TEB_BASE_ADDR + 0x1000u;
    cpu.write_cstr(cmdline_va, cmd_line);

    env_va = TEB_BASE_ADDR + 0x1800u;
    cpu.write_cstr(env_va, "PATH=C:\\FT");
    cpu.write8(env_va + 11, 0);

    envw_va = TEB_BASE_ADDR + 0x1C00u;
    cpu.write32(envw_va, 0);

    // Pre-populate registry defaults so FT1/FT2 skip first-run DirectX hardware/fullscreen prompts cleanly
    // (window mode=1, CD-DA audio, software/hardware ok)
    uint32_t one = 1, zero = 0;
    std::vector<uint8_t> v1(4), v0(4);
    std::memcpy(v1.data(), &one, 4);
    std::memcpy(v0.data(), &zero, 4);
    // Real FT1 / FT2 registry keys (verified from FT.EXE / FT2.EXE DLG 156):
    registry_kv["EmulationMode"] = v0;     // 0 = Hardware DirectDraw
    registry_kv["MusicDevice"] = v0;       // 0 = CD-DA (_INMM.dll MP3 BGM)
    registry_kv["FullScreenMode"] = v0;    // 0 = Windowed 640x480
    registry_kv["SilenceEffect"] = v0;     // 0 = SFX ON!
    registry_kv["DisableEffectAnime"] = v0;
    // Legacy aliases
    registry_kv["WindowMode"] = v1;
    registry_kv["ScreenMode"] = v0;
    registry_kv["SoundMode"] = v1;

    cpu.hle_dispatch = &Win32Env::dispatch_stub;
    cpu.hle_user = this;
    cpu.eip = pe.entry_va;
    cpu.regs[REG_ESP] = STACK_TOP_ADDR;
    cpu.push32(CALLBACK_RET_ADDR);
    return true;
}

void Win32Env::post_msg(uint32_t hwnd, uint32_t msg, uint32_t wp, uint32_t lp) {
    WinMsg m;
    m.hwnd = hwnd ? hwnd : main_hwnd;
    m.message = msg;
    m.wparam = wp;
    m.lparam = lp;
    m.time = uint32_t(virtual_ms);
    m.pt_x = cursor_x;
    m.pt_y = cursor_y;
    msg_queue.push_back(m);
}

void Win32Env::inject_mouse_move(int x, int y) {
    cursor_x = std::max(0, std::min(SCREEN_W - 1, x));
    cursor_y = std::max(0, std::min(SCREEN_H - 1, y));
    uint32_t wp = (left_btn_down ? 1u : 0u) | (right_btn_down ? 2u : 0u);
    uint32_t lp = (uint32_t(cursor_y & 0xFFFF) << 16) | uint32_t(cursor_x & 0xFFFF);
    post_msg(main_hwnd, 0x0200u, wp, lp); // WM_MOUSEMOVE
}

void Win32Env::load_item_stat_tags(bool hard_or_newdata) {
    item_stat_tags_cp949.clear();
    std::vector<uint8_t> raw;
    bool loaded = false;
    if (is_ft2 && hard_or_newdata) loaded = vfs.read_file("DATA/ITEM.NDT", raw, true);
    if (!loaded) loaded = vfs.read_file("DATA/ITEM.DAT", raw, true);
    if (!loaded || raw.size() < 56) return;

    auto s16 = [&](size_t off) -> int {
        return int(int16_t(uint16_t(raw[off]) | (uint16_t(raw[off + 1]) << 8)));
    };
    size_t count = raw.size() / 56;
    for (size_t i = 0; i < count; ++i) {
        size_t o = i * 56;
        size_t nlen = 0;
        while (nlen < 20 && raw[o + nlen] != 0) ++nlen;
        std::string name(reinterpret_cast<const char*>(raw.data() + o), nlen);
        while (!name.empty() && (name.back() == ' ' || name.back() == '\t')) name.pop_back();
        size_t lead = 0;
        while (lead < name.size() && (name[lead] == ' ' || name[lead] == '\t')) ++lead;
        if (lead > 0) name.erase(0, lead);
        if (name.empty()) continue;

        int hp   = s16(o + 22);
        int mp   = s16(o + 24);
        int atk  = s16(o + 26);
        int def  = s16(o + 28);
        int intl = s16(o + 30);
        int mdef = s16(o + 32);
        int agi  = s16(o + 34);
        int minr = s16(o + 42);
        int maxr = s16(o + 44);
        int cat  = s16(o + 46); // 0=consumable, 1=weapon, 2=armor, 3=accessory

        std::string stats;
        auto add_stat = [&](const char* k, int v) {
            if (v == 0) return;
            if (!stats.empty()) stats += ' ';
            char b[32];
            std::snprintf(b, sizeof(b), "%s%+d", k, v);
            stats += b;
        };
        add_stat("ATK", atk);
        add_stat("DEF", def);
        add_stat("INT", intl);
        add_stat("MDEF", mdef);
        add_stat("AGI", agi);
        add_stat("HP", hp);
        add_stat("MP", mp);
        if (cat == 1 && maxr > 1) {
            if (!stats.empty()) stats += ' ';
            char b[32];
            std::snprintf(b, sizeof(b), "RNG%d-%d", std::max(1, minr), maxr);
            stats += b;
        }
        if (!stats.empty() && item_stat_tags_cp949.find(name) == item_stat_tags_cp949.end()) {
            item_stat_tags_cp949[name] = "  [" + stats + "]";
        }
    }
}

std::string Win32Env::enrich_item_cp949(const std::string& raw_cp949) const {
    if (raw_cp949.empty() || item_stat_tags_cp949.empty()) return raw_cp949;
    // Trim leading/trailing spaces and strip trailing price/count columns (e.g. Shop "쇼트 소드   100G")
    auto trim = [](std::string s) {
        size_t a = 0;
        while (a < s.size() && (s[a] == ' ' || s[a] == '\t')) ++a;
        size_t b = s.size();
        while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t')) --b;
        return s.substr(a, b - a);
    };
    std::string t = trim(raw_cp949);
    auto it = item_stat_tags_cp949.find(t);
    if (it != item_stat_tags_cp949.end()) return raw_cp949 + it->second;
    // Try prefix before double-space or tab (Shop rows: "<ItemName>   <Price>")
    size_t sp2 = t.find("  ");
    size_t tb = t.find('\t');
    size_t cut = std::min(sp2, tb);
    if (cut != std::string::npos && cut > 0) {
        std::string head = trim(t.substr(0, cut));
        it = item_stat_tags_cp949.find(head);
        if (it != item_stat_tags_cp949.end()) return raw_cp949 + it->second;
    }
    return raw_cp949;
}

void Win32Env::inject_mouse_button(int button, bool down, int x, int y) {
    cursor_x = std::max(0, std::min(SCREEN_W - 1, x));
    cursor_y = std::max(0, std::min(SCREEN_H - 1, y));
    if (button == 0) {
        left_btn_down = down;
        key_state[0x01] = down ? 0x80u : 0; // VK_LBUTTON
    } else {
        right_btn_down = down;
        key_state[0x02] = down ? 0x80u : 0; // VK_RBUTTON
    }
    uint32_t wp = (left_btn_down ? 1u : 0u) | (right_btn_down ? 2u : 0u);
    uint32_t lp = (uint32_t(cursor_y & 0xFFFF) << 16) | uint32_t(cursor_x & 0xFFFF);
    uint32_t msg = (button == 0) ? (down ? 0x0201u : 0x0202u) : (down ? 0x0204u : 0x0205u);
    post_msg(main_hwnd, msg, wp, lp);
    // On Victory Condition banner (gm == 7 in both FT1 & FT2), allow Right-Click (pad B) to dismiss cleanly too!
    uint32_t gm_va = is_ft2 ? 0x00448484u : 0x004548B4u;
    if (button != 0 && down && cpu.valid_addr(gm_va, 2) && cpu.read16(gm_va) == 7u) {
        post_msg(main_hwnd, 0x0201u, 1u, lp);
        post_msg(main_hwnd, 0x0202u, 0u, lp);
    }
}

void Win32Env::inject_key(int vk, bool down) {
    if (vk < 0 || vk >= 256) return;
    key_state[vk] = down ? 0x80u : 0;
    post_msg(main_hwnd, down ? 0x0100u : 0x0101u, uint32_t(vk), 1u); // WM_KEYDOWN / WM_KEYUP
    if (down && vk >= 0x20 && vk <= 0x7E) {
        post_msg(main_hwnd, 0x0102u, uint32_t(vk), 1u); // WM_CHAR
    }
    // On Victory Condition banner (gm == 7), allow ESC / Enter / Space to dismiss cleanly!
    uint32_t gm_va = is_ft2 ? 0x00448484u : 0x004548B4u;
    if (down && (vk == 0x1B || vk == 0x0D || vk == 0x20) && cpu.valid_addr(gm_va, 2) && cpu.read16(gm_va) == 7u) {
        uint32_t lp = (240u << 16) | 320u;
        post_msg(main_hwnd, 0x0201u, 1u, lp);
        post_msg(main_hwnd, 0x0202u, 0u, lp);
    }
}

// v1.0.22: FT.EXE Death Fault (#61) per-frame handler 0x413c37 continues only while 0x40aaa5 reports a
// "dirty" sprite (call 0x40aaa5 / test eax,eax / je 0x413df4), otherwise 0x413f96 ends the spell at once.
// The setup (0x410960) hides every unit (0x42c4f8(0)); a unit whose idle animation ticked during that
// slow setup stays dirty for the whole 4000ms because hidden sprites are never redrawn. On a real PC the
// setup (map redraw + 960 Lock/Unlock row clears) takes real time, so a tick always lands; here it runs
// in zero virtual time and from the 2nd cast on the split ended after 1 frame (effect "disappears").
// Skip that one gate so the shear runs to its own 4000ms end (0x413d79 elapsed > 40).
// At the original AI's final physical-vs-spell branch the destination is known.
// Recheck heals against living units. Only the AI path comes here, never manual casts.
static bool select_heal(X86Cpu& c, bool ft2, uint32_t actor, uint32_t cell) {
    const int spell = c.read16(cell + 6);
    if (spell != 22 && spell != 32 && spell != 40) return true;
    const uint32_t base = ft2 ? 0x469670 : 0x471e00;
    if (actor < base || actor >= base + 50*124 || (actor-base)%124) return true;
    const int level = c.read16(actor + 4);
    const int radius = spell == 40 ? std::min(2, std::max(0, level - 1) / 10) : 0;
    const int team = c.read16(actor + 18);
    struct Wound { int x, y, priority; } wounds[50];
    int count = 0;
    for (uint32_t u = base; u < base + 50*124; u += 124) {
        int side = c.read16(u + 18), status = c.read16(u + 16), race = c.read16(u + 2);
        if (!c.read16(u) || side >= 7 || (side <= 1) != (team <= 1) || status == 1 ||
            (ft2 && status == 9) || (!ft2 && race >= 68 && race <= 70)) continue;
        int hp = int16_t(c.read16(u + 0x26)), maxHp = int16_t(c.read16(u + 0x24));
        if (hp <= 0 || hp >= maxHp) continue;
        wounds[count++] = {int(c.read16(u + 8)), int(c.read16(u + 12)), 1 + (maxHp-hp)*100/maxHp};
    }
    // Include the original map-validated area aim last, preferring unit tiles on ties.
    int score = 0, bestX = 0, bestY = 0;
    for (int i = 0; i < count + (radius > 0); ++i) {
        int x = i < count ? wounds[i].x : int(c.read32(cell+12));
        int y = i < count ? wounds[i].y : int(c.read32(cell+16));
        if (x < 0 || y < 0 || x >= 0xffff || y >= 0xffff) continue;
        int range = std::abs(x - int(c.read16(actor+8))) + std::abs(y - int(c.read16(actor+12)));
        if (range > 6 || (range == 0 && spell == 22)) continue;
        int sum = 0;
        for (int j = 0; j < count; ++j)
            if (std::abs(x-wounds[j].x) + std::abs(y-wounds[j].y) <= radius) sum += wounds[j].priority;
        if (sum > score) { score = sum; bestX = x; bestY = y; }
    }
    if (!score) return false;
    c.write32(cell+12, bestX);
    c.write32(cell+16, bestY);
    return true;
}

static void install_ai_heal_check(Win32Env& env) {
    bool ft2 = env.is_ft2;
    auto& cpu = env.cpu;
    const uint32_t pc = ft2 ? 0x4226ea : 0x436c09;
    const uint32_t fallback = ft2 ? 0x422772 : 0x436ce9;
    constexpr uint32_t stub = CALLBACK_RET_ADDR - 16;
    // Check the exact comparison and continuation. Reinstall on older quick saves too.
    if (cpu.read32(pc+6) != (ft2 ? 0x14247c39u : 0x8b08458bu)) return;
    if (cpu.read16(pc) == 0x8d0f && cpu.read32(pc+2) == fallback - pc - 6) {
        cpu.write8(pc, 0xe9);
        cpu.write32(pc+1, stub - pc - 5);
        cpu.write8(pc+5, 0x90);
    } else if (cpu.read8(pc) != 0xe9 || cpu.read32(pc+1) != stub - pc - 5) return;
    // Aid (22) was dispatched to the offensive default. Share Earth's heal scoring.
    uint32_t table = ft2 ? 0x423724 : 0x438453;
    if (cpu.read8(table+9) == (ft2 ? 7 : 8) && cpu.read8(table+19) == 1 && cpu.read8(table+27) == 2)
        cpu.write8(table+9, 1);
    env.com_handlers[stub] = [ft2, pc, fallback](X86Cpu& c) {
        const uint32_t actor = ft2 ? c.regs[REG_ESI] : c.read32(c.regs[REG_EBP]+8);
        const uint32_t cell = ft2 ? c.regs[REG_EBX] : c.read32(c.regs[REG_EBP]-12);
        bool cast = int16_t(c.read16(cell+2)) < int16_t(c.read16(cell+4));
        // Moving units get a fresh decision after their move in the original engine.
        bool stationary = ft2 ? (c.read32(c.regs[REG_ESP]+0x14) == c.regs[REG_EDI] &&
                                  c.read32(c.regs[REG_ESP]+0x10) == c.regs[REG_EBP])
                             : (c.read32(c.regs[REG_EBP]-4) == c.read32(actor+8) &&
                                c.read32(c.regs[REG_EBP]-8) == c.read32(actor+12));
        if (cast && stationary) cast = select_heal(c, ft2, actor, cell);
        c.eip = cast ? pc + 6 : fallback;
    };
}

bool Win32Env::apply_exe_timing_fixes() {
    install_ai_heal_check(*this);
    // FT2's CP949 speaker table lives in the guest image, including in quick saves.
    if (is_ft2 && cpu.read32(0x4489ac) == 0x4488d8 &&
        std::memcmp(cpu.mem + 0x4488d8, "\xb7\xa1\xb5\xf0\xbd\xac", 7) == 0)
        std::memcpy(cpu.mem + 0x4488d8, "\xb6\xf3\xb5\xf7\xbd\xb4", 6); // 라딧슈

    if (is_ft2) return false;
    static const int16_t sig[] = {0xE8,-1,-1,-1,-1, 0x85,0xC0, 0x0F,0x84,-1,-1,-1,-1,
                                  0x8B,0x45,0x08, 0x2B,0x05,-1,-1,-1,-1, 0xB9,0x64,0x00,0x00,0x00};
    const size_t n = sizeof(sig) / sizeof(sig[0]);
    for (uint32_t a = 0x00401000u; a + n < 0x00460000u; ++a) {
        bool ok = true;
        for (size_t i = 0; i < n && ok; ++i) ok = sig[i] < 0 || cpu.mem[a + i] == uint8_t(sig[i]);
        if (!ok) continue;
        // Only patch a je that lands on the Death Fault frame's own exit (jmp 0x413f96).
        uint32_t tgt = a + 13u + cpu.read32(a + 9u);
        if (cpu.mem[tgt] != 0xE9) return false;
        for (int i = 0; i < 6; ++i) cpu.mem[a + 7u + i] = 0x90;
        return true;
    }
    return false;
}

void Win32Env::inject_menu_command(uint16_t cmd_id) {
    post_msg(main_hwnd, 0x0111u, uint32_t(cmd_id), 0); // WM_COMMAND
}

void Win32Env::fire_due_timers() {
    for (auto& t : timers) {
        if (virtual_ms >= t.next_fire_ms) {
            t.next_fire_ms = virtual_ms + std::max<uint32_t>(1u, t.interval_ms);
            post_msg(t.hwnd ? t.hwnd : main_hwnd, 0x0113u, t.id, t.proc); // WM_TIMER
        }
    }
}

std::string Win32Env::describe_stub(uint32_t stub_addr) {
    auto iit = pe.stub_to_import.find(stub_addr);
    if (iit != pe.stub_to_import.end()) return iit->second.dll + "!" + iit->second.name;
    char b[32];
    std::snprintf(b, sizeof(b), "COM@%08X", stub_addr);
    return b;
}

// Full diagnostic dump (fault, hang suspicion, close).
void Win32Env::log_report(const char* why) {
    if (!log_enabled()) return;
    log_line(LOG_ERROR, "report", "===== %s =====", why);
    log_line(LOG_ERROR, "report", "frame=%llu insns=%llu api_calls=%llu presents=%llu virtual_ms=%.0f speed=%.2f",
             (unsigned long long)frame_no, (unsigned long long)cpu.insn_count, (unsigned long long)api_total,
             (unsigned long long)present_count, virtual_ms, double(speed_multiplier));
    log_line(LOG_ERROR, "report", "EIP=%08X insn=%08X ESP=%08X EBP=%08X EAX=%08X EBX=%08X ECX=%08X EDX=%08X ESI=%08X EDI=%08X",
             cpu.eip, cpu.cur_insn_eip, cpu.regs[REG_ESP], cpu.regs[REG_EBP], cpu.regs[REG_EAX], cpu.regs[REG_EBX],
             cpu.regs[REG_ECX], cpu.regs[REG_EDX], cpu.regs[REG_ESI], cpu.regs[REG_EDI]);
    std::string tr;
    char b[24];
    for (uint32_t i = 0; i < 24; ++i) {
        uint32_t v = cpu.trace_eip[(cpu.trace_pos + i) % 24];
        if (v) { std::snprintf(b, sizeof(b), " %X", v); tr += b; }
    }
    log_line(LOG_ERROR, "report", "last instructions:%s", tr.c_str());
    std::string ring;
    for (uint32_t i = 0; i < 48; ++i) {
        uint32_t v = stub_ring[(stub_ring_pos + i) % 48];
        if (v) { ring += " "; ring += describe_stub(v); }
    }
    log_line(LOG_ERROR, "report", "last API calls (old->new):%s", ring.c_str());
    std::string st;
    uint32_t esp = cpu.regs[REG_ESP];
    for (int i = 0; i < 24; ++i) {
        uint32_t a = esp + uint32_t(i) * 4u;
        if (!cpu.valid_addr(a, 4)) break;
        uint32_t v;
        std::memcpy(&v, cpu.mem + a, 4);
        std::snprintf(b, sizeof(b), " %08X", v);
        st += b;
    }
    log_line(LOG_ERROR, "report", "stack@ESP:%s", st.c_str());
    log_line(LOG_ERROR, "report", "state: surfaces=%zu palettes=%zu open_files=%zu windows=%zu timers=%zu msg_queue=%zu ds_buffers=%zu primary=0x%08X",
             dd_surfaces.size(), dd_palettes.size(), open_files.size(), windows.size(), timers.size(), msg_queue.size(),
             ds_buffers.size(), primary_surface_ptr);
    for (const auto& kv : open_files)
        log_line(LOG_ERROR, "report", "open file h=0x%X '%s' size=%zu pos=%zu writable=%d dirty=%d", kv.first,
                 kv.second.rel_path.c_str(), kv.second.data.size(), kv.second.pos, kv.second.writable ? 1 : 0, kv.second.dirty ? 1 : 0);
    std::vector<std::pair<uint64_t, std::string>> top;
    for (const auto& kv : api_counts) top.push_back({kv.second, kv.first});
    std::sort(top.rbegin(), top.rend());
    std::string tops;
    for (size_t i = 0; i < top.size() && i < 12; ++i) tops += " " + top[i].second + "=" + std::to_string((unsigned long long)top[i].first);
    log_line(LOG_ERROR, "report", "most called APIs:%s", tops.c_str());
    for (const auto& m : missing_apis) log_line(LOG_ERROR, "report", "unimplemented API used: %s", m.c_str());
}

bool Win32Env::step_frame(double real_dt_ms, uint64_t max_insns) {
    if (paused || cpu.halted || cpu.faulted || quit_posted) {
        if (cpu.faulted && !fault_reported) {
            fault_reported = true;
            log_line(LOG_ERROR, "fault", "%s", cpu.fault_msg.c_str());
            log_report("guest CPU fault");
        }
        return !cpu.halted && !cpu.faulted && !quit_posted;
    }
    double base_dt = std::max(1.0, std::min(50.0, real_dt_ms));
    double mult = std::max(0.25, std::min(6.0, double(speed_multiplier)));
    speed_accum += mult;
    int substeps = int(std::floor(speed_accum + 1e-6));
    if (substeps < 1) substeps = 1;
    if (substeps > 6) substeps = 6;
    speed_accum = std::max(0.0, speed_accum - double(substeps));
    audio_clock_ms += base_dt; // Exact 1.0x real wall-clock ms (never accelerated by speedhack or Sleep/PeekMessage!)

    ++frame_no;
    for (int s = 0; s < substeps; ++s) {
        virtual_ms += base_dt;
        fire_due_timers();
        apply_cheats_tick();
        uint64_t i0 = cpu.insn_count, a0 = api_total;
        // FT1 safety guard: if 0x40E24E aborted early (e.g. user folder missing a spell/caster APD) leaving
        // g_magic_caster (0x4575BC) == 0 while state (0x4548B4) == 3, 0x41026F->0x410EBE would fault at 0x70.
        // Cleanly complete the spell via FT1's own magic-done handler (0x42394F) instead of crashing!
        if (!is_ft2 && cpu.read16(0x004548B4u) == 3u && cpu.read32(0x004575BCu) == 0u) {
            cpu.call_cdecl(0x0042394Fu, {}, 2000000ULL);
        }
        // FT2 safety guard: if 0x4390B0 aborted early (missing effect BMP/APD) leaving g_effect_apd (0x4601C4) == 0
        // while [0x4601B4] == 0 and game_mode (0x448484) == 3, 0x43B66E would fault reading [eax+0x70].
        if (is_ft2 && cpu.read16(0x00448484u) == 3u && cpu.read32(0x004601B4u) == 0u && cpu.read32(0x004601C4u) == 0u) {
            cpu.write16(0x00448484u, 1u);
        }
        cpu.run(max_insns);
        // Hang detector: a whole run slice that burned (almost) the full instruction budget without a single API call.
        if (cpu.insn_count - i0 >= max_insns - max_insns / 50 && api_total == a0) ++spin_frames;
        else spin_frames = 0;
        if (spin_frames == 20 || (spin_frames > 20 && spin_frames % 600 == 0)) {
            if (spin_report_count++ < 6) {
                log_line(LOG_ERROR, "hang", "게임 코드가 API 호출 없이 %d프레임째 계속 도는 중 (EIP=%08X) — 먹통(무한 루프) 의심", spin_frames, cpu.eip);
                log_report("HANG SUSPECT (busy loop without API calls)");
            }
        }
        if (cpu.halted || cpu.faulted || quit_posted) break;
    }
    tick_deferred_commands();

    // Heartbeat every ~5 s of wall time.
    double now = std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
    if (hb_wall_last == 0) { hb_wall_last = now; hb_frames0 = frame_no; hb_insn0 = cpu.insn_count; hb_api0 = api_total; hb_present0 = present_count; }
    if (now - hb_wall_last >= 5.0) {
        double dt = now - hb_wall_last;
        uint64_t pres = present_count - hb_present0;
        log_line(LOG_DEBUG, "beat", "fps=%.1f insns/frame=%llu api/s=%.0f presents=%llu EIP=%08X spin=%d msgs=%zu timers=%zu",
                 double(frame_no - hb_frames0) / dt,
                 (unsigned long long)((cpu.insn_count - hb_insn0) / std::max<uint64_t>(1, frame_no - hb_frames0)),
                 double(api_total - hb_api0) / dt, (unsigned long long)pres, cpu.eip, spin_frames, msg_queue.size(), timers.size());
        if (pres == 0) {
            if (++hb_stale_present == 3) {
                log_line(LOG_WARN, "hang", "15초 동안 화면 갱신(Flip/Blt to primary)이 한 번도 없었어요 (EIP=%08X)", cpu.eip);
                log_report("NO PRESENT for 15s");
            }
        } else {
            hb_stale_present = 0;
        }
        hb_wall_last = now; hb_frames0 = frame_no; hb_insn0 = cpu.insn_count; hb_api0 = api_total; hb_present0 = present_count;
    }
    if (cpu.faulted && !fault_reported) {
        fault_reported = true;
        log_line(LOG_ERROR, "fault", "%s", cpu.fault_msg.c_str());
        log_report("guest CPU fault");
    }
    return !cpu.halted && !cpu.faulted && !quit_posted;
}

// ---- Win32 wsprintfA / wvsprintfA formatter ----
std::string Win32Env::format_win32_printf(const std::string& fmt, uint32_t args_va, bool /*is_va_list*/) {
    std::string out;
    size_t i = 0;
    uint32_t cur = args_va;
    while (i < fmt.size()) {
        if (fmt[i] != '%') { out.push_back(fmt[i++]); continue; }
        ++i;
        if (i < fmt.size() && fmt[i] == '%') { out.push_back('%'); ++i; continue; }
        std::string spec = "%";
        while (i < fmt.size() && (fmt[i] == '-' || fmt[i] == '+' || fmt[i] == ' ' || fmt[i] == '0' || fmt[i] == '#')) {
            spec.push_back(fmt[i++]);
        }
        while (i < fmt.size() && fmt[i] >= '0' && fmt[i] <= '9') spec.push_back(fmt[i++]);
        if (i < fmt.size() && fmt[i] == '.') {
            spec.push_back(fmt[i++]);
            while (i < fmt.size() && fmt[i] >= '0' && fmt[i] <= '9') spec.push_back(fmt[i++]);
        }
        if (i < fmt.size() && (fmt[i] == 'l' || fmt[i] == 'h')) ++i;
        if (i >= fmt.size()) break;
        char conv = fmt[i++];
        spec.push_back(conv);
        uint32_t val = cpu.read32(cur);
        cur += 4;
        char buf[512];
        if (conv == 's' || conv == 'S') {
            std::string s = cpu.read_cstr(val);
            std::snprintf(buf, sizeof(buf), spec.c_str(), s.c_str());
            out += buf;
        } else if (conv == 'c' || conv == 'C') {
            out.push_back(char(val & 0xFFu));
        } else if (conv == 'd' || conv == 'i') {
            std::snprintf(buf, sizeof(buf), spec.c_str(), int32_t(val));
            out += buf;
        } else {
            std::snprintf(buf, sizeof(buf), spec.c_str(), val);
            out += buf;
        }
    }
    return out;
}

// ---- Menu Resource -> WinMenu ----
uint32_t Win32Env::build_menu_from_res(const std::vector<MenuItemRes>& items) {
    uint32_t hm = alloc_handle();
    WinMenu m;
    m.hmenu = hm;
    for (const auto& r : items) {
        WinMenu::Item it;
        it.id = r.id;
        it.flags = r.flags;
        it.text = r.text;
        it.text_is_utf8 = true;
        it.separator = r.is_separator;
        it.disabled = (r.flags & 0x0003u) != 0;
        it.checked = (r.flags & 0x0008u) != 0;
        if (r.is_popup) {
            it.submenu = build_menu_from_res(r.children);
        }
        m.items.push_back(std::move(it));
    }
    menus[hm] = std::move(m);
    return hm;
}

// ---- Modal & Modeless Dialogs ----
uint32_t Win32Env::find_dlg_item(uint32_t dlg_hwnd, uint16_t ctrl_id) const {
    // Deterministically prefer real dialog controls (e.g. buddy EDIT 1073/1086) over hidden msctls_updown32
    // spin controls that share the exact same ctrl_id (FT1/FT2 Shop DLG 151 & 153), and break ties by
    // lowest hwnd (dialog-template creation order, NEVER arbitrary unordered_map hash bucket order!).
    uint32_t best_primary = 0;
    uint32_t best_fallback = 0;
    for (const auto& kv : windows) {
        if (kv.second.parent != dlg_hwnd || kv.second.ctrl_id != ctrl_id) continue;
        if (kv.second.cls != "msctls_updown32") {
            if (best_primary == 0 || kv.first < best_primary) best_primary = kv.first;
        } else {
            if (best_fallback == 0 || kv.first < best_fallback) best_fallback = kv.first;
        }
    }
    return best_primary ? best_primary : best_fallback;
}

uint32_t Win32Env::create_modeless_dialog(uint16_t dlg_id, uint32_t parent_hwnd, uint32_t dlgproc, uint32_t lparam) {
    uint32_t hwnd = alloc_handle();
    WinWindow w;
    w.hwnd = hwnd;
    w.parent = parent_hwnd;
    w.dlgproc = dlgproc;
    w.dlg_id = dlg_id;
    w.is_dialog = true;
    w.visible = true;
    auto dit = pe.dialogs.find(dlg_id);
    if (dit != pe.dialogs.end()) {
        w.text = dit->second.title;
        w.text_is_utf8 = true;
        w.w = dit->second.w;
        w.h = dit->second.h;
        int ord = 0;
        for (const auto& c : dit->second.controls) {
            uint32_t chwnd = alloc_handle();
            WinWindow cw;
            cw.hwnd = chwnd;
            cw.parent = hwnd;
            cw.ctrl_id = c.id;
            cw.order_idx = ord++;
            cw.x = c.x; cw.y = c.y; cw.w = c.w; cw.h = c.h;
            cw.cls = c.cls;
            cw.style = c.style;
            cw.text = c.text;
            cw.text_is_utf8 = true;
            cw.visible = (c.style & 0x10000000u) != 0; // WS_VISIBLE (most controls have it; fallback true below if 0)
            // FT2 DLG 162 (경험치 배분) creates all 7 character rows hidden and shows only the party's rows
            // with ShowWindow(SW_SHOWNA) in WM_INITDIALOG (0x404b57..), so honour WS_VISIBLE there.
            if (!cw.visible && !(is_ft2 && dlg_id == 162)) cw.visible = true;
            cw.enabled = (c.style & 0x08000000u) == 0; // !WS_DISABLED
            windows[chwnd] = std::move(cw);
        }
    }
    windows[hwnd] = std::move(w);
    if (dlgproc) {
        cpu.call_stdcall(dlgproc, {hwnd, 0x0110u, 0, lparam}); // WM_INITDIALOG
    }
    return hwnd;
}

// The PC portrait sheets are bottom-up indexed BMPs, with a 16-pixel strip below the portrait.
// Use the registered game's own palette. Dialog work surfaces can contain a previous animation.
bool Win32Env::load_dialog_face(int id, UiDialogControl& out) {
    if (id < 1 || id > 27) return false;
    char path[40];
    std::snprintf(path, sizeof(path), "BMP/FACE%02dA.BMP", id);
    std::vector<uint8_t> bmp;
    if (!vfs.read_file(path, bmp, true) || bmp.size() < 1078 || bmp[0] != 'B' || bmp[1] != 'M') return false;
    auto word = [&](int p) { return uint32_t(bmp[p]) | (uint32_t(bmp[p+1]) << 8); };
    auto dword = [&](int p) { return word(p) | (word(p+2) << 16); };
    const size_t offset = dword(10);
    if (dword(14) != 40 || dword(18) != 240 || dword(22) != 192 || word(26) != 1 ||
        word(28) != 8 || dword(30) != 0 || offset < 1078 || offset + 240*192 > bmp.size()) return false;
    const int step = is_ft2 ? 2 : 1;
    out.img_w = 240 / step;
    out.img_h = 176 / step;
    out.image.resize(out.img_w * out.img_h);
    for (int y = 0; y < out.img_h; ++y) {
        for (int x = 0; x < out.img_w; ++x) {
            int idx = bmp[offset + (191 - y * step) * 240 + x * step];
            out.image[y * out.img_w + x] = 0xff000000u | (dword(54 + idx * 4) & 0xffffff);
        }
    }
    return true;
}

uint32_t Win32Env::run_modal_dialog(uint16_t dlg_id, uint32_t parent_hwnd, uint32_t dlgproc, uint32_t lparam) {
    uint32_t hwnd = create_modeless_dialog(dlg_id, parent_hwnd, dlgproc, lparam);

    if (dlg_id == 107) {
        active_modal_unit_dlg = hwnd;
        // Ensure DLG 107 unit list (ctrl_id=1002) defaults to slot 0 so ODS_SELECTED populates Tab 0 immediately!
        for (auto& kv : windows) {
            if (kv.second.parent == hwnd && kv.second.ctrl_id == 1002 &&
                kv.second.list_cur_sel < 0 && !kv.second.list_items.empty()) {
                kv.second.list_cur_sel = 0;
                break;
            }
        }
    }

    auto capture_owner_draw_item = [&](uint32_t owner_dlg, uint32_t owner_proc, uint32_t lb_hwnd, size_t idx, uint32_t item_action = 1u) -> std::string {
        auto lbit = windows.find(lb_hwnd);
        if (!owner_proc || lbit == windows.end() || idx >= lbit->second.list_items.size()) return "";
        uint16_t lb_ctrl_id = lbit->second.ctrl_id;
        uint32_t item_data = (idx < lbit->second.list_item_data.size()) ? lbit->second.list_item_data[idx] : 0u;
        // CRITICAL: Pass ODS_SELECTED (1) for the selected item!
        // - FT1 & FT2 DLG 107 update g_selected_unit when (itemState & ODS_SELECTED) != 0
        // - FT1 (0x430589) & FT2 (0x4213AF) DLG 143 Save/Load update g_selected_slot ONLY when itemAction == ODA_SELECT (2)!
        uint32_t item_state = (int(idx) == lbit->second.list_cur_sel) ? 1u : 0u;

        uint32_t cap_hdc = alloc_handle();
        GdiDC dc;
        dc.hdc = cap_hdc;
        dc.hwnd = owner_dlg;
        dc.capture_text = true;
        gdi_dcs[cap_hdc] = std::move(dc);

        uint32_t dis_va = guest_alloc(64, true);
        cpu.write32(dis_va + 0, 2u);            // CtlType = ODT_LISTBOX
        cpu.write32(dis_va + 4, lb_ctrl_id);    // CtlID
        cpu.write32(dis_va + 8, uint32_t(idx)); // itemID
        cpu.write32(dis_va + 12, item_action);  // itemAction: ODA_DRAWENTIRE (1) or ODA_SELECT (2)
        cpu.write32(dis_va + 16, item_state);   // itemState = ODS_SELECTED if selected!
        cpu.write32(dis_va + 20, lb_hwnd);      // hwndItem
        cpu.write32(dis_va + 24, cap_hdc);      // hDC
        cpu.write32(dis_va + 28, 0u);
        cpu.write32(dis_va + 32, 0u);
        cpu.write32(dis_va + 36, 260u);
        cpu.write32(dis_va + 40, 18u);
        cpu.write32(dis_va + 44, item_data);    // itemData

        bool prev_cap = capturing_drawitem;
        capturing_drawitem = true;
        drawitem_texts.clear();
        cpu.call_stdcall(owner_proc, {owner_dlg, 0x002Bu, uint32_t(lb_ctrl_id), dis_va}); // WM_DRAWITEM
        capturing_drawitem = prev_cap;

        std::string joined;
        if (!drawitem_texts.empty()) {
            std::stable_sort(drawitem_texts.begin(), drawitem_texts.end(),
                             [](const auto& a, const auto& b) { return a.first < b.first; });
            for (const auto& kv : drawitem_texts) {
                std::string piece = kv.second;
                while (!piece.empty() && (piece.back() == ' ' || piece.back() == '\t')) piece.pop_back();
                if (piece.empty()) continue;
                if (!joined.empty()) joined += "  ";
                joined += piece;
            }
            drawitem_texts.clear();
        }
        gdi_dcs.erase(cap_hdc);
        guest_free(dis_va);
        return joined; // raw CP949 bytes
    };

    std::function<void(uint32_t, std::vector<UiDialogControl>&)> collect_from_dlg =
        [&](uint32_t d_hwnd, std::vector<UiDialogControl>& out) {
        auto dit = windows.find(d_hwnd);
        if (dit == windows.end()) return;
        uint32_t d_proc = dit->second.dlgproc;
        uint16_t d_id = dit->second.dlg_id;

        std::vector<std::pair<uint32_t, uint32_t>> child_hwnds;
        for (const auto& kv : windows) {
            if (kv.second.parent == d_hwnd && !kv.second.is_dialog && kv.second.visible) {
                child_hwnds.emplace_back(kv.second.order_idx, kv.first);
            }
        }
        std::sort(child_hwnds.begin(), child_hwnds.end());

        // FT2 DLG 162 (경험치 배분): the per-character values "%5d(+%d)" in STATIC 1114..1120 are written by
        // SetDlgItemTextA *inside* WM_DRAWITEM of the owner-drawn gauge controls (1104..1107, 1111..1113;
        // FT2.EXE 0x40480f..0x404a0f). Windows repaints those gauges after 균등배분/밸런스 배분 invalidate the
        // dialog; replay that paint here so the numbers appear and follow every redistribution.
        if (is_ft2 && d_id == 162 && d_proc) {
            for (const auto& ch_pair : child_hwnds) {
                auto gw = windows.find(ch_pair.second);
                if (gw == windows.end()) continue;
                uint16_t gid = gw->second.ctrl_id;
                bool gauge = (gid >= 1104 && gid <= 1107) || (gid >= 1111 && gid <= 1113);
                if (!gauge) continue;
                uint32_t cap_hdc = alloc_handle();
                GdiDC dc;
                dc.hdc = cap_hdc;
                dc.hwnd = d_hwnd;
                dc.capture_text = true;
                gdi_dcs[cap_hdc] = std::move(dc);
                uint32_t dis_va = guest_alloc(64, true);
                bool is_btn = (gw->second.cls == "BUTTON");
                cpu.write32(dis_va + 0, is_btn ? 4u : 5u); // ODT_BUTTON / ODT_STATIC
                cpu.write32(dis_va + 4, gid);
                cpu.write32(dis_va + 8, 0u);
                cpu.write32(dis_va + 12, 1u);              // ODA_DRAWENTIRE
                cpu.write32(dis_va + 16, 0u);
                cpu.write32(dis_va + 20, ch_pair.second);
                cpu.write32(dis_va + 24, cap_hdc);
                cpu.write32(dis_va + 28, 0u);
                cpu.write32(dis_va + 32, 0u);
                cpu.write32(dis_va + 36, uint32_t(std::max(1, gw->second.w)));
                cpu.write32(dis_va + 40, uint32_t(std::max(1, gw->second.h)));
                cpu.write32(dis_va + 44, 0u);
                bool prev_cap = capturing_drawitem;
                capturing_drawitem = true;
                drawitem_texts.clear();
                cpu.call_stdcall(d_proc, {d_hwnd, 0x002Bu, uint32_t(gid), dis_va}); // WM_DRAWITEM
                capturing_drawitem = prev_cap;
                drawitem_texts.clear();
                gdi_dcs.erase(cap_hdc);
                guest_free(dis_va);
            }
        }

        for (const auto& ch_pair : child_hwnds) {
            uint32_t cw_hwnd = ch_pair.second;
            auto cwit = windows.find(cw_hwnd);
            if (cwit == windows.end()) continue;
            const WinWindow cw_snap = cwit->second;
            const WinWindow& cw = cw_snap;
            UiDialogControl uc;
            uc.id = cw.ctrl_id;
            uc.owner_hwnd = d_hwnd;
            uc.x = cw.x; uc.y = cw.y; uc.w = cw.w; uc.h = cw.h;
            uc.cls = cw.cls;
            if (is_ft2 && d_id == 162) {
                // A row is keyed by party slot, not the displayed name or control order.
                // WM_DRAWITEM (0x404880) uses the same EXP, pending share and common scale.
                if (cw.ctrl_id >= 1114 && cw.ctrl_id <= 1120) {
                    int slot = cw.ctrl_id - 1114;
                    uint32_t unit = 0x469670 + slot * 0x7c;
                    int id = cpu.read16(unit);
                    if (id >= 1 && id <= 7) {
                        static const char* names[] = {"", "카린", "알", "앨리스", "사라", "라딧슈", "소피아", "루루"};
                        uc.cls = "EXP";
                        uc.text_utf8 = names[id];
                        uc.exp_current = cpu.read16(unit + 0x2c);
                        uc.exp_added = int32_t(cpu.read32(0x44c290 + slot * 4));
                        uc.exp_scale = std::max(1, int32_t(cpu.read32(0x44c288)));
                        load_dialog_face(id, uc);
                        out.push_back(std::move(uc));
                        continue;
                    }
                }
                if ((cw.ctrl_id >= 1121 && cw.ctrl_id <= 1134) ||
                    (cw.ctrl_id >= 1104 && cw.ctrl_id <= 1107) ||
                    (cw.ctrl_id >= 1111 && cw.ctrl_id <= 1113)) continue;
            }
            if (!is_ft2 && cw.ctrl_id == 1011 && (d_id == 117 || d_id == 145)) {
                uint32_t u = cpu.read32(d_id == 117 ? 0x453b38 : 0x461638);
                if (u && cpu.valid_addr(u, 4)) {
                    int id = cpu.read16(u), race = cpu.read16(u + 2);
                    if (((id == 25 && race == 66) || (id == 26 && race == 71) || (id == 27 && race == 72))
                            && load_dialog_face(id, uc)) {
                        uc.cls = "IMAGE";
                        out.push_back(std::move(uc));
                        continue;
                    }
                }
            }
            if (cw.cls == "BUTTON") {
                uint32_t bs = cw.style & 0x0Fu;
                if (bs == 2 || bs == 3) uc.cls = "CHECKBOX";
                else if (bs == 4 || bs == 9) uc.cls = "RADIO";
                else if (bs == 7) uc.cls = "GROUPBOX";
                else if (bs == 11) {
                    // BS_OWNERDRAW picture box: FT1 DLG 117 portrait (1011) and element icons (1044/1046/1048),
                    // drawn by StretchBlt from a DirectDraw surface DC in WM_DRAWITEM (FT.EXE 0x42cce0 -> 0x4307d0).
                    if (!d_proc || cw.w <= 0 || cw.h <= 0 || cw.w > 320 || cw.h > 240) continue;
                    // Control sizes are dialog units; FT.EXE's pictures are 2 px per unit (portrait 240x176).
                    const int iw = cw.w * 2, ih = cw.h * 2;
                    std::vector<uint32_t> img(size_t(iw) * ih, 0u);
                    uint32_t cap_hdc = alloc_handle();
                    GdiDC dc;
                    dc.hdc = cap_hdc;
                    dc.hwnd = d_hwnd;
                    dc.capture_text = true;
                    dc.capture_img = &img;
                    dc.cap_w = iw; dc.cap_h = ih;
                    gdi_dcs[cap_hdc] = std::move(dc);
                    uint32_t dis_va = guest_alloc(64, true);
                    cpu.write32(dis_va + 0, 4u);            // ODT_BUTTON
                    cpu.write32(dis_va + 4, cw.ctrl_id);
                    cpu.write32(dis_va + 8, 0u);
                    cpu.write32(dis_va + 12, 1u);           // ODA_DRAWENTIRE
                    cpu.write32(dis_va + 16, 0u);
                    cpu.write32(dis_va + 20, cw_hwnd);
                    cpu.write32(dis_va + 24, cap_hdc);
                    cpu.write32(dis_va + 28, 0u);
                    cpu.write32(dis_va + 32, 0u);
                    cpu.write32(dis_va + 36, uint32_t(iw));
                    cpu.write32(dis_va + 40, uint32_t(ih));
                    cpu.write32(dis_va + 44, 0u);
                    bool prev_cap = capturing_drawitem;
                    capturing_drawitem = true;
                    drawitem_texts.clear();
                    cpu.call_stdcall(d_proc, {d_hwnd, 0x002Bu, uint32_t(cw.ctrl_id), dis_va}); // WM_DRAWITEM
                    capturing_drawitem = prev_cap;
                    drawitem_texts.clear();
                    // A wide sprite can use a higher-resolution capture at the
                    // same display aspect. Read it back after WM_DRAWITEM.
                    auto captured = gdi_dcs.find(cap_hdc);
                    if (captured != gdi_dcs.end()) {
                        uc.img_w = captured->second.cap_w;
                        uc.img_h = captured->second.cap_h;
                        gdi_dcs.erase(captured);
                    }
                    guest_free(dis_va);
                    if (uc.img_w <= 0 || uc.img_h <= 0 || size_t(uc.img_w) * uc.img_h != img.size()) continue;
                    bool any = false;
                    for (uint32_t px : img) if (px) { any = true; break; }
                    if (!any) continue;
                    uc.cls = "IMAGE";
                    uc.image = std::move(img);
                    out.push_back(std::move(uc));
                    continue;
                }
            } else if (cw.cls == "SysTabControl32") {
                uc.cls = "TAB";
            }
            uc.text_utf8 = cw.text_is_utf8
                ? cw.text
                : cp949_to_utf8(reinterpret_cast<const uint8_t*>(cw.text.data()), cw.text.size());
            uc.enabled = cw.enabled;
            uc.checked = (cw.check_state != 0);
            uc.selected_index = cw.list_cur_sel;
            uc.has_range = cw.has_updown;
            uc.range_min = cw.ud_min;
            uc.range_max = cw.ud_max;

            bool is_owner_draw_lb = (cw.cls == "LISTBOX" && (cw.style & 0x0030u) != 0);
            bool is_item_stat_lb = (cw.cls == "LISTBOX") && (
                d_id == 150 ||
                cw.ctrl_id == 1035 || cw.ctrl_id == 1036 || cw.ctrl_id == 1037 ||
                cw.ctrl_id == 1034 || cw.ctrl_id == 1032 || cw.ctrl_id == 1044 || cw.ctrl_id == 1049);
            for (size_t idx = 0; idx < cw.list_items.size(); ++idx) {
                const auto& li = cw.list_items[idx];
                bool is_u8 = (idx < cw.list_items_utf8.size() && cw.list_items_utf8[idx]);
                if (is_owner_draw_lb && li.empty()) {
                    std::string cap_cp949 = capture_owner_draw_item(d_hwnd, d_proc, cw_hwnd, idx);
                    if (!cap_cp949.empty()) {
                        if (is_item_stat_lb && d_id != 143) {
                            cap_cp949 = enrich_item_cp949(cap_cp949);
                        }
                        // Enrich DLG 107 (Unit List) rows: replace bare graphic-bar labels "HP  MP" with live LV/HP/MP!
                        if (d_id == 107 && cw.ctrl_id == 1002) {
                            uint32_t item_d = (idx < cw.list_item_data.size()) ? cw.list_item_data[idx] : 0xFFFFFFFFu;
                            uint32_t ubase = is_ft2 ? 0x00469670u : 0x00471E00u;
                            uint32_t u = (item_d < 50u) ? (ubase + item_d * 0x7Cu)
                                       : ((item_d >= ubase && item_d < ubase + 50u * 0x7Cu) ? item_d : 0u);
                            if (u && cpu.valid_addr(u, 0x7Cu)) {
                                int16_t lv = int16_t(cpu.read16(u + 0x04u));
                                int16_t mhp = int16_t(cpu.read16(u + 0x24u));
                                int16_t hp = int16_t(cpu.read16(u + 0x26u));
                                int16_t mmp = int16_t(cpu.read16(u + 0x28u));
                                int16_t mp = int16_t(cpu.read16(u + 0x2Au));
                                if (mhp > 0 && mhp <= 9999) {
                                    // Strip trailing "  HP  MP" / "HP  MP" placeholder text drawn next to bar sprites
                                    auto strip_pos = cap_cp949.find("  HP");
                                    if (strip_pos != std::string::npos) cap_cp949.erase(strip_pos);
                                    char stat_buf[96];
                                    std::snprintf(stat_buf, sizeof(stat_buf), "  L%d  HP %d/%d  MP %d/%d",
                                                  int(lv), int(hp), int(mhp), int(mp), int(mmp));
                                    cap_cp949 += stat_buf;
                                }
                            }
                        }
                        uc.list_items_utf8.push_back(cp949_to_utf8(
                            reinterpret_cast<const uint8_t*>(cap_cp949.data()), cap_cp949.size()));
                        continue;
                    }
                    // For DLG 107 (Unit List): empty WM_DRAWITEM means an unused party padding row in FT2 —
                    // emit blank so RpgOverlayUi hides it instead of showing fake "Unit 3 LV.0 HP 0/0"!
                    if (d_id == 107 && cw.ctrl_id == 1002) {
                        uc.list_items_utf8.push_back("");
                        continue;
                    }
                    // Fallback for DLG 143 (Save/Load) if WM_DRAWITEM returned empty
                    if (d_id == 143) {
                        char fname[64];
                        std::snprintf(fname, sizeof(fname), "SAVE/SAVE%02d.DAT", int(idx));
                        std::vector<uint8_t> raw;
                        if (vfs.read_file(fname, raw, true) && raw.size() >= 0x60) {
                            uint16_t stage = uint16_t(raw[4]) | (uint16_t(raw[5]) << 8);
                            size_t toff = is_ft2 ? 0x5Au : 0x3Au;
                            uint16_t mo = uint16_t(raw[toff + 2]) | (uint16_t(raw[toff + 3]) << 8);
                            uint16_t dy = uint16_t(raw[toff + 6]) | (uint16_t(raw[toff + 7]) << 8);
                            uint16_t hr = uint16_t(raw[toff + 8]) | (uint16_t(raw[toff + 9]) << 8);
                            uint16_t mn = uint16_t(raw[toff + 10]) | (uint16_t(raw[toff + 11]) << 8);
                            size_t turn_off = is_ft2 ? 0x26u : 0x06u;
                            int16_t turn_raw = int16_t(uint16_t(raw[turn_off]) | (uint16_t(raw[turn_off + 1]) << 8));
                            char line[160];
                            if (is_ft2) {
                                std::snprintf(line, sizeof(line), "%02d: %2d일째  Turn %-3d  (%02d/%02d %02d:%02d)",
                                              int(idx + 1), int(stage), int(turn_raw) + 1, int(mo), int(dy), int(hr), int(mn));
                            } else {
                                std::snprintf(line, sizeof(line), "%02d: Stage %02d - Turn %-3d  (%02d/%02d %02d:%02d)",
                                              int(idx + 1), int(stage), int(turn_raw) + 1, int(mo), int(dy), int(hr), int(mn));
                            }
                            uc.list_items_utf8.push_back(line);
                        } else {
                            char line[64];
                            std::snprintf(line, sizeof(line), "%02d: 비어 있음", int(idx + 1));
                            uc.list_items_utf8.push_back(line);
                        }
                        continue;
                    }
                    uc.list_items_utf8.push_back("—");
                } else {
                    std::string display_li = (is_item_stat_lb && !is_u8 && d_id != 143)
                        ? enrich_item_cp949(li) : li;
                    uc.list_items_utf8.push_back(is_u8
                        ? display_li
                        : cp949_to_utf8(reinterpret_cast<const uint8_t*>(display_li.data()), display_li.size()));
                }
            }
            out.push_back(std::move(uc));
        }

        // Also include controls from any visible child modeless dialogs (parented to d_hwnd OR to a child control like SysTabControl32!)
        std::vector<uint32_t> child_dlgs;
        for (const auto& kv : windows) {
            if (!kv.second.is_dialog || !kv.second.visible || kv.first == d_hwnd) continue;
            bool attached = (kv.second.parent == d_hwnd);
            if (!attached) {
                for (const auto& ch_pair : child_hwnds) {
                    if (kv.second.parent == ch_pair.second) { attached = true; break; }
                }
            }
            if (attached) child_dlgs.push_back(kv.first);
        }
        std::sort(child_dlgs.begin(), child_dlgs.end());
        for (uint32_t ch : child_dlgs) {
            collect_from_dlg(ch, out);
        }
    };

    auto collect_controls = [&]() -> std::vector<UiDialogControl> {
        std::vector<UiDialogControl> out;
        collect_from_dlg(hwnd, out);
        return out;
    };

    // Always auto-confirm 1996 startup DirectX display config (DLG 156) and CD-DA audio selector (DLG 147)
    // so Android users go straight into the original game cleanly.
    bool auto_ok_startup = (dlg_id == 156 || dlg_id == 147);

    int safety = 0;
    while (!windows[hwnd].dlg_ended && !cpu.faulted && !cpu.halted && safety++ < 256) {
        UiDialogAction act;
        if (auto_ok_startup) {
            act.type = 1; // Click IDOK (1)
            act.ctrl_id = 1;
            act.owner_hwnd = hwnd;
        } else if (host.on_dialog_step) {
            std::string title = windows[hwnd].text;
            act = host.on_dialog_step(hwnd, dlg_id, title, collect_controls());
        } else {
            // Headless default: click IDOK (1) then IDCANCEL (2)
            act.type = 1;
            act.ctrl_id = (safety == 1) ? 1 : 2;
            act.owner_hwnd = hwnd;
        }

        uint32_t target_dlg = (act.owner_hwnd && windows.count(act.owner_hwnd)) ? act.owner_hwnd : hwnd;
        uint32_t target_proc = windows[target_dlg].dlgproc ? windows[target_dlg].dlgproc : dlgproc;

        auto sync_and_close_dlg107_move = [&]() {
            uint32_t u_va = 0;
            for (const auto& kv : windows) {
                if (kv.second.parent == hwnd && kv.second.ctrl_id == 1002) {
                    int sel = kv.second.list_cur_sel;
                    if (sel >= 0 && size_t(sel) < kv.second.list_item_data.size()) {
                        uint32_t item_d = kv.second.list_item_data[size_t(sel)];
                        uint32_t ubase = is_ft2 ? 0x00469670u : 0x00471E00u;
                        if (item_d < 50u) u_va = ubase + item_d * 0x7Cu;
                        else if (item_d >= ubase && item_d < ubase + 50u * 0x7Cu) u_va = item_d;
                    }
                    break;
                }
            }
            if (!windows[hwnd].dlg_ended && dlgproc) {
                // In windowed mode, DLG 107 '이동' (1004) keeps the dialog open; on Android modal overlay, close cleanly so player sees the unit!
                for (const auto& kv : windows) {
                    if (kv.second.parent == hwnd && kv.second.ctrl_id == 1005) {
                        cpu.call_stdcall(dlgproc, {hwnd, 0x0111u, 1005u, kv.first});
                        break;
                    }
                }
                if (!windows[hwnd].dlg_ended) {
                    windows[hwnd].dlg_ended = true;
                    windows[hwnd].dlg_result = 0;
                }
            }
            if (u_va) sync_grid_cursor_to_unit_ptr(u_va);
        };

        if (act.type == 0) { // cancel / close
            if (dlgproc) {
                // CRITICAL: In FT1 Shop DLG 150, ctrl_id == 2 is "사다 (Buy)", NOT Cancel!
                // Sending 2 on DLG 150 accidentally opens a Buy dialog instead of leaving/cancelling!
                if (dlg_id != 150) {
                    cpu.call_stdcall(dlgproc, {hwnd, 0x0111u, 2u, 0}); // WM_COMMAND IDCANCEL
                }
                if (!windows[hwnd].dlg_ended) {
                    // Dialogs like DLG 107 (1005 닫기), DLG 144/145 (1064 확인), DLG 150 (1078 나가기) use custom close IDs
                    static const uint16_t close_ids[] = {1005, 1064, 1078, 1};
                    for (uint16_t cid : close_ids) {
                        uint32_t ch = find_dlg_item(hwnd, cid);
                        if (ch) {
                            cpu.call_stdcall(dlgproc, {hwnd, 0x0111u, uint32_t(cid), ch});
                            if (windows[hwnd].dlg_ended) break;
                        }
                    }
                }
            }
            if (!windows[hwnd].dlg_ended) {
                // On DLG 150 ("상점을 나갑니까?"), if user answered "아니오", keep the shop open instead of force-closing!
                if (dlg_id != 150) {
                    windows[hwnd].dlg_ended = true;
                    windows[hwnd].dlg_result = 0;
                }
            }
        } else if (act.type == 1) { // click button
            uint32_t ctrl_hwnd = find_dlg_item(target_dlg, act.ctrl_id);
            std::vector<std::pair<uint32_t, int32_t>> od_sync;
            for (const auto& kv : windows) {
                if (kv.second.parent == target_dlg) {
                    if (act.ctrl_id == 1 && kv.second.cls == "LISTBOX" &&
                        (kv.second.style & 0x0030u) != 0 && kv.second.list_cur_sel >= 0) {
                        od_sync.emplace_back(kv.first, kv.second.list_cur_sel);
                    }
                }
            }
            // Before IDOK, ensure owner-draw listboxes (e.g. DLG 143 Save/Load) have synced g_selected_slot via ODA_SELECT!
            for (const auto& p : od_sync) {
                capture_owner_draw_item(target_dlg, target_proc, p.first, size_t(p.second), 2u);
            }
            if (target_proc) cpu.call_stdcall(target_proc, {target_dlg, 0x0111u, uint32_t(act.ctrl_id), ctrl_hwnd});
            if (dlg_id == 107 && act.ctrl_id == 1004) {
                sync_and_close_dlg107_move();
            }
        } else if (act.type == 2 || act.type == 3) { // listbox selchange (1) or dblclk (2)
            uint32_t ctrl_hwnd = find_dlg_item(target_dlg, act.ctrl_id);
            bool is_od = false;
            if (ctrl_hwnd && windows.count(ctrl_hwnd)) {
                auto& cw = windows[ctrl_hwnd];
                cw.list_cur_sel = act.index;
                is_od = (cw.cls == "LISTBOX" && (cw.style & 0x0030u) != 0);
            }
            // Immediately dispatch WM_DRAWITEM with ODA_SELECT (2) + ODS_SELECTED (1) so BOTH:
            // - DLG 143 Save/Load (FT1 0x430589 / FT2 0x4213AF) updates g_selected_slot = itemID!
            // - DLG 107 Unit List updates g_selected_unit & child tabs!
            if (is_od && ctrl_hwnd && act.index >= 0) {
                capture_owner_draw_item(target_dlg, target_proc, ctrl_hwnd, size_t(act.index), 2u);
            }
            uint32_t notify = (act.type == 3) ? 2u : 1u; // LBN_DBLCLK=2, LBN_SELCHANGE=1
            if (target_proc) cpu.call_stdcall(target_proc, {target_dlg, 0x0111u, (notify << 16) | act.ctrl_id, ctrl_hwnd});
            if (dlg_id == 107 && act.type == 3 && act.ctrl_id == 1002) {
                sync_and_close_dlg107_move();
            }
        } else if (act.type == 4) { // toggle checkbox / radio
            uint32_t ctrl_hwnd = find_dlg_item(target_dlg, act.ctrl_id);
            if (ctrl_hwnd && windows.count(ctrl_hwnd)) {
                windows[ctrl_hwnd].check_state = windows[ctrl_hwnd].check_state ? 0 : 1;
            }
            if (target_proc) cpu.call_stdcall(target_proc, {target_dlg, 0x0111u, uint32_t(act.ctrl_id), ctrl_hwnd});
        } else if (act.type == 5) { // set text (e.g. DLG 151/153 quantity EDIT + UpDown buddy)
            uint32_t ctrl_hwnd = find_dlg_item(target_dlg, act.ctrl_id);
            if (ctrl_hwnd && windows.count(ctrl_hwnd)) {
                auto& cw = windows[ctrl_hwnd];
                std::string cp_txt = utf8_to_cp949(act.text_utf8);
                int32_t nval = std::atoi(act.text_utf8.c_str());
                cw.text = cp_txt;
                cw.text_is_utf8 = false;
                if (cw.has_updown) cw.ud_pos = nval;
                for (auto& kv : windows) {
                    if (kv.second.ud_buddy == ctrl_hwnd) {
                        kv.second.ud_pos = nval;
                        kv.second.text = cp_txt;
                        kv.second.text_is_utf8 = false;
                    }
                }
                // Notify DlgProc with EN_CHANGE (0x0300) so shop quantity dialogs recalculate total price immediately!
                if (target_proc) {
                    cpu.call_stdcall(target_proc, {target_dlg, 0x0111u, (0x0300u << 16) | act.ctrl_id, ctrl_hwnd});
                }
            }
        } else if (act.type == 6) { // tab select (SysTabControl32 -> WM_NOTIFY TCN_SELCHANGE)
            uint32_t ctrl_hwnd = find_dlg_item(target_dlg, act.ctrl_id);
            if (ctrl_hwnd && windows.count(ctrl_hwnd)) {
                windows[ctrl_hwnd].list_cur_sel = act.index;
            }
            if (target_proc && ctrl_hwnd) {
                uint32_t nmhdr_va = guest_alloc(16, true);
                cpu.write32(nmhdr_va + 0, ctrl_hwnd);
                cpu.write32(nmhdr_va + 4, act.ctrl_id);
                cpu.write32(nmhdr_va + 8, 0xFFFFFDD9u); // TCN_SELCHANGE (-551)
                cpu.call_stdcall(target_proc, {target_dlg, 0x004Eu, uint32_t(act.ctrl_id), nmhdr_va}); // WM_NOTIFY
                guest_free(nmhdr_va);
            }
        }
    }

    if (host.on_dialog_close) host.on_dialog_close(hwnd);
    if (active_modal_unit_dlg == hwnd) active_modal_unit_dlg = 0;
    uint32_t res = windows[hwnd].dlg_result;

    // Cleanup child windows (including nested child modeless dialogs parented to hwnd or child controls like Tab!)
    std::vector<uint32_t> to_del;
    auto collect_tree = [&](uint32_t root_h, auto& self_ref) -> void {
        for (const auto& kv : windows) {
            if (kv.second.parent == root_h && kv.first != root_h) {
                to_del.push_back(kv.first);
                self_ref(kv.first, self_ref);
            }
        }
    };
    collect_tree(hwnd, collect_tree);
    for (uint32_t ch : to_del) windows.erase(ch);
    windows.erase(hwnd);
    return res;
}

// ---- Master HLE Dispatcher ----
void Win32Env::dispatch_stub(X86Cpu& cpu, uint32_t stub_addr, void* user) {
    Win32Env* env = static_cast<Win32Env*>(user);
    ++env->api_total;
    env->stub_ring[env->stub_ring_pos++ % 48] = stub_addr;
    auto cit = env->com_handlers.find(stub_addr);
    if (cit != env->com_handlers.end()) {
        cit->second(cpu);
        return;
    }
    auto iit = env->pe.stub_to_import.find(stub_addr);
    if (iit != env->pe.stub_to_import.end()) {
        env->api_counts[iit->second.name]++;
        env->dispatch_win32(iit->second);
        return;
    }
    cpu.set_fault("Unknown HLE stub", stub_addr);
}

void Win32Env::dispatch_win32(const ImportEntry& ie) {
    if (dispatch_ddraw_api(ie)) return;
    if (dispatch_audio_api(ie)) return;

    const std::string& nm = ie.name;

    // =================== KERNEL32 & LZ32 ===================
    if (nm == "ExitProcess" || nm == "TerminateProcess") {
        cpu.halted = true;
        quit_posted = true;
        return;
    }
    if (nm == "GetVersion") { cpu.ret_stdcall(0x040003B6u, 0); return; } // Win95 4.00
    if (nm == "GetCurrentProcess") { cpu.ret_stdcall(0xFFFFFFFFu, 0); return; }
    if (nm == "GetModuleHandleA") { cpu.ret_stdcall(pe.image_base, 1); return; }
    if (nm == "GetModuleFileNameA") {
        uint32_t buf = cpu.arg(1), sz = cpu.arg(2);
        std::string fn = is_ft2 ? "C:\\FT\\FT2.EXE" : "C:\\FT\\FT.EXE";
        if (buf && sz > 0) cpu.write_cstr(buf, fn, sz);
        cpu.ret_stdcall(uint32_t(fn.size()), 3);
        return;
    }
    if (nm == "GetCommandLineA") { cpu.ret_stdcall(cmdline_va, 0); return; }
    if (nm == "GetEnvironmentStrings") { cpu.ret_stdcall(env_va, 0); return; }
    if (nm == "GetEnvironmentStringsW") { cpu.ret_stdcall(envw_va, 0); return; }
    if (nm == "FreeEnvironmentStringsA" || nm == "FreeEnvironmentStringsW") { cpu.ret_stdcall(1, 1); return; }
    if (nm == "GetStartupInfoA") {
        uint32_t p = cpu.arg(0);
        if (p && cpu.valid_addr(p, 68)) {
            std::memset(cpu.mem + p, 0, 68);
            cpu.write32(p, 68);
            cpu.write16(p + 48, 1); // SW_SHOWNORMAL
        }
        cpu.ret_stdcall(0, 1);
        return;
    }
    if (nm == "HeapCreate") { cpu.ret_stdcall(0x00010001u, 3); return; }
    if (nm == "HeapAlloc") {
        uint32_t flags = cpu.arg(1), bytes = cpu.arg(2);
        cpu.ret_stdcall(guest_alloc(bytes, (flags & 8u) != 0), 3);
        return;
    }
    if (nm == "HeapFree") { guest_free(cpu.arg(2)); cpu.ret_stdcall(1, 3); return; }
    if (nm == "GlobalAlloc" || nm == "LocalAlloc") {
        uint32_t flags = cpu.arg(0), bytes = cpu.arg(1);
        cpu.ret_stdcall(guest_alloc(bytes, (flags & 0x40u) != 0), 2);
        return;
    }
    if (nm == "GlobalFree" || nm == "LocalFree") { guest_free(cpu.arg(0)); cpu.ret_stdcall(0, 1); return; }
    if (nm == "GlobalLock" || nm == "GlobalHandle") { cpu.ret_stdcall(cpu.arg(0), 1); return; }
    if (nm == "GlobalUnlock") { cpu.ret_stdcall(0, 1); return; }
    if (nm == "GetStdHandle") { cpu.ret_stdcall(0x10u, 1); return; }
    if (nm == "GetFileType") { cpu.ret_stdcall(2u, 1); return; } // FILE_TYPE_CHAR
    if (nm == "SetHandleCount") { cpu.ret_stdcall(cpu.arg(0), 1); return; }
    if (nm == "GetOEMCP") { cpu.ret_stdcall(949u, 0); return; } // Korean CP949
    if (nm == "GetCPInfo") {
        uint32_t p = cpu.arg(1);
        if (p && cpu.valid_addr(p, 20)) {
            std::memset(cpu.mem + p, 0, 20);
            cpu.write32(p, 2);       // MaxCharSize = 2 (DBCS)
            cpu.write8(p + 4, '?');  // DefaultChar
            cpu.write8(p + 6, 0x81); // LeadByte[0]
            cpu.write8(p + 7, 0xFE);
        }
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "IsDBCSLeadByteEx") {
        uint8_t ch = uint8_t(cpu.arg(1) & 0xFFu);
        cpu.ret_stdcall((ch >= 0x81 && ch <= 0xFE) ? 1u : 0u, 2);
        return;
    }
    if (nm == "Sleep") {
        uint32_t ms = cpu.arg(0);
        double adv = double(std::min<uint32_t>(ms, 50u)) * std::max(1.0, double(speed_multiplier));
        virtual_ms += adv;
        if (ms > 0) {
            if (cpu.call_depth > 0 && host.on_nested_yield) {
                fire_due_timers();
                apply_cheats_tick();
                host.on_nested_yield();
            } else {
                cpu.yield_requested = true;
            }
        }
        cpu.ret_stdcall(0, 1);
        return;
    }
    if (nm == "GetCurrentDirectoryA") {
        uint32_t sz = cpu.arg(0), buf = cpu.arg(1);
        std::string d = "C:\\FT";
        if (buf && sz > 0) cpu.write_cstr(buf, d, sz);
        cpu.ret_stdcall(uint32_t(d.size()), 2);
        return;
    }
    if (nm == "GetDriveTypeA") { cpu.ret_stdcall(3u, 1); return; } // DRIVE_FIXED
    if (nm == "GetLocalTime") {
        uint32_t p = cpu.arg(0);
        if (p && cpu.valid_addr(p, 16)) {
            std::time_t now = std::time(nullptr);
            std::tm lt{};
            localtime_r(&now, &lt);
            cpu.write16(p + 0, uint16_t(lt.tm_year + 1900));
            cpu.write16(p + 2, uint16_t(lt.tm_mon + 1));
            cpu.write16(p + 4, uint16_t(lt.tm_wday));
            cpu.write16(p + 6, uint16_t(lt.tm_mday));
            cpu.write16(p + 8, uint16_t(lt.tm_hour));
            cpu.write16(p + 10, uint16_t(lt.tm_min));
            cpu.write16(p + 12, uint16_t(lt.tm_sec));
            cpu.write16(p + 14, uint16_t(uint64_t(virtual_ms) % 1000));
        }
        cpu.ret_stdcall(0, 1);
        return;
    }
    if (nm == "SystemTimeToFileTime") {
        uint32_t ft = cpu.arg(1);
        if (ft) { cpu.write32(ft, uint32_t(virtual_ms)); cpu.write32(ft + 4, 0x01D00000u); }
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "lstrlenA") { cpu.ret_stdcall(uint32_t(cpu.read_cstr(cpu.arg(0)).size()), 1); return; }
    if (nm == "lstrcpyA") {
        uint32_t dst = cpu.arg(0), src = cpu.arg(1);
        cpu.write_cstr(dst, cpu.read_cstr(src));
        cpu.ret_stdcall(dst, 2);
        return;
    }
    if (nm == "lstrcatA") {
        uint32_t dst = cpu.arg(0), src = cpu.arg(1);
        cpu.write_cstr(dst, cpu.read_cstr(dst) + cpu.read_cstr(src));
        cpu.ret_stdcall(dst, 2);
        return;
    }
    if (nm == "lstrcmpiA") {
        std::string a = to_lower_str(cpu.read_cstr(cpu.arg(0)));
        std::string b = to_lower_str(cpu.read_cstr(cpu.arg(1)));
        int r = (a < b) ? -1 : (a > b ? 1 : 0);
        cpu.ret_stdcall(uint32_t(r), 2);
        return;
    }
    if (nm == "CreateEventA") { cpu.ret_stdcall(alloc_handle(), 4); return; }
    if (nm == "SetEvent") { cpu.ret_stdcall(1, 1); return; }
    if (nm == "WaitForSingleObject") { cpu.ret_stdcall(0, 2); return; }
    if (nm == "LoadLibraryA") { cpu.ret_stdcall(0x10000000u, 1); return; }
    if (nm == "GetProcAddress") { cpu.ret_stdcall(0, 2); return; }
    if (nm == "UnhandledExceptionFilter") { cpu.ret_stdcall(1, 1); return; }
    if (nm == "RaiseException") { cpu.ret_stdcall(0, 4); return; }
    if (nm == "RtlUnwind") { cpu.ret_stdcall(0, 4); return; }
    if (nm == "GetStringTypeA") {
        int cch = int32_t(cpu.arg(3));
        uint32_t src = cpu.arg(2), out = cpu.arg(4);
        if (cch < 0) cch = int(cpu.read_cstr(src).size()) + 1;
        for (int i = 0; i < cch; ++i) {
            uint8_t ch = cpu.read8(src + uint32_t(i));
            uint16_t t = 0;
            if (ch >= 'A' && ch <= 'Z') t |= 0x0101u;
            if (ch >= 'a' && ch <= 'z') t |= 0x0102u;
            if (ch >= '0' && ch <= '9') t |= 0x0004u;
            if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') t |= 0x0008u;
            if (ch < 0x20) t |= 0x0020u;
            if (out) cpu.write16(out + uint32_t(i) * 2u, t);
        }
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "GetStringTypeW") {
        int cch = int32_t(cpu.arg(2));
        uint32_t src = cpu.arg(1), out = cpu.arg(3);
        if (cch < 0) cch = 1;
        for (int i = 0; i < cch; ++i) {
            uint16_t ch = cpu.read16(src + uint32_t(i) * 2u);
            uint16_t t = 0;
            if (ch >= 'A' && ch <= 'Z') t |= 0x0101u;
            if (ch >= 'a' && ch <= 'z') t |= 0x0102u;
            if (ch >= '0' && ch <= '9') t |= 0x0004u;
            if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') t |= 0x0008u;
            if (out) cpu.write16(out + uint32_t(i) * 2u, t);
        }
        cpu.ret_stdcall(1, 4);
        return;
    }
    if (nm == "LCMapStringA" || nm == "LCMapStringW") {
        uint32_t src = cpu.arg(2);
        int srclen = int32_t(cpu.arg(3));
        uint32_t dst = cpu.arg(4);
        int dstlen = int32_t(cpu.arg(5));
        if (srclen < 0) srclen = int(cpu.read_cstr(src).size()) + 1;
        if (dst && dstlen > 0) {
            int n = std::min(srclen, dstlen);
            if (nm == "LCMapStringA") {
                for (int i = 0; i < n; ++i) cpu.write8(dst + uint32_t(i), cpu.read8(src + uint32_t(i)));
            } else {
                for (int i = 0; i < n; ++i) cpu.write16(dst + uint32_t(i) * 2u, cpu.read16(src + uint32_t(i) * 2u));
            }
        }
        cpu.ret_stdcall(uint32_t(srclen), 6);
        return;
    }
    if (nm == "MultiByteToWideChar") {
        uint32_t src = cpu.arg(2);
        int srclen = int32_t(cpu.arg(3));
        uint32_t dst = cpu.arg(4);
        int dstlen = int32_t(cpu.arg(5));
        if (srclen < 0) srclen = int(cpu.read_cstr(src).size()) + 1;
        if (dst && dstlen > 0) {
            int n = std::min(srclen, dstlen);
            for (int i = 0; i < n; ++i) cpu.write16(dst + uint32_t(i) * 2u, cpu.read8(src + uint32_t(i)));
        }
        cpu.ret_stdcall(uint32_t(srclen), 6);
        return;
    }
    if (nm == "WideCharToMultiByte") {
        uint32_t src = cpu.arg(2);
        int srclen = int32_t(cpu.arg(3));
        uint32_t dst = cpu.arg(4);
        int dstlen = int32_t(cpu.arg(5));
        if (srclen < 0) {
            srclen = 0;
            while (cpu.read16(src + uint32_t(srclen) * 2u) != 0 && srclen < 4096) ++srclen;
            ++srclen;
        }
        if (dst && dstlen > 0) {
            int n = std::min(srclen, dstlen);
            for (int i = 0; i < n; ++i) cpu.write8(dst + uint32_t(i), uint8_t(cpu.read16(src + uint32_t(i) * 2u) & 0xFFu));
        }
        cpu.ret_stdcall(uint32_t(srclen), 8);
        return;
    }

    // ---- File I/O (CreateFileA, ReadFile, WriteFile, SetFilePointer, GetFileSize, CloseHandle, LZ32) ----
    // FT1 (FT.EXE 0x43032E -> 0x441917) expects SAVE00.DAT..SAVE31.DAT to exist as 0-byte files on a fresh install
    // (the 1996 FT1 CD-ROM ships 0-byte SAVE01..29.DAT). If a read returns INVALID_HANDLE_VALUE, FT.EXE pops 32
    // error MessageBoxes and releases DirectDraw surfaces 0x4548C4/0x453ADC, faulting DLG 143!
    // If an FT1 SAVE%02d.DAT slot does not exist in either APK save_root/ or PC game_root/SAVE/,
    // synthesize a 0-byte virtual handle so FT.EXE DLG 143 never crashes with 32 error popups.
    auto is_virtual_empty_ft1_save = [&](const std::string& raw_path) -> bool {
        if (is_ft2) return false;
        std::string rel = vfs.normalize_rel(raw_path);
        for (char& c : rel) if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
        if (rel.size() == 15 && rel.rfind("save/save", 0) == 0 && rel.substr(11) == ".dat" &&
            rel[9] >= '0' && rel[9] <= '9' && rel[10] >= '0' && rel[10] <= '9') {
            int slot = (rel[9] - '0') * 10 + (rel[10] - '0');
            return slot >= 0 && slot <= 31;
        }
        return false;
    };
    if (nm == "CreateFileA") {
        std::string path = cpu.read_cstr(cpu.arg(0));
        uint32_t access = cpu.arg(1);
        uint32_t disp = cpu.arg(4);
        bool wants_write = (access & 0x40000000u) != 0; // GENERIC_WRITE
        bool create_always = (disp == 2u || disp == 4u || disp == 5u);

        OpenFile of;
        of.rel_path = path;
        of.writable = wants_write;
        if (create_always && wants_write) {
            of.dirty = true;
            uint32_t h = alloc_handle();
            open_files[h] = std::move(of);
            log_limited("file", "create:" + path, 40, LOG_INFO, "파일 새로 만들기(쓰기) '" + path + "' h=" + std::to_string(h));
            cpu.ret_stdcall(h, 7);
        } else if (vfs.read_file(path, of.data, false)) {
            uint32_t h = alloc_handle();
            size_t sz = of.data.size();
            open_files[h] = std::move(of);
            if (wants_write) log_limited("file", "openrw:" + path, 40, LOG_INFO, "파일 열기(읽기/쓰기) '" + path + "' " + std::to_string(sz) + "B");
            cpu.ret_stdcall(h, 7);
        } else if (wants_write) {
            of.dirty = true;
            uint32_t h = alloc_handle();
            open_files[h] = std::move(of);
            log_limited("file", "newrw:" + path, 40, LOG_INFO, "파일 없음 -> 새로 만들기 '" + path + "'");
            cpu.ret_stdcall(h, 7);
        } else if (is_virtual_empty_ft1_save(path)) {
            uint32_t h = alloc_handle();
            open_files[h] = std::move(of); // 0-byte virtual empty slot
            cpu.ret_stdcall(h, 7);
        } else {
            log_limited("file", "miss:" + path, 60, LOG_WARN, "파일 열기 실패(없음) '" + path + "'");
            cpu.ret_stdcall(0xFFFFFFFFu, 7);
        }
        return;
    }
    if (nm == "LZOpenFileA") {
        std::string path = cpu.read_cstr(cpu.arg(0));
        OpenFile of;
        of.rel_path = path;
        if (vfs.read_file(path, of.data, true)) {
            uint32_t h = alloc_handle();
            open_files[h] = std::move(of);
            cpu.ret_stdcall(h, 3);
        } else if (is_virtual_empty_ft1_save(path)) {
            uint32_t h = alloc_handle();
            open_files[h] = std::move(of); // 0-byte virtual empty slot
            cpu.ret_stdcall(h, 3);
        } else {
            cpu.ret_stdcall(0xFFFFFFFFu, 3);
        }
        return;
    }
    if (nm == "GetFileSize") {
        auto it = open_files.find(cpu.arg(0));
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 2); return; }
        if (cpu.arg(1)) cpu.write32(cpu.arg(1), 0);
        cpu.ret_stdcall(uint32_t(it->second.data.size()), 2);
        return;
    }
    if (nm == "ReadFile") {
        uint32_t h = cpu.arg(0), dst = cpu.arg(1), req = cpu.arg(2), out_n = cpu.arg(3);
        auto it = open_files.find(h);
        if (it == open_files.end()) { if (out_n) cpu.write32(out_n, 0); cpu.ret_stdcall(0, 5); return; }
        OpenFile& f = it->second;
        size_t avail = (f.pos < f.data.size()) ? (f.data.size() - f.pos) : 0;
        size_t n = std::min<size_t>(req, avail);
        if (n > 0 && dst && cpu.valid_addr(dst, uint32_t(n))) {
            std::memcpy(cpu.mem + dst, f.data.data() + f.pos, n);
            f.pos += n;
        }
        if (out_n) cpu.write32(out_n, uint32_t(n));
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "LZRead") {
        uint32_t h = cpu.arg(0), dst = cpu.arg(1), req = cpu.arg(2);
        auto it = open_files.find(h);
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 3); return; }
        OpenFile& f = it->second;
        size_t avail = (f.pos < f.data.size()) ? (f.data.size() - f.pos) : 0;
        size_t n = std::min<size_t>(req, avail);
        if (n > 0 && dst && cpu.valid_addr(dst, uint32_t(n))) {
            std::memcpy(cpu.mem + dst, f.data.data() + f.pos, n);
            f.pos += n;
        }
        cpu.ret_stdcall(uint32_t(n), 3);
        return;
    }
    if (nm == "WriteFile") {
        uint32_t h = cpu.arg(0), src = cpu.arg(1), req = cpu.arg(2), out_n = cpu.arg(3);
        auto it = open_files.find(h);
        if (it == open_files.end()) { if (out_n) cpu.write32(out_n, req); cpu.ret_stdcall(1, 5); return; }
        OpenFile& f = it->second;
        if (f.pos + req > f.data.size()) f.data.resize(f.pos + req);
        if (req > 0 && src && cpu.valid_addr(src, req)) {
            std::memcpy(f.data.data() + f.pos, cpu.mem + src, req);
            f.pos += req;
            f.dirty = true;
        }
        if (out_n) cpu.write32(out_n, req);
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "SetFilePointer") {
        uint32_t h = cpu.arg(0);
        int32_t off = int32_t(cpu.arg(1));
        uint32_t method = cpu.arg(3);
        auto it = open_files.find(h);
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 4); return; }
        OpenFile& f = it->second;
        int64_t np = 0;
        if (method == 0) np = off;
        else if (method == 1) np = int64_t(f.pos) + off;
        else np = int64_t(f.data.size()) + off;
        if (np < 0) np = 0;
        f.pos = size_t(np);
        cpu.ret_stdcall(uint32_t(f.pos), 4);
        return;
    }
    if (nm == "LZSeek") {
        uint32_t h = cpu.arg(0);
        int32_t off = int32_t(cpu.arg(1));
        uint32_t method = cpu.arg(2);
        auto it = open_files.find(h);
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 3); return; }
        OpenFile& f = it->second;
        int64_t np = (method == 0) ? off : ((method == 1) ? (int64_t(f.pos) + off) : (int64_t(f.data.size()) + off));
        if (np < 0) np = 0;
        if (np > int64_t(f.data.size())) np = int64_t(f.data.size());
        f.pos = size_t(np);
        cpu.ret_stdcall(uint32_t(f.pos), 3);
        return;
    }
    if (nm == "CloseHandle" || nm == "LZClose") {
        uint32_t h = cpu.arg(0);
        auto it = open_files.find(h);
        if (it != open_files.end()) {
            if (it->second.dirty && !it->second.rel_path.empty()) {
                bool wok = vfs.write_file(it->second.rel_path, it->second.data.data(), it->second.data.size());
                log_limited("file", "write:" + it->second.rel_path, 60, wok ? LOG_INFO : LOG_ERROR,
                            std::string(wok ? "파일 저장 '" : "파일 저장 실패 '") + it->second.rel_path + "' " +
                                std::to_string(it->second.data.size()) + "B");
            }
            open_files.erase(it);
        }
        cpu.ret_stdcall(1, 1);
        return;
    }

    // =================== ADVAPI32 (Registry) ===================
    if (nm == "RegOpenKeyExA") {
        if (cpu.arg(4)) cpu.write32(cpu.arg(4), 0x7777u);
        cpu.ret_stdcall(0, 5);
        return;
    }
    if (nm == "RegCreateKeyExA") {
        if (cpu.arg(7)) cpu.write32(cpu.arg(7), 0x7777u);
        if (cpu.arg(8)) cpu.write32(cpu.arg(8), 2u); // REG_OPENED_EXISTING_KEY
        cpu.ret_stdcall(0, 9);
        return;
    }
    if (nm == "RegQueryValueExA") {
        std::string key = cpu.read_cstr(cpu.arg(1));
        uint32_t type_va = cpu.arg(3), data_va = cpu.arg(4), cb_va = cpu.arg(5);
        auto it = registry_kv.find(key);
        if (it == registry_kv.end()) {
            cpu.ret_stdcall(2u, 6); // ERROR_FILE_NOT_FOUND
        } else {
            if (type_va) cpu.write32(type_va, 4u); // REG_DWORD
            uint32_t avail = cb_va ? cpu.read32(cb_va) : uint32_t(it->second.size());
            uint32_t n = std::min<uint32_t>(avail, uint32_t(it->second.size()));
            if (data_va && n > 0) std::memcpy(cpu.mem + data_va, it->second.data(), n);
            if (cb_va) cpu.write32(cb_va, uint32_t(it->second.size()));
            cpu.ret_stdcall(0, 6);
        }
        return;
    }
    if (nm == "RegSetValueExA") {
        std::string key = cpu.read_cstr(cpu.arg(1));
        uint32_t data_va = cpu.arg(4), cb = cpu.arg(5);
        if (data_va && cb > 0 && cb <= 1024 && cpu.valid_addr(data_va, cb)) {
            registry_kv[key].assign(cpu.mem + data_va, cpu.mem + data_va + cb);
        }
        cpu.ret_stdcall(0, 6);
        return;
    }
    if (nm == "RegCloseKey") { cpu.ret_stdcall(0, 1); return; }

    // =================== COMCTL32 ===================
    if (nm == "InitCommonControls" || nm == "ORD:17") { cpu.ret_stdcall(0, 0); return; }
    // COMCTL32!ORD:16 is CreateUpDownControl(dwStyle, x, y, cx, cy, hParent, nID, hInst, hBuddy, nUpper, nLower, nPos) — 12 stdcall args (48B)!
    // Previously mis-stubbed as 0-arg InitCommonControls, which corrupted ESP in FT2 Day 2 General Store AND prevented
    // FT1 Shop DLG 151 buddy EDIT 1073 from initializing to "1" (causing GetDlgItemInt -> 0 on consumable purchase)!
    if (nm == "ORD:16" || nm == "CreateUpDownControl") {
        uint32_t dwStyle = cpu.arg(0);
        int32_t x = int32_t(cpu.arg(1)), y = int32_t(cpu.arg(2));
        int32_t cx = int32_t(cpu.arg(3)), cy = int32_t(cpu.arg(4));
        uint32_t hParent = cpu.arg(5);
        uint16_t nID = uint16_t(cpu.arg(6) & 0xFFFFu);
        uint32_t hBuddy = cpu.arg(8);
        int32_t nUpper = int32_t(cpu.arg(9));
        int32_t nLower = int32_t(cpu.arg(10));
        int32_t nPos   = int32_t(cpu.arg(11));
        int32_t lo = std::min(nLower, nUpper);
        int32_t hi = std::max(nLower, nUpper);
        if (nPos < lo) nPos = lo;
        if (nPos > hi) nPos = hi;

        uint32_t h = alloc_handle();
        WinWindow w;
        w.hwnd = h;
        w.parent = hParent;
        w.ctrl_id = nID;
        w.style = dwStyle;
        w.x = x; w.y = y; w.w = cx; w.h = cy;
        w.cls = "msctls_updown32";
        w.visible = false; // Buddy EDIT displays & edits the numeric value
        w.enabled = true;
        w.has_updown = true;
        w.ud_buddy = hBuddy;
        w.ud_min = lo;
        w.ud_max = hi;
        w.ud_pos = nPos;
        w.text = std::to_string(nPos);
        w.text_is_utf8 = false;
        windows[h] = std::move(w);

        if (hBuddy && windows.count(hBuddy)) {
            WinWindow& bw = windows[hBuddy];
            bw.has_updown = true;
            bw.ud_min = lo;
            bw.ud_max = hi;
            bw.ud_pos = nPos;
            bw.text = std::to_string(nPos);
            bw.text_is_utf8 = false;
            // Fire EN_CHANGE to parent dialog if it has a DlgProc so initial price/count displays immediately!
            if (hParent && windows.count(hParent) && windows[hParent].dlgproc) {
                uint32_t pproc = windows[hParent].dlgproc;
                uint16_t bid = bw.ctrl_id;
                cpu.call_stdcall(pproc, {hParent, 0x0111u, (0x0300u << 16) | bid, hBuddy});
            }
        }
        cpu.ret_stdcall(h, 12);
        return;
    }

    // =================== GDI32 ===================
    if (nm == "CreateFontA") {
        uint32_t hf = alloc_handle();
        GdiFont f;
        f.height = int32_t(cpu.arg(0));
        f.width = int32_t(cpu.arg(1));
        f.weight = int32_t(cpu.arg(4));
        f.face = cpu.read_cstr(cpu.arg(13));
        gdi_fonts[hf] = std::move(f);
        cpu.ret_stdcall(hf, 14);
        return;
    }
    if (nm == "SelectObject") {
        uint32_t hdc = cpu.arg(0), hobj = cpu.arg(1);
        uint32_t prev = 0;
        auto it = gdi_dcs.find(hdc);
        if (it != gdi_dcs.end() && gdi_fonts.count(hobj)) {
            prev = it->second.selected_font;
            it->second.selected_font = hobj;
        }
        cpu.ret_stdcall(prev, 2);
        return;
    }
    if (nm == "DeleteObject") { gdi_fonts.erase(cpu.arg(0)); cpu.ret_stdcall(1, 1); return; }
    if (nm == "SetBkMode") {
        uint32_t hdc = cpu.arg(0);
        int mode = int(cpu.arg(1));
        int prev = 1;
        auto it = gdi_dcs.find(hdc);
        if (it != gdi_dcs.end()) { prev = it->second.bk_mode; it->second.bk_mode = mode; }
        cpu.ret_stdcall(uint32_t(prev), 2);
        return;
    }
    if (nm == "SetTextColor") {
        uint32_t hdc = cpu.arg(0), col = cpu.arg(1);
        uint32_t prev = 0;
        auto it = gdi_dcs.find(hdc);
        if (it != gdi_dcs.end()) { prev = it->second.text_color; it->second.text_color = col; }
        cpu.ret_stdcall(prev, 2);
        return;
    }
    if (nm == "TextOutA") {
        uint32_t hdc = cpu.arg(0);
        int x = int32_t(cpu.arg(1)), y = int32_t(cpu.arg(2));
        uint32_t str_va = cpu.arg(3);
        int len = int32_t(cpu.arg(4));
        if (str_va && len > 0 && cpu.valid_addr(str_va, uint32_t(len))) {
            handle_gdi_textout(hdc, x, y, cpu.mem + str_va, len);
        }
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "GetTextExtentPoint32A") {
        uint32_t hdc = cpu.arg(0), str_va = cpu.arg(1);
        int len = int32_t(cpu.arg(2));
        uint32_t sz_va = cpu.arg(3);
        int w = 0, h = 14;
        if (str_va && len > 0 && cpu.valid_addr(str_va, uint32_t(len))) {
            handle_gdi_extent(hdc, cpu.mem + str_va, len, w, h);
        }
        if (sz_va) { cpu.write32(sz_va, uint32_t(w)); cpu.write32(sz_va + 4, uint32_t(h)); }
        cpu.ret_stdcall(1, 4);
        return;
    }
    if (nm == "GetOutlineTextMetricsA") {
        uint32_t hdc = cpu.arg(0), cb = cpu.arg(1), buf = cpu.arg(2);
        if (buf && cb >= 16 && cpu.valid_addr(buf, cb)) {
            std::memset(cpu.mem + buf, 0, cb);
            int font_px = 16;
            int weight = 400;
            auto dcit = gdi_dcs.find(hdc);
            if (dcit != gdi_dcs.end()) {
                auto fit = gdi_fonts.find(dcit->second.selected_font);
                if (fit != gdi_fonts.end()) {
                    font_px = std::max(8, std::abs(fit->second.height));
                    weight = fit->second.weight;
                }
            }
            // Authentic Windows 95 GulimChe metrics (FT2 0x426126 reads otmAscent at +0x60 for dialogue line spacing!)
            int ascent = std::max(8, font_px - 2);
            int descent = std::max(1, font_px - ascent);
            if (cb >= 4) cpu.write32(buf + 0x00, cb);                // otmSize
            if (cb >= 0x3C) {
                cpu.write32(buf + 0x04, uint32_t(font_px));          // otmTextMetrics.tmHeight
                cpu.write32(buf + 0x08, uint32_t(ascent));           // otmTextMetrics.tmAscent
                cpu.write32(buf + 0x0C, uint32_t(descent));          // otmTextMetrics.tmDescent
                cpu.write32(buf + 0x18, uint32_t(font_px / 2));      // otmTextMetrics.tmAveCharWidth
                cpu.write32(buf + 0x1C, uint32_t(font_px));          // otmTextMetrics.tmMaxCharWidth
                cpu.write32(buf + 0x20, uint32_t(weight));           // otmTextMetrics.tmWeight
                cpu.write32(buf + 0x28, 96u);                        // otmTextMetrics.tmDigitizedAspectX
                cpu.write32(buf + 0x2C, 96u);                        // otmTextMetrics.tmDigitizedAspectY
            }
            if (cb >= 0x6C) {
                cpu.write32(buf + 0x5C, uint32_t(font_px));          // otmEMSquare
                cpu.write32(buf + 0x60, uint32_t(ascent));           // otmAscent (line step = ascent + 5 = 19px!)
                cpu.write32(buf + 0x64, uint32_t(-descent));         // otmDescent
                cpu.write32(buf + 0x68, 2u);                         // otmLineGap
            }
        }
        cpu.ret_stdcall(cb ? cb : 212u, 3);
        return;
    }
    if (nm == "StretchBlt") {
        handle_gdi_stretchblt(cpu.arg(0), int32_t(cpu.arg(1)), int32_t(cpu.arg(2)),
                              int32_t(cpu.arg(3)), int32_t(cpu.arg(4)),
                              cpu.arg(5), int32_t(cpu.arg(6)), int32_t(cpu.arg(7)),
                              int32_t(cpu.arg(8)), int32_t(cpu.arg(9)));
        cpu.ret_stdcall(1, 11);
        return;
    }
    if (nm == "SetSystemPaletteUse") { cpu.ret_stdcall(1, 2); return; }
    if (nm == "GetSystemPaletteEntries") {
        uint32_t start = cpu.arg(1), count = cpu.arg(2), dst = cpu.arg(3);
        if (dst) {
            DDrawPalette tmp; init_default_palette(tmp);
            for (uint32_t i = 0; i < count && start + i < 256; ++i) {
                for (int k = 0; k < 4; ++k) cpu.write8(dst + i * 4 + k, tmp.raw_pe[(start + i) * 4 + k]);
            }
        }
        cpu.ret_stdcall(count, 4);
        return;
    }

    // =================== USER32 ===================
    if (nm == "wsprintfA") {
        uint32_t dst = cpu.arg(0), fmt_va = cpu.arg(1);
        std::string s = format_win32_printf(cpu.read_cstr(fmt_va), cpu.regs[REG_ESP] + 12u, false);
        cpu.write_cstr(dst, s);
        cpu.ret_cdecl(uint32_t(s.size())); // wsprintfA is CDECL!
        return;
    }
    if (nm == "wvsprintfA") {
        uint32_t dst = cpu.arg(0), fmt_va = cpu.arg(1), ap = cpu.arg(2);
        std::string s = format_win32_printf(cpu.read_cstr(fmt_va), ap, true);
        cpu.write_cstr(dst, s);
        cpu.ret_stdcall(uint32_t(s.size()), 3);
        return;
    }
    if (nm == "RegisterClassA") {
        uint32_t wc = cpu.arg(0);
        if (wc) {
            uint32_t proc = cpu.read32(wc + 4);
            uint32_t name_va = cpu.read32(wc + 36);
            std::string cls = to_lower_str(cpu.read_cstr(name_va));
            wnd_classes[cls] = proc;
        }
        cpu.ret_stdcall(0xC001u, 1);
        return;
    }
    if (nm == "UnregisterClassA") { cpu.ret_stdcall(1, 2); return; }
    if (nm == "CreateWindowExA") {
        uint32_t ex = cpu.arg(0);
        std::string cls = to_lower_str(cpu.read_cstr(cpu.arg(1)));
        std::string title = cpu.read_cstr(cpu.arg(2));
        uint32_t style = cpu.arg(3);
        int32_t x = int32_t(cpu.arg(4)), y = int32_t(cpu.arg(5));
        int32_t w = int32_t(cpu.arg(6)), h = int32_t(cpu.arg(7));
        uint32_t parent = cpu.arg(8), hmenu = cpu.arg(9), param = cpu.arg(11);
        if (w <= 0 || w == int32_t(0x80000000u)) w = SCREEN_W;
        if (h <= 0 || h == int32_t(0x80000000u)) h = SCREEN_H;

        uint32_t hwnd = alloc_handle();
        WinWindow win;
        win.hwnd = hwnd;
        win.parent = parent;
        win.cls = cls;
        win.text = title;
        win.style = style;
        win.ex_style = ex;
        win.x = (x == int32_t(0x80000000u)) ? 0 : x;
        win.y = (y == int32_t(0x80000000u)) ? 0 : y;
        win.w = SCREEN_W;
        win.h = SCREEN_H;
        win.hmenu = hmenu;
        win.visible = (style & 0x10000000u) != 0;
        auto cit = wnd_classes.find(cls);
        if (cit != wnd_classes.end()) win.wndproc = cit->second;
        windows[hwnd] = win;
        if (!main_hwnd && parent == 0) { main_hwnd = hwnd; active_hwnd = hwnd; }

        if (win.wndproc) {
            cpu.call_stdcall(win.wndproc, {hwnd, 0x0001u, 0, param}); // WM_CREATE
            cpu.call_stdcall(win.wndproc, {hwnd, 0x0005u, 0, (uint32_t(SCREEN_H) << 16) | SCREEN_W}); // WM_SIZE
            cpu.call_stdcall(win.wndproc, {hwnd, 0x0006u, 1u, 0}); // WM_ACTIVATE (WA_ACTIVE)
            cpu.call_stdcall(win.wndproc, {hwnd, 0x001Cu, 1u, 0}); // WM_ACTIVATEAPP
        }
        cpu.ret_stdcall(hwnd, 12);
        return;
    }
    if (nm == "DestroyWindow") {
        uint32_t hwnd = cpu.arg(0);
        auto it = windows.find(hwnd);
        if (it != windows.end()) {
            uint32_t proc = it->second.wndproc ? it->second.wndproc : it->second.dlgproc;
            if (it->second.is_dialog) {
                it->second.dlg_ended = true;
                it->second.visible = false;
                if (proc) cpu.call_stdcall(proc, {hwnd, 0x0002u, 0, 0}); // WM_DESTROY
            } else {
                if (hwnd == main_hwnd) windows_before_quit = windows;
                if (proc) cpu.call_stdcall(proc, {hwnd, 0x0002u, 0, 0}); // WM_DESTROY
                windows.erase(hwnd);
            }
        }
        cpu.ret_stdcall(1, 1);
        return;
    }
    if (nm == "ShowWindow") {
        auto it = windows.find(cpu.arg(0));
        if (it != windows.end()) it->second.visible = (cpu.arg(1) != 0);
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "UpdateWindow") {
        uint32_t hwnd = cpu.arg(0);
        auto it = windows.find(hwnd);
        if (it != windows.end() && it->second.wndproc) {
            cpu.call_stdcall(it->second.wndproc, {hwnd, 0x000Fu, 0, 0}); // WM_PAINT
        }
        cpu.ret_stdcall(1, 1);
        return;
    }
    if (nm == "DefWindowProcA") {
        uint32_t msg = cpu.arg(1);
        if (msg == 0x0010u) { // WM_CLOSE
            post_msg(cpu.arg(0), 0x0012u, 0, 0); // WM_QUIT
            cpu.ret_stdcall(0, 4);
            return;
        }
        cpu.ret_stdcall(0, 4);
        return;
    }
    if (nm == "PostQuitMessage") {
        quit_posted = true;
        post_msg(main_hwnd, 0x0012u, cpu.arg(0), 0); // WM_QUIT
        cpu.ret_stdcall(0, 1);
        return;
    }
    if (nm == "PeekMessageA") {
        uint32_t msg_va = cpu.arg(0);
        uint32_t remove_flags = cpu.arg(4);
        fire_due_timers();
        if (msg_queue.empty()) {
            if (++idle_poll_count >= 8) {
                idle_poll_count = 0;
                if (cpu.call_depth > 0) {
                    // Inside nested WndProc loop (battle animation, F3 minimap, victory condition, dialogue):
                    // Advance virtual time scaled by speed_multiplier & pump live host frame/inputs!
                    virtual_ms += 16.0 * std::max(1.0, double(speed_multiplier));
                    fire_due_timers();
                    apply_cheats_tick();
                    if (host.on_nested_yield) {
                        host.on_nested_yield();
                    } else {
                        cpu.yield_requested = true;
                    }
                } else {
                    virtual_ms += 1.0;
                    cpu.yield_requested = true;
                }
            }
            cpu.ret_stdcall(0, 5);
            return;
        }
        idle_poll_count = 0;
        WinMsg m = msg_queue.front();
        if (remove_flags & 1u) msg_queue.pop_front();
        if (msg_va) {
            cpu.write32(msg_va + 0, m.hwnd);
            cpu.write32(msg_va + 4, m.message);
            cpu.write32(msg_va + 8, m.wparam);
            cpu.write32(msg_va + 12, m.lparam);
            cpu.write32(msg_va + 16, m.time);
            cpu.write32(msg_va + 20, uint32_t(m.pt_x));
            cpu.write32(msg_va + 24, uint32_t(m.pt_y));
        }
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "GetMessageA") {
        uint32_t msg_va = cpu.arg(0);
        fire_due_timers();
        if (msg_queue.empty()) {
            if (cpu.call_depth > 0 && host.on_nested_yield) {
                // Inside nested modal/banner loop (e.g. FT2 '클리어 조건' 0x426f85):
                // Pump live frame & inputs until a timer or user tap/click arrives!
                virtual_ms += 16.0 * std::max(1.0, double(speed_multiplier));
                fire_due_timers();
                apply_cheats_tick();
                host.on_nested_yield();
                return; // Retry GetMessageA cleanly without tripping call_stdcall timeout!
            }
            // Top-level message loop: cooperatively yield until the next frame supplies a timer or input!
            cpu.yield_requested = true;
            return;
        }
        WinMsg m = msg_queue.front();
        msg_queue.pop_front();
        if (msg_va) {
            cpu.write32(msg_va + 0, m.hwnd);
            cpu.write32(msg_va + 4, m.message);
            cpu.write32(msg_va + 8, m.wparam);
            cpu.write32(msg_va + 12, m.lparam);
            cpu.write32(msg_va + 16, m.time);
            cpu.write32(msg_va + 20, uint32_t(m.pt_x));
            cpu.write32(msg_va + 24, uint32_t(m.pt_y));
        }
        cpu.ret_stdcall((m.message == 0x0012u) ? 0u : 1u, 4);
        return;
    }
    if (nm == "TranslateMessage") { cpu.ret_stdcall(0, 1); return; }
    if (nm == "TranslateAcceleratorA") {
        uint32_t hwnd = cpu.arg(0), hacc = cpu.arg(1), msg_va = cpu.arg(2);
        uint32_t handled = 0;
        if (msg_va && cpu.read32(msg_va + 4) == 0x0100u) { // WM_KEYDOWN
            uint16_t vk = uint16_t(cpu.read32(msg_va + 8) & 0xFFFFu);
            bool ctrl_dn = (key_state[0x11] & 0x80u) != 0;
            bool alt_dn = (key_state[0x12] & 0x80u) != 0;
            bool shift_dn = (key_state[0x10] & 0x80u) != 0;
            auto it = accel_tables.find(hacc);
            if (it != accel_tables.end()) {
                for (const auto& ae : it->second) {
                    bool need_ctrl = (ae.fVirt & 0x08u) != 0;
                    bool need_alt = (ae.fVirt & 0x10u) != 0;
                    bool need_shift = (ae.fVirt & 0x04u) != 0;
                    if (ae.key == vk && need_ctrl == ctrl_dn && need_alt == alt_dn && need_shift == shift_dn) {
                        auto wit = windows.find(hwnd);
                        if (wit != windows.end() && wit->second.wndproc) {
                            cpu.call_stdcall(wit->second.wndproc, {hwnd, 0x0111u, (1u << 16) | ae.cmd, 0});
                        }
                        handled = 1;
                        break;
                    }
                }
            }
        }
        cpu.ret_stdcall(handled, 3);
        return;
    }
    if (nm == "DispatchMessageA") {
        uint32_t msg_va = cpu.arg(0);
        uint32_t res = 0;
        if (msg_va) {
            uint32_t hwnd = cpu.read32(msg_va + 0);
            uint32_t message = cpu.read32(msg_va + 4);
            uint32_t wp = cpu.read32(msg_va + 8);
            uint32_t lp = cpu.read32(msg_va + 12);
            if (message == 0x0113u && lp != 0) {
                res = cpu.call_stdcall(lp, {hwnd, message, wp, uint32_t(virtual_ms)});
            } else {
                auto it = windows.find(hwnd ? hwnd : main_hwnd);
                if (it != windows.end()) {
                    uint32_t proc = it->second.is_dialog ? it->second.dlgproc : it->second.wndproc;
                    if (proc) res = cpu.call_stdcall(proc, {it->first, message, wp, lp});
                }
            }
        }
        cpu.ret_stdcall(res, 1);
        return;
    }
    if (nm == "PostMessageA") {
        post_msg(cpu.arg(0), cpu.arg(1), cpu.arg(2), cpu.arg(3));
        cpu.ret_stdcall(1, 4);
        return;
    }
    if (nm == "SendMessageA" || nm == "SendDlgItemMessageA") {
        uint32_t target_hwnd = cpu.arg(0);
        uint32_t msg = 0, wp = 0, lp = 0;
        int nargs = 4;
        if (nm == "SendDlgItemMessageA") {
            uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
            msg = cpu.arg(2); wp = cpu.arg(3); lp = cpu.arg(4);
            nargs = 5;
            target_hwnd = find_dlg_item(target_hwnd, cid);
        } else {
            msg = cpu.arg(1); wp = cpu.arg(2); lp = cpu.arg(3);
        }
        uint32_t ret = 0;
        auto it = windows.find(target_hwnd);
        if (it != windows.end()) {
            WinWindow& w = it->second;
            // Handle standard LISTBOX / TAB / BUTTON / EDIT control messages
            if (msg == 0x0180u || msg == 0x0181u) { // LB_ADDSTRING / LB_INSERTSTRING
                std::string s;
                bool is_u8 = false;
                bool owner_draw_no_strings = ((w.style & 0x0030u) != 0) && ((w.style & 0x0040u) == 0);
                if (!owner_draw_no_strings && lp >= 0x10000u && cpu.valid_addr(lp, 1)) {
                    s = cpu.read_cstr(lp);
                }
                if (msg == 0x0181u && int32_t(wp) >= 0 && size_t(wp) < w.list_items.size()) {
                    w.list_items.insert(w.list_items.begin() + wp, s);
                    w.list_items_utf8.insert(w.list_items_utf8.begin() + wp, is_u8);
                    w.list_item_data.insert(w.list_item_data.begin() + wp, lp);
                    ret = wp;
                } else {
                    w.list_items.push_back(s);
                    w.list_items_utf8.push_back(is_u8);
                    w.list_item_data.push_back(lp);
                    ret = uint32_t(w.list_items.size() - 1);
                }
            } else if (msg == 0x0182u) { // LB_DELETESTRING
                if (wp < w.list_items.size()) {
                    w.list_items.erase(w.list_items.begin() + wp);
                    w.list_items_utf8.erase(w.list_items_utf8.begin() + wp);
                    w.list_item_data.erase(w.list_item_data.begin() + wp);
                }
                ret = uint32_t(w.list_items.size());
            } else if (msg == 0x0184u) { // LB_RESETCONTENT
                w.list_items.clear(); w.list_items_utf8.clear(); w.list_item_data.clear(); w.list_cur_sel = -1;
            } else if (msg == 0x0186u) { // LB_SETCURSEL
                w.list_cur_sel = int32_t(wp); ret = wp;
            } else if (msg == 0x0188u) { // LB_GETCURSEL
                ret = uint32_t(w.list_cur_sel);
            } else if (msg == 0x018Bu) { // LB_GETCOUNT
                ret = uint32_t(w.list_items.size());
            } else if (msg == 0x0189u) { // LB_GETTEXT
                if (wp < w.list_items.size() && lp) {
                    cpu.write_cstr(lp, w.list_items[wp]);
                    ret = uint32_t(w.list_items[wp].size());
                }
            } else if (msg == 0x018Au) { // LB_GETTEXTLEN
                ret = (wp < w.list_items.size()) ? uint32_t(w.list_items[wp].size()) : 0u;
            } else if (msg == 0x0199u) { // LB_GETITEMDATA
                ret = (wp < w.list_item_data.size()) ? w.list_item_data[wp] : 0u;
            } else if (msg == 0x019Au) { // LB_SETITEMDATA
                if (wp < w.list_item_data.size()) { w.list_item_data[wp] = lp; ret = 0; }
                else ret = 0xFFFFFFFFu;
            } else if (msg == 0x018Eu || msg == 0x0197u || msg == 0x01A0u || msg == 0x01A1u) {
                ret = (msg == 0x01A1u) ? 16u : 0u;
            } else if (msg == 0x1304u) { // TCM_GETITEMCOUNT
                ret = uint32_t(w.list_items.size());
            } else if (msg == 0x1307u) { // TCM_INSERTITEMA
                // TCITEMA: mask(+0), dwState(+4), dwStateMask(+8), pszText(+12), cchTextMax(+16), iImage(+20), lParam(+24)
                std::string label;
                if (lp && cpu.valid_addr(lp, 16)) {
                    uint32_t psz = cpu.read32(lp + 12);
                    if (psz && cpu.valid_addr(psz, 1)) label = cpu.read_cstr(psz);
                }
                size_t idx = std::min<size_t>(size_t(wp), w.list_items.size());
                w.list_items.insert(w.list_items.begin() + idx, label);
                w.list_items_utf8.insert(w.list_items_utf8.begin() + idx, false);
                w.list_item_data.insert(w.list_item_data.begin() + idx, 0);
                if (w.list_cur_sel < 0) w.list_cur_sel = 0;
                ret = uint32_t(idx);
            } else if (msg == 0x1309u) { // TCM_DELETEALLITEMS
                w.list_items.clear(); w.list_items_utf8.clear(); w.list_item_data.clear(); w.list_cur_sel = -1; ret = 1;
            } else if (msg == 0x130Bu) { // TCM_GETCURSEL
                ret = uint32_t(std::max(0, w.list_cur_sel));
            } else if (msg == 0x130Cu) { // TCM_SETCURSEL
                int prev = w.list_cur_sel;
                w.list_cur_sel = int32_t(wp);
                ret = uint32_t(prev);
            } else if (msg == 0x0465u) { // UDM_SETRANGE (lp = MAKELONG(nUpper, nLower))
                int32_t hi = int16_t(lp & 0xFFFFu);
                int32_t lo = int16_t((lp >> 16) & 0xFFFFu);
                w.ud_min = std::min(lo, hi);
                w.ud_max = std::max(lo, hi);
                if (w.ud_buddy && windows.count(w.ud_buddy)) {
                    windows[w.ud_buddy].has_updown = true;
                    windows[w.ud_buddy].ud_min = w.ud_min;
                    windows[w.ud_buddy].ud_max = w.ud_max;
                }
                ret = 0;
            } else if (msg == 0x0467u) { // UDM_SETPOS (lp = nPos)
                int32_t prev = w.ud_pos;
                int32_t nv = int16_t(lp & 0xFFFFu);
                w.ud_pos = std::max(w.ud_min, std::min(w.ud_max, nv));
                w.text = std::to_string(w.ud_pos);
                w.text_is_utf8 = false;
                if (w.ud_buddy && windows.count(w.ud_buddy)) {
                    windows[w.ud_buddy].ud_pos = w.ud_pos;
                    windows[w.ud_buddy].text = w.text;
                    windows[w.ud_buddy].text_is_utf8 = false;
                }
                ret = uint32_t(prev);
            } else if (msg == 0x0468u) { // UDM_GETPOS
                ret = uint32_t(w.ud_pos & 0xFFFF);
            } else if (msg == 0x00F0u) { // BM_GETCHECK
                ret = uint32_t(w.check_state);
            } else if (msg == 0x00F1u) { // BM_SETCHECK
                w.check_state = int(wp);
            } else if (msg == 0x000Cu) { // WM_SETTEXT
                w.text = cpu.read_cstr(lp); w.text_is_utf8 = false; ret = 1;
            } else if (msg == 0x000Du) { // WM_GETTEXT
                if (lp && wp > 0) cpu.write_cstr(lp, w.text, wp);
                ret = uint32_t(w.text.size());
            } else if (w.wndproc) {
                ret = cpu.call_stdcall(w.wndproc, {target_hwnd, msg, wp, lp});
            } else if (w.dlgproc) {
                ret = cpu.call_stdcall(w.dlgproc, {target_hwnd, msg, wp, lp});
            }
        }
        cpu.ret_stdcall(ret, nargs);
        return;
    }

    if (nm == "SetTimer") {
        uint32_t hwnd = cpu.arg(0), id = cpu.arg(1), elapse = cpu.arg(2), proc = cpu.arg(3);
        if (id == 0) id = alloc_handle();
        if (elapse < 10) elapse = 16;
        bool updated = false;
        for (auto& t : timers) {
            if (t.hwnd == hwnd && t.id == id) {
                t.interval_ms = elapse; t.proc = proc; t.next_fire_ms = virtual_ms + elapse;
                updated = true; break;
            }
        }
        if (!updated) timers.push_back(WinTimer{hwnd, id, elapse, virtual_ms + elapse, proc});
        cpu.ret_stdcall(id, 4);
        return;
    }
    if (nm == "KillTimer") {
        uint32_t hwnd = cpu.arg(0), id = cpu.arg(1);
        timers.erase(std::remove_if(timers.begin(), timers.end(),
                                    [&](const WinTimer& t) { return t.hwnd == hwnd && t.id == id; }),
                     timers.end());
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "GetAsyncKeyState") {
        uint32_t vk = cpu.arg(0) & 0xFFu;
        cpu.ret_stdcall(key_state[vk] ? 0x8000u : 0u, 1);
        return;
    }
    if (nm == "GetKeyboardState") {
        uint32_t dst = cpu.arg(0);
        if (dst && cpu.valid_addr(dst, 256)) std::memcpy(cpu.mem + dst, key_state, 256);
        cpu.ret_stdcall(1, 1);
        return;
    }
    if (nm == "GetCursorPos") {
        uint32_t pt = cpu.arg(0);
        if (pt) { cpu.write32(pt, uint32_t(cursor_x)); cpu.write32(pt + 4, uint32_t(cursor_y)); }
        cpu.ret_stdcall(1, 1);
        return;
    }
    if (nm == "SetCursorPos") {
        cursor_x = std::max(0, std::min(SCREEN_W - 1, int32_t(cpu.arg(0))));
        cursor_y = std::max(0, std::min(SCREEN_H - 1, int32_t(cpu.arg(1))));
        ++guest_cursor_seq;
        uint32_t wp = (left_btn_down ? 1u : 0u) | (right_btn_down ? 2u : 0u);
        uint32_t lp = (uint32_t(cursor_y & 0xFFFF) << 16) | uint32_t(cursor_x & 0xFFFF);
        post_msg(main_hwnd, 0x0200u, wp, lp); // WM_MOUSEMOVE so target tile highlights immediately!
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "ScreenToClient" || nm == "ClientToScreen") { cpu.ret_stdcall(1, 2); return; }
    if (nm == "GetClientRect" || nm == "GetWindowRect") {
        uint32_t rc = cpu.arg(1);
        if (rc) {
            cpu.write32(rc + 0, 0); cpu.write32(rc + 4, 0);
            cpu.write32(rc + 8, SCREEN_W); cpu.write32(rc + 12, SCREEN_H);
        }
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "AdjustWindowRectEx") { cpu.ret_stdcall(1, 4); return; }
    if (nm == "SetWindowPos") { cpu.ret_stdcall(1, 7); return; }
    if (nm == "GetSystemMetrics") {
        int idx = int(cpu.arg(0));
        uint32_t v = (idx == 0) ? SCREEN_W : ((idx == 1) ? SCREEN_H : 0);
        cpu.ret_stdcall(v, 1);
        return;
    }
    if (nm == "GetDC") {
        uint32_t hdc = alloc_handle();
        GdiDC dc; dc.hdc = hdc; dc.hwnd = cpu.arg(0); dc.surface_ptr = primary_surface_ptr;
        gdi_dcs[hdc] = dc;
        cpu.ret_stdcall(hdc, 1);
        return;
    }
    if (nm == "ReleaseDC") { gdi_dcs.erase(cpu.arg(1)); cpu.ret_stdcall(1, 2); return; }
    if (nm == "BeginPaint") {
        uint32_t ps = cpu.arg(1);
        uint32_t hdc = alloc_handle();
        GdiDC dc; dc.hdc = hdc; dc.hwnd = cpu.arg(0); dc.surface_ptr = primary_surface_ptr;
        gdi_dcs[hdc] = dc;
        if (ps && cpu.valid_addr(ps, 64)) {
            std::memset(cpu.mem + ps, 0, 64);
            cpu.write32(ps, hdc);
            cpu.write32(ps + 16, SCREEN_W);
            cpu.write32(ps + 20, SCREEN_H);
        }
        cpu.ret_stdcall(hdc, 2);
        return;
    }
    if (nm == "EndPaint") {
        uint32_t ps = cpu.arg(1);
        if (ps) gdi_dcs.erase(cpu.read32(ps));
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "InvalidateRect") { cpu.ret_stdcall(1, 3); return; }
    if (nm == "GetActiveWindow" || nm == "GetFocus" || nm == "SetFocus" || nm == "SetActiveWindow" || nm == "SetCapture") {
        cpu.ret_stdcall(active_hwnd ? active_hwnd : main_hwnd, (nm == "GetActiveWindow" || nm == "GetFocus") ? 0 : 1);
        return;
    }
    if (nm == "ReleaseCapture") { cpu.ret_stdcall(1, 0); return; }
    if (nm == "IsIconic") { cpu.ret_stdcall(0, 1); return; }
    if (nm == "IsWindowEnabled") {
        auto it = windows.find(cpu.arg(0));
        cpu.ret_stdcall((it != windows.end() && it->second.enabled) ? 1u : 0u, 1);
        return;
    }
    if (nm == "EnableWindow") {
        auto it = windows.find(cpu.arg(0));
        if (it != windows.end()) it->second.enabled = (cpu.arg(1) != 0);
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "SetWindowTextA") {
        auto it = windows.find(cpu.arg(0));
        if (it != windows.end()) it->second.text = cpu.read_cstr(cpu.arg(1));
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "GetWindowLongA") {
        auto it = windows.find(cpu.arg(0));
        int idx = int32_t(cpu.arg(1));
        uint32_t v = 0;
        if (it != windows.end()) {
            if (idx == -16) v = it->second.style;
            else if (idx == -20) v = it->second.ex_style;
            else if (idx == -21) v = it->second.user_data;
            else if (idx == -4) v = it->second.wndproc;
        }
        cpu.ret_stdcall(v, 2);
        return;
    }
    if (nm == "SetWindowLongA") {
        auto it = windows.find(cpu.arg(0));
        int idx = int32_t(cpu.arg(1));
        uint32_t nv = cpu.arg(2), prev = 0;
        if (it != windows.end()) {
            if (idx == -16) { prev = it->second.style; it->second.style = nv; }
            else if (idx == -20) { prev = it->second.ex_style; it->second.ex_style = nv; }
            else if (idx == -21) { prev = it->second.user_data; it->second.user_data = nv; }
            else if (idx == -4) { prev = it->second.wndproc; it->second.wndproc = nv; }
        }
        cpu.ret_stdcall(prev, 3);
        return;
    }
    if (nm == "GetSysColor") { cpu.ret_stdcall(0x00C0C0C0u, 1); return; }
    if (nm == "LoadIconA" || nm == "LoadCursorA") { cpu.ret_stdcall(cpu.arg(1) ? cpu.arg(1) : 1u, 2); return; }
    if (nm == "SetCursor") { cpu.ret_stdcall(cpu.arg(0), 1); return; }
    if (nm == "GetCursor") { cpu.ret_stdcall(1u, 0); return; }
    if (nm == "LoadAcceleratorsA") {
        uint16_t id = uint16_t(cpu.arg(1) & 0xFFFFu);
        uint32_t h = alloc_handle();
        if (pe.accels.count(id)) accel_tables[h] = pe.accels[id];
        cpu.ret_stdcall(h, 2);
        return;
    }

    // ---- Rect & String Helpers ----
    if (nm == "SetRect") {
        uint32_t rc = cpu.arg(0);
        if (rc) {
            cpu.write32(rc + 0, cpu.arg(1)); cpu.write32(rc + 4, cpu.arg(2));
            cpu.write32(rc + 8, cpu.arg(3)); cpu.write32(rc + 12, cpu.arg(4));
        }
        cpu.ret_stdcall(1, 5);
        return;
    }
    if (nm == "SetRectEmpty") {
        uint32_t rc = cpu.arg(0);
        if (rc) { cpu.write32(rc, 0); cpu.write32(rc + 4, 0); cpu.write32(rc + 8, 0); cpu.write32(rc + 12, 0); }
        cpu.ret_stdcall(1, 1);
        return;
    }
    if (nm == "IsRectEmpty") {
        uint32_t rc = cpu.arg(0);
        bool empty = !rc || (int32_t(cpu.read32(rc)) >= int32_t(cpu.read32(rc + 8))) ||
                            (int32_t(cpu.read32(rc + 4)) >= int32_t(cpu.read32(rc + 12)));
        cpu.ret_stdcall(empty ? 1u : 0u, 1);
        return;
    }
    if (nm == "CopyRect") {
        uint32_t d = cpu.arg(0), s = cpu.arg(1);
        if (d && s) for (int i = 0; i < 4; ++i) cpu.write32(d + i * 4, cpu.read32(s + i * 4));
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "OffsetRect") {
        uint32_t rc = cpu.arg(0);
        int32_t dx = int32_t(cpu.arg(1)), dy = int32_t(cpu.arg(2));
        if (rc) {
            cpu.write32(rc + 0, uint32_t(int32_t(cpu.read32(rc + 0)) + dx));
            cpu.write32(rc + 4, uint32_t(int32_t(cpu.read32(rc + 4)) + dy));
            cpu.write32(rc + 8, uint32_t(int32_t(cpu.read32(rc + 8)) + dx));
            cpu.write32(rc + 12, uint32_t(int32_t(cpu.read32(rc + 12)) + dy));
        }
        cpu.ret_stdcall(1, 3);
        return;
    }
    if (nm == "IntersectRect") {
        uint32_t d = cpu.arg(0), s1 = cpu.arg(1), s2 = cpu.arg(2);
        int32_t l = std::max(int32_t(cpu.read32(s1 + 0)), int32_t(cpu.read32(s2 + 0)));
        int32_t t = std::max(int32_t(cpu.read32(s1 + 4)), int32_t(cpu.read32(s2 + 4)));
        int32_t r = std::min(int32_t(cpu.read32(s1 + 8)), int32_t(cpu.read32(s2 + 8)));
        int32_t b = std::min(int32_t(cpu.read32(s1 + 12)), int32_t(cpu.read32(s2 + 12)));
        if (l < r && t < b) {
            cpu.write32(d + 0, uint32_t(l)); cpu.write32(d + 4, uint32_t(t));
            cpu.write32(d + 8, uint32_t(r)); cpu.write32(d + 12, uint32_t(b));
            cpu.ret_stdcall(1, 3);
        } else {
            cpu.write32(d + 0, 0); cpu.write32(d + 4, 0); cpu.write32(d + 8, 0); cpu.write32(d + 12, 0);
            cpu.ret_stdcall(0, 3);
        }
        return;
    }
    if (nm == "PtInRect") {
        uint32_t rc = cpu.arg(0);
        int32_t px = int32_t(cpu.arg(1)), py = int32_t(cpu.arg(2));
        bool in = rc && px >= int32_t(cpu.read32(rc)) && px < int32_t(cpu.read32(rc + 8)) &&
                        py >= int32_t(cpu.read32(rc + 4)) && py < int32_t(cpu.read32(rc + 12));
        cpu.ret_stdcall(in ? 1u : 0u, 3);
        return;
    }
    if (nm == "CharNextExA") {
        uint32_t p = cpu.arg(1);
        uint8_t c = cpu.read8(p);
        uint32_t res = (c == 0) ? p : ((c >= 0x81 && c <= 0xFE && cpu.read8(p + 1) != 0) ? p + 2 : p + 1);
        cpu.ret_stdcall(res, 3);
        return;
    }
    if (nm == "CharPrevExA") {
        uint32_t start = cpu.arg(1), cur = cpu.arg(2);
        if (cur <= start) { cpu.ret_stdcall(start, 4); return; }
        uint32_t p = start, prev = start;
        while (p < cur) {
            prev = p;
            uint8_t c = cpu.read8(p);
            p += (c >= 0x81 && c <= 0xFE && p + 1 < cur) ? 2 : 1;
        }
        cpu.ret_stdcall(prev, 4);
        return;
    }
    if (nm == "CharLowerBuffA") {
        uint32_t p = cpu.arg(0), len = cpu.arg(1);
        for (uint32_t i = 0; i < len; ++i) {
            uint8_t c = cpu.read8(p + i);
            if (c >= 'A' && c <= 'Z') cpu.write8(p + i, uint8_t(c - 'A' + 'a'));
        }
        cpu.ret_stdcall(len, 2);
        return;
    }
    if (nm == "IsCharAlphaA") {
        uint8_t c = uint8_t(cpu.arg(0) & 0xFFu);
        cpu.ret_stdcall(((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) ? 1u : 0u, 1);
        return;
    }

    // ---- Menus ----
    if (nm == "LoadMenuA") {
        uint16_t id = uint16_t(cpu.arg(1) & 0xFFFFu);
        auto it = pe.menus.find(id);
        uint32_t hm = (it != pe.menus.end()) ? build_menu_from_res(it->second) : alloc_handle();
        cpu.ret_stdcall(hm, 2);
        return;
    }
    if (nm == "CreatePopupMenu") {
        uint32_t hm = alloc_handle();
        menus[hm] = WinMenu{hm, {}};
        cpu.ret_stdcall(hm, 0);
        return;
    }
    if (nm == "DestroyMenu") { menus.erase(cpu.arg(0)); cpu.ret_stdcall(1, 1); return; }
    if (nm == "GetSubMenu") {
        auto it = menus.find(cpu.arg(0));
        uint32_t pos = cpu.arg(1);
        uint32_t sub = 0;
        if (it != menus.end() && pos < it->second.items.size()) sub = it->second.items[pos].submenu;
        cpu.ret_stdcall(sub, 2);
        return;
    }
    if (nm == "AppendMenuA" || nm == "InsertMenuA") {
        bool is_insert = (nm == "InsertMenuA");
        uint32_t hm = cpu.arg(0);
        uint32_t pos = is_insert ? cpu.arg(1) : 0;
        uint32_t flags = is_insert ? cpu.arg(2) : cpu.arg(1);
        uint32_t id = is_insert ? cpu.arg(3) : cpu.arg(2);
        uint32_t txt_va = is_insert ? cpu.arg(4) : cpu.arg(3);
        auto it = menus.find(hm);
        if (it != menus.end()) {
            WinMenu::Item mi;
            mi.flags = flags;
            mi.separator = (flags & 0x0800u) != 0;
            mi.disabled = (flags & 0x0003u) != 0;
            mi.checked = (flags & 0x0008u) != 0;
            if (flags & 0x0010u) mi.submenu = id; else mi.id = id;
            if (!mi.separator && txt_va) mi.text = cpu.read_cstr(txt_va);
            if (is_insert && (flags & 0x0400u) && pos < it->second.items.size()) {
                it->second.items.insert(it->second.items.begin() + pos, std::move(mi));
            } else {
                it->second.items.push_back(std::move(mi));
            }
        }
        cpu.ret_stdcall(1, is_insert ? 5 : 4);
        return;
    }
    if (nm == "EnableMenuItem" || nm == "CheckMenuItem") {
        uint32_t hm = cpu.arg(0), id = cpu.arg(1), flags = cpu.arg(2);
        bool by_pos = (flags & 0x0400u) != 0;
        auto it = menus.find(hm);
        if (it != menus.end()) {
            for (size_t i = 0; i < it->second.items.size(); ++i) {
                auto& item = it->second.items[i];
                if ((by_pos && i == id) || (!by_pos && item.id == id)) {
                    if (nm == "EnableMenuItem") item.disabled = (flags & 0x0003u) != 0;
                    else item.checked = (flags & 0x0008u) != 0;
                    break;
                }
            }
        }
        cpu.ret_stdcall(0, 3);
        return;
    }
    if (nm == "TrackPopupMenu") {
        uint32_t hm = cpu.arg(0), flags = cpu.arg(1);
        int x = int32_t(cpu.arg(2)), y = int32_t(cpu.arg(3));
        uint32_t hwnd = cpu.arg(5);
        std::function<std::vector<UiMenuItem>(uint32_t)> build_ui = [&](uint32_t mh) {
            std::vector<UiMenuItem> out;
            auto it = menus.find(mh);
            if (it == menus.end()) return out;
            for (const auto& mi : it->second.items) {
                UiMenuItem ui;
                ui.id = mi.id;
                ui.enabled = !mi.disabled;
                ui.checked = mi.checked;
                ui.separator = mi.separator;
                ui.label_utf8 = mi.text_is_utf8
                    ? mi.text
                    : cp949_to_utf8(reinterpret_cast<const uint8_t*>(mi.text.data()), mi.text.size());
                if (mi.submenu) ui.children = build_ui(mi.submenu);
                out.push_back(std::move(ui));
            }
            return out;
        };
        uint32_t chosen = 0;
        if (host.on_popup_menu) {
            chosen = host.on_popup_menu(build_ui(hm), x, y);
        }
        if (chosen != 0 && !(flags & 0x0100u)) { // !TPM_RETURNCMD
            uint32_t target = hwnd ? hwnd : main_hwnd;
            auto wit = windows.find(target);
            if (wit != windows.end() && wit->second.is_dialog && wit->second.dlgproc) {
                // Modal child dialog popup (e.g. DLG 107 Tab 1 Equipment "장착/해제/버리기"):
                // dispatch WM_COMMAND immediately to the dialog proc because msg_queue is not pumped during run_modal_dialog!
                uint32_t dproc = wit->second.dlgproc;
                cpu.call_stdcall(dproc, {target, 0x0111u, chosen, 0});
            } else {
                post_msg(target, 0x0111u, chosen, 0); // WM_COMMAND
            }
            cpu.ret_stdcall(1, 7);
        } else {
            cpu.ret_stdcall(chosen, 7);
        }
        // FT2 town (game_mode 9): WM_RBUTTONDOWN (0x424114) clears the hovered spot and arms a flag (0x449EB8)
        // that swallows the next WM_LBUTTONDOWN. With a mouse that click is the one that dismissed the menu;
        // on a pad/touch nothing else moves the cursor, so pad A after closing the menu silently did nothing.
        // Disarm it and re-hover the spot under the cursor so the next A/tap enters the highlighted building.
        if (is_ft2 && cpu.valid_addr(0x00448484u, 2) && cpu.read16(0x00448484u) == 9u &&
            cpu.valid_addr(0x00449EB8u, 4)) {
            cpu.write32(0x00449EB8u, 0u);
            post_msg(main_hwnd, 0x0200u, 0u, (uint32_t(cursor_y & 0xFFFF) << 16) | uint32_t(cursor_x & 0xFFFF));
        }
        return;
    }

    // ---- Dialogs & MessageBox ----
    if (nm == "DialogBoxParamA") {
        uint16_t dlg_id = uint16_t(cpu.arg(1) & 0xFFFFu);
        uint32_t parent = cpu.arg(2), proc = cpu.arg(3), lp = cpu.arg(4);
        uint32_t res = run_modal_dialog(dlg_id, parent, proc, lp);
        cpu.ret_stdcall(res, 5);
        return;
    }
    if (nm == "CreateDialogParamA") {
        uint16_t dlg_id = uint16_t(cpu.arg(1) & 0xFFFFu);
        uint32_t parent = cpu.arg(2), proc = cpu.arg(3), lp = cpu.arg(4);
        // Top-level modeless dialogs (e.g. DLG 107 '유니트 일람' in windowed mode) run interactively
        // as modal overlays on Android, then return 0 (closed) so the game never thinks a stray floating window is still open!
        if (dlg_id == 107) {
            if (active_modal_unit_dlg != 0) {
                // Close button (1005) sends toggle WM_COMMAND 40010 -> mark current dialog ended!
                auto it = windows.find(active_modal_unit_dlg);
                if (it != windows.end()) it->second.dlg_ended = true;
                cpu.ret_stdcall(0, 5);
                return;
            }
            run_modal_dialog(dlg_id, parent, proc, lp);
            cpu.ret_stdcall(0, 5);
        } else {
            uint32_t h = create_modeless_dialog(dlg_id, parent, proc, lp);
            cpu.ret_stdcall(h, 5);
        }
        return;
    }
    if (nm == "EndDialog") {
        auto it = windows.find(cpu.arg(0));
        if (it != windows.end()) {
            it->second.dlg_ended = true;
            it->second.dlg_result = cpu.arg(1);
        }
        cpu.ret_stdcall(1, 2);
        return;
    }
    if (nm == "IsDialogMessageA") { cpu.ret_stdcall(0, 2); return; }
    if (nm == "GetDlgItem") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        cpu.ret_stdcall(find_dlg_item(dlg, cid), 2);
        return;
    }
    if (nm == "GetDlgCtrlID") {
        auto it = windows.find(cpu.arg(0));
        cpu.ret_stdcall((it != windows.end()) ? it->second.ctrl_id : 0u, 1);
        return;
    }
    if (nm == "SetDlgItemTextA") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        std::string txt = cpu.read_cstr(cpu.arg(2));
        uint32_t ch = find_dlg_item(dlg, cid);
        if (ch && windows.count(ch)) {
            windows[ch].text = txt;
            windows[ch].text_is_utf8 = false;
            if (windows[ch].has_updown) {
                int32_t nval = std::atoi(txt.c_str());
                windows[ch].ud_pos = nval;
                for (auto& kv : windows) {
                    if (kv.second.ud_buddy == ch) { kv.second.ud_pos = nval; kv.second.text = txt; }
                }
            }
        }
        cpu.ret_stdcall(1, 3);
        return;
    }
    if (nm == "SetDlgItemInt") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        int32_t val = int32_t(cpu.arg(2));
        bool is_signed = (cpu.arg(3) != 0);
        std::string txt = is_signed ? std::to_string(val) : std::to_string(uint32_t(val));
        uint32_t ch = find_dlg_item(dlg, cid);
        if (ch && windows.count(ch)) {
            windows[ch].text = txt;
            windows[ch].text_is_utf8 = false;
            if (windows[ch].has_updown) {
                windows[ch].ud_pos = val;
                for (auto& kv : windows) {
                    if (kv.second.ud_buddy == ch) { kv.second.ud_pos = val; kv.second.text = txt; }
                }
            }
        }
        cpu.ret_stdcall(1, 4);
        return;
    }
    if (nm == "GetDlgItemInt") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        uint32_t ok_va = cpu.arg(2);
        int32_t v = 0; bool ok = false;
        uint32_t ch = find_dlg_item(dlg, cid);
        if (ch && windows.count(ch)) {
            v = std::atoi(windows[ch].text.c_str());
            ok = true;
        }
        if (ok_va) cpu.write32(ok_va, ok ? 1u : 0u);
        cpu.ret_stdcall(uint32_t(v), 4);
        return;
    }
    if (nm == "CheckDlgButton") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        int st = int(cpu.arg(2));
        uint32_t ch = find_dlg_item(dlg, cid);
        if (ch && windows.count(ch)) windows[ch].check_state = st;
        cpu.ret_stdcall(1, 3);
        return;
    }
    if (nm == "IsDlgButtonChecked") {
        uint32_t dlg = cpu.arg(0); uint16_t cid = uint16_t(cpu.arg(1) & 0xFFFFu);
        uint32_t ch = find_dlg_item(dlg, cid);
        uint32_t st = (ch && windows.count(ch)) ? uint32_t(windows[ch].check_state) : 0u;
        cpu.ret_stdcall(st, 2);
        return;
    }
    if (nm == "CheckRadioButton") {
        uint32_t dlg = cpu.arg(0);
        uint16_t first = uint16_t(cpu.arg(1) & 0xFFFFu), last = uint16_t(cpu.arg(2) & 0xFFFFu), chk = uint16_t(cpu.arg(3) & 0xFFFFu);
        for (auto& kv : windows) {
            if (kv.second.parent == dlg && kv.second.ctrl_id >= first && kv.second.ctrl_id <= last) {
                kv.second.check_state = (kv.second.ctrl_id == chk) ? 1 : 0;
            }
        }
        cpu.ret_stdcall(1, 4);
        return;
    }
    if (nm == "MessageBoxA") {
        std::string txt = cpu.read_cstr(cpu.arg(1));
        std::string cap = cpu.read_cstr(cpu.arg(2));
        uint32_t flags = cpu.arg(3);
        int res = ((flags & 0x0Fu) == 4u) ? 6 : 1; // IDYES=6, IDOK=1
        if (host.on_messagebox) {
            res = host.on_messagebox(
                cp949_to_utf8(reinterpret_cast<const uint8_t*>(cap.data()), cap.size()),
                cp949_to_utf8(reinterpret_cast<const uint8_t*>(txt.data()), txt.size()),
                flags);
        }
        cpu.ret_stdcall(uint32_t(res), 4);
        return;
    }

    // Fallback for any unexpected API
    if (std::find(missing_apis.begin(), missing_apis.end(), ie.dll + "!" + nm) == missing_apis.end()) {
        missing_apis.push_back(ie.dll + "!" + nm);
        log_line(LOG_WARN, "api", "미구현 API 호출: %s!%s (호출자 EIP 근처 ret=%08X, args=%08X %08X %08X %08X) -> 0 반환",
                 ie.dll.c_str(), nm.c_str(), cpu.read32(cpu.regs[REG_ESP]), cpu.arg(0), cpu.arg(1), cpu.arg(2), cpu.arg(3));
    }
    cpu.ret_stdcall(0, 0);
}

} // namespace ftorig
