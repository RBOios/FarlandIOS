#include <algorithm>
#include "win32_env.h"
#include <cstdio>
#include <cstring>
#include <fstream>
#include <zlib.h>

namespace ftorig {

static constexpr uint32_t STATE_MAGIC = 0x53544631u; // "1FTS"
static constexpr uint32_t STATE_VER   = 3u;
static constexpr uint32_t WND_SECTION_MAGIC = 0x53444E57u; // "WNDS"

struct BinWriter {
    std::vector<uint8_t> buf;
    template<typename T> void pod(const T& v) {
        const uint8_t* p = reinterpret_cast<const uint8_t*>(&v);
        buf.insert(buf.end(), p, p + sizeof(T));
    }
    void bytes(const void* p, size_t n) {
        uint32_t sz = uint32_t(n);
        pod(sz);
        const uint8_t* b = reinterpret_cast<const uint8_t*>(p);
        buf.insert(buf.end(), b, b + n);
    }
    void str(const std::string& s) { bytes(s.data(), s.size()); }
};

struct BinReader {
    const uint8_t* data = nullptr;
    size_t size = 0;
    size_t pos = 0;
    bool ok = true;

    template<typename T> void pod(T& v) {
        if (pos + sizeof(T) > size) { ok = false; return; }
        std::memcpy(&v, data + pos, sizeof(T));
        pos += sizeof(T);
    }
    void bytes(void* dst, size_t expected) {
        uint32_t sz = 0; pod(sz);
        if (!ok || sz != expected || pos + sz > size) { ok = false; return; }
        std::memcpy(dst, data + pos, sz);
        pos += sz;
    }
    void vec(std::vector<uint8_t>& out) {
        uint32_t sz = 0; pod(sz);
        if (!ok || pos + sz > size) { ok = false; return; }
        out.assign(data + pos, data + pos + sz);
        pos += sz;
    }
    std::string str() {
        uint32_t sz = 0; pod(sz);
        if (!ok || pos + sz > size) { ok = false; return ""; }
        std::string s(reinterpret_cast<const char*>(data + pos), sz);
        pos += sz;
        return s;
    }
};

static void write_window(BinWriter& w, const WinWindow& v) {
    w.pod(v.hwnd); w.pod(v.parent); w.pod(v.wndproc); w.pod(v.dlgproc); w.pod(v.style); w.pod(v.ex_style);
    w.pod(v.x); w.pod(v.y); w.pod(v.w); w.pod(v.h); w.pod(v.hmenu); w.pod(v.user_data);
    w.pod(v.ctrl_id); w.pod(v.dlg_id); w.pod(v.order_idx);
    w.str(v.cls); w.str(v.text);
    w.pod(v.text_is_utf8); w.pod(v.visible); w.pod(v.enabled); w.pod(v.is_dialog); w.pod(v.dlg_ended);
    w.pod(v.dlg_result); w.pod(v.check_state);
    uint32_t n = uint32_t(v.list_items.size());
    w.pod(n);
    for (uint32_t i = 0; i < n; ++i) {
        w.str(v.list_items[i]);
        uint8_t u = (i < v.list_items_utf8.size() && v.list_items_utf8[i]) ? 1 : 0;
        uint32_t d = i < v.list_item_data.size() ? v.list_item_data[i] : 0;
        w.pod(u); w.pod(d);
    }
    w.pod(v.list_cur_sel); w.pod(v.has_updown); w.pod(v.ud_buddy); w.pod(v.ud_min); w.pod(v.ud_max); w.pod(v.ud_pos);
}

static void read_window(BinReader& r, WinWindow& v) {
    r.pod(v.hwnd); r.pod(v.parent); r.pod(v.wndproc); r.pod(v.dlgproc); r.pod(v.style); r.pod(v.ex_style);
    r.pod(v.x); r.pod(v.y); r.pod(v.w); r.pod(v.h); r.pod(v.hmenu); r.pod(v.user_data);
    r.pod(v.ctrl_id); r.pod(v.dlg_id); r.pod(v.order_idx);
    v.cls = r.str(); v.text = r.str();
    r.pod(v.text_is_utf8); r.pod(v.visible); r.pod(v.enabled); r.pod(v.is_dialog); r.pod(v.dlg_ended);
    r.pod(v.dlg_result); r.pod(v.check_state);
    uint32_t n = 0; r.pod(n);
    for (uint32_t i = 0; r.ok && i < n && i < 65536; ++i) {
        v.list_items.push_back(r.str());
        uint8_t u = 0; uint32_t d = 0;
        r.pod(u); r.pod(d);
        v.list_items_utf8.push_back(u != 0);
        v.list_item_data.push_back(d);
    }
    r.pod(v.list_cur_sel); r.pod(v.has_updown); r.pod(v.ud_buddy); r.pod(v.ud_min); r.pod(v.ud_max); r.pod(v.ud_pos);
}

bool Win32Env::save_state(const std::string& path) {
    BinWriter w;
    w.pod(STATE_MAGIC);
    w.pod(STATE_VER);
    uint8_t ft2_flag = is_ft2 ? 1 : 0;
    w.pod(ft2_flag);

    // 1. CPU Registers & FPU
    w.pod(cpu.regs);
    w.pod(cpu.eip);
    w.pod(cpu.eflags);
    w.pod(cpu.fs_base);
    w.pod(cpu.fpu);
    w.pod(cpu.insn_count);

    // 2. Active Guest RAM segments (PE image + stack + COM/TEB + used heap up to heap_cursor)
    // Dump 3 compact ranges: [0x400000..0x960000] and [HEAP_BASE_ADDR..heap_cursor]
    uint32_t low_start = 0x00400000u;
    uint32_t low_len = 0x00960000u - low_start;
    w.pod(low_start);
    w.bytes(cpu.mem + low_start, low_len);

    uint32_t heap_len = (heap_cursor > HEAP_BASE_ADDR) ? (heap_cursor - HEAP_BASE_ADDR) : 0;
    w.pod(heap_cursor);
    w.bytes(cpu.mem + HEAP_BASE_ADDR, heap_len);

    // 3. Heap blocks
    uint32_t nb = uint32_t(heap_blocks.size());
    w.pod(nb);
    for (const auto& b : heap_blocks) w.pod(b);

    // 4. Runtime scalars
    w.pod(virtual_ms);
    w.pod(cursor_x);
    w.pod(cursor_y);
    w.pod(left_btn_down);
    w.pod(right_btn_down);
    w.pod(key_state);
    w.pod(main_hwnd);
    w.pod(active_hwnd);
    w.pod(primary_surface_ptr);
    w.pod(ddraw_obj_ptr);
    w.pod(dsound_obj_ptr);
    w.pod(next_com_addr);
    w.pod(next_handle);
    w.pod(current_bgm_track);
    w.pod(bgm_volume_pct);
    w.pod(bgm_playing);

    // 5. DirectDraw Palettes, Surfaces, Clippers & COM free lists
    uint32_t npal = uint32_t(dd_palettes.size());
    w.pod(npal);
    for (const auto& kv : dd_palettes) w.pod(kv.second);

    uint32_t nsurf = uint32_t(dd_surfaces.size());
    w.pod(nsurf);
    for (const auto& kv : dd_surfaces) w.pod(kv.second);

    uint32_t nclip = uint32_t(dd_clippers.size());
    w.pod(nclip);
    for (const auto& kv : dd_clippers) w.pod(kv.second);

    // 6. DirectSound Buffers
    uint32_t ndsb = uint32_t(ds_buffers.size());
    w.pod(ndsb);
    for (const auto& kv : ds_buffers) w.pod(kv.second);

    auto write_u32_vec = [&](const std::vector<uint32_t>& v) {
        uint32_t n = uint32_t(v.size());
        w.pod(n);
        for (uint32_t x : v) w.pod(x);
    };
    write_u32_vec(free_dds_ptrs);
    write_u32_vec(free_ddp_ptrs);
    write_u32_vec(free_ddc_ptrs);
    write_u32_vec(free_dsb_ptrs);

    // 7. Timers & Message Queue
    uint32_t nt = uint32_t(timers.size());
    w.pod(nt);
    for (const auto& t : timers) w.pod(t);

    uint32_t nm = uint32_t(msg_queue.size());
    w.pod(nm);
    for (const auto& m : msg_queue) w.pod(m);

    // 8. Open files (just paths & positions — re-opened transparently if still open)
    uint32_t nf = uint32_t(open_files.size());
    w.pod(nf);
    for (const auto& kv : open_files) {
        w.pod(kv.first);
        w.str(kv.second.rel_path);
        w.pod(kv.second.pos);
        w.pod(kv.second.writable);
        w.pod(kv.second.dirty);
        w.bytes(kv.second.data.data(), kv.second.data.size());
    }

    // 9. Window list (optional trailing section; readers before v1.0.20 stop at the open files and ignore it).
    //    Without it, loading a state into a game whose window was destroyed (startup data dialog 취소 -> WM_QUIT)
    //    left no main window, so every click/menu command in the restored town was dropped.
    w.pod(WND_SECTION_MAGIC);
    uint32_t nw = uint32_t(windows.size());
    w.pod(nw);
    for (const auto& kv : windows) write_window(w, kv.second);
    uint32_t nmenu = uint32_t(menus.size());
    w.pod(nmenu);
    for (const auto& kv : menus) {
        w.pod(kv.second.hmenu);
        uint32_t ni = uint32_t(kv.second.items.size());
        w.pod(ni);
        for (const auto& it : kv.second.items) {
            w.pod(it.id); w.pod(it.flags); w.pod(it.submenu);
            w.str(it.text);
            w.pod(it.text_is_utf8); w.pod(it.checked); w.pod(it.disabled); w.pod(it.separator);
        }
    }

    // 10. Compress with zlib (fast level 1: 10MB RAM compresses to ~300KB in <30ms!)
    uLongf comp_bound = compressBound(uLong(w.buf.size()));
    std::vector<uint8_t> comp(comp_bound + 8);
    uint32_t raw_sz = uint32_t(w.buf.size());
    std::memcpy(comp.data(), "FTSS", 4);
    std::memcpy(comp.data() + 4, &raw_sz, 4);
    uLongf dest_len = comp_bound;
    if (compress2(comp.data() + 8, &dest_len, w.buf.data(), uLong(w.buf.size()), 1) != Z_OK) {
        return false;
    }
    comp.resize(8 + size_t(dest_len));

    std::ofstream f(path, std::ios::binary | std::ios::trunc);
    if (!f) return false;
    f.write(reinterpret_cast<const char*>(comp.data()), std::streamsize(comp.size()));
    return bool(f);
}

bool Win32Env::load_state(const std::string& path) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    if (!f) return false;
    std::streamsize fsz = f.tellg();
    if (fsz < 12) return false;
    std::vector<uint8_t> comp(static_cast<size_t>(fsz));
    f.seekg(0);
    if (!f.read(reinterpret_cast<char*>(comp.data()), fsz)) return false;
    if (std::memcmp(comp.data(), "FTSS", 4) != 0) return false;

