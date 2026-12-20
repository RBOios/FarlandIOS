// C API over Win32Env (replaces Android's jni_bridge.cpp). See include/ft_orig.h for the threading model.
#include "include/ft_orig.h"
#include "win32_env.h"
#include "ft_log.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <unordered_set>
#include <vector>

using namespace ftorig;

namespace {

std::mutex g_emu_mutex;
std::mutex g_fb_mutex;
std::mutex g_input_mutex;
std::mutex g_cb_mutex;

std::unique_ptr<Win32Env> g_emu;
uint32_t g_present_fb[SCREEN_W * SCREEN_H] = {0};
std::atomic<int> g_cursor_x{320};
std::atomic<int> g_cursor_y{240};
std::atomic<uint64_t> g_guest_cursor_seq{0};
std::atomic<int> g_unacted_allies{-1};
TacticalOverlayInfo g_tactical_info{};
std::atomic<bool> g_in_modal{false};
std::atomic<bool> g_closing{false};
std::atomic<float> g_speed_mult{1.0f};

FtOrigCallbacks g_cb{};
bool g_cb_set = false;

struct PendingInput {
    int type;   // 1=move, 2=btn, 3=key, 4=tile_step, 5=cheats, 6=cheat_action, 7=menu_cmd, 8=jump_next_ally
    int a = 0, b = 0, c = 0, d = 0;
};
std::vector<PendingInput> g_pending_inputs;

FtOrigCallbacks current_callbacks() {
    std::lock_guard<std::mutex> lk(g_cb_mutex);
    return g_cb;
}

void copy_cstr(char* dst, int cap, const std::string& s) {
    if (!dst || cap <= 0) return;
    size_t n = std::min(size_t(cap - 1), s.size());
    std::memcpy(dst, s.data(), n);
    dst[n] = 0;
}

std::string json_esc(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s) {
        if (c == '"') out += "\\\"";
        else if (c == '\\') out += "\\\\";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else if (c < 0x20) {
            char b[8];
            std::snprintf(b, sizeof(b), "\\u%04x", c);
            out += b;
        } else {
            out.push_back(char(c));
        }
    }
    return out;
}

std::string hex_encode(const std::string& raw) {
    static const char* H = "0123456789abcdef";
    std::string out;
    out.reserve(raw.size() * 2);
    for (unsigned char c : raw) {
        out.push_back(H[c >> 4]);
        out.push_back(H[c & 0xF]);
    }
    return out;
}

void serialize_menu_items(std::ostringstream& oss, const std::vector<UiMenuItem>& items) {
    oss << "[";
    for (size_t i = 0; i < items.size(); ++i) {
        if (i) oss << ",";
        const auto& it = items[i];
        bool is_cp949 = (!it.label_utf8.empty() && it.label_utf8[0] == '\x01');
        oss << "{\"id\":" << it.id
            << ",\"en\":" << (it.enabled ? "true" : "false")
            << ",\"ck\":" << (it.checked ? "true" : "false")
            << ",\"sep\":" << (it.separator ? "true" : "false");
        if (is_cp949) oss << ",\"hex\":\"" << hex_encode(it.label_utf8.substr(1)) << "\"";
        else oss << ",\"txt\":\"" << json_esc(it.label_utf8) << "\"";
        if (!it.children.empty()) {
            oss << ",\"sub\":";
            serialize_menu_items(oss, it.children);
        }
        oss << "}";
    }
    oss << "]";
}

// Owner-drawn dialog pictures (FT1 unit-list portrait / element icons) are sent once per distinct image; the Swift side
// keeps the decoded images by id for the life of the process.
static std::unordered_set<uint64_t> g_sent_dialog_images;

