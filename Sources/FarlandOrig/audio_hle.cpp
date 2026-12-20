#include "win32_env.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <sstream>
#ifdef __ANDROID__
#include <android/log.h>
#define AUD_LOGI(...) __android_log_print(ANDROID_LOG_INFO, "FTOrig", __VA_ARGS__)
#else
#define AUD_LOGI(...) ((void)0)
#endif

namespace ftorig {

static constexpr uint32_t DS_OK = 0;
static constexpr uint32_t DSBSTATUS_PLAYING = 0x00000001u;
static constexpr uint32_t DSBSTATUS_LOOPING = 0x00000004u;

void Win32Env::load_inmm_ini() {
    inmm_tracks.clear();
    inmm_tracks.push_back(""); // Track 0 unused
    inmm_tracks.push_back(""); // Track 1 is data track on CD-ROM
    std::vector<uint8_t> bytes;
    if (vfs.read_file("_inmm.ini", bytes, false)) {
        std::string txt(reinterpret_cast<const char*>(bytes.data()), bytes.size());
        std::istringstream iss(txt);
        std::string line;
        while (std::getline(iss, line)) {
            while (!line.empty() && (line.back() == '\r' || line.back() == '\n' || line.back() == ' ')) {
                line.pop_back();
            }
            if (line.empty() || line[0] == ';') continue;
            for (char& ch : line) if (ch == '\\') ch = '/';
            inmm_tracks.push_back(line);
        }
    }
    // Fallback if _inmm.ini missing: Track02.mp3..Track35.mp3
    if (inmm_tracks.size() <= 2) {
        for (int t = 2; t <= 35; ++t) {
            char buf[64];
            std::snprintf(buf, sizeof(buf), "BGM/Track%02d.mp3", t);
            inmm_tracks.push_back(buf);
        }
    }
}

static bool is_voice_audio_path(const std::string& raw_low) {
    if (raw_low.empty()) return false;
    std::string p = raw_low;
    for (char& ch : p) if (ch == '\\') ch = '/';
    if (p.find("voice") != std::string::npos) return true;
    // In both FT1 & FT2, ALL SFX live directly in WAVE/*.WAV while ALL dialogue voices live in subdirectories
    // under WAVE/ (e.g. wave/stage01/..., wave/open/..., wave/ending/..., wave/final/...).
    size_t wpos = p.find("wave/");
    if (wpos != std::string::npos) {
        size_t next_sl = p.find('/', wpos + 5);
        if (next_sl != std::string::npos) return true;
    }
    return false;
}

static uint32_t ensure_dsbuffer_vtbl(Win32Env& env) {
    if (env.dsbuffer_vtbl_va) return env.dsbuffer_vtbl_va;

    std::vector<std::function<void(X86Cpu&)>> vt(21);
    for (int i = 0; i < 21; ++i) vt[i] = [i](X86Cpu& c) {
        log_limited("com", "DSBuffer.vt" + std::to_string(i), 2, LOG_WARN, "미구현 DirectSoundBuffer 메서드 vtable[" + std::to_string(i) + "] 호출 (DS_OK 반환)");
        c.ret_stdcall(DS_OK, 1);
    };
    vt[0] = [](X86Cpu& c) { if (c.arg(2)) c.write32(c.arg(2), c.arg(0)); c.ret_stdcall(DS_OK, 3); };
    vt[1] = [](X86Cpu& c) { c.ret_stdcall(2, 1); };
    vt[2] = [&env](X86Cpu& c) {
        uint32_t self = c.arg(0);
        auto it = env.ds_buffers.find(self);
        if (it != env.ds_buffers.end()) {
            DSoundBuffer& b = it->second;
            // Dialogue voices track 1.0x real audio_clock_ms so 1s WM_TIMER GC never cuts them off mid-sentence;
            // non-voice SFX (healing/magic/meter/hits) track virtual_ms so 2x/3x/4x speedhack speeds up battle & numbers!
            double clk_now = b.is_voice ? env.audio_clock_ms : env.virtual_ms;
            bool still_playing_real = b.playing && (b.looping || clk_now < b.play_end_ms);
            if (!b.is_primary && still_playing_real && env.host.on_stop_pcm) {
                env.host.on_stop_pcm(b.host_sound_id);
            }
            if (env.active_voice_sound_id == b.host_sound_id) env.active_voice_sound_id = 0;
            if (b.owns_data && b.data_va) {
                env.guest_free(b.data_va);
                b.data_va = 0;
            }
            b.playing = false;
            env.ds_buffers.erase(it);
            env.free_dsb_ptrs.push_back(self);
        }
        c.ret_stdcall(0, 1);
    };
    // 3: GetCaps(this, lpCaps)
    vt[3] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        uint32_t p = c.arg(1);
        if (it != env.ds_buffers.end() && p) {
            c.write32(p + 8, it->second.size);
        }
        c.ret_stdcall(DS_OK, 2);
    };
    // 4: GetCurrentPosition(this, lpdwPlay, lpdwWrite)
    vt[4] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        uint32_t pos = (it != env.ds_buffers.end()) ? it->second.play_pos : 0;
        if (c.arg(1)) c.write32(c.arg(1), pos);
        if (c.arg(2)) c.write32(c.arg(2), pos);
        c.ret_stdcall(DS_OK, 3);
    };
    // 6: GetVolume(this, lplVol)
    vt[6] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end() && c.arg(1)) c.write32(c.arg(1), uint32_t(it->second.volume_mb));
        c.ret_stdcall(DS_OK, 2);
    };
    // 9: GetStatus(this, lpdwStatus)
    vt[9] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        uint32_t st = 0;
        if (it != env.ds_buffers.end()) {
            DSoundBuffer& b = it->second;
            double clk_now = b.is_voice ? env.audio_clock_ms : env.virtual_ms;
            if (b.playing && !b.looping && !b.is_primary && clk_now >= b.play_end_ms) {
                b.playing = false;
            }
            if (b.playing) {
                st |= DSBSTATUS_PLAYING;
                if (b.looping) st |= DSBSTATUS_LOOPING;
            }
        }
        if (c.arg(1)) c.write32(c.arg(1), st);
        c.ret_stdcall(DS_OK, 2);
    };
    // 11: Lock(this, dwWriteCursor, dwWriteBytes, lplpvAudioPtr1, lpdwAudioBytes1, lplpvAudioPtr2, lpdwAudioBytes2, dwFlags)
    vt[11] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end()) {
            DSoundBuffer& b = it->second;
            uint32_t off = c.arg(1);
            uint32_t req = c.arg(2);
            uint32_t flags = c.arg(7);
            if (flags & 0x02u) { off = 0; req = b.size; } // DSBLOCK_ENTIREBUFFER
            if (off >= b.size) off = 0;
            uint32_t n1 = std::min(req, b.size - off);
            if (c.arg(3)) c.write32(c.arg(3), b.data_va + off);
            if (c.arg(4)) c.write32(c.arg(4), n1);
            if (c.arg(5)) c.write32(c.arg(5), 0);
            if (c.arg(6)) c.write32(c.arg(6), 0);
        }
        c.ret_stdcall(DS_OK, 8);
    };
    // 12: Play(this, dwReserved1, dwReserved2, dwFlags)
    vt[12] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end()) {
            DSoundBuffer& b = it->second;
            b.playing = true;
            b.looping = (c.arg(3) & 1u) != 0;
            if (!b.is_primary) {
                double bytes_per_sec = double(std::max(1, b.sample_rate)) *
                                       double(std::max(1, b.channels)) *
                                       double(std::max(1, b.bits_per_sample / 8));
                double dur_ms = (double(b.size) * 1000.0) / bytes_per_sec;
                // Classify dialogue voice clips accurately by path (DATA/VOICE* or WAVE/<subdir>/*) so ALL FT1/FT2
                // voices (stage*, open, ending, final) use VOICE_SLOT_IDX=0 while long SFX (WAVE/ANGRY.WAV) never steal it!
                if (!b.is_voice && !b.looping && is_voice_audio_path(env.last_audio_path_low)) {
                    b.is_voice = true;
                }
                // Dialogue voices use 1.0x real wall-clock audio_clock_ms (+220ms pipeline margin) so FT.EXE's 1s
                // GetStatus() GC never cuts off speech mid-sentence at 1x-4x; non-voice SFX (healing, magic, hits,
                // meter) use virtual_ms so 2x/3x/4x speedhack accelerates spell/number tempos cleanly like v1.0.8!
                double base_clk = b.is_voice ? env.audio_clock_ms : env.virtual_ms;
                double margin_ms = b.is_voice ? 220.0 : 40.0;
                b.play_end_ms = base_clk + std::max(40.0, dur_ms) + margin_ms;
                // Enforce single active voice clip so advancing dialogue at 2x-4x NEVER overlaps two voices!
                if (b.is_voice) {
                    if (env.active_voice_sound_id != 0 && env.active_voice_sound_id != b.host_sound_id && env.host.on_stop_pcm) {
                        env.host.on_stop_pcm(env.active_voice_sound_id);
                    }
                    env.active_voice_sound_id = b.host_sound_id;
                }
                int vol_pct = 100;
                if (b.volume_mb <= -10000) vol_pct = 0;
                else if (b.volume_mb < 0) {
                    vol_pct = int(std::round(100.0 * std::pow(10.0, double(b.volume_mb) / 2000.0)));
                    vol_pct = std::max(0, std::min(100, vol_pct));
                }
                int tagged_vol = vol_pct | (b.is_voice ? 0x10000 : 0);
                if (env.host.on_play_pcm && b.data_va && b.size > 0 && c.valid_addr(b.data_va, b.size)) {
                    env.host.on_play_pcm(b.host_sound_id, c.mem + b.data_va, b.size,
                                         b.sample_rate, b.channels, b.bits_per_sample, b.looping, tagged_vol);
                }
            }
        }
        c.ret_stdcall(DS_OK, 4);
    };
    // 13: SetCurrentPosition(this, dwNewPos)
    vt[13] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end()) it->second.play_pos = c.arg(1);
        c.ret_stdcall(DS_OK, 2);
    };
    // 14: SetFormat(this, lpcfxFormat)
    vt[14] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        uint32_t wf = c.arg(1);
        if (it != env.ds_buffers.end() && wf) {
            it->second.channels = c.read16(wf + 2);
            it->second.sample_rate = int(c.read32(wf + 4));
            it->second.bits_per_sample = c.read16(wf + 14);
        }
        c.ret_stdcall(DS_OK, 2);
    };
    // 15: SetVolume(this, lVolume)
    vt[15] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end()) it->second.volume_mb = int32_t(c.arg(1));
        c.ret_stdcall(DS_OK, 2);
    };
    vt[16] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); }; // SetPan
    vt[17] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); }; // SetFrequency
    // 18: Stop(this)
    vt[18] = [&env](X86Cpu& c) {
        auto it = env.ds_buffers.find(c.arg(0));
        if (it != env.ds_buffers.end()) {
            double clk_now = it->second.is_voice ? env.audio_clock_ms : env.virtual_ms;
            bool still_playing_real = it->second.playing && (it->second.looping || clk_now < it->second.play_end_ms);
            it->second.playing = false;
            if (still_playing_real && !it->second.is_primary && env.host.on_stop_pcm) {
                env.host.on_stop_pcm(it->second.host_sound_id);
            }
            if (env.active_voice_sound_id == it->second.host_sound_id) env.active_voice_sound_id = 0;
        }
        c.ret_stdcall(DS_OK, 1);
    };
    // 19: Unlock(this, ptr1, bytes1, ptr2, bytes2)
    vt[19] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 5); };
    // 20: Restore(this)
    vt[20] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 1); };

    // Allocate the shared vtable & its 21 HLE stubs ONCE (zero leak across thousands of SFX/Voice plays!)
    uint32_t proto = env.alloc_com_object(vt);
    env.dsbuffer_vtbl_va = env.cpu.read32(proto);
    return env.dsbuffer_vtbl_va;
}