    uint32_t raw_sz = 0;
    std::memcpy(&raw_sz, comp.data() + 4, 4);
    if (raw_sz == 0 || raw_sz > 128u * 1024u * 1024u) return false;

    std::vector<uint8_t> raw(raw_sz);
    uLongf out_len = raw_sz;
    if (uncompress(raw.data(), &out_len, comp.data() + 8, uLong(comp.size() - 8)) != Z_OK) {
        return false;
    }

    BinReader r{raw.data(), out_len, 0, true};
    uint32_t magic = 0, ver = 0;
    uint8_t ft2_flag = 0;
    r.pod(magic); r.pod(ver); r.pod(ft2_flag);
    if (!r.ok || magic != STATE_MAGIC || ver != STATE_VER) return false;
    if ((ft2_flag != 0) != is_ft2) return false;

    // 1. CPU
    r.pod(cpu.regs);
    r.pod(cpu.eip);
    r.pod(cpu.eflags);
    r.pod(cpu.fs_base);
    r.pod(cpu.fpu);
    r.pod(cpu.insn_count);
    cpu.halted = false;
    cpu.faulted = false;
    cpu.yield_requested = false;
    quit_posted = false;

    // 2. Guest RAM
    uint32_t low_start = 0;
    r.pod(low_start);
    uint32_t low_len = 0x00960000u - low_start;
    r.bytes(cpu.mem + low_start, low_len);