static std::string base64_rgb(const std::vector<uint32_t>& argb) {
    static const char* B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string raw;
    raw.reserve(argb.size() * 3);
    for (uint32_t p : argb) { raw.push_back(char(p >> 16)); raw.push_back(char(p >> 8)); raw.push_back(char(p)); }
    std::string out;
    out.reserve((raw.size() + 2) / 3 * 4);
    for (size_t i = 0; i < raw.size(); i += 3) {
        uint32_t v = uint32_t(uint8_t(raw[i])) << 16;
        if (i + 1 < raw.size()) v |= uint32_t(uint8_t(raw[i + 1])) << 8;
        if (i + 2 < raw.size()) v |= uint32_t(uint8_t(raw[i + 2]));
        out.push_back(B[(v >> 18) & 63]);
        out.push_back(B[(v >> 12) & 63]);
        out.push_back(i + 1 < raw.size() ? B[(v >> 6) & 63] : '=');
        out.push_back(i + 2 < raw.size() ? B[v & 63] : '=');
    }
    return out;
}

std::string serialize_dialog_controls(const std::vector<UiDialogControl>& ctrls) {
    std::ostringstream oss;
    oss << "[";
    for (size_t i = 0; i < ctrls.size(); ++i) {
        if (i) oss << ",";
        const auto& c = ctrls[i];
        bool is_cp949 = (!c.text_utf8.empty() && c.text_utf8[0] == '\x01');
        oss << "{\"id\":" << c.id
            << ",\"own\":" << c.owner_hwnd
            << ",\"x\":" << c.x << ",\"y\":" << c.y << ",\"w\":" << c.w << ",\"h\":" << c.h
            << ",\"cls\":\"" << json_esc(c.cls) << "\""
            << ",\"en\":" << (c.enabled ? "true" : "false")
            << ",\"ck\":" << (c.checked ? "true" : "false")
            << ",\"sel\":" << c.selected_index;
        if (c.has_range) oss << ",\"rmin\":" << c.range_min << ",\"rmax\":" << c.range_max;
        if (is_cp949) oss << ",\"hex\":\"" << hex_encode(c.text_utf8.substr(1)) << "\"";
        else oss << ",\"txt\":\"" << json_esc(c.text_utf8) << "\"";
        if (c.cls == "EXP") {
            oss << ",\"exp\":" << c.exp_current << ",\"share\":" << c.exp_added << ",\"scale\":" << c.exp_scale;
        }
        if ((c.cls == "IMAGE" || c.cls == "EXP") && c.img_w > 0 && c.img_h > 0 && c.image.size() == size_t(c.img_w) * c.img_h) {
            uint64_t h = 1469598103934665603ULL ^ (uint64_t(c.img_w) << 32 | uint32_t(c.img_h));
            for (uint32_t px : c.image) { h ^= px; h *= 1099511628211ULL; }
            char idbuf[24];
            std::snprintf(idbuf, sizeof(idbuf), "%016llx", (unsigned long long)h);
            oss << ",\"imgid\":\"" << idbuf << "\",\"iw\":" << c.img_w << ",\"ih\":" << c.img_h;
            if (g_sent_dialog_images.insert(h).second) oss << ",\"img\":\"" << base64_rgb(c.image) << "\"";
        }
        if (!c.list_items_utf8.empty()) {
            oss << ",\"items\":[";
            for (size_t k = 0; k < c.list_items_utf8.size(); ++k) {
                if (k) oss << ",";
                const auto& li = c.list_items_utf8[k];
                if (!li.empty() && li[0] == '\x01') oss << "{\"hex\":\"" << hex_encode(li.substr(1)) << "\"}";
                else oss << "{\"txt\":\"" << json_esc(li) << "\"}";
            }
            oss << "]";
        }
        oss << "}";
    }
    oss << "]";
    return oss.str();
}

