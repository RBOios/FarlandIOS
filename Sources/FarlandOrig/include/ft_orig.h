// Plain-C API around the original-binary player (x86 interpreter + Win32/DirectDraw/DirectSound HLE).
// This replaces the Android JNI layer (jni_bridge.cpp). Threading model is the same as on Android:
//   * one "emulation thread" calls ft_orig_step_frame() in a loop; the dialog/message-box callbacks BLOCK that thread
//     until the UI thread has an answer;
//   * any other thread may call the input / query functions (they only touch mutex-protected queues and snapshots).
#ifndef FT_ORIG_H
#define FT_ORIG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FT_ORIG_SCREEN_W 640
#define FT_ORIG_SCREEN_H 480

typedef struct FtOrigCallbacks {
    void* user;

    // CP949 text -> 8-bit alpha bitmap. Must always set *out_w / *out_h. When need_pixels != 0 and buf != NULL the callee writes
    // out_w * out_h bytes (row-major, 0..255) into buf, provided out_w * out_h <= cap.
    void (*rasterize_text)(void* user, const uint8_t* cp949, int len, int font_px, int bold, int need_pixels,
                           int* out_w, int* out_h, uint8_t* buf, int cap);

    void (*play_pcm)(void* user, int id, const uint8_t* pcm, int len, int rate, int channels, int bits, int loop, int volume);
    void (*stop_pcm)(void* user, int id);
    void (*bgm_play)(void* user, const char* rel_path, int loop);
    void (*bgm_stop)(void* user);
    void (*bgm_volume)(void* user, int volume);

    // Modal UI. Called on the emulation thread and expected to block until the user answered.
    // title / text: first byte 0x01 = CP949 payload follows, otherwise UTF-8.
    int (*message_box)(void* user, const uint8_t* title, int title_len, const uint8_t* text, int text_len, int flags);
    int (*popup_menu)(void* user, const char* menu_json, int x, int y);
    // out_action = { type, ctrl_id, index, owner_hwnd }.  type: 0 none, 1 button, 2 list select, 3 list activate,
    // 4 check/radio toggle, 6 tab select.  text_buf may receive a UTF-8 string (EDIT contents); leave it empty otherwise.
    void (*dialog_step)(void* user, int hwnd, int dlg_id, const uint8_t* title, int title_len, const char* controls_json,
                        int* out_action, char* text_buf, int text_cap);
    void (*dialog_close)(void* user, int hwnd);
} FtOrigCallbacks;

void ft_orig_set_callbacks(const FtOrigCallbacks* cb);
// Session log file written by the native player (append mode; the Swift side writes its own lines to the same file).
// Pass NULL or "" to stop logging.
void ft_orig_log_set_path(const char* path);

// Returns 1 on success. On failure returns 0 and writes a UTF-8 message into err.
int  ft_orig_load_game(const char* game_root, const char* save_root, int ft2, int voice, int hard_or_newdata, int debug_mode,
                       char* err, int err_cap);
void ft_orig_close_game(void);
// Runs one host frame. Returns 0 when the guest quit / faulted / nothing is loaded.
int  ft_orig_step_frame(double dt_ms, float speed_mult);
// Copies the last presented frame as RGBA8888 (R,G,B,A byte order), 640*480*4 bytes. Returns 1 on success.
int  ft_orig_blit_rgba(uint8_t* dst);

void ft_orig_mouse_move(int x, int y);
void ft_orig_mouse_button(int button, int down, int x, int y);
void ft_orig_key(int vk, int down);
void ft_orig_tile_step(int dx, int dy);
void ft_orig_menu_command(int cmd_id);
int  ft_orig_cursor_x(void);
int  ft_orig_cursor_y(void);
uint64_t ft_orig_guest_cursor_seq(void);
int  ft_orig_unacted_allies(void);
void ft_orig_jump_next_unacted_ally(void);
void ft_orig_pan_camera(int dx, int dy);
// out16: valid, battle_phase, tile_tx, tile_ty, tile_sx, tile_sy, facing_cx, facing_cy,
//        hover_unit_id, hover_team, hover_lv, hover_hp, hover_max_hp, hover_mp, hover_max_mp, hover_acted
void ft_orig_tactical_info(int32_t* out16);
int  ft_orig_save_state(const char* path);
int  ft_orig_load_state(const char* path);
/// Port option: draw face-less units in the unit detail picture from their own sprite pixels (call before ft_orig_load_game).
void ft_orig_set_unit_sprite_zoom(int on);
void ft_orig_set_cheats(int god, int one_hit_kill, int infinite_actions, int exp_5x);
void ft_orig_cheat_action(int action);
// Returns 1 and fills msg when the guest CPU faulted.
int  ft_orig_get_fault(char* msg, int cap);
// 1 while a modal callback is blocking the emulation thread.
int  ft_orig_in_modal(void);

#ifdef __cplusplus
}
#endif
#endif
