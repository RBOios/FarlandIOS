#pragma once
#include "x86_cpu.h"
#include <cstdint>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace ftorig {

struct ImportEntry {
    std::string dll;
    std::string name;
    uint32_t stub_addr = 0;
    uint32_t iat_va = 0;
};

struct MenuItemRes {
    uint16_t id = 0;
    uint16_t flags = 0;
    bool is_popup = false;
    bool is_separator = false;
    std::string text; // UTF-8
    std::vector<MenuItemRes> children;
};

struct DialogCtrlRes {
    uint16_t id = 0;
    uint32_t style = 0;
    int16_t x = 0, y = 0, w = 0, h = 0;
    std::string cls;   // "BUTTON", "EDIT", "STATIC", "LISTBOX", "SCROLLBAR", "COMBOBOX", or custom
    std::string text;  // UTF-8
};

struct DialogRes {
    uint16_t id = 0;
    uint32_t style = 0;
    int16_t x = 0, y = 0, w = 0, h = 0;
    std::string title; // UTF-8
    std::vector<DialogCtrlRes> controls;
};

struct AccelEntry {
    uint8_t fVirt = 0;
    uint16_t key = 0;
    uint16_t cmd = 0;
};

struct PeImage {
    uint32_t image_base = 0x00400000u;
    uint32_t size_of_image = 0;
    uint32_t entry_va = 0;
    bool is_ft2 = false;

    std::vector<ImportEntry> imports;
    std::unordered_map<uint32_t, ImportEntry> stub_to_import;

    std::map<uint16_t, std::vector<MenuItemRes>> menus;
    std::map<uint16_t, DialogRes> dialogs;
    std::map<uint16_t, std::vector<AccelEntry>> accels;

    bool load(X86Cpu& cpu, const std::vector<uint8_t>& file_bytes, uint32_t& next_stub_addr, std::string& err);
};

std::string utf16le_to_utf8(const uint8_t* p, size_t max_bytes, size_t& consumed_bytes);

} // namespace ftorig