void drain_pending_inputs(Win32Env& emu) {
    std::vector<PendingInput> batch;
    {
        std::lock_guard<std::mutex> ilk(g_input_mutex);
        batch.swap(g_pending_inputs);
    }
    for (const auto& pi : batch) {
        switch (pi.type) {
            case 1:
                emu.grid_cursor_active = false;   // mouse stick / touch took control
                emu.inject_mouse_move(pi.a, pi.b);
                break;
            case 2: {
                int bx = pi.c, by = pi.d;
                if (emu.grid_cursor_active && bx == emu.cursor_x && by == emu.cursor_y) {
                    // virtual pad A/B click: keep the cursor locked to the blinking yellow tile
                    emu.sync_grid_cursor_to_mouse(true);
                    bx = emu.cursor_x;
                    by = emu.cursor_y;
                } else if (bx != emu.cursor_x || by != emu.cursor_y) {
                    emu.grid_cursor_active = false;
                }
                emu.inject_mouse_button(pi.a, pi.b != 0, bx, by);
                break;
            }
            case 3: emu.inject_key(pi.a, pi.b != 0); break;
            case 4: emu.cheat_move_cursor_tile(pi.a, pi.b); break;
            case 5:
                emu.cheats.god_mode = (pi.a != 0);
                emu.cheats.one_hit_kill = (pi.b != 0);
                emu.cheats.infinite_actions = (pi.c != 0);
                emu.cheats.exp_5x = (pi.d != 0);
                break;
            case 6:
                if (pi.a == 1) emu.cheat_add_gold(999999);
                else if (pi.a == 2) emu.cheat_heal_all();
                else if (pi.a == 3) emu.cheat_level_up_all();
                else if (pi.a == 4) {
                    emu.cheat_refresh_allies();
                    emu.safe_inject_menu_command(40026, true);   // original Ctrl+Z turn refresh
                } else if (pi.a == 5) {
                    emu.safe_inject_menu_command(40020, true);   // instant stage clear
                }
                break;
            case 7: emu.safe_inject_menu_command(uint16_t(pi.a), false); break;
            case 8: emu.cheat_jump_next_unacted_ally(); break;
            case 9: emu.pan_camera_by(pi.a, pi.b); break;   // Android v1.0.11: drag-to-scroll
        }
    }
}

void sync_present_fb(Win32Env& emu) {
    std::lock_guard<std::mutex> lk(g_fb_mutex);
    std::memcpy(g_present_fb, emu.framebuffer, sizeof(g_present_fb));
    g_cursor_x.store(emu.cursor_x, std::memory_order_relaxed);
    g_cursor_y.store(emu.cursor_y, std::memory_order_relaxed);
    g_guest_cursor_seq.store(emu.guest_cursor_seq, std::memory_order_relaxed);
    g_unacted_allies.store(emu.get_unacted_ally_count(), std::memory_order_relaxed);
    g_tactical_info = emu.get_tactical_overlay_info();
}