static uint32_t create_dsbuffer_com(Win32Env& env, uint32_t desc_va) {
    uint32_t dw_flags = desc_va ? env.cpu.read32(desc_va + 4) : 0;
    bool is_primary = (dw_flags & 0x00000001u) != 0; // DSBCAPS_PRIMARYBUFFER
    uint32_t buf_bytes = desc_va ? env.cpu.read32(desc_va + 8) : 0;
    uint32_t wfx_va = desc_va ? env.cpu.read32(desc_va + 16) : 0;
    int ch = 1, rate = 22050, bits = 8;
    if (wfx_va) {
        ch = env.cpu.read16(wfx_va + 2);
        rate = int(env.cpu.read32(wfx_va + 4));
        bits = env.cpu.read16(wfx_va + 14);
    }
    if (ch <= 0 || ch > 2) ch = 1;
    if (rate < 4000 || rate > 96000) rate = 22050;
    if (bits != 8 && bits != 16) bits = 8;
    if (buf_bytes == 0) buf_bytes = 4096;
    uint32_t data_va = env.guest_alloc(buf_bytes, true);

    uint32_t vtbl_va = ensure_dsbuffer_vtbl(env);
    uint32_t ptr = 0;
    if (!env.free_dsb_ptrs.empty()) {
        ptr = env.free_dsb_ptrs.back();
        env.free_dsb_ptrs.pop_back();
    } else {
        ptr = env.next_com_addr;
        env.next_com_addr += 16u;
    }
    env.cpu.write32(ptr, vtbl_va);

    DSoundBuffer b;
    b.com_ptr = ptr;
    b.data_va = data_va;
    b.size = buf_bytes;
    b.channels = ch;
    b.sample_rate = rate;
    b.bits_per_sample = bits;
    b.is_primary = is_primary;
    b.owns_data = true;
    b.is_voice = (!is_primary && is_voice_audio_path(env.last_audio_path_low));
    b.host_sound_id = env.next_sound_id++;
    env.ds_buffers[ptr] = b;
    return ptr;
}

