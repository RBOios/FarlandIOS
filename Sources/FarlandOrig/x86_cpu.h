#pragma once
#include <cstdint>
#include <cstddef>
#include <functional>
#include <string>
#include <vector>

namespace ftorig {

// Flat 64 MB guest virtual address space:
//   0x00000000 - 0x003FFFFF : Reserved / null guard
//   0x00400000 - 0x005FFFFF : PE image (FT.EXE 552KB / FT2.EXE 488KB)
//   0x00600000 - 0x007FFFFF : Guest stack (2 MB, ESP starts at 0x007FF000)
//   0x00900000 - 0x0091FFFF : Win32 / COM HLE dispatch thunks
//   0x00920000 - 0x0093FFFF : COM vtables & synthetic objects
//   0x00940000 - 0x0094FFFF : TEB (FS segment base) & PEB & cmdline/env
//   0x01000000 - 0x03EFFFFF : Guest heap (GlobalAlloc / HeapAlloc / DirectDraw surfaces)
static constexpr uint32_t GUEST_MEM_SIZE       = 64u * 1024u * 1024u;
static constexpr uint32_t STACK_TOP_ADDR       = 0x007FF000u;
static constexpr uint32_t HLE_STUB_BASE        = 0x00900000u;
static constexpr uint32_t HLE_STUB_LIMIT       = 0x00920000u;
static constexpr uint32_t CALLBACK_RET_ADDR    = 0x0091FFF0u;
static constexpr uint32_t COM_AREA_BASE        = 0x00920000u;
static constexpr uint32_t TEB_BASE_ADDR        = 0x00940000u;
static constexpr uint32_t HEAP_BASE_ADDR       = 0x01000000u;
static constexpr uint32_t HEAP_LIMIT_ADDR      = 0x03F00000u;

enum Reg32 : int {
    REG_EAX = 0, REG_ECX = 1, REG_EDX = 2, REG_EBX = 3,
    REG_ESP = 4, REG_EBP = 5, REG_ESI = 6, REG_EDI = 7
};

// EFLAGS bits
static constexpr uint32_t FLAG_CF = 0x0001u;
static constexpr uint32_t FLAG_PF = 0x0004u;
static constexpr uint32_t FLAG_AF = 0x0010u;
static constexpr uint32_t FLAG_ZF = 0x0040u;
static constexpr uint32_t FLAG_SF = 0x0080u;
static constexpr uint32_t FLAG_DF = 0x0400u;
static constexpr uint32_t FLAG_OF = 0x0800u;

struct X87State {
    double st[8] = {0};
    int top = 0;
    uint16_t cw = 0x037Fu;
    uint16_t sw = 0;

    inline double& reg(int i) { return st[(top + i) & 7]; }
    inline void push(double v) { top = (top - 1) & 7; st[top] = v; }
    inline double pop() { double v = st[top]; top = (top + 1) & 7; return v; }
};

struct X86Cpu;
using HleDispatcher = void(*)(X86Cpu& cpu, uint32_t stub_addr, void* user);

struct X86Cpu {
    uint8_t* mem = nullptr;
    uint32_t regs[8] = {0};
    uint32_t eip = 0;
    uint32_t eflags = 0x00000202u;
    uint32_t fs_base = TEB_BASE_ADDR;
    X87State fpu;

    bool halted = false;
    bool yield_requested = false;
    bool faulted = false;
    int call_depth = 0;
    std::string fault_msg;
    uint64_t insn_count = 0;
    // Diagnostics: start address of the instruction being executed + ring buffer of the last instruction starts.
    uint32_t cur_insn_eip = 0;
    uint32_t trace_eip[24] = {0};
    uint32_t trace_pos = 0;
    // Reads from the null page (addr < 0x1000) return 0 instead of aborting the game (original Windows code that
    // only works because of emulation differences); counted for the fault report.

    HleDispatcher hle_dispatch = nullptr;
    void* hle_user = nullptr;

    X86Cpu();
    ~X86Cpu();
    X86Cpu(const X86Cpu&) = delete;
    X86Cpu& operator=(const X86Cpu&) = delete;

    void reset();

    // Direct memory accessors (little-endian, unaligned-safe)
    inline bool valid_addr(uint32_t addr, uint32_t sz = 1) const {
        return addr >= 0x1000u && addr + sz <= GUEST_MEM_SIZE && addr + sz >= addr;
    }