void setup_callbacks(Win32Env& emu) {
    emu.host.rasterize_text = [](const uint8_t* cp949, size_t len, int font_px, bool bold,
                                 int& out_w, int& out_h, std::vector<uint8_t>* out_alpha) {
        FtOrigCallbacks cb = current_callbacks();
        if (!cb.rasterize_text) {
            out_w = int(len) * (font_px / 2);
            out_h = font_px;
            return;
        }
        int w = 0, h = font_px;
        cb.rasterize_text(cb.user, cp949, int(len), font_px, bold ? 1 : 0, 0, &w, &h, nullptr, 0);
        out_w = w;
        out_h = h;
        if (out_alpha && w > 0 && h > 0) {
            out_alpha->assign(size_t(w) * size_t(h), 0);
            int w2 = w, h2 = h;
            cb.rasterize_text(cb.user, cp949, int(len), font_px, bold ? 1 : 0, 1, &w2, &h2,
                              out_alpha->data(), int(out_alpha->size()));
        }
    };

    emu.host.on_play_pcm = [](int id, const uint8_t* pcm, size_t len, int rate, int ch, int bits, bool loop, int vol) {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.play_pcm) cb.play_pcm(cb.user, id, pcm, int(len), rate, ch, bits, loop ? 1 : 0, vol);
    };
    emu.host.on_stop_pcm = [](int id) {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.stop_pcm) cb.stop_pcm(cb.user, id);
    };
    emu.host.on_bgm_play = [](const std::string& rel_path, bool loop) {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.bgm_play) cb.bgm_play(cb.user, rel_path.c_str(), loop ? 1 : 0);
    };
    emu.host.on_bgm_stop = []() {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.bgm_stop) cb.bgm_stop(cb.user);
    };
    emu.host.on_bgm_volume = [](int vol) {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.bgm_volume) cb.bgm_volume(cb.user, vol);
    };

    emu.host.on_messagebox = [&emu](const std::string& title, const std::string& text, uint32_t flags) -> int {
        sync_present_fb(emu);
        FtOrigCallbacks cb = current_callbacks();
        if (!cb.message_box) return 1;
        log_line(LOG_INFO, "modal", "메시지 박스 열림 flags=0x%X 제목='%.80s' 내용='%.200s'", flags, title.c_str(), text.c_str());
        g_in_modal.store(true);
        int res = cb.message_box(cb.user, reinterpret_cast<const uint8_t*>(title.data()), int(title.size()),
                                 reinterpret_cast<const uint8_t*>(text.data()), int(text.size()), int(flags));
        g_in_modal.store(false);
        log_line(LOG_INFO, "modal", "메시지 박스 결과=%d", res);
        return res;
    };

    emu.host.on_popup_menu = [&emu](const std::vector<UiMenuItem>& items, int x, int y) -> uint32_t {
        sync_present_fb(emu);
        FtOrigCallbacks cb = current_callbacks();
        if (!cb.popup_menu) return 0;
        log_line(LOG_INFO, "modal", "팝업 메뉴 열림 항목=%zu 위치=(%d,%d)", items.size(), x, y);
        g_in_modal.store(true);
        std::ostringstream oss;
        serialize_menu_items(oss, items);
        std::string json = oss.str();
        int res = cb.popup_menu(cb.user, json.c_str(), x, y);
        g_in_modal.store(false);
        log_line(LOG_INFO, "modal", "팝업 메뉴 선택=%d", res);
        return uint32_t(res);
    };

    emu.host.on_dialog_step = [&emu](uint32_t hwnd, uint16_t dlg_id, const std::string& title,
                                     const std::vector<UiDialogControl>& ctrls) -> UiDialogAction {
        sync_present_fb(emu);
        UiDialogAction act;
        FtOrigCallbacks cb = current_callbacks();
        if (!cb.dialog_step) {
            act.type = 0;
            return act;
        }
        g_in_modal.store(true);
        std::string cjson = serialize_dialog_controls(ctrls);
        int out[4] = {0, 0, -1, int(hwnd)};
        std::vector<char> text(4096, 0);
        cb.dialog_step(cb.user, int(hwnd), int(dlg_id), reinterpret_cast<const uint8_t*>(title.data()), int(title.size()),
                       cjson.c_str(), out, text.data(), int(text.size()));
        if (out[0] != 0) log_line(LOG_INFO, "modal", "대화상자 dlg=%u hwnd=0x%X 제목='%.60s' 동작 type=%d ctrl=%d index=%d",
                                  unsigned(dlg_id), unsigned(hwnd), title.c_str(), out[0], out[1], out[2]);
        act.type = out[0];
        act.ctrl_id = uint16_t(out[1]);
        act.index = out[2];
        act.owner_hwnd = uint32_t(out[3]);
        if (text[0] != 0) act.text_utf8 = text.data();
        g_in_modal.store(false);
        return act;
    };

    emu.host.on_dialog_close = [](uint32_t hwnd) {
        FtOrigCallbacks cb = current_callbacks();
        if (cb.dialog_close) cb.dialog_close(cb.user, int(hwnd));
    };

    emu.host.on_nested_yield = [&emu]() {
        if (g_closing.load(std::memory_order_relaxed)) {
            emu.cpu.halted = true;
            emu.quit_posted = true;
            return;
        }
        float sp = g_speed_mult.load(std::memory_order_relaxed);
        emu.speed_multiplier = sp;
        sync_present_fb(emu);
        drain_pending_inputs(emu);
        // sleep scaled inversely by the speed multiplier so animations stay smooth
        int sleep_ms = std::max(1, int(14.0f / std::max(0.5f, sp)));
        std::this_thread::sleep_for(std::chrono::milliseconds(sleep_ms));
        emu.audio_clock_ms += double(sleep_ms);
    };
}

}  // namespace