void Win32Env::create_dsound_object(uint32_t out_pp_va) {
    std::vector<std::function<void(X86Cpu&)>> vt(11);
    for (int i = 0; i < 11; ++i) vt[i] = [i](X86Cpu& c) {
        log_limited("com", "DirectSound.vt" + std::to_string(i), 2, LOG_WARN, "미구현 DirectSound 메서드 vtable[" + std::to_string(i) + "] 호출 (DS_OK 반환)");
        c.ret_stdcall(DS_OK, 1);
    };
    vt[0] = [](X86Cpu& c) { if (c.arg(2)) c.write32(c.arg(2), c.arg(0)); c.ret_stdcall(DS_OK, 3); };
    vt[1] = [](X86Cpu& c) { c.ret_stdcall(2, 1); };
    vt[2] = [](X86Cpu& c) { c.ret_stdcall(0, 1); };
    // 3: CreateSoundBuffer(this, lpDesc, lplpDSB, pUnkOuter)
    vt[3] = [this](X86Cpu& c) {
        uint32_t sb = create_dsbuffer_com(*this, c.arg(1));
        if (c.arg(2)) c.write32(c.arg(2), sb);
        c.ret_stdcall(DS_OK, 4);
    };
    // 4: GetCaps(this, lpDSCaps)
    vt[4] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); };
    // 5: DuplicateSoundBuffer(this, lpOriginal, lplpDest)
    vt[5] = [this](X86Cpu& c) {
        auto it = ds_buffers.find(c.arg(1));
        uint32_t sb = create_dsbuffer_com(*this, 0);
        if (it != ds_buffers.end() && ds_buffers.count(sb)) {
            if (ds_buffers[sb].owns_data && ds_buffers[sb].data_va) {
                guest_free(ds_buffers[sb].data_va);
            }
            ds_buffers[sb].data_va = it->second.data_va;
            ds_buffers[sb].size = it->second.size;
            ds_buffers[sb].channels = it->second.channels;
            ds_buffers[sb].sample_rate = it->second.sample_rate;
            ds_buffers[sb].bits_per_sample = it->second.bits_per_sample;
            ds_buffers[sb].is_primary = false;
            ds_buffers[sb].owns_data = false;
        }
        if (c.arg(2)) c.write32(c.arg(2), sb);
        c.ret_stdcall(DS_OK, 3);
    };
    // 6: SetCooperativeLevel(this, hwnd, level)
    vt[6] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 3); };
    vt[7] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 1); };
    vt[8] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); };
    vt[9] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); };
    vt[10] = [](X86Cpu& c) { c.ret_stdcall(DS_OK, 2); };

    dsound_obj_ptr = alloc_com_object(vt);
    ensure_dsbuffer_vtbl(*this);
    if (out_pp_va) cpu.write32(out_pp_va, dsound_obj_ptr);
}

