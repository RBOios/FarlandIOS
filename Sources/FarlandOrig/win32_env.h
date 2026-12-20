#pragma once
#include <atomic>
#include "pe_loader.h"
#include "vfs.h"
#include "x86_cpu.h"
#include "ft_log.h"
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace ftorig {
// Port option: draw face-less units in the unit detail picture from their own sprite pixels (ddraw_hle.cpp).
extern std::atomic<bool> g_unit_sprite_zoom;

static constexpr int SCREEN_W = 640;
static constexpr int SCREEN_H = 480;

// ---- Guest Heap Allocator ----
struct HeapBlock {
    uint32_t addr = 0;
    uint32_t size = 0;
    bool in_use = false;
};

// ---- File / MMIO Handles ----
struct OpenFile {
    std::string rel_path;
    std::vector<uint8_t> data;
    size_t pos = 0;
    bool writable = false;
    bool dirty = false;
};

// ---- DirectDraw HLE Structures ----
struct DDrawPalette {
    uint32_t com_ptr = 0;
    int32_t ref_count = 1;
    uint32_t entries[256] = {0}; // 0xAARRGGBB (alpha=0xFF)
    uint8_t raw_pe[256 * 4] = {0}; // PALETTEENTRY (r,g,b,flags)
};

struct DDrawSurface {
    uint32_t com_ptr = 0;
    int32_t ref_count = 1;
    int width = 0;
    int height = 0;
    int pitch = 0;
    int bpp = 8;
    uint32_t caps = 0;
    uint32_t pixels_va = 0; // Allocated in guest RAM!
    uint32_t palette_ptr = 0;
    uint32_t clipper_ptr = 0;
    uint32_t attached_back = 0;
    bool has_src_ckey = false;
    uint32_t src_ckey_lo = 0;
    uint32_t src_ckey_hi = 0;
    bool is_primary = false;
    bool is_backbuffer = false;
    uint32_t active_dc = 0;
};

struct DDrawClipper {
    uint32_t com_ptr = 0;
    int32_t ref_count = 1;
    uint32_t hwnd = 0;
};

// ---- DirectSound HLE Structures ----
struct DSoundBuffer {
    uint32_t com_ptr = 0;
    uint32_t data_va = 0;
    uint32_t size = 0;
    int channels = 1;
    int sample_rate = 22050;
    int bits_per_sample = 8;
    int volume_mb = 0; // DirectSound millibels (-10000..0)
    uint32_t play_pos = 0;
    double play_end_ms = 0.0;
    bool playing = false;
    bool looping = false;
    bool is_primary = false;
    bool owns_data = true;
    bool is_voice = false;
    int host_sound_id = 0;
};

// ---- GDI HLE Structures ----
struct GdiFont {
    int height = 14;
    int width = 0;
    int weight = 400;
    std::string face;
};

struct GdiDC {
    uint32_t hdc = 0;
    uint32_t surface_ptr = 0; // 0 = screen/window DC
    uint32_t hwnd = 0;
    uint32_t selected_font = 0;
    uint32_t text_color = 0x00FFFFFFu; // COLORREF 0x00BBGGRR
    uint32_t bk_color = 0x00000000u;
    int bk_mode = 1; // 1=TRANSPARENT, 2=OPAQUE
    bool capture_text = false;
    std::vector<std::pair<int, std::string>> captured_texts;
    // Owner-drawn picture capture (FT1 DLG 117 portrait / element icons): StretchBlt into this ARGB buffer.
    std::vector<uint32_t>* capture_img = nullptr;
    int cap_w = 0, cap_h = 0;
};

// ---- Window / Dialog / Menu HLE Structures ----
struct WinMsg {
    uint32_t hwnd = 0;
    uint32_t message = 0;
    uint32_t wparam = 0;
    uint32_t lparam = 0;
    uint32_t time = 0;
    int32_t pt_x = 0;
    int32_t pt_y = 0;
};

struct WinTimer {
    uint32_t hwnd = 0;
    uint32_t id = 0;
    uint32_t interval_ms = 16;
    double next_fire_ms = 0;
    uint32_t proc = 0;
};

struct WinWindow {
    uint32_t hwnd = 0;
    uint32_t parent = 0;
    uint32_t wndproc = 0;
    uint32_t dlgproc = 0;
    uint32_t style = 0;
    uint32_t ex_style = 0;
    int32_t x = 0, y = 0, w = SCREEN_W, h = SCREEN_H;
    uint32_t hmenu = 0;
    uint32_t user_data = 0;
    uint16_t ctrl_id = 0;
    uint16_t dlg_id = 0;
    int order_idx = 0;
    std::string cls;
    std::string text; // CP949 raw bytes or UTF-8 when text_is_utf8 is true
    bool text_is_utf8 = false;
    bool visible = false;
    bool enabled = true;
    bool is_dialog = false;
    bool dlg_ended = false;
    uint32_t dlg_result = 0;
    // Control-specific state
    int check_state = 0;
    std::vector<std::string> list_items; // CP949 raw bytes (or UTF-8 if list_items_utf8[i])
    std::vector<bool> list_items_utf8;
    std::vector<uint32_t> list_item_data;
    int list_cur_sel = -1;
    // UpDown / numeric spinner metadata (COMCTL32!ORD:16 CreateUpDownControl)
    bool has_updown = false;
    uint32_t ud_buddy = 0;
    int32_t ud_min = 0;
    int32_t ud_max = 99;
    int32_t ud_pos = 1;
};

struct WinMenu {
    uint32_t hmenu = 0;
    struct Item {
        uint32_t id = 0;
        uint32_t flags = 0;
        uint32_t submenu = 0;
        std::string text; // CP949 or UTF-8 (converted cleanly on UI side)
        bool text_is_utf8 = false;
        bool checked = false;
        bool disabled = false;
        bool separator = false;
    };
    std::vector<Item> items;
};

// ---- UI Request Structs (for Android / Host modal dialogs & menus) ----
struct UiMenuItem {
    uint32_t id = 0;
    std::string label_utf8;
    bool enabled = true;
    bool checked = false;
    bool separator = false;
    std::vector<UiMenuItem> children;
};

struct UiDialogControl {
    uint16_t id = 0;
    uint32_t owner_hwnd = 0;
    int x = 0, y = 0, w = 0, h = 0;
    std::string cls;      // BUTTON, STATIC, LISTBOX, EDIT, GROUPBOX, RADIO, CHECKBOX, TAB
    std::string text_utf8;
    bool enabled = true;
    bool checked = false;
    int selected_index = -1;
    bool has_range = false;
    int range_min = 0;
    int range_max = 0;
    std::vector<std::string> list_items_utf8;
    int exp_current = 0, exp_added = 0, exp_scale = 0; // FT2 DLG 162 only
    std::vector<uint32_t> image; // ARGB, cls == "IMAGE" (owner-drawn BS_OWNERDRAW picture box)
    int img_w = 0, img_h = 0;
};

struct UiDialogAction {
    int type = 0; // 0=cancel/close, 1=click_button, 2=listbox_select, 3=listbox_dblclk, 4=toggle_check, 5=set_text, 6=tab_select
    uint16_t ctrl_id = 0;
    uint32_t owner_hwnd = 0;
    int index = -1;
    std::string text_utf8;
};

// ---- Host Platform Callbacks ----
struct HostCallbacks {
    // Rasterize CP949 string into an 8-bit alpha buffer (row-major out_w * out_h).
    // If out_alpha is null, only measure text width & height.
    std::function<void(const uint8_t* cp949, size_t len, int font_px, bool bold,
                       int& out_w, int& out_h, std::vector<uint8_t>* out_alpha)> rasterize_text;

    // Audio callbacks (vol_pct: 0..100; bit 16 (0x10000) set when clip is dialogue voice!)
    std::function<void(int sound_id, const uint8_t* pcm, size_t len, int rate, int ch, int bits, bool loop, int vol_pct)> on_play_pcm;
    std::function<void(int sound_id)> on_stop_pcm;
    std::function<void(const std::string& rel_path, bool loop)> on_bgm_play;
    std::function<void()> on_bgm_stop;
    std::function<void(int vol_0_100)> on_bgm_volume;

    // Native modal UI callbacks (called from emulation thread; may block waiting for user input on Android UI thread)
    std::function<int(const std::string& title_utf8, const std::string& text_utf8, uint32_t mb_flags)> on_messagebox;
    std::function<uint32_t(const std::vector<UiMenuItem>& items, int x, int y)> on_popup_menu;
    // Interactive dialog: shows dialog with current controls; calls poll_action repeatedly until dialog ends.
    // Returns an action to deliver to DlgProc.
    std::function<UiDialogAction(uint32_t hwnd, uint16_t dlg_id, const std::string& title_utf8,
                                 const std::vector<UiDialogControl>& controls)> on_dialog_step;
    std::function<void(uint32_t hwnd)> on_dialog_close;

    // Called when guest polls PeekMessageA/Sleep inside a nested WndProc loop (e.g. battle animations,
    // minimap F3, victory-condition banner) so the host presents the frame, sleeps per speedhack, and pumps inputs!
    std::function<void()> on_nested_yield;
};

// ---- Live Tactical Overlay Snapshot (for Remaster-style Tile Cursor & Hovered Unit HUD) ----
struct TacticalOverlayInfo {
    int32_t valid = 0;         // 1 when battle map loaded & active
    int32_t battle_phase = 0;  // 0=free, 1=move/atk, 2=facing, 3=skill, 4=item, 5/6=busy
    int32_t tile_tx = -1;
    int32_t tile_ty = -1;
    int32_t tile_sx = 320;     // Exact 3D height-adjusted diamond center X (640x480)
    int32_t tile_sy = 240;     // Exact 3D height-adjusted diamond center Y (640x480)
    int32_t facing_cx = 320;   // Facing center X (unit_sx) when battle_phase == 2
    int32_t facing_cy = 240;   // Facing center Y (unit_sy - 48) when battle_phase == 2
    int32_t hover_unit_id = 0; // >0 if a live unit occupies (tile_tx, tile_ty)
    int32_t hover_team = 0;    // 0=ally, 2..6=enemy
    int32_t hover_lv = 0;
    int32_t hover_hp = 0;
    int32_t hover_max_hp = 0;
    int32_t hover_mp = 0;
    int32_t hover_max_mp = 0;
    int32_t hover_acted = 0;   // 1 if already acted
};

// ---- Cheats State (original binary memory hooks) ----
struct OrigCheatState {
    bool god_mode = false;        // Ally HP stays full / never dies
    bool one_hit_kill = false;    // Enemy HP reduced to 1 on ally turn or combat
    bool infinite_actions = false;// Clear moved/acted flags for allies
    bool exp_5x = false;          // 5x EXP multiplier
};

// ---- Complete Win32 Runtime Environment ----
class Win32Env {
public:
    X86Cpu cpu;
    PeImage pe;
    GameVfs vfs;
    HostCallbacks host;
    OrigCheatState cheats;

    // Framebuffer (640x480 ARGB/RGBA 0xAARRGGBB for Android Bitmap ARGB_8888)
    uint32_t framebuffer[SCREEN_W * SCREEN_H] = {0};
    bool fb_dirty = false;
    uint64_t present_count = 0;

    // Virtual time & Speedhack
    double virtual_ms = 1000.0;
    double audio_clock_ms = 0.0; // Unscaled 1.0x real wall-clock ms for DirectSound playback timing
    double speed_accum = 0.0;
    int idle_poll_count = 0;
    float speed_multiplier = 1.0f;
    bool paused = false;
    bool quit_posted = false;

    // Launch flags
    bool is_ft2 = false;
    std::string cmd_line;

    // Mouse & Keyboard state
    int32_t cursor_x = 320;
    int32_t cursor_y = 240;
    uint8_t key_state[256] = {0};
    bool left_btn_down = false;
    bool right_btn_down = false;

    // Guest Heap
    uint32_t heap_cursor = HEAP_BASE_ADDR;
    std::vector<HeapBlock> heap_blocks;

    // Handles & Objects
    uint32_t next_stub_addr = HLE_STUB_BASE;
    uint32_t next_com_addr = COM_AREA_BASE;
    uint32_t next_handle = 0x1000u;

    std::unordered_map<uint32_t, std::function<void(X86Cpu&)>> com_handlers;
    std::unordered_map<uint32_t, OpenFile> open_files;
    std::unordered_map<uint32_t, DDrawPalette> dd_palettes;
    std::unordered_map<uint32_t, DDrawSurface> dd_surfaces;
    std::unordered_map<uint32_t, DDrawClipper> dd_clippers;
    std::unordered_map<uint32_t, DSoundBuffer> ds_buffers;
    std::unordered_map<uint32_t, GdiFont> gdi_fonts;
    std::unordered_map<uint32_t, GdiDC> gdi_dcs;
    std::unordered_map<std::string, uint32_t> wnd_classes; // class_lower -> wndproc
    std::unordered_map<uint32_t, WinWindow> windows;
    // Copy of the window list taken right before the main window is destroyed (startup 취소 / 게임종료), so an older
    // savestate without a window section can still be loaded into a game that already closed its window.
    std::unordered_map<uint32_t, WinWindow> windows_before_quit;
    std::unordered_map<uint32_t, WinMenu> menus;
    std::unordered_map<uint32_t, std::vector<AccelEntry>> accel_tables;
    std::map<std::string, std::vector<uint8_t>> registry_kv;

    uint32_t main_hwnd = 0;
    uint32_t active_hwnd = 0;
    uint32_t active_modal_unit_dlg = 0;
    bool capturing_drawitem = false;
    std::vector<std::pair<int, std::string>> drawitem_texts;
    uint32_t primary_surface_ptr = 0;
    uint32_t ddraw_obj_ptr = 0;
    uint32_t dsound_obj_ptr = 0;
    uint32_t ddsurface_vtbl_va = 0;
    uint32_t ddpalette_vtbl_va = 0;
    uint32_t ddclipper_vtbl_va = 0;
    uint32_t dsbuffer_vtbl_va = 0;
    std::vector<uint32_t> free_dds_ptrs;
    std::vector<uint32_t> free_ddp_ptrs;
    std::vector<uint32_t> free_ddc_ptrs;
    std::vector<uint32_t> free_dsb_ptrs;
    uint32_t cmdline_va = 0;
    uint32_t env_va = 0;
    uint32_t envw_va = 0;
    int next_sound_id = 1;
    uint64_t guest_cursor_seq = 0; // Incremented whenever guest calls SetCursorPos (e.g. F8 next ally)
    int32_t last_grid_tx = -1;
    int32_t last_grid_ty = -1;
    bool grid_cursor_active = false; // True while steering with D-Pad / R1 (single source of truth!)
    int32_t last_sync_cam_x = -999999;
    int32_t last_sync_cam_y = -999999;
    int32_t last_sync_phase = -1;
    int32_t last_unacted_ally_idx = -1;
    int32_t pending_jump_unacted_frames = 0; // Deferred R1 jump after cancelling phase 1/3/4 cleanly
    int32_t pending_jump_from_tx = -1;
    int32_t pending_jump_from_ty = -1;
    uint16_t pending_menu_cmd = 0;           // Deferred WM_COMMAND after cancelling phase 1/3/4 cleanly
    int32_t pending_menu_cmd_frames = 0;
    bool pending_menu_cmd_needs_debug = false;
    int32_t restore_debug_flag_frames = 0;
    uint32_t saved_debug_flag_val = 0;
    int32_t restore_fs_flag_frames = 0;
    uint32_t saved_fs_flag_val = 0;

    // _INMM CD-DA track mapping (track index 1-based -> rel path)
    std::vector<std::string> inmm_tracks;
    int current_bgm_track = -1;
    int bgm_volume_pct = 100;
    // Last opened MMIO/file path hint for classifying dialogue voice buffers vs SFX
    std::string last_audio_path_low;
    int active_voice_sound_id = 0;
    bool bgm_playing = false;

    // Equipment/Item stat lookup table from DATA/ITEM.DAT or ITEM.NDT (CP949 item name -> "[ATK+5 ...]")
    std::unordered_map<std::string, std::string> item_stat_tags_cp949;
    void load_item_stat_tags(bool hard_or_newdata);
    std::string enrich_item_cp949(const std::string& raw_cp949) const;

    std::deque<WinMsg> msg_queue;
    std::vector<WinTimer> timers;

    // Debug / telemetry
    std::unordered_map<std::string, uint64_t> api_counts;
    std::vector<std::string> missing_apis;

    // Diagnostics (written to the session log file, see ft_log.h)
    uint64_t frame_no = 0;
    uint64_t api_total = 0;
    uint32_t stub_ring[48] = {0};
    uint32_t stub_ring_pos = 0;
    int spin_frames = 0;
    bool fault_reported = false;
    double hb_wall_last = 0;
    uint64_t hb_frames0 = 0, hb_insn0 = 0, hb_api0 = 0, hb_present0 = 0;
    int hb_stale_present = 0;
    int spin_report_count = 0;
    std::string describe_stub(uint32_t stub_addr);
    void log_report(const char* why);

    // ---- Core Lifecycle ----
    bool load_game(const std::string& game_root, const std::string& save_root,
                   bool ft2, bool voice, bool hard_or_newdata, bool debug_mode,
                   std::string& err);

    // Run one video frame worth of guest execution (returns true if still running)
    bool step_frame(double real_dt_ms, uint64_t max_insns = 4000000ULL);

    // Input injection (in 640x480 game coordinates)
    void inject_mouse_move(int x, int y);
    void inject_mouse_button(int button, bool down, int x, int y); // button: 0=left, 1=right
    void inject_key(int vk, bool down);
    void inject_menu_command(uint16_t cmd_id);

    // Framebuffer composition
    void composite_primary_to_rgba();

    // Helpers
    uint32_t guest_alloc(uint32_t size, bool zero = true);
    void guest_free(uint32_t addr);
    uint32_t alloc_com_object(const std::vector<std::function<void(X86Cpu&)>>& vtable_methods);
    uint32_t alloc_handle() { return next_handle += 4u; }

    // Subsystems (defined in win32_hle.cpp, ddraw_hle.cpp, audio_hle.cpp)
    static void dispatch_stub(X86Cpu& cpu, uint32_t stub_addr, void* user);
    void dispatch_win32(const ImportEntry& ie);
    bool dispatch_ddraw_api(const ImportEntry& ie);
    bool dispatch_audio_api(const ImportEntry& ie);

    void create_ddraw_object(uint32_t out_pp_va);
    void create_dsound_object(uint32_t out_pp_va);
    void load_inmm_ini();

    void handle_gdi_textout(uint32_t hdc, int x, int y, const uint8_t* str, int len);
    void handle_gdi_extent(uint32_t hdc, const uint8_t* str, int len, int& w, int& h);
    void handle_gdi_stretchblt(uint32_t dst_hdc, int dx, int dy, int dw, int dh,
                               uint32_t src_hdc, int sx, int sy, int sw, int sh);

    bool load_dialog_face(int id, UiDialogControl& out);
    uint32_t run_modal_dialog(uint16_t dlg_id, uint32_t parent_hwnd, uint32_t dlgproc, uint32_t lparam);
    uint32_t create_modeless_dialog(uint16_t dlg_id, uint32_t parent_hwnd, uint32_t dlgproc, uint32_t lparam);
    uint32_t find_dlg_item(uint32_t dlg_hwnd, uint16_t ctrl_id) const;
    uint32_t build_menu_from_res(const std::vector<MenuItemRes>& items);

    // Cheats & Gamepad tile bridge
    void apply_cheats_tick();
    bool apply_exe_timing_fixes(); // v1.0.22: FT.EXE Death Fault gate (see win32_hle.cpp)
    void cheat_add_gold(int amount);
    void cheat_heal_all();
    void cheat_level_up_all();
    void cheat_refresh_allies();
    int get_unacted_ally_count() const;
    TacticalOverlayInfo get_tactical_overlay_info() const;
    void cheat_jump_next_unacted_ally();
    void cheat_move_cursor_tile(int dx, int dy); // Exact height-aware 1-tile step + 4-way facing!
    void pan_camera_by(int dx, int dy); // Smooth native camera pan via SetCameraCenter (syncs all 50 sprites!)
    void safe_inject_menu_command(uint16_t cmd_id, bool needs_debug = false);
    void tick_deferred_commands();
    void sync_grid_cursor_to_mouse(bool force = false);
    void sync_grid_cursor_to_unit_ptr(uint32_t unit_va);

    // Savestate (defined in savestate.cpp)
    bool save_state(const std::string& path);
    bool load_state(const std::string& path);

    // CP949 <-> UTF-8 conversion helper
    static std::string cp949_to_utf8(const uint8_t* data, size_t len);
    static std::string utf8_to_cp949(const std::string& utf8);

    void init_default_palette(DDrawPalette& pal);

private:
    void fire_due_timers();
    void post_msg(uint32_t hwnd, uint32_t msg, uint32_t wp, uint32_t lp);
    uint8_t nearest_palette_index(const DDrawPalette& pal, uint32_t colorref);
    std::string format_win32_printf(const std::string& fmt, uint32_t args_va, bool is_va_list);
};

} // namespace ftorig