extern "C" {

void ft_orig_set_callbacks(const FtOrigCallbacks* cb) {
    std::lock_guard<std::mutex> lk(g_cb_mutex);
    if (cb) {
        g_cb = *cb;
        g_cb_set = true;
    } else {
        g_cb = FtOrigCallbacks{};
        g_cb_set = false;
    }
}

void ft_orig_log_set_path(const char* path) { log_set_path(path); }

int ft_orig_load_game(const char* game_root, const char* save_root, int ft2, int voice, int hard_or_newdata, int debug_mode,
                      char* err, int err_cap) {
    g_closing.store(false, std::memory_order_relaxed);
    log_line(LOG_INFO, "load", "원본 게임 로드 시작: game_root=%s save_root=%s game=%s voice=%d hard_or_newdata=%d debug=%d",
             game_root ? game_root : "(null)", save_root ? save_root : "(null)", ft2 ? "FT2" : "FT1", voice, hard_or_newdata, debug_mode);
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    {
        std::lock_guard<std::mutex> ilk(g_input_mutex);
        g_pending_inputs.clear();
    }
    g_emu = std::make_unique<Win32Env>();
    setup_callbacks(*g_emu);
    std::string msg;
    if (!g_emu->load_game(game_root ? game_root : "", save_root ? save_root : "", ft2 != 0, voice != 0, hard_or_newdata != 0,
                          debug_mode != 0, msg)) {
        g_emu.reset();
        log_line(LOG_ERROR, "load", "원본 게임 로드 실패: %s", msg.empty() ? "load_game failed" : msg.c_str());
        copy_cstr(err, err_cap, msg.empty() ? "load_game failed" : msg);
        return 0;
    }
    log_line(LOG_INFO, "load", "원본 게임 로드 성공 (이미지 베이스=0x%08X)", g_emu->pe.image_base);
    sync_present_fb(*g_emu);
    copy_cstr(err, err_cap, "");
    return 1;
}

void ft_orig_close_game(void) {
    g_closing.store(true, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    if (g_emu) {
        log_line(LOG_INFO, "load", "원본 게임 종료: frames=%llu api_calls=%llu faulted=%d halted=%d",
                 (unsigned long long)g_emu->frame_no, (unsigned long long)g_emu->api_total, g_emu->cpu.faulted ? 1 : 0, g_emu->cpu.halted ? 1 : 0);
        if (!g_emu->missing_apis.empty()) {
            std::string m;
            for (const auto& a : g_emu->missing_apis) m += " " + a;
            log_line(LOG_WARN, "load", "이번 실행에서 미구현이라 0을 돌려준 API:%s", m.c_str());
        }
    }
    g_emu.reset();
    g_closing.store(false, std::memory_order_relaxed);
    std::lock_guard<std::mutex> flk(g_fb_mutex);
    std::memset(g_present_fb, 0, sizeof(g_present_fb));
}

int ft_orig_step_frame(double dt_ms, float speed_mult) {
    g_speed_mult.store(speed_mult, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    if (!g_emu) return 0;
    drain_pending_inputs(*g_emu);
    g_emu->speed_multiplier = speed_mult;
    auto t0 = std::chrono::steady_clock::now();
    bool alive = g_emu->step_frame(dt_ms, 3500000ULL);
    double took = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    if (took > 400.0) log_limited("slow", "frame", 20, LOG_WARN, "느린 프레임 " + std::to_string(int(took)) + "ms (EIP=" + std::to_string(g_emu->cpu.eip) + ")");
    sync_present_fb(*g_emu);
    return alive ? 1 : 0;
}

int ft_orig_blit_rgba(uint8_t* dst) {
    if (!dst) return 0;
    std::lock_guard<std::mutex> lk(g_fb_mutex);
    for (int i = 0; i < SCREEN_W * SCREEN_H; ++i) {
        uint32_t c = g_present_fb[i];
        dst[i * 4 + 0] = uint8_t((c >> 16) & 0xFF);
        dst[i * 4 + 1] = uint8_t((c >> 8) & 0xFF);
        dst[i * 4 + 2] = uint8_t(c & 0xFF);
        dst[i * 4 + 3] = 0xFF;
    }
    return 1;
}

void ft_orig_mouse_move(int x, int y) {
    g_cursor_x.store(x, std::memory_order_relaxed);
    g_cursor_y.store(y, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{1, x, y, 0, 0});
}

void ft_orig_mouse_button(int button, int down, int x, int y) {
    g_cursor_x.store(x, std::memory_order_relaxed);
    g_cursor_y.store(y, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{2, button, down ? 1 : 0, x, y});
}

void ft_orig_key(int vk, int down) {
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{3, vk, down ? 1 : 0, 0, 0});
}

void ft_orig_tile_step(int dx, int dy) {
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{4, dx, dy, 0, 0});
}

void ft_orig_menu_command(int cmd_id) {
    log_line(LOG_DEBUG, "input", "메뉴 명령 id=%d", cmd_id);
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{7, cmd_id, 0, 0, 0});
}