    r.pod(heap_cursor);
    uint32_t heap_len = (heap_cursor > HEAP_BASE_ADDR) ? (heap_cursor - HEAP_BASE_ADDR) : 0;
    r.bytes(cpu.mem + HEAP_BASE_ADDR, heap_len);

    // 3. Heap blocks
    uint32_t nb = 0; r.pod(nb);
    heap_blocks.resize(nb);
    for (uint32_t i = 0; i < nb; ++i) r.pod(heap_blocks[i]);
    // The allocator binary-searches and coalesces by address (v1.0.15); older states are already ordered, but sort anyway.
    std::sort(heap_blocks.begin(), heap_blocks.end(),
              [](const HeapBlock& x, const HeapBlock& y) { return x.addr < y.addr; });

    // 4. Scalars
    r.pod(virtual_ms);
    audio_clock_ms = 0.0;
    active_voice_sound_id = 0;
    for (auto& kv : ds_buffers) {
        kv.second.playing = false;
        kv.second.play_end_ms = 0.0;
    }
    r.pod(cursor_x);
    r.pod(cursor_y);
    r.pod(left_btn_down);
    r.pod(right_btn_down);
    r.pod(key_state);
    r.pod(main_hwnd);
    r.pod(active_hwnd);
    r.pod(primary_surface_ptr);
    r.pod(ddraw_obj_ptr);
    r.pod(dsound_obj_ptr);
    r.pod(next_com_addr);
    r.pod(next_handle);
    r.pod(current_bgm_track);
    r.pod(bgm_volume_pct);
    r.pod(bgm_playing);

