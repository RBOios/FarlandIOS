#include "vfs.h"
#include "ft_log.h"
#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <fstream>
#include <sys/stat.h>
#ifdef __ANDROID__
#include <android/log.h>
#define VFS_LOGI(...) __android_log_print(ANDROID_LOG_INFO, "FTOrig", __VA_ARGS__)
#else
#define VFS_LOGI(...) ((void)0)
#endif

namespace ftorig {

static std::string to_lower_ascii(std::string s) {
    for (char& c : s) {
        if (c >= 'A' && c <= 'Z') c = char(c - 'A' + 'a');
    }
    return s;
}

static void mkdirs(const std::string& path) {
    if (path.empty()) return;
    std::string cur;
    for (size_t i = 0; i < path.size(); ++i) {
        cur.push_back(path[i]);
        if (path[i] == '/' && cur.size() > 1) {
            mkdir(cur.c_str(), 0755);
        }
    }
    mkdir(cur.c_str(), 0755);
}

static void scan_dir(const std::string& base, const std::string& rel_prefix,
                     std::unordered_map<std::string, std::string>& out) {
    std::string full = rel_prefix.empty() ? base : (base + "/" + rel_prefix);
    DIR* d = opendir(full.c_str());
    if (!d) return;
    struct dirent* ent;
    while ((ent = readdir(d)) != nullptr) {
        std::string name = ent->d_name;
        if (name == "." || name == "..") continue;
        std::string child_rel = rel_prefix.empty() ? name : (rel_prefix + "/" + name);
        std::string child_full = base + "/" + child_rel;
        struct stat st;
        if (stat(child_full.c_str(), &st) != 0) continue;
        if (S_ISDIR(st.st_mode)) {
            scan_dir(base, child_rel, out);
        } else {
            out[to_lower_ascii(child_rel)] = child_full;
        }
    }
    closedir(d);
}

void GameVfs::set_roots(const std::string& game_root, const std::string& save_root) {
    game_root_ = game_root;
    save_root_ = save_root;
    while (!game_root_.empty() && game_root_.back() == '/') game_root_.pop_back();
    while (!save_root_.empty() && save_root_.back() == '/') save_root_.pop_back();
    if (!save_root_.empty()) mkdirs(save_root_);
    rebuild_index();
}

void GameVfs::rebuild_index() {
    index_.clear();
    if (!game_root_.empty()) {
        scan_dir(game_root_, "", index_);
    }
    size_t wavs = 0, voices = 0;
    for (const auto& kv : index_) {
        if (kv.first.rfind("wave/", 0) == 0) ++wavs;
        if (kv.first.rfind("data/voice", 0) == 0) ++voices;
    }
    VFS_LOGI("VFS indexed %zu files (wave/=%zu, data/voice*=%zu) root=%s",
             index_.size(), wavs, voices, game_root_.c_str());
    log_line(LOG_INFO, "vfs", "게임 폴더 인덱스: %zu개 파일 (wave=%zu, voice=%zu) root=%s save_root=%s", index_.size(), wavs, voices,
             game_root_.c_str(), save_root_.c_str());
    // Save files that ship inside the game folder (size 0 = empty slot) and the ones in the writable save root.
    int shown = 0;
    for (const auto& kv : index_) {
        if (kv.first.rfind("save/", 0) != 0) continue;
        struct stat st;
        if (stat(kv.second.c_str(), &st) == 0 && st.st_size > 0 && shown++ < 40)
            log_line(LOG_INFO, "save", "게임 폴더에 들어있는 세이브: %s (%lld바이트)", kv.first.c_str(), (long long)st.st_size);
    }
    if (!save_root_.empty()) {
        std::unordered_map<std::string, std::string> sidx;
        scan_dir(save_root_, "", sidx);
        for (const auto& kv : sidx) {
            struct stat st;
            if (stat(kv.second.c_str(), &st) == 0)
                log_line(LOG_INFO, "save", "앱 저장 폴더 파일: %s (%lld바이트)", kv.first.c_str(), (long long)st.st_size);
        }
    }
}

std::string GameVfs::normalize_rel(const std::string& win_path) const {
    std::string p = win_path;
    for (char& c : p) {
        if (c == '\\') c = '/';
    }
    // Strip drive letters or synthetic C:/FT/ prefix
    if (p.size() >= 2 && p[1] == ':') p = p.substr(2);
    while (!p.empty() && p[0] == '/') p.erase(p.begin());
    std::string low = to_lower_ascii(p);
    if (low.rfind("ft/", 0) == 0) p = p.substr(3);
    while (p.rfind("./", 0) == 0) p = p.substr(2);
    while (!p.empty() && p[0] == '/') p.erase(p.begin());

    // Collapse double slashes and ".."
    std::vector<std::string> parts;
    size_t i = 0;
    while (i < p.size()) {
        size_t j = p.find('/', i);
        if (j == std::string::npos) j = p.size();
        std::string part = p.substr(i, j - i);
        if (part == "..") {
            if (!parts.empty()) parts.pop_back();
        } else if (!part.empty() && part != ".") {
            // Windows Win32 filesystem strips trailing dots and spaces from path components!
            while (!part.empty() && (part.back() == '.' || part.back() == ' ')) {
                part.pop_back();
            }
            if (!part.empty()) parts.push_back(part);
        }
        i = j + 1;
    }
    std::string res;
    for (size_t k = 0; k < parts.size(); ++k) {
        if (k) res.push_back('/');
        res += parts[k];
    }
    return res;
}

std::string GameVfs::resolve_read_path(const std::string& win_path) const {
    std::string rel = normalize_rel(win_path);
    std::string low = to_lower_ascii(rel);
    if (low.empty()) return "";

    // Check writable save_root first (for APK-created & explicitly imported user saves)
    if (!save_root_.empty()) {
        std::unordered_map<std::string, std::string> save_idx;
        scan_dir(save_root_, "", save_idx);
        auto sit = save_idx.find(low);
        if (sit != save_idx.end()) {
            if (low.rfind("save/", 0) == 0) log_limited("save", "r-app:" + low, 20, LOG_INFO, "읽기 " + low + " -> 앱 저장 폴더");
            return sit->second;
        }
    }
    if (low.rfind("save/", 0) == 0) {
        auto gi = index_.find(low);
        log_limited("save", "r-game:" + low, 20, LOG_INFO, "읽기 " + low + " -> " + (gi != index_.end() ? "게임 폴더(원본 파일)" : "없음"));
    }

    // Never fall back to pre-existing Doogie/PC bundled SAVE/* files inside game_root_ when isolated!
    if (ignore_bundled_saves_ && (low.rfind("save/", 0) == 0)) {
        return "";
    }

    auto it = index_.find(low);
    if (it != index_.end()) return it->second;

    // LZ32 fallback: if requesting foo.ext and foo.ex_ exists
    if (low.size() >= 2) {
        std::string alt = low;
        alt.back() = '_';
        auto it2 = index_.find(alt);
        if (it2 != index_.end()) return it2->second;
    }

    // Space <-> Underscore & Space-strip fallback (FT1 MAGIC.DAT lists "BREATH 1..6" while disk ships "BREATH_1..6.APD" or "BREATH1..6.APD"!)
    auto try_alt = [&](std::string alt) -> std::string {
        auto it_a = index_.find(alt);
        if (it_a != index_.end()) return it_a->second;
        if (alt.size() >= 2) {
            std::string sz = alt;
            sz.back() = '_';
            auto it_b = index_.find(sz);
            if (it_b != index_.end()) return it_b->second;
        }
        return "";
    };
    if (low.find(' ') != std::string::npos) {
        std::string alt = low;
        for (char& c : alt) if (c == ' ') c = '_';
        std::string r = try_alt(alt);
        if (!r.empty()) return r;
        std::string stripped;
        stripped.reserve(low.size());
        for (char c : low) if (c != ' ') stripped.push_back(c);
        r = try_alt(stripped);
        if (!r.empty()) return r;
    }
    if (low.find('_') != std::string::npos) {
        std::string alt = low;
        for (char& c : alt) if (c == '_') c = ' ';
        std::string r = try_alt(alt);
        if (!r.empty()) return r;
    }
    // Known 1997 TGL FT2 asset typos in shipped APDs:
    // - BREATH_4.APD (#74 바람브레스) references "Tornado.bmp" while disk ships "TORNADE.BMP" (prevents 0x0043B66E crash!)
    // - CHAR_11E.APD references "Char_11e.bmp" while disk ships "CHAR_11A.BMP"
    if (low == "sprite/tornado.bmp") {
        std::string r = try_alt("sprite/tornade.bmp");
        if (!r.empty()) return r;
    }
    if (low == "sprite/char_11e.bmp") {
        std::string r = try_alt("sprite/char_11a.bmp");
        if (!r.empty()) return r;
    }
    return "";
}

std::string GameVfs::resolve_write_path(const std::string& win_path) const {
    std::string rel = normalize_rel(win_path);
    if (rel.empty() || save_root_.empty()) return "";
    // Normalize filename uppercase/lowercase cleanly inside save_root
    std::string full = save_root_ + "/" + rel;
    if (to_lower_ascii(rel).rfind("save/", 0) == 0) log_limited("save", "w:" + rel, 20, LOG_INFO, "쓰기 " + rel + " -> " + full);
    size_t slash = full.rfind('/');
    if (slash != std::string::npos) mkdirs(full.substr(0, slash));
    return full;
}

std::vector<uint8_t> GameVfs::decompress_szdd(const std::vector<uint8_t>& src) {
    if (src.size() < 14 || src[0] != 'S' || src[1] != 'Z' || src[2] != 'D' || src[3] != 'D') {
        return src;
    }
    uint32_t exp_size = uint32_t(src[10]) | (uint32_t(src[11]) << 8) |
                        (uint32_t(src[12]) << 16) | (uint32_t(src[13]) << 24);
    std::vector<uint8_t> out;
    if (exp_size > 0 && exp_size < 32u * 1024u * 1024u) out.reserve(exp_size);

    uint8_t win[4096];
    std::memset(win, ' ', sizeof(win));
    int pos = 4096 - 16;
    size_t i = 14;
    size_t n = src.size();

    while (i < n) {
        uint8_t ctl = src[i++];
        for (int bit = 0; bit < 8 && i < n; ++bit) {
            if (ctl & (1 << bit)) {
                uint8_t c = src[i++];
                out.push_back(c);
                win[pos] = c;
                pos = (pos + 1) & 4095;
            } else {
                if (i + 1 >= n) { i = n; break; }
                uint8_t lo = src[i++];
                uint8_t hi = src[i++];
                int off = lo | ((hi & 0xF0) << 4);
                int len = (hi & 0x0F) + 3;
                for (int k = 0; k < len; ++k) {
                    uint8_t c = win[(off + k) & 4095];
                    out.push_back(c);
                    win[pos] = c;
                    pos = (pos + 1) & 4095;
                }
            }
        }
    }
    return out;
}

// Remaster town saves store the current set of accessible locations in
// the checkpoint trailer. FT2.EXE reads 15 DWORDs from its extra block
// (0x449bc8 - 0x449b70). Restore them in memory only, without touching
// the event variables controlling the shop inventory or the file on disk.
static void restore_ft2_town_access(std::vector<uint8_t>& data) {
    constexpr size_t extra = 0x1d4 + 50 * 124;
    constexpr size_t cp = extra + 180;
    constexpr size_t count = cp + 13 + 26 * 4;
    if (data.size() < count + 2 + 12 || data[4] < 1 || data[4] > 17 || data[5] ||
        std::memcmp(data.data(), "\xd4\x01\0\0", 4) ||
        data[0x26] != 0xff || data[0x27] != 0xff ||
        std::memcmp(data.data()+extra, "\xb4\0\0\0", 4) ||
        std::memcmp(data.data()+cp, "FTC1\1", 5)) return;
    const size_t tail = data.size() - 12;
    if (std::memcmp(data.data()+tail+4, "FTM2\xff\xff\xff\xff", 8)) return;
    // DataOutputStream writes the event count, UTF lengths and mask big endian.
    auto word = [&](size_t i) { return (unsigned(data[i]) << 8) | data[i+1]; };
    size_t pos = count + 2;
    for (unsigned n = word(count); n; --n) {
        if (pos + 2 > tail) return;
        pos += 2 + word(pos);
    }
    if (pos != tail || word(tail) || word(tail+2) > 0x7fff) return;
    unsigned mask = word(tail+2);
    for (unsigned i = 0; i < 15; ++i) {
        size_t field = extra + 88 + 4 * i;
        data[field] = (mask >> i) & 1;
        data[field+1] = data[field+2] = data[field+3] = 0;
    }
}

bool GameVfs::read_file(const std::string& win_path, std::vector<uint8_t>& out, bool auto_szdd) const {
    std::string p = resolve_read_path(win_path);
    if (p.empty()) return false;
    std::ifstream f(p, std::ios::binary | std::ios::ate);
    if (!f) return false;
    std::streamsize sz = f.tellg();
    if (sz < 0) return false;
    out.resize(size_t(sz));
    f.seekg(0);
    if (sz > 0 && !f.read(reinterpret_cast<char*>(out.data()), sz)) return false;
    if (auto_szdd) {
        out = decompress_szdd(out);
    }
    if (out.size() >= 6848 && out[0] == 0xd4 &&
        to_lower_ascii(normalize_rel(win_path)).rfind("save/save", 0) == 0)
        restore_ft2_town_access(out);
    // Older remaster saves carried EVENT26 variable a only in the FTC1 trailer.
    // Repair the read buffer only for a confirmed chapter 26 battle checkpoint.
    constexpr size_t checkpoint = 0x194 + 50 * 124;
    if (out.size() >= checkpoint + 131 && out[4] == 26 &&
        std::memcmp(out.data(), "\x94\x01\0\0\x1a\0", 6) == 0 && !out[8] && !out[9] &&
        std::memcmp(out.data()+checkpoint, "FTC1\0", 5) == 0 &&
        std::memcmp(out.data()+checkpoint+13, "\0\0\0\1", 4) == 0 &&
        std::memcmp(out.data()+out.size()-8, "FTM2\0\0\0\2", 8) == 0 &&
        to_lower_ascii(normalize_rel(win_path)).rfind("save/save", 0) == 0) {
        out[8] = 1;
    }
    // FT2 New Data item descriptions use a different spelling than the dialogue.
    // Both names occupy six CP949 bytes. Keep offsets and registered files intact.
    if (to_lower_ascii(normalize_rel(win_path)) == "data/itemcom.ndt") {
        static const uint8_t from[] = {0xb7,0xa1,0xb5,0xf0,0xbd,0xac};
        static const uint8_t to[] = {0xb6,0xf3,0xb5,0xf7,0xbd,0xb4};
        for (size_t i = 1024; i + 6 <= out.size(); ++i) {
            if (std::memcmp(out.data()+i, from, 6) == 0) std::memcpy(out.data()+i, to, 6);
        }
    }
    return true;
}

bool GameVfs::write_file(const std::string& win_path, const uint8_t* data, size_t size) const {
    std::string p = resolve_write_path(win_path);
    if (p.empty()) return false;
    std::ofstream f(p, std::ios::binary | std::ios::trunc);
    if (!f) return false;
    if (size > 0) f.write(reinterpret_cast<const char*>(data), std::streamsize(size));
    return bool(f);
}

} // namespace ftorig