int ft_orig_cursor_x(void) { return g_cursor_x.load(std::memory_order_relaxed); }
int ft_orig_cursor_y(void) { return g_cursor_y.load(std::memory_order_relaxed); }
uint64_t ft_orig_guest_cursor_seq(void) { return g_guest_cursor_seq.load(std::memory_order_relaxed); }
int ft_orig_unacted_allies(void) { return g_unacted_allies.load(std::memory_order_relaxed); }

void ft_orig_jump_next_unacted_ally(void) {
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{8, 0, 0, 0, 0});
}

/// Android v1.0.11: scroll the battle camera by (dx, dy) game pixels through the native SetCameraCenter (keeps all 50 sprites in sync).
void ft_orig_pan_camera(int dx, int dy) {
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{9, dx, dy, 0, 0});
}

void ft_orig_tactical_info(int32_t* out16) {
    if (!out16) return;
    TacticalOverlayInfo info;
    {
        std::lock_guard<std::mutex> lk(g_fb_mutex);
        info = g_tactical_info;
    }
    const int32_t arr[16] = {
        info.valid, info.battle_phase, info.tile_tx, info.tile_ty,
        info.tile_sx, info.tile_sy, info.facing_cx, info.facing_cy,
        info.hover_unit_id, info.hover_team, info.hover_lv, info.hover_hp,
        info.hover_max_hp, info.hover_mp, info.hover_max_mp, info.hover_acted
    };
    std::memcpy(out16, arr, sizeof(arr));
}

int ft_orig_save_state(const char* path) {
    if (g_in_modal.load() || !path) return 0;
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    if (!g_emu) return 0;
    bool sok = g_emu->save_state(path);
    log_line(sok ? LOG_INFO : LOG_ERROR, "state", "세이브스테이트 저장 %s -> %s", path ? path : "(null)", sok ? "성공" : "실패");
    return sok ? 1 : 0;
}

int ft_orig_load_state(const char* path) {
    if (g_in_modal.load() || !path) return 0;
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    if (!g_emu) return 0;
    bool ok = g_emu->load_state(path);
    log_line(ok ? LOG_INFO : LOG_ERROR, "state", "세이브스테이트 불러오기 %s -> %s", path, ok ? "성공" : "실패");
    if (ok) {
        g_emu->pending_jump_unacted_frames = 0;
        g_emu->pending_menu_cmd = 0;
        g_emu->pending_menu_cmd_frames = 0;
        ++g_emu->guest_cursor_seq;
        sync_present_fb(*g_emu);
    }
    return ok ? 1 : 0;
}

void ft_orig_set_unit_sprite_zoom(int on) {
    g_unit_sprite_zoom.store(on != 0);
}

void ft_orig_set_cheats(int god, int one_hit_kill, int infinite_actions, int exp_5x) {
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{5, god ? 1 : 0, one_hit_kill ? 1 : 0, infinite_actions ? 1 : 0, exp_5x ? 1 : 0});
}

void ft_orig_cheat_action(int action) {
    log_line(LOG_INFO, "cheat", "치트 동작 요청 action=%d", action);
    std::lock_guard<std::mutex> lk(g_input_mutex);
    g_pending_inputs.push_back(PendingInput{6, action, 0, 0, 0});
}

int ft_orig_get_fault(char* msg, int cap) {
    if (g_in_modal.load()) return 0;
    std::lock_guard<std::mutex> lk(g_emu_mutex);
    if (!g_emu || !g_emu->cpu.faulted) return 0;
    copy_cstr(msg, cap, g_emu->cpu.fault_msg);
    return 1;
}

int ft_orig_in_modal(void) { return g_in_modal.load() ? 1 : 0; }

}  // extern "C"