    inline uint8_t read8(uint32_t addr) {
        if (!valid_addr(addr, 1)) { set_fault("OOB read8", addr); return 0; }
        return mem[addr];
    }
    inline uint16_t read16(uint32_t addr) {
        if (!valid_addr(addr, 2)) { set_fault("OOB read16", addr); return 0; }
        return uint16_t(mem[addr]) | (uint16_t(mem[addr + 1]) << 8);
    }
    inline uint32_t read32(uint32_t addr) {
        if (!valid_addr(addr, 4)) { set_fault("OOB read32", addr); return 0; }
        return uint32_t(mem[addr]) | (uint32_t(mem[addr + 1]) << 8) |
               (uint32_t(mem[addr + 2]) << 16) | (uint32_t(mem[addr + 3]) << 24);
    }
    inline uint64_t read64(uint32_t addr) {
        return uint64_t(read32(addr)) | (uint64_t(read32(addr + 4)) << 32);
    }

    inline void write8(uint32_t addr, uint8_t v) {
        if (!valid_addr(addr, 1)) { set_fault("OOB write8", addr); return; }
        mem[addr] = v;
    }
    inline void write16(uint32_t addr, uint16_t v) {
        if (!valid_addr(addr, 2)) { set_fault("OOB write16", addr); return; }
        mem[addr] = uint8_t(v);
        mem[addr + 1] = uint8_t(v >> 8);
    }
    inline void write32(uint32_t addr, uint32_t v) {
        if (!valid_addr(addr, 4)) { set_fault("OOB write32", addr); return; }
        mem[addr] = uint8_t(v);
        mem[addr + 1] = uint8_t(v >> 8);
        mem[addr + 2] = uint8_t(v >> 16);
        mem[addr + 3] = uint8_t(v >> 24);
    }
    inline void write64(uint32_t addr, uint64_t v) {
        write32(addr, uint32_t(v));
        write32(addr + 4, uint32_t(v >> 32));
    }

    inline void push32(uint32_t v) {
        regs[REG_ESP] -= 4;
        write32(regs[REG_ESP], v);
    }
    inline uint32_t pop32() {
        uint32_t v = read32(regs[REG_ESP]);
        regs[REG_ESP] += 4;
        return v;
    }
    inline void push16(uint16_t v) {
        regs[REG_ESP] -= 2;
        write16(regs[REG_ESP], v);
    }
    inline uint16_t pop16() {
        uint16_t v = read16(regs[REG_ESP]);
        regs[REG_ESP] += 2;
        return v;
    }

    inline uint8_t get_r8(int idx) const {
        if (idx < 4) return uint8_t(regs[idx] & 0xFFu);
        return uint8_t((regs[idx - 4] >> 8) & 0xFFu);
    }
    inline void set_r8(int idx, uint8_t v) {
        if (idx < 4) regs[idx] = (regs[idx] & ~0xFFu) | v;
        else regs[idx - 4] = (regs[idx - 4] & ~0xFF00u) | (uint32_t(v) << 8);
    }
    inline uint16_t get_r16(int idx) const { return uint16_t(regs[idx] & 0xFFFFu); }
    inline void set_r16(int idx, uint16_t v) { regs[idx] = (regs[idx] & ~0xFFFFu) | v; }

    inline std::string read_cstr(uint32_t addr, size_t max_len = 4096) {
        std::string s;
        if (!addr || !valid_addr(addr, 1)) return s;
        for (size_t i = 0; i < max_len && addr + i < GUEST_MEM_SIZE; ++i) {
            uint8_t c = mem[addr + i];
            if (c == 0) break;
            s.push_back(char(c));
        }
        return s;
    }
    inline void write_cstr(uint32_t addr, const std::string& s, size_t max_buf = 0) {
        if (!addr) return;
        size_t n = s.size();
        if (max_buf > 0 && n >= max_buf) n = max_buf - 1;
        for (size_t i = 0; i < n; ++i) write8(addr + uint32_t(i), uint8_t(s[i]));
        write8(addr + uint32_t(n), 0);
    }

