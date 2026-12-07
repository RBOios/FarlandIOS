#pragma once
#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace ftorig {

// Case-insensitive virtual filesystem over the original game directory
// with a separate writable save directory so original game files are never modified.
class GameVfs {
public:
    void set_roots(const std::string& game_root, const std::string& save_root);
    void set_ignore_bundled_saves(bool ignore) { ignore_bundled_saves_ = ignore; }
    bool ignore_bundled_saves() const { return ignore_bundled_saves_; }
    const std::string& game_root() const { return game_root_; }
    const std::string& save_root() const { return save_root_; }

    // Normalize Windows path (e.g. "C:\FT\DATA\RACE.DAT", ".\BMP\TITLE.BMP", "SAVE\SAVE00.DAT")
    std::string normalize_rel(const std::string& win_path) const;

    // Resolve an existing file path (checks save_root first for SAVE/, then game_root)
    std::string resolve_read_path(const std::string& win_path) const;

    // Resolve a writable path (always under save_root, creating parent dirs)
    std::string resolve_write_path(const std::string& win_path) const;

    bool read_file(const std::string& win_path, std::vector<uint8_t>& out, bool auto_szdd = false) const;
    bool write_file(const std::string& win_path, const uint8_t* data, size_t size) const;

    static std::vector<uint8_t> decompress_szdd(const std::vector<uint8_t>& src);

private:
    std::string game_root_;
    std::string save_root_;
    bool ignore_bundled_saves_ = false;
    // Lowercase relative path -> actual filesystem path
    std::unordered_map<std::string, std::string> index_;
    void rebuild_index();
};

} // namespace ftorig
