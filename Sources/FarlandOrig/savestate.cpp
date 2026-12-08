#include <algorithm>
#include "win32_env.h"
#include <cstdio>
#include <cstring>
#include <fstream>
#include <zlib.h>

namespace ftorig {

static constexpr uint32_t STATE_MAGIC = 0x53544631u; // "1FTS"
static constexpr uint32_t STATE_VER   = 3u;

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

    // 9. Compress with zlib (fast level 1: 10MB RAM compresses to ~300KB in <30ms!)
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

    // Restore BGM playback and refresh framebuffer immediately!
    if (bgm_playing && current_bgm_track >= 0 && size_t(current_bgm_track) < inmm_tracks.size()) {
        if (host.on_bgm_play) host.on_bgm_play(inmm_tracks[size_t(current_bgm_track)], true);
        if (host.on_bgm_volume) host.on_bgm_volume(bgm_volume_pct);
    } else if (host.on_bgm_stop) {
        host.on_bgm_stop();
    }
    composite_primary_to_rgba();
    return true;
}

} // namespace ftorig