    // Read stdcall argument i (0-based, ESP points to return address)
    inline uint32_t arg(int i) {
        return read32(regs[REG_ESP] + 4u + uint32_t(i) * 4u);
    }
    // Return from stdcall HLE function with n_args popped
    inline void ret_stdcall(uint32_t retval, int n_args) {
        uint32_t ret_ip = pop32();
        regs[REG_ESP] += uint32_t(n_args) * 4u;
        regs[REG_EAX] = retval;
        eip = ret_ip;
    }
    // Return from cdecl HLE function (caller cleans stack)
    inline void ret_cdecl(uint32_t retval) {
        uint32_t ret_ip = pop32();
        regs[REG_EAX] = retval;
        eip = ret_ip;
    }

    void set_fault(const char* reason, uint32_t addr);

    // Execute up to max_steps instructions; stops early if halted, faulted, or yield_requested
    uint64_t run(uint64_t max_steps);

    // Invoke a guest stdcall callback (e.g. WndProc/DlgProc) synchronously
    uint32_t call_stdcall(uint32_t func_addr, const std::vector<uint32_t>& args, uint64_t max_steps = 250000000ULL);

    // Invoke a guest cdecl helper (e.g. SetCameraCenter) preserving ALL guest registers, ESP, and EFLAGS
    uint32_t call_cdecl(uint32_t func_addr, const std::vector<uint32_t>& args, uint64_t max_steps = 500000ULL);

private:
    bool step_one();
    void exec_0f(bool op16, bool addr16, uint32_t seg_base, int rep);
    void exec_fpu(uint8_t op, bool addr16, uint32_t seg_base);
    uint32_t decode_modrm_ea(uint8_t modrm, bool addr16, uint32_t seg_base);

    // Flag helpers
    static inline bool parity8(uint8_t v) {
        v ^= v >> 4; v ^= v >> 2; v ^= v >> 1;
        return (v & 1) == 0;
    }
    inline void set_szp8(uint8_t r) {
        eflags &= ~(FLAG_ZF | FLAG_SF | FLAG_PF);
        if (r == 0) eflags |= FLAG_ZF;
        if (r & 0x80u) eflags |= FLAG_SF;
        if (parity8(r)) eflags |= FLAG_PF;
    }
    inline void set_szp16(uint16_t r) {
        eflags &= ~(FLAG_ZF | FLAG_SF | FLAG_PF);
        if (r == 0) eflags |= FLAG_ZF;
        if (r & 0x8000u) eflags |= FLAG_SF;
        if (parity8(uint8_t(r))) eflags |= FLAG_PF;
    }
    inline void set_szp32(uint32_t r) {
        eflags &= ~(FLAG_ZF | FLAG_SF | FLAG_PF);
        if (r == 0) eflags |= FLAG_ZF;
        if (r & 0x80000000u) eflags |= FLAG_SF;
        if (parity8(uint8_t(r))) eflags |= FLAG_PF;
    }
    inline bool eval_cc(int cc) const {
        bool cf = (eflags & FLAG_CF) != 0;
        bool zf = (eflags & FLAG_ZF) != 0;
        bool sf = (eflags & FLAG_SF) != 0;
        bool of = (eflags & FLAG_OF) != 0;
        bool pf = (eflags & FLAG_PF) != 0;
        switch (cc & 0xF) {
            case 0x0: return of;
            case 0x1: return !of;
            case 0x2: return cf;
            case 0x3: return !cf;
            case 0x4: return zf;
            case 0x5: return !zf;
            case 0x6: return cf || zf;
            case 0x7: return !cf && !zf;
            case 0x8: return sf;
            case 0x9: return !sf;
            case 0xA: return pf;
            case 0xB: return !pf;
            case 0xC: return sf != of;
            case 0xD: return sf == of;
            case 0xE: return zf || (sf != of);
            case 0xF: return !zf && (sf == of);
        }
        return false;
    }

    uint8_t alu8(int op, uint8_t a, uint8_t b);
    uint16_t alu16(int op, uint16_t a, uint16_t b);
    uint32_t alu32(int op, uint32_t a, uint32_t b);
    uint8_t shift8(int op, uint8_t v, uint8_t cnt);
    uint16_t shift16(int op, uint16_t v, uint8_t cnt);
    uint32_t shift32(int op, uint32_t v, uint8_t cnt);
};

} // namespace ftorig
