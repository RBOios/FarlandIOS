#include "pe_loader.h"
#include <algorithm>
#include <cstring>

namespace ftorig {

static inline uint16_t rd16(const uint8_t* p) {
    return uint16_t(p[0]) | (uint16_t(p[1]) << 8);
}
static inline uint32_t rd32(const uint8_t* p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

static void append_utf8(std::string& out, uint32_t cp) {
    if (cp < 0x80) {
        out.push_back(char(cp));
    } else if (cp < 0x800) {
        out.push_back(char(0xC0 | (cp >> 6)));
        out.push_back(char(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
        out.push_back(char(0xE0 | (cp >> 12)));
        out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(char(0x80 | (cp & 0x3F)));
    } else {
        out.push_back(char(0xF0 | (cp >> 18)));
        out.push_back(char(0x80 | ((cp >> 12) & 0x3F)));
        out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(char(0x80 | (cp & 0x3F)));
    }
}

std::string utf16le_to_utf8(const uint8_t* p, size_t max_bytes, size_t& consumed) {
    std::string out;
    consumed = 0;
    while (consumed + 2 <= max_bytes) {
        uint16_t ch = rd16(p + consumed);
        consumed += 2;
        if (ch == 0) break;
        append_utf8(out, ch);
    }
    return out;
}

static std::string read_sz_or_ord(const uint8_t* buf, size_t len, size_t& pos) {
    if (pos + 2 > len) return "";
    uint16_t w = rd16(buf + pos);
    if (w == 0x0000) { pos += 2; return ""; }
    if (w == 0xFFFF) {
        if (pos + 4 > len) { pos = len; return ""; }
        uint16_t ord = rd16(buf + pos + 2);
        pos += 4;
        switch (ord) {
            case 0x0080: return "BUTTON";
            case 0x0081: return "EDIT";
            case 0x0082: return "STATIC";
            case 0x0083: return "LISTBOX";
            case 0x0084: return "SCROLLBAR";
            case 0x0085: return "COMBOBOX";
            default: return "#" + std::to_string(ord);
        }
    }
    size_t used = 0;
    std::string s = utf16le_to_utf8(buf + pos, len - pos, used);
    pos += used;
    return s;
}

static DialogRes parse_dialog_res(uint16_t dlg_id, const uint8_t* buf, size_t len) {
    DialogRes d;
    d.id = dlg_id;
    if (len < 18) return d;

    bool is_ex = (rd16(buf) == 1 && rd16(buf + 2) == 0xFFFF);
    size_t pos = 0;
    uint16_t cdit = 0;

    if (is_ex) {
        if (len < 26) return d;
        // DLGTEMPLATEEX: dlgVer(2) sig(2) helpID(4) exStyle(4) style(4) cDlgItems(2) x(2) y(2) cx(2) cy(2)
        d.style = rd32(buf + 12);
        cdit = rd16(buf + 16);
        d.x = int16_t(rd16(buf + 18));
        d.y = int16_t(rd16(buf + 20));
        d.w = int16_t(rd16(buf + 22));
        d.h = int16_t(rd16(buf + 24));
        pos = 26;
        (void)read_sz_or_ord(buf, len, pos); // menu
        (void)read_sz_or_ord(buf, len, pos); // windowClass
        size_t used = 0;
        d.title = utf16le_to_utf8(buf + pos, len - pos, used);
        pos += used;
        if (d.style & 0x48u) { // DS_SETFONT | DS_SHELLFONT
            if (pos + 6 <= len) {
                pos += 6; // pointsize(2) weight(2) italic(1) charset(1)
                size_t fu = 0;
                (void)utf16le_to_utf8(buf + pos, len - pos, fu);
                pos += fu;
            }
        }
        for (uint16_t i = 0; i < cdit; ++i) {
            pos = (pos + 3) & ~size_t(3);
            if (pos + 24 > len) break;
            DialogCtrlRes c;
            // DLGITEMTEMPLATEEX: helpID(4) exStyle(4) style(4) x(2) y(2) cx(2) cy(2) id(4)
            c.style = rd32(buf + pos + 8);
            c.x = int16_t(rd16(buf + pos + 12));
            c.y = int16_t(rd16(buf + pos + 14));
            c.w = int16_t(rd16(buf + pos + 16));
            c.h = int16_t(rd16(buf + pos + 18));
            c.id = uint16_t(rd32(buf + pos + 20) & 0xFFFFu);
            pos += 24;
            c.cls = read_sz_or_ord(buf, len, pos);
            c.text = read_sz_or_ord(buf, len, pos);
            if (pos + 2 <= len) {
                uint16_t extra = rd16(buf + pos);
                pos += 2 + extra;
            }
            d.controls.push_back(std::move(c));
        }
    } else {
        // DLGTEMPLATE: style(4) exStyle(4) cdit(2) x(2) y(2) cx(2) cy(2)
        d.style = rd32(buf + 0);
        cdit = rd16(buf + 8);
        d.x = int16_t(rd16(buf + 10));
        d.y = int16_t(rd16(buf + 12));
        d.w = int16_t(rd16(buf + 14));
        d.h = int16_t(rd16(buf + 16));
        pos = 18;
        (void)read_sz_or_ord(buf, len, pos); // menu
        (void)read_sz_or_ord(buf, len, pos); // class
        size_t used = 0;
        d.title = utf16le_to_utf8(buf + pos, len - pos, used);
        pos += used;
        if (d.style & 0x40u) { // DS_SETFONT
            if (pos + 2 <= len) {
                pos += 2;
                size_t fu = 0;
                (void)utf16le_to_utf8(buf + pos, len - pos, fu);
                pos += fu;
            }
        }
        for (uint16_t i = 0; i < cdit; ++i) {
            pos = (pos + 3) & ~size_t(3);
            if (pos + 18 > len) break;
            DialogCtrlRes c;
            c.style = rd32(buf + pos + 0);
            c.x = int16_t(rd16(buf + pos + 8));
            c.y = int16_t(rd16(buf + pos + 10));
            c.w = int16_t(rd16(buf + pos + 12));
            c.h = int16_t(rd16(buf + pos + 14));
            c.id = rd16(buf + pos + 16);
            pos += 18;
            c.cls = read_sz_or_ord(buf, len, pos);
            c.text = read_sz_or_ord(buf, len, pos);
            if (pos + 2 <= len) {
                uint16_t extra = rd16(buf + pos);
                pos += 2 + extra;
            }
            d.controls.push_back(std::move(c));
        }
    }
    return d;
}

static std::vector<MenuItemRes> parse_menu_items(const uint8_t* buf, size_t len, size_t& pos) {
    std::vector<MenuItemRes> items;
    while (pos + 2 <= len) {
        uint16_t flags = rd16(buf + pos);
        pos += 2;
        MenuItemRes it;
        it.flags = flags;
        it.is_popup = (flags & 0x0010u) != 0; // MF_POPUP
        if (!it.is_popup) {
            if (pos + 2 > len) break;
            it.id = rd16(buf + pos);
            pos += 2;
        }
        size_t used = 0;
        it.text = utf16le_to_utf8(buf + pos, len - pos, used);
        pos += used;
        it.is_separator = (!it.is_popup && it.id == 0 && it.text.empty());
        if (it.is_popup) {
            it.children = parse_menu_items(buf, len, pos);
        }
        items.push_back(std::move(it));
        if (flags & 0x0080u) break; // MF_END
    }
    return items;
}

bool PeImage::load(X86Cpu& cpu, const std::vector<uint8_t>& file_bytes, uint32_t& next_stub_addr, std::string& err) {
    if (file_bytes.size() < 0x100 || file_bytes[0] != 'M' || file_bytes[1] != 'Z') {
        err = "Invalid MZ header";
        return false;
    }
    uint32_t pe_off = rd32(file_bytes.data() + 0x3C);
    if (pe_off + 24 > file_bytes.size() || std::memcmp(file_bytes.data() + pe_off, "PE\0\0", 4) != 0) {
        err = "Invalid PE signature";
        return false;
    }
    uint16_t num_sec = rd16(file_bytes.data() + pe_off + 6);
    uint16_t opt_size = rd16(file_bytes.data() + pe_off + 20);
    uint32_t opt_off = pe_off + 24;
    if (opt_off + opt_size > file_bytes.size()) {
        err = "Truncated PE optional header";
        return false;
    }

    uint32_t entry_rva = rd32(file_bytes.data() + opt_off + 16);
    image_base = rd32(file_bytes.data() + opt_off + 28);
    size_of_image = rd32(file_bytes.data() + opt_off + 56);
    uint32_t size_of_headers = rd32(file_bytes.data() + opt_off + 60);
    entry_va = image_base + entry_rva;

    if (image_base + size_of_image >= GUEST_MEM_SIZE) {
        err = "PE image exceeds guest address space";
        return false;
    }

    // Copy PE headers
    uint32_t hdr_copy = std::min<uint32_t>(size_of_headers, uint32_t(file_bytes.size()));
    std::memcpy(cpu.mem + image_base, file_bytes.data(), hdr_copy);

    // Map all sections
    uint32_t sec_off = opt_off + opt_size;
    for (uint16_t i = 0; i < num_sec; ++i) {
        uint32_t s = sec_off + i * 40u;
        uint32_t vsize = rd32(file_bytes.data() + s + 8);
        uint32_t va = rd32(file_bytes.data() + s + 12);
        uint32_t rsize = rd32(file_bytes.data() + s + 16);
        uint32_t roff = rd32(file_bytes.data() + s + 20);
        uint32_t dest = image_base + va;
        if (vsize > 0 && dest + vsize < GUEST_MEM_SIZE) {
            std::memset(cpu.mem + dest, 0, vsize);
        }
        if (rsize > 0 && roff + rsize <= file_bytes.size() && dest + rsize < GUEST_MEM_SIZE) {
            std::memcpy(cpu.mem + dest, file_bytes.data() + roff, rsize);
        }
    }

    // Heuristic: FT2 has ImageSize ~0x7a000 and entry around 0x479000 or 0x443260
    is_ft2 = (size_of_image < 0x80000u);

    // Parse & patch Import Directory (DataDirectory[1])
    uint32_t imp_rva = rd32(file_bytes.data() + opt_off + 96 + 8);
    if (imp_rva != 0) {
        uint32_t desc_va = image_base + imp_rva;
        for (;;) {
            uint32_t orig_first = cpu.read32(desc_va + 0);
            uint32_t name_rva = cpu.read32(desc_va + 12);
            uint32_t first_thunk = cpu.read32(desc_va + 16);
            if (!name_rva) break;

            std::string dll_name = cpu.read_cstr(image_base + name_rva);
            std::string dll_upper = dll_name;
            for (char& ch : dll_upper) ch = char(std::toupper(static_cast<unsigned char>(ch)));

            uint32_t lookup_va = image_base + (orig_first ? orig_first : first_thunk);
            uint32_t iat_va = image_base + first_thunk;
            for (uint32_t j = 0;; ++j) {
                uint32_t thunk = cpu.read32(lookup_va + j * 4u);
                if (thunk == 0) break;

                ImportEntry ie;
                ie.dll = dll_upper;
                ie.iat_va = iat_va + j * 4u;
                if (thunk & 0x80000000u) {
                    ie.name = "ORD:" + std::to_string(thunk & 0xFFFFu);
                } else {
                    ie.name = cpu.read_cstr(image_base + thunk + 2);
                }
                ie.stub_addr = next_stub_addr;
                next_stub_addr += 16u;

                cpu.write32(ie.iat_va, ie.stub_addr);
                imports.push_back(ie);
                stub_to_import[ie.stub_addr] = ie;
            }
            desc_va += 20u;
        }
    }

    // Parse Resource Directory (DataDirectory[2])
    uint32_t rsrc_rva = rd32(file_bytes.data() + opt_off + 96 + 16);
    uint32_t rsrc_sz = rd32(file_bytes.data() + opt_off + 96 + 20);
    if (rsrc_rva != 0 && rsrc_sz > 16) {
        const uint8_t* rsrc = cpu.mem + image_base + rsrc_rva;
        auto parse_dir = [&](uint32_t type_id, uint32_t sub_off) {
            if (sub_off + 16 > rsrc_sz) return;
            uint16_t nn2 = rd16(rsrc + sub_off + 12);
            uint16_t ni2 = rd16(rsrc + sub_off + 14);
            for (uint16_t j = 0; j < nn2 + ni2; ++j) {
                uint32_t e2 = sub_off + 16 + j * 8u;
                if (e2 + 8 > rsrc_sz) break;
                uint32_t res_id = rd32(rsrc + e2);
                uint32_t sub2 = rd32(rsrc + e2 + 4);
                if (res_id & 0x80000000u) continue;
                uint32_t data_entry_off = sub2;
                if (sub2 & 0x80000000u) {
                    uint32_t l3 = sub2 & 0x7FFFFFFFu;
                    if (l3 + 24 > rsrc_sz) continue;
                    data_entry_off = rd32(rsrc + l3 + 20);
                }
                if (data_entry_off + 16 > rsrc_sz) continue;
                uint32_t drva = rd32(rsrc + data_entry_off);
                uint32_t dsz = rd32(rsrc + data_entry_off + 4);
                if (image_base + drva + dsz >= GUEST_MEM_SIZE) continue;
                const uint8_t* dbuf = cpu.mem + image_base + drva;

                if (type_id == 4) { // MENU
                    if (dsz >= 4) {
                        uint16_t ver = rd16(dbuf);
                        uint16_t hdr_off = rd16(dbuf + 2);
                        if (ver == 0) {
                            size_t pos = 4 + hdr_off;
                            menus[uint16_t(res_id)] = parse_menu_items(dbuf, dsz, pos);
                        }
                    }
                } else if (type_id == 5) { // DIALOG
                    dialogs[uint16_t(res_id)] = parse_dialog_res(uint16_t(res_id), dbuf, dsz);
                } else if (type_id == 9) { // ACCELERATOR
                    std::vector<AccelEntry> list;
                    for (size_t p = 0; p + 8 <= dsz; p += 8) {
                        AccelEntry ae;
                        ae.fVirt = dbuf[p];
                        ae.key = rd16(dbuf + p + 2);
                        ae.cmd = rd16(dbuf + p + 4);
                        list.push_back(ae);
                        if (ae.fVirt & 0x80u) break;
                    }
                    accels[uint16_t(res_id)] = std::move(list);
                }
            }
        };

        uint16_t nn = rd16(rsrc + 12);
        uint16_t ni = rd16(rsrc + 14);
        for (uint16_t i = 0; i < nn + ni; ++i) {
            uint32_t e = 16 + i * 8u;
            if (e + 8 > rsrc_sz) break;
            uint32_t tid = rd32(rsrc + e);
            uint32_t sub = rd32(rsrc + e + 4);
            if (!(tid & 0x80000000u) && (sub & 0x80000000u)) {
                if (tid == 4 || tid == 5 || tid == 9) {
                    parse_dir(tid, sub & 0x7FFFFFFFu);
                }
            }
        }
    }

    return true;
}

} // namespace ftorig