    // 5. DirectDraw Palettes, Surfaces, Clippers (shared vtables stay valid across every stage & scene!)
    dd_palettes.clear();
    uint32_t npal = 0; r.pod(npal);
    for (uint32_t i = 0; i < npal; ++i) {
        DDrawPalette pal; r.pod(pal);
        dd_palettes[pal.com_ptr] = pal;
    }
    dd_surfaces.clear();
    uint32_t nsurf = 0; r.pod(nsurf);
    for (uint32_t i = 0; i < nsurf; ++i) {
        DDrawSurface s; r.pod(s);
        dd_surfaces[s.com_ptr] = s;
    }
    dd_clippers.clear();
    uint32_t nclip = 0; r.pod(nclip);
    for (uint32_t i = 0; i < nclip; ++i) {
        DDrawClipper cl; r.pod(cl);
        dd_clippers[cl.com_ptr] = cl;
    }

    // 6. DirectSound Buffers
    ds_buffers.clear();
    uint32_t ndsb = 0; r.pod(ndsb);
    for (uint32_t i = 0; i < ndsb; ++i) {
        DSoundBuffer b; r.pod(b);
        ds_buffers[b.com_ptr] = b;
    }

    auto read_u32_vec = [&](std::vector<uint32_t>& v) {
        uint32_t n = 0; r.pod(n);
        v.resize(n);
        for (uint32_t i = 0; i < n; ++i) r.pod(v[i]);
    };
    read_u32_vec(free_dds_ptrs);
    read_u32_vec(free_ddp_ptrs);
    read_u32_vec(free_ddc_ptrs);
    read_u32_vec(free_dsb_ptrs);

    // 7. Timers & Queue
    uint32_t nt = 0; r.pod(nt);
    timers.resize(nt);
    for (uint32_t i = 0; i < nt; ++i) r.pod(timers[i]);

    uint32_t nm = 0; r.pod(nm);
    msg_queue.clear();
    for (uint32_t i = 0; i < nm; ++i) {
        WinMsg m; r.pod(m);
        msg_queue.push_back(m);
    }

    // 8. Open files
    uint32_t nf = 0; r.pod(nf);
    open_files.clear();
    for (uint32_t i = 0; i < nf; ++i) {
        uint32_t h = 0; r.pod(h);
        OpenFile of;
        of.rel_path = r.str();
        r.pod(of.pos);
        r.pod(of.writable);
        r.pod(of.dirty);
        r.vec(of.data);
        open_files[h] = std::move(of);
    }

    if (!r.ok) return false;

    // 9. Window list & menus (absent in states written before v1.0.20)
    bool have_windows = false;
    if (r.pos + sizeof(uint32_t) <= r.size) {
        uint32_t wm = 0; r.pod(wm);
        if (r.ok && wm == WND_SECTION_MAGIC) {
            std::unordered_map<uint32_t, WinWindow> wins;
            uint32_t nw = 0; r.pod(nw);
            for (uint32_t i = 0; r.ok && i < nw && i < 4096; ++i) {
                WinWindow win;
                read_window(r, win);
                wins[win.hwnd] = std::move(win);
            }
            std::unordered_map<uint32_t, WinMenu> mens;
            uint32_t nmenu = 0; r.pod(nmenu);
            for (uint32_t i = 0; r.ok && i < nmenu && i < 4096; ++i) {
                WinMenu m;
                r.pod(m.hmenu);
                uint32_t ni = 0; r.pod(ni);
                for (uint32_t k = 0; r.ok && k < ni && k < 4096; ++k) {
                    WinMenu::Item it;
                    r.pod(it.id); r.pod(it.flags); r.pod(it.submenu);
                    it.text = r.str();
                    r.pod(it.text_is_utf8); r.pod(it.checked); r.pod(it.disabled); r.pod(it.separator);
                    m.items.push_back(std::move(it));
                }
                mens[m.hmenu] = std::move(m);
            }
            if (r.ok) {
                windows = std::move(wins);
                menus = std::move(mens);
                have_windows = true;
            }
        }
        r.ok = true; // the section is optional; the core state above was already read completely
    }
    if (!have_windows && windows.find(main_hwnd) == windows.end() &&
        windows_before_quit.find(main_hwnd) != windows_before_quit.end()) {
        windows = windows_before_quit; // older state loaded after the game closed its window
    }

    // Restore BGM playback and refresh framebuffer immediately!
    if (bgm_playing && current_bgm_track >= 0 && size_t(current_bgm_track) < inmm_tracks.size()) {
        if (host.on_bgm_play) host.on_bgm_play(inmm_tracks[size_t(current_bgm_track)], true);
        if (host.on_bgm_volume) host.on_bgm_volume(bgm_volume_pct);
    } else if (host.on_bgm_stop) {
        host.on_bgm_stop();
    }
    composite_primary_to_rgba();
    apply_exe_timing_fixes(); // states saved before v1.0.22 hold the unpatched FT.EXE code bytes
    return true;
}

} // namespace ftorig