bool Win32Env::dispatch_audio_api(const ImportEntry& ie) {
    const std::string& nm = ie.name;
    if (nm == "DirectSoundCreate") {
        create_dsound_object(cpu.arg(1));
        AUD_LOGI("DirectSoundCreate -> obj=0x%08X", dsound_obj_ptr);
        log_line(LOG_INFO, "audio", "DirectSoundCreate -> obj=0x%08X", dsound_obj_ptr);
        cpu.ret_stdcall(DS_OK, 3);
        return true;
    }

    // ---- _INMM.dll (Patched WINMM.dll) ----
    if (nm == "_imeGetTime" || nm == "timeGetTime") {
        cpu.ret_stdcall(uint32_t(virtual_ms), 0);
        return true;
    }
    if (nm == "_uxGetVolume" || nm == "auxGetVolume") {
        uint32_t out_va = cpu.arg(1);
        uint16_t v = uint16_t((bgm_volume_pct * 65535) / 100);
        if (out_va) cpu.write32(out_va, uint32_t(v) | (uint32_t(v) << 16));
        cpu.ret_stdcall(0, 2);
        return true;
    }
    if (nm == "_uxSetVolume" || nm == "auxSetVolume") {
        uint32_t v = cpu.arg(1);
        int pct = int((uint32_t(v & 0xFFFFu) * 100u) / 65535u);
        bgm_volume_pct = std::max(0, std::min(100, pct));
        if (host.on_bgm_volume) host.on_bgm_volume(bgm_volume_pct);
        cpu.ret_stdcall(0, 2);
        return true;
    }
    if (nm == "_ciSendCommandA" || nm == "mciSendCommandA") {
        // MCIERROR mciSendCommandA(MCIDEVICEID IDDevice, UINT uMsg, DWORD fdwCommand, DWORD dwParam)
        uint32_t msg = cpu.arg(1);
        uint32_t flags = cpu.arg(2);
        uint32_t param = cpu.arg(3);
        // MCI_OPEN = 0x0803, MCI_CLOSE = 0x0804, MCI_PLAY = 0x0806, MCI_STOP = 0x0808, MCI_PAUSE = 0x0809, MCI_STATUS = 0x0814, MCI_SET = 0x080D
        if (msg == 0x0803u) { // MCI_OPEN
            if (param) cpu.write32(param + 4, 1); // wDeviceID = 1
        } else if (msg == 0x0806u) { // MCI_PLAY
            // MCI_PLAY_PARMS: dwCallback(+0), dwFrom(+4), dwTo(+8)
            uint32_t from = (param && (flags & 0x00000004u)) ? cpu.read32(param + 4) : 2;
            int track = int(from & 0xFFu); // TMSF low byte = track number
            if (track < 2 && from >= 2) track = int(from);
            current_bgm_track = track;
            bgm_playing = true;
            if (track >= 0 && size_t(track) < inmm_tracks.size() && !inmm_tracks[size_t(track)].empty()) {
                if (host.on_bgm_play) host.on_bgm_play(inmm_tracks[size_t(track)], true);
            }
        } else if (msg == 0x0808u || msg == 0x0804u || msg == 0x0809u) { // STOP / CLOSE / PAUSE
            bgm_playing = false;
            if (host.on_bgm_stop) host.on_bgm_stop();
        } else if (msg == 0x0814u) { // MCI_STATUS
            // MCI_STATUS_PARMS: dwCallback(+0), dwReturn(+4), dwItem(+8), dwTrack(+12)
            uint32_t item = param ? cpu.read32(param + 8) : 0;
            uint32_t retv = 0;
            if (item == 0x00000004u) retv = bgm_playing ? 526u : 525u; // MCI_MODE_PLAY : MCI_MODE_STOP
            else if (item == 0x00000003u) retv = uint32_t(std::max<size_t>(2, inmm_tracks.size() - 1)); // number of tracks
            else if (item == 0x00000001u) retv = 180000u; // length
            else if (item == 0x00000002u) retv = (current_bgm_track > 0) ? uint32_t(current_bgm_track) : 2u;
            else if (item == 0x00004002u) retv = 1u; // media present = TRUE
            if (param) cpu.write32(param + 4, retv);
        }
        cpu.ret_stdcall(0, 4);
        return true;
    }
    if (nm == "_ciGetErrorStringA" || nm == "mciGetErrorStringA") {
        uint32_t buf = cpu.arg(1), sz = cpu.arg(2);
        if (buf && sz > 0) cpu.write_cstr(buf, "OK", sz);
        cpu.ret_stdcall(1, 3);
        return true;
    }

    // ---- MMIO (_mio* / mmio*) for WAV loading ----
    if (nm == "_mioOpenA" || nm == "mmioOpenA") {
        uint32_t name_va = cpu.arg(0);
        uint32_t info_va = cpu.arg(1);
        std::string path = name_va ? cpu.read_cstr(name_va) : "";
        std::vector<uint8_t> data;
        if (!path.empty() && vfs.read_file(path, data, false)) {
            uint32_t h = alloc_handle();
            OpenFile of;
            of.rel_path = path;
            of.data = std::move(data);
            of.pos = 0;
            open_files[h] = std::move(of);
            {
                std::string low = path;
                for (char& ch : low) if (ch >= 'A' && ch <= 'Z') ch = char(ch - 'A' + 'a');
                last_audio_path_low = std::move(low);
            }
            AUD_LOGI("_mioOpenA OK: '%s' (%zuB) -> h=0x%X", path.c_str(), open_files[h].data.size(), h);
            cpu.ret_stdcall(h, 3);
        } else if (path.empty() && info_va) {
            // Memory-backed MMIO (Win32 MMIOINFO: cchBuffer at +20, pchBuffer at +24)
            uint32_t cch = cpu.read32(info_va + 20);
            uint32_t pch = cpu.read32(info_va + 24);
            if (pch && cch > 0 && cpu.valid_addr(pch, cch)) {
                uint32_t h = alloc_handle();
                OpenFile of;
                of.data.assign(cpu.mem + pch, cpu.mem + pch + cch);
                of.pos = 0;
                open_files[h] = std::move(of);
                // Memory-backed WAVs in FT1/FT2 are voice clips extracted from DATA/VOICE*.DAT!
                last_audio_path_low = "data/voice_mem";
                cpu.ret_stdcall(h, 3);
            } else {
                cpu.ret_stdcall(0, 3);
            }
        } else {
            AUD_LOGI("_mioOpenA MISS: '%s'", path.c_str());
            cpu.ret_stdcall(0, 3);
        }
        return true;
    }
    if (nm == "_mioClose" || nm == "mmioClose") {
        open_files.erase(cpu.arg(0));
        cpu.ret_stdcall(0, 2);
        return true;
    }
    if (nm == "_mioRead" || nm == "mmioRead") {
        uint32_t h = cpu.arg(0), dst = cpu.arg(1), len = cpu.arg(2);
        auto it = open_files.find(h);
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 3); return true; }
        OpenFile& f = it->second;
        size_t avail = (f.pos < f.data.size()) ? (f.data.size() - f.pos) : 0;
        size_t n = std::min<size_t>(len, avail);
        if (n > 0 && dst && cpu.valid_addr(dst, uint32_t(n))) {
            std::memcpy(cpu.mem + dst, f.data.data() + f.pos, n);
            f.pos += n;
        }
        cpu.ret_stdcall(uint32_t(n), 3);
        return true;
    }
    if (nm == "_mioSeek" || nm == "mmioSeek") {
        uint32_t h = cpu.arg(0);
        int32_t off = int32_t(cpu.arg(1));
        int origin = int(cpu.arg(2));
        auto it = open_files.find(h);
        if (it == open_files.end()) { cpu.ret_stdcall(0xFFFFFFFFu, 3); return true; }
        OpenFile& f = it->second;
        int64_t np = 0;
        if (origin == 0) np = off;
        else if (origin == 1) np = int64_t(f.pos) + off;
        else if (origin == 2) np = int64_t(f.data.size()) + off;
        if (np < 0) np = 0;
        if (np > int64_t(f.data.size())) np = int64_t(f.data.size());
        f.pos = size_t(np);
        cpu.ret_stdcall(uint32_t(f.pos), 3);
        return true;
    }
    if (nm == "_mioDescend" || nm == "mmioDescend") {
        // MMRESULT mmioDescend(HMMIO hmmio, LPMMCKINFO lpck, LPMMCKINFO lpckParent, UINT wFlags)
        // MMCKINFO: ckid(+0), cksize(+4), fccType(+8), dwDataOffset(+12), dwFlags(+16)
        uint32_t h = cpu.arg(0), ck_va = cpu.arg(1), parent_va = cpu.arg(2), flags = cpu.arg(3);
        auto it = open_files.find(h);
        if (it == open_files.end() || !ck_va) { cpu.ret_stdcall(265u, 4); return true; }
        OpenFile& f = it->second;
        uint32_t want_ckid = cpu.read32(ck_va + 0);
        uint32_t want_fcc = cpu.read32(ck_va + 8);
        size_t end_limit = f.data.size();
        if (parent_va) {
            uint32_t p_off = cpu.read32(parent_va + 12);
            uint32_t p_sz = cpu.read32(parent_va + 4);
            end_limit = std::min<size_t>(f.data.size(), size_t(p_off) + size_t(p_sz));
        }
        bool find_chunk = (flags & 0x10u) != 0; // MMIO_FINDCHUNK
        bool find_riff = (flags & 0x20u) != 0;  // MMIO_FINDRIFF
        bool find_list = (flags & 0x40u) != 0;  // MMIO_FINDLIST
        while (f.pos + 8 <= end_limit) {
            uint32_t ckid = uint32_t(f.data[f.pos]) | (uint32_t(f.data[f.pos + 1]) << 8) |
                            (uint32_t(f.data[f.pos + 2]) << 16) | (uint32_t(f.data[f.pos + 3]) << 24);
            uint32_t cksz = uint32_t(f.data[f.pos + 4]) | (uint32_t(f.data[f.pos + 5]) << 8) |
                            (uint32_t(f.data[f.pos + 6]) << 16) | (uint32_t(f.data[f.pos + 7]) << 24);
            size_t data_off = f.pos + 8;
            bool is_riff_or_list = (ckid == 0x46464952u || ckid == 0x5453494Cu); // 'RIFF' or 'LIST'
            uint32_t fcc = 0;
            if (is_riff_or_list && data_off + 4 <= end_limit) {
                fcc = uint32_t(f.data[data_off]) | (uint32_t(f.data[data_off + 1]) << 8) |
                      (uint32_t(f.data[data_off + 2]) << 16) | (uint32_t(f.data[data_off + 3]) << 24);
            }
            bool match = false;
            if (find_riff) match = (ckid == 0x46464952u && (want_fcc == 0 || fcc == want_fcc));
            else if (find_list) match = (ckid == 0x5453494Cu && (want_fcc == 0 || fcc == want_fcc));
            else if (find_chunk) match = (ckid == want_ckid);
            else match = true;

            if (match) {
                cpu.write32(ck_va + 0, ckid);
                // Three original FT2 voice files have sample bytes in the RIFF/data
                // length fields. Never pass a size beyond the enclosing chunk to DirectSound.
                const size_t available = end_limit - data_off;
                cpu.write32(ck_va + 4, uint32_t(std::min<size_t>(cksz, available)));
                cpu.write32(ck_va + 8, fcc);
                // Win32 mmioDescend: dwDataOffset is ALWAYS offset right after the 8-byte chunk header
                // (so for RIFF/LIST it points to the 4-byte fccType; callers do dwDataOffset + 4 to skip fccType!),
                // while file position advances past fccType for RIFF/LIST.
                cpu.write32(ck_va + 12, uint32_t(data_off));
                cpu.write32(ck_va + 16, 0);
                f.pos = is_riff_or_list ? (data_off + 4) : data_off;
                cpu.ret_stdcall(0, 4);
                return true;
            }
            size_t next_pos = data_off + cksz + (cksz & 1u);
            if (next_pos <= f.pos) break;
            f.pos = next_pos;
        }
        cpu.ret_stdcall(265u, 4); // MMIOERR_CHUNKNOTFOUND
        return true;
    }
    if (nm == "_mioGetInfo" || nm == "mmioGetInfo") {
        uint32_t h = cpu.arg(0), info_va = cpu.arg(1);
        auto it = open_files.find(h);
        if (it != open_files.end() && info_va) {
            OpenFile& f = it->second;
            // Allocate guest mirror buffer for direct mmioAdvance reads.
            // Win32 MMIOINFO layout (72 bytes):
            //   +0 dwFlags, +4 fccIOProc, +8 pIOProc, +12 wErrorRet, +16 htask,
            //   +20 cchBuffer, +24 pchBuffer, +28 pchNext, +32 pchEndRead, +36 pchEndWrite,
            //   +40 lBufOffset, +44 lDiskOffset, +48 adwInfo[3], +60 dwRes1, +64 dwRes2, +68 hmmio
            uint32_t buf_va = guest_alloc(uint32_t(std::max<size_t>(1, f.data.size())), false);
            if (!f.data.empty()) std::memcpy(cpu.mem + buf_va, f.data.data(), f.data.size());
            std::memset(cpu.mem + info_va, 0, 72);
            cpu.write32(info_va + 20, uint32_t(f.data.size()));           // cchBuffer
            cpu.write32(info_va + 24, buf_va);                             // pchBuffer
            cpu.write32(info_va + 28, buf_va + uint32_t(f.pos));           // pchNext
            cpu.write32(info_va + 32, buf_va + uint32_t(f.data.size()));   // pchEndRead
            cpu.write32(info_va + 36, buf_va + uint32_t(f.data.size()));   // pchEndWrite
            cpu.write32(info_va + 40, 0);                                  // lBufOffset
            cpu.write32(info_va + 44, uint32_t(f.pos));                    // lDiskOffset
            cpu.write32(info_va + 68, h);                                  // hmmio
            cpu.ret_stdcall(0, 3);
        } else {
            cpu.ret_stdcall(1, 3);
        }
        return true;
    }
    if (nm == "_mioSetInfo" || nm == "mmioSetInfo") {
        uint32_t h = cpu.arg(0), info_va = cpu.arg(1);
        auto it = open_files.find(h);
        if (it != open_files.end() && info_va) {
            uint32_t buf_va = cpu.read32(info_va + 24);
            uint32_t next_va = cpu.read32(info_va + 28);
            if (next_va >= buf_va) {
                it->second.pos = std::min<size_t>(it->second.data.size(), size_t(next_va - buf_va));
            }
            guest_free(buf_va);
        }
        cpu.ret_stdcall(0, 3);
        return true;
    }
    if (nm == "_mioAdvance" || nm == "mmioAdvance") {
        cpu.ret_stdcall(0, 3);
        return true;
    }

    // ---- MIDI stream stubs (_idi*) ----
    if (nm == "_idiStreamOpen") {
        if (cpu.arg(0)) cpu.write32(cpu.arg(0), alloc_handle());
        cpu.ret_stdcall(0, 6);
        return true;
    }
    if (nm == "_idiStreamClose" || nm == "_idiStreamStop" || nm == "_idiStreamPause" ||
        nm == "_idiStreamRestart" || nm == "_idiOutReset") {
        cpu.ret_stdcall(0, 1);
        return true;
    }
    if (nm == "_idiOutShortMsg") { cpu.ret_stdcall(0, 2); return true; }
    if (nm == "_idiStreamProperty" || nm == "_idiStreamOut" || nm == "_idiOutPrepareHeader" ||
        nm == "_idiOutUnprepareHeader" || nm == "_idiOutGetDevCapsA") {
        cpu.ret_stdcall(0, 3);
        return true;
    }

    return false;
}

} // namespace ftorig
