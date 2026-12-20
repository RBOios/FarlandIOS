#include "x86_cpu.h"
#include "ft_log.h"
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace ftorig {

X86Cpu::X86Cpu() {
    mem = static_cast<uint8_t*>(std::calloc(1, GUEST_MEM_SIZE));
    reset();
}

X86Cpu::~X86Cpu() {
    std::free(mem);
    mem = nullptr;
}

void X86Cpu::reset() {
    if (mem) std::memset(mem, 0, GUEST_MEM_SIZE);
    std::memset(regs, 0, sizeof(regs));
    regs[REG_ESP] = STACK_TOP_ADDR;
    eip = 0;
    eflags = 0x00000202u;
    fs_base = TEB_BASE_ADDR;
    fpu = X87State{};
    halted = false;
    yield_requested = false;
    faulted = false;
    fault_msg.clear();
    insn_count = 0;
    // Initialize TEB self-pointer and empty SEH chain
    if (mem) {
        write32(TEB_BASE_ADDR + 0x00, 0xFFFFFFFFu); // SEH list end
        write32(TEB_BASE_ADDR + 0x04, STACK_TOP_ADDR);
        write32(TEB_BASE_ADDR + 0x08, 0x00600000u);
        write32(TEB_BASE_ADDR + 0x18, TEB_BASE_ADDR); // NtTib.Self
        write32(TEB_BASE_ADDR + 0x20, 1000u);         // PID
        write32(TEB_BASE_ADDR + 0x24, 1001u);         // TID
    }
}

void X86Cpu::set_fault(const char* reason, uint32_t addr) {
    if (faulted) return;
    faulted = true;
    char buf[256];
    std::snprintf(buf, sizeof(buf), "%s @ addr=0x%08X (EIP=0x%08X ESP=0x%08X EAX=0x%08X)",
                  reason, addr, eip, regs[REG_ESP], regs[REG_EAX]);
    fault_msg = buf;
    // Extra diagnostics: instruction start, its bytes, registers and the last executed instruction starts.
    char ex[512];
    int n = std::snprintf(ex, sizeof(ex), "\ninsn=0x%08X bytes=", cur_insn_eip);
    for (int i = 0; i < 8 && n < 200; ++i) {
        uint32_t a = cur_insn_eip + uint32_t(i);
        n += std::snprintf(ex + n, sizeof(ex) - size_t(n), "%02X ", (a >= 0x1000u && a < GUEST_MEM_SIZE && mem) ? mem[a] : 0);
    }
    n += std::snprintf(ex + n, sizeof(ex) - size_t(n), "\nEBX=%08X ECX=%08X EDX=%08X ESI=%08X EDI=%08X EBP=%08X",
                       regs[REG_EBX], regs[REG_ECX], regs[REG_EDX], regs[REG_ESI], regs[REG_EDI], regs[REG_EBP]);
    n += std::snprintf(ex + n, sizeof(ex) - size_t(n), "\ntrace:");
    for (uint32_t i = 0; i < 24 && n < 480; ++i) {
        uint32_t v = trace_eip[(trace_pos + i) % 24];
        if (v) n += std::snprintf(ex + n, sizeof(ex) - size_t(n), " %X", v);
    }
    fault_msg += ex;
}

uint8_t X86Cpu::alu8(int op, uint8_t a, uint8_t b) {
    uint32_t res = 0;
    uint32_t cf = (eflags & FLAG_CF) ? 1u : 0u;
    switch (op & 7) {
        case 0: // ADD
            res = uint32_t(a) + uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFu) eflags |= FLAG_CF;
            if (((a ^ res) & (b ^ res) & 0x80u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp8(uint8_t(res));
            return uint8_t(res);
        case 1: // OR
            res = uint32_t(a) | uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp8(uint8_t(res));
            return uint8_t(res);
        case 2: // ADC
            res = uint32_t(a) + uint32_t(b) + cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFu) eflags |= FLAG_CF;
            if (((a ^ res) & (b ^ res) & 0x80u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp8(uint8_t(res));
            return uint8_t(res);
        case 3: // SBB
            res = uint32_t(a) - uint32_t(b) - cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (uint32_t(a) < uint32_t(b) + cf) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ res) & 0x80u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp8(uint8_t(res));
            return uint8_t(res);
        case 4: // AND
            res = uint32_t(a) & uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp8(uint8_t(res));
            return uint8_t(res);
        case 5: // SUB
        case 7: // CMP
            res = uint32_t(a) - uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (a < b) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ res) & 0x80u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp8(uint8_t(res));
            return (op == 7) ? a : uint8_t(res);
        case 6: // XOR
            res = uint32_t(a) ^ uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp8(uint8_t(res));
            return uint8_t(res);
    }
    return a;
}

uint16_t X86Cpu::alu16(int op, uint16_t a, uint16_t b) {
    uint32_t res = 0;
    uint32_t cf = (eflags & FLAG_CF) ? 1u : 0u;
    switch (op & 7) {
        case 0: // ADD
            res = uint32_t(a) + uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFFFu) eflags |= FLAG_CF;
            if (((a ^ res) & (b ^ res) & 0x8000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp16(uint16_t(res));
            return uint16_t(res);
        case 1: // OR
            res = uint32_t(a) | uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp16(uint16_t(res));
            return uint16_t(res);
        case 2: // ADC
            res = uint32_t(a) + uint32_t(b) + cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFFFu) eflags |= FLAG_CF;
            if (((a ^ res) & (b ^ res) & 0x8000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp16(uint16_t(res));
            return uint16_t(res);
        case 3: // SBB
            res = uint32_t(a) - uint32_t(b) - cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (uint32_t(a) < uint32_t(b) + cf) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ res) & 0x8000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp16(uint16_t(res));
            return uint16_t(res);
        case 4: // AND
            res = uint32_t(a) & uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp16(uint16_t(res));
            return uint16_t(res);
        case 5: // SUB
        case 7: // CMP
            res = uint32_t(a) - uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (a < b) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ res) & 0x8000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ res) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp16(uint16_t(res));
            return (op == 7) ? a : uint16_t(res);
        case 6: // XOR
            res = uint32_t(a) ^ uint32_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp16(uint16_t(res));
            return uint16_t(res);
    }
    return a;
}

uint32_t X86Cpu::alu32(int op, uint32_t a, uint32_t b) {
    uint64_t res = 0;
    uint64_t cf = (eflags & FLAG_CF) ? 1ULL : 0ULL;
    switch (op & 7) {
        case 0: // ADD
            res = uint64_t(a) + uint64_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFFFFFFFULL) eflags |= FLAG_CF;
            if (((a ^ uint32_t(res)) & (b ^ uint32_t(res)) & 0x80000000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ uint32_t(res)) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp32(uint32_t(res));
            return uint32_t(res);
        case 1: // OR
            res = uint64_t(a | b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp32(uint32_t(res));
            return uint32_t(res);
        case 2: // ADC
            res = uint64_t(a) + uint64_t(b) + cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (res > 0xFFFFFFFFULL) eflags |= FLAG_CF;
            if (((a ^ uint32_t(res)) & (b ^ uint32_t(res)) & 0x80000000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ uint32_t(res)) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp32(uint32_t(res));
            return uint32_t(res);
        case 3: // SBB
            res = uint64_t(a) - uint64_t(b) - cf;
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (uint64_t(a) < uint64_t(b) + cf) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ uint32_t(res)) & 0x80000000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ uint32_t(res)) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp32(uint32_t(res));
            return uint32_t(res);
        case 4: // AND
            res = uint64_t(a & b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp32(uint32_t(res));
            return uint32_t(res);
        case 5: // SUB
        case 7: // CMP
            res = uint64_t(a) - uint64_t(b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            if (a < b) eflags |= FLAG_CF;
            if (((a ^ b) & (a ^ uint32_t(res)) & 0x80000000u) != 0) eflags |= FLAG_OF;
            if (((a ^ b ^ uint32_t(res)) & 0x10u) != 0) eflags |= FLAG_AF;
            set_szp32(uint32_t(res));
            return (op == 7) ? a : uint32_t(res);
        case 6: // XOR
            res = uint64_t(a ^ b);
            eflags &= ~(FLAG_CF | FLAG_OF | FLAG_AF);
            set_szp32(uint32_t(res));
            return uint32_t(res);
    }
    return a;
}

uint8_t X86Cpu::shift8(int op, uint8_t v, uint8_t cnt) {
    cnt &= 31;
    if (cnt == 0) return v;
    uint8_t r = v;
    bool cf = (eflags & FLAG_CF) != 0;
    bool of = false;
    switch (op & 7) {
        case 0: { // ROL
            uint8_t c = cnt & 7;
            r = c ? uint8_t((v << c) | (v >> (8 - c))) : v;
            cf = (r & 1) != 0;
            of = ((r >> 7) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 1: { // ROR
            uint8_t c = cnt & 7;
            r = c ? uint8_t((v >> c) | (v << (8 - c))) : v;
            cf = (r & 0x80) != 0;
            of = (((r >> 7) ^ (r >> 6)) & 1) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 2: { // RCL
            for (int i = 0; i < (cnt % 9); ++i) {
                bool ncf = (r & 0x80) != 0;
                r = uint8_t((r << 1) | (cf ? 1 : 0));
                cf = ncf;
            }
            of = ((r >> 7) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 3: { // RCR
            of = (((r >> 7) ^ (cf ? 1 : 0)) & 1) != 0;
            for (int i = 0; i < (cnt % 9); ++i) {
                bool ncf = (r & 1) != 0;
                r = uint8_t((r >> 1) | (cf ? 0x80 : 0));
                cf = ncf;
            }
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 4: // SHL
        case 6:
            cf = (cnt <= 8) ? (((v >> (8 - cnt)) & 1) != 0) : false;
            r = (cnt < 8) ? uint8_t(v << cnt) : 0;
            of = ((r >> 7) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp8(r);
            return r;
        case 5: // SHR
            cf = (cnt <= 8) ? (((v >> (cnt - 1)) & 1) != 0) : false;
            of = (v & 0x80) != 0;
            r = (cnt < 8) ? uint8_t(v >> cnt) : 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp8(r);
            return r;
        case 7: // SAR
            cf = (cnt < 8) ? ((((int8_t)v >> (cnt - 1)) & 1) != 0) : ((v & 0x80) != 0);
            r = (cnt < 8) ? uint8_t((int8_t)v >> cnt) : uint8_t((v & 0x80) ? 0xFF : 0);
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0);
            set_szp8(r);
            return r;
    }
    return v;
}

uint16_t X86Cpu::shift16(int op, uint16_t v, uint8_t cnt) {
    cnt &= 31;
    if (cnt == 0) return v;
    uint16_t r = v;
    bool cf = (eflags & FLAG_CF) != 0;
    bool of = false;
    switch (op & 7) {
        case 0: {
            uint8_t c = cnt & 15;
            r = c ? uint16_t((v << c) | (v >> (16 - c))) : v;
            cf = (r & 1) != 0;
            of = ((r >> 15) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 1: {
            uint8_t c = cnt & 15;
            r = c ? uint16_t((v >> c) | (v << (16 - c))) : v;
            cf = (r & 0x8000) != 0;
            of = (((r >> 15) ^ (r >> 14)) & 1) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 2: {
            for (int i = 0; i < (cnt % 17); ++i) {
                bool ncf = (r & 0x8000) != 0;
                r = uint16_t((r << 1) | (cf ? 1 : 0));
                cf = ncf;
            }
            of = ((r >> 15) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 3: {
            of = (((r >> 15) ^ (cf ? 1 : 0)) & 1) != 0;
            for (int i = 0; i < (cnt % 17); ++i) {
                bool ncf = (r & 1) != 0;
                r = uint16_t((r >> 1) | (cf ? 0x8000 : 0));
                cf = ncf;
            }
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        }
        case 4:
        case 6:
            cf = (cnt <= 16) ? (((v >> (16 - cnt)) & 1) != 0) : false;
            r = (cnt < 16) ? uint16_t(v << cnt) : 0;
            of = ((r >> 15) ^ (cf ? 1 : 0)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp16(r);
            return r;
        case 5:
            cf = (cnt <= 16) ? (((v >> (cnt - 1)) & 1) != 0) : false;
            of = (v & 0x8000) != 0;
            r = (cnt < 16) ? uint16_t(v >> cnt) : 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp16(r);
            return r;
        case 7:
            cf = (cnt < 16) ? ((((int16_t)v >> (cnt - 1)) & 1) != 0) : ((v & 0x8000) != 0);
            r = (cnt < 16) ? uint16_t((int16_t)v >> cnt) : uint16_t((v & 0x8000) ? 0xFFFF : 0);
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0);
            set_szp16(r);
            return r;
    }
    return v;
}

uint32_t X86Cpu::shift32(int op, uint32_t v, uint8_t cnt) {
    cnt &= 31;
    if (cnt == 0) return v;
    uint32_t r = v;
    bool cf = (eflags & FLAG_CF) != 0;
    bool of = false;
    switch (op & 7) {
        case 0:
            r = (v << cnt) | (v >> (32 - cnt));
            cf = (r & 1u) != 0;
            of = ((r >> 31) ^ (cf ? 1u : 0u)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        case 1:
            r = (v >> cnt) | (v << (32 - cnt));
            cf = (r & 0x80000000u) != 0;
            of = (((r >> 31) ^ (r >> 30)) & 1u) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        case 2:
            for (int i = 0; i < cnt; ++i) {
                bool ncf = (r & 0x80000000u) != 0;
                r = (r << 1) | (cf ? 1u : 0u);
                cf = ncf;
            }
            of = ((r >> 31) ^ (cf ? 1u : 0u)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        case 3:
            of = (((r >> 31) ^ (cf ? 1u : 0u)) & 1u) != 0;
            for (int i = 0; i < cnt; ++i) {
                bool ncf = (r & 1u) != 0;
                r = (r >> 1) | (cf ? 0x80000000u : 0u);
                cf = ncf;
            }
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            return r;
        case 4:
        case 6:
            cf = ((v >> (32 - cnt)) & 1u) != 0;
            r = v << cnt;
            of = ((r >> 31) ^ (cf ? 1u : 0u)) != 0;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp32(r);
            return r;
        case 5:
            cf = ((v >> (cnt - 1)) & 1u) != 0;
            of = (v & 0x80000000u) != 0;
            r = v >> cnt;
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0) | (of ? FLAG_OF : 0);
            set_szp32(r);
            return r;
        case 7:
            cf = ((((int32_t)v >> (cnt - 1)) & 1) != 0);
            r = uint32_t((int32_t)v >> cnt);
            eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (cf ? FLAG_CF : 0);
            set_szp32(r);
            return r;
    }
    return v;
}

uint32_t X86Cpu::decode_modrm_ea(uint8_t modrm, bool addr16, uint32_t seg_base) {
    uint8_t mod = modrm >> 6;
    uint8_t rm = modrm & 7;
    if (addr16) {
        uint16_t ea = 0;
        switch (rm) {
            case 0: ea = uint16_t(regs[REG_EBX] + regs[REG_ESI]); break;
            case 1: ea = uint16_t(regs[REG_EBX] + regs[REG_EDI]); break;
            case 2: ea = uint16_t(regs[REG_EBP] + regs[REG_ESI]); break;
            case 3: ea = uint16_t(regs[REG_EBP] + regs[REG_EDI]); break;
            case 4: ea = uint16_t(regs[REG_ESI]); break;
            case 5: ea = uint16_t(regs[REG_EDI]); break;
            case 6: ea = (mod == 0) ? (eip += 2, read16(eip - 2)) : uint16_t(regs[REG_EBP]); break;
            case 7: ea = uint16_t(regs[REG_EBX]); break;
        }
        if (mod == 1) { int8_t d = int8_t(read8(eip++)); ea = uint16_t(ea + d); }
        else if (mod == 2) { int16_t d = int16_t(read16(eip)); eip += 2; ea = uint16_t(ea + d); }
        return seg_base + ea;
    }
    uint32_t ea = 0;
    if (rm == 4) {
        uint8_t sib = read8(eip++);
        uint8_t scale = sib >> 6;
        uint8_t index = (sib >> 3) & 7;
        uint8_t base = sib & 7;
        if (base == 5 && mod == 0) {
            ea = read32(eip); eip += 4;
        } else {
            ea = regs[base];
        }
        if (index != 4) {
            ea += regs[index] << scale;
        }
    } else if (rm == 5 && mod == 0) {
        ea = read32(eip); eip += 4;
        return seg_base + ea;
    } else {
        ea = regs[rm];
    }
    if (mod == 1) {
        int8_t d = int8_t(read8(eip++));
        ea += uint32_t(int32_t(d));
    } else if (mod == 2) {
        int32_t d = int32_t(read32(eip)); eip += 4;
        ea += uint32_t(d);
    }
    return seg_base + ea;
}

void X86Cpu::exec_0f(bool op16, bool /*addr16*/, uint32_t seg_base, int /*rep*/) {
    uint8_t op2 = read8(eip++);
    // 0F 80..8F: Jcc rel16/rel32
    if ((op2 & 0xF0) == 0x80) {
        int32_t rel = op16 ? int32_t(int16_t(read16(eip))) : int32_t(read32(eip));
        eip += op16 ? 2 : 4;
        if (eval_cc(op2 & 0xF)) eip += uint32_t(rel);
        return;
    }
    // 0F 90..9F: SETcc r/m8
    if ((op2 & 0xF0) == 0x90) {
        uint8_t m = read8(eip++);
        uint8_t val = eval_cc(op2 & 0xF) ? 1 : 0;
        if ((m >> 6) == 3) set_r8(m & 7, val);
        else write8(decode_modrm_ea(m, false, seg_base), val);
        return;
    }
    // 0F 40..4F: CMOVcc r, r/m
    if ((op2 & 0xF0) == 0x40) {
        uint8_t m = read8(eip++);
        int reg = (m >> 3) & 7;
        uint32_t src = 0;
        if ((m >> 6) == 3) src = op16 ? get_r16(m & 7) : regs[m & 7];
        else { uint32_t ea = decode_modrm_ea(m, false, seg_base); src = op16 ? read16(ea) : read32(ea); }
        if (eval_cc(op2 & 0xF)) {
            if (op16) set_r16(reg, uint16_t(src)); else regs[reg] = src;
        }
        return;
    }
    // 0F C8..CF: BSWAP r32
    if ((op2 & 0xF8) == 0xC8) {
        int r = op2 & 7;
        uint32_t v = regs[r];
        regs[r] = ((v & 0xFFu) << 24) | ((v & 0xFF00u) << 8) | ((v >> 8) & 0xFF00u) | ((v >> 24) & 0xFFu);
        return;
    }
    switch (op2) {
        case 0x31: { // RDTSC
            uint64_t t = insn_count * 4ULL;
            regs[REG_EAX] = uint32_t(t);
            regs[REG_EDX] = uint32_t(t >> 32);
            return;
        }
        case 0xA0: push32(0); return; // PUSH FS
        case 0xA1: pop32(); return;   // POP FS
        case 0xA2: { // CPUID (Pentium-like)
            if (regs[REG_EAX] == 0) {
                regs[REG_EAX] = 1; regs[REG_EBX] = 0x756e6547u; regs[REG_EDX] = 0x49656e69u; regs[REG_ECX] = 0x6c65746eu;
            } else {
                regs[REG_EAX] = 0x0000052Bu; regs[REG_EBX] = 0; regs[REG_ECX] = 0; regs[REG_EDX] = 0x00000001u;
            }
            return;
        }
        case 0xA3: case 0xAB: case 0xB3: case 0xBB: { // BT / BTS / BTR / BTC r/m, r
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            int32_t bit = op16 ? int16_t(get_r16(reg)) : int32_t(regs[reg]);
            if ((m >> 6) == 3) {
                uint32_t b = uint32_t(bit) & (op16 ? 15u : 31u);
                uint32_t val = op16 ? get_r16(m & 7) : regs[m & 7];
                if ((val >> b) & 1u) eflags |= FLAG_CF; else eflags &= ~FLAG_CF;
                if (op2 == 0xAB) val |= (1u << b);
                else if (op2 == 0xB3) val &= ~(1u << b);
                else if (op2 == 0xBB) val ^= (1u << b);
                if (op16) set_r16(m & 7, uint16_t(val)); else regs[m & 7] = val;
            } else {
                uint32_t ea = decode_modrm_ea(m, false, seg_base);
                int32_t byte_off = (bit >= 0) ? (bit >> 3) : -(((-bit) + 7) >> 3);
                uint8_t b = uint8_t(bit - byte_off * 8);
                uint8_t val = read8(ea + uint32_t(byte_off));
                if ((val >> b) & 1u) eflags |= FLAG_CF; else eflags &= ~FLAG_CF;
                if (op2 == 0xAB) val |= uint8_t(1u << b);
                else if (op2 == 0xB3) val &= uint8_t(~(1u << b));
                else if (op2 == 0xBB) val ^= uint8_t(1u << b);
                if (op2 != 0xA3) write8(ea + uint32_t(byte_off), val);
            }
            return;
        }
        case 0xBA: { // BT/BTS/BTR/BTC r/m, imm8
            uint8_t m = read8(eip++);
            int sub = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
            uint8_t imm = read8(eip++);
            uint32_t b = imm & (op16 ? 15u : 31u);
            uint32_t val = ((m >> 6) == 3) ? (op16 ? get_r16(m & 7) : regs[m & 7]) : (op16 ? read16(ea) : read32(ea));
            if ((val >> b) & 1u) eflags |= FLAG_CF; else eflags &= ~FLAG_CF;
            if (sub == 5) val |= (1u << b);
            else if (sub == 6) val &= ~(1u << b);
            else if (sub == 7) val ^= (1u << b);
            if (sub != 4) {
                if ((m >> 6) == 3) { if (op16) set_r16(m & 7, uint16_t(val)); else regs[m & 7] = val; }
                else { if (op16) write16(ea, uint16_t(val)); else write32(ea, val); }
            }
            return;
        }
        case 0xA4: case 0xA5: case 0xAC: case 0xAD: { // SHLD / SHRD
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            bool is_right = (op2 == 0xAC || op2 == 0xAD);
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
            uint8_t cnt = (op2 == 0xA4 || op2 == 0xAC) ? read8(eip++) : uint8_t(regs[REG_ECX]);
            cnt &= 31;
            if (cnt == 0) return;
            if (op16) {
                uint16_t dst = ((m >> 6) == 3) ? get_r16(m & 7) : read16(ea);
                uint16_t src = get_r16(reg);
                uint32_t comb = is_right ? (uint32_t(src) << 16 | dst) : (uint32_t(dst) << 16 | src);
                uint16_t res = is_right ? uint16_t(comb >> cnt) : uint16_t((comb << cnt) >> 16);
                bool cf = is_right ? (((comb >> (cnt - 1)) & 1u) != 0) : (((comb >> (32 - cnt)) & 1u) != 0);
                eflags = (eflags & ~FLAG_CF) | (cf ? FLAG_CF : 0);
                set_szp16(res);
                if ((m >> 6) == 3) set_r16(m & 7, res); else write16(ea, res);
            } else {
                uint32_t dst = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                uint32_t src = regs[reg];
                uint64_t comb = is_right ? ((uint64_t(src) << 32) | dst) : ((uint64_t(dst) << 32) | src);
                uint32_t res = is_right ? uint32_t(comb >> cnt) : uint32_t((comb << cnt) >> 32);
                bool cf = is_right ? (((comb >> (cnt - 1)) & 1ULL) != 0) : (((comb >> (64 - cnt)) & 1ULL) != 0);
                eflags = (eflags & ~FLAG_CF) | (cf ? FLAG_CF : 0);
                set_szp32(res);
                if ((m >> 6) == 3) regs[m & 7] = res; else write32(ea, res);
            }
            return;
        }
        case 0xAF: { // IMUL r, r/m
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                int16_t a = int16_t(get_r16(reg));
                int16_t b = ((m >> 6) == 3) ? int16_t(get_r16(m & 7)) : int16_t(read16(decode_modrm_ea(m, false, seg_base)));
                int32_t res = int32_t(a) * int32_t(b);
                set_r16(reg, uint16_t(res));
                bool ov = (res != int32_t(int16_t(res)));
                eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
            } else {
                int32_t a = int32_t(regs[reg]);
                int32_t b = ((m >> 6) == 3) ? int32_t(regs[m & 7]) : int32_t(read32(decode_modrm_ea(m, false, seg_base)));
                int64_t res = int64_t(a) * int64_t(b);
                regs[reg] = uint32_t(res);
                bool ov = (res != int64_t(int32_t(res)));
                eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
            }
            return;
        }
        case 0xB6: { // MOVZX r16/32, r/m8
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            uint8_t v = ((m >> 6) == 3) ? get_r8(m & 7) : read8(decode_modrm_ea(m, false, seg_base));
            if (op16) set_r16(reg, uint16_t(v)); else regs[reg] = uint32_t(v);
            return;
        }
        case 0xB7: { // MOVZX r32, r/m16
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            uint16_t v = ((m >> 6) == 3) ? get_r16(m & 7) : read16(decode_modrm_ea(m, false, seg_base));
            if (op16) set_r16(reg, v); else regs[reg] = uint32_t(v);
            return;
        }
        case 0xBE: { // MOVSX r16/32, r/m8
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            int8_t v = int8_t(((m >> 6) == 3) ? get_r8(m & 7) : read8(decode_modrm_ea(m, false, seg_base)));
            if (op16) set_r16(reg, uint16_t(int16_t(v))); else regs[reg] = uint32_t(int32_t(v));
            return;
        }
        case 0xBF: { // MOVSX r32, r/m16
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            int16_t v = int16_t(((m >> 6) == 3) ? get_r16(m & 7) : read16(decode_modrm_ea(m, false, seg_base)));
            if (op16) set_r16(reg, uint16_t(v)); else regs[reg] = uint32_t(int32_t(v));
            return;
        }
        case 0xBC: case 0xBD: { // BSF / BSR
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            uint32_t v = ((m >> 6) == 3) ? (op16 ? get_r16(m & 7) : regs[m & 7]) : (op16 ? read16(decode_modrm_ea(m, false, seg_base)) : read32(decode_modrm_ea(m, false, seg_base)));
            if (v == 0) {
                eflags |= FLAG_ZF;
            } else {
                eflags &= ~FLAG_ZF;
                uint32_t idx = (op2 == 0xBC) ? uint32_t(__builtin_ctz(v)) : uint32_t(31 - __builtin_clz(v));
                if (op16) set_r16(reg, uint16_t(idx)); else regs[reg] = idx;
            }
            return;
        }
        case 0xC0: case 0xC1: { // XADD
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op2 == 0xC0) {
                uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
                uint8_t dst = ((m >> 6) == 3) ? get_r8(m & 7) : read8(ea);
                uint8_t src = get_r8(reg);
                uint8_t sum = alu8(0, dst, src);
                set_r8(reg, dst);
                if ((m >> 6) == 3) set_r8(m & 7, sum); else write8(ea, sum);
            } else {
                uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
                uint32_t dst = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                uint32_t src = regs[reg];
                uint32_t sum = alu32(0, dst, src);
                regs[reg] = dst;
                if ((m >> 6) == 3) regs[m & 7] = sum; else write32(ea, sum);
            }
            return;
        }
        case 0xB0: case 0xB1: { // CMPXCHG
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op2 == 0xB0) {
                uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
                uint8_t dst = ((m >> 6) == 3) ? get_r8(m & 7) : read8(ea);
                alu8(7, get_r8(0), dst);
                if (eflags & FLAG_ZF) {
                    if ((m >> 6) == 3) set_r8(m & 7, get_r8(reg)); else write8(ea, get_r8(reg));
                } else {
                    set_r8(0, dst);
                }
            } else {
                uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, false, seg_base);
                uint32_t dst = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                alu32(7, regs[REG_EAX], dst);
                if (eflags & FLAG_ZF) {
                    if ((m >> 6) == 3) regs[m & 7] = regs[reg]; else write32(ea, regs[reg]);
                } else {
                    regs[REG_EAX] = dst;
                }
            }
            return;
        }
        case 0x1F: { // Multi-byte NOP
            uint8_t m = read8(eip++);
            if ((m >> 6) != 3) decode_modrm_ea(m, false, seg_base);
            return;
        }
        default: {
            char msg[128];
            std::snprintf(msg, sizeof(msg), "Unsupported 0F opcode 0x%02X", op2);
            set_fault(msg, eip - 2);
            return;
        }
    }
}

void X86Cpu::exec_fpu(uint8_t op, bool addr16, uint32_t seg_base) {
    uint8_t m = read8(eip++);
    uint8_t mod = m >> 6;
    uint8_t reg = (m >> 3) & 7;
    uint8_t rm = m & 7;

    auto set_fpu_cmp = [&](double a, double b) {
        fpu.sw &= ~(0x4500u);
        if (std::isnan(a) || std::isnan(b)) fpu.sw |= 0x4500u;
        else if (a < b) fpu.sw |= 0x0100u;
        else if (a == b) fpu.sw |= 0x4000u;
    };
    auto round_fpu = [&](double v) {
        switch ((fpu.cw >> 10) & 3) {
            case 0: return std::nearbyint(v);
            case 1: return std::floor(v);
            case 2: return std::ceil(v);
            default: return std::trunc(v);
        }
    };
    auto fist = [&](double v, int bits) -> uint64_t {
        const double rounded = round_fpu(v);
        const uint64_t indefinite = uint64_t(1) << (bits - 1);
        const double limit = double(indefinite);
        // Masked x87 invalid conversion stores the destination's integer indefinite.
        // Compare against the exclusive upper bound, as INT64_MAX rounds to 2^63.
        if (!(rounded >= -limit && rounded < limit)) {
            fpu.sw |= 1;
            return indefinite;
        }
        return uint64_t(int64_t(rounded));
    };
    auto read_f32 = [&](uint32_t ea) -> double {
        uint32_t u = read32(ea); float f; std::memcpy(&f, &u, 4); return double(f);
    };
    auto read_f64 = [&](uint32_t ea) -> double {
        uint64_t u = read64(ea); double d; std::memcpy(&d, &u, 8); return d;
    };
    auto write_f32 = [&](uint32_t ea, double v) {
        float f = float(v); uint32_t u; std::memcpy(&u, &f, 4); write32(ea, u);
    };
    auto write_f64 = [&](uint32_t ea, double v) {
        uint64_t u; std::memcpy(&u, &v, 8); write64(ea, u);
    };

    if (mod != 3) {
        uint32_t ea = decode_modrm_ea(m, addr16, seg_base);
        switch (op) {
            case 0xD8: { // float32 memory ops
                double v = read_f32(ea);
                switch (reg) {
                    case 0: fpu.reg(0) += v; break;
                    case 1: fpu.reg(0) *= v; break;
                    case 2: set_fpu_cmp(fpu.reg(0), v); break;
                    case 3: set_fpu_cmp(fpu.reg(0), v); fpu.pop(); break;
                    case 4: fpu.reg(0) -= v; break;
                    case 5: fpu.reg(0) = v - fpu.reg(0); break;
                    case 6: fpu.reg(0) /= v; break;
                    case 7: fpu.reg(0) = v / fpu.reg(0); break;
                }
                return;
            }
            case 0xD9:
                switch (reg) {
                    case 0: fpu.push(read_f32(ea)); break;
                    case 2: write_f32(ea, fpu.reg(0)); break;
                    case 3: write_f32(ea, fpu.pop()); break;
                    case 5: fpu.cw = read16(ea); break; // FLDCW
                    case 7: write16(ea, fpu.cw); break; // FNSTCW
                    default: break;
                }
                return;
            case 0xDA: { // int32 memory ops
                double v = double(int32_t(read32(ea)));
                switch (reg) {
                    case 0: fpu.reg(0) += v; break;
                    case 1: fpu.reg(0) *= v; break;
                    case 2: set_fpu_cmp(fpu.reg(0), v); break;
                    case 3: set_fpu_cmp(fpu.reg(0), v); fpu.pop(); break;
                    case 4: fpu.reg(0) -= v; break;
                    case 5: fpu.reg(0) = v - fpu.reg(0); break;
                    case 6: fpu.reg(0) /= v; break;
                    case 7: fpu.reg(0) = v / fpu.reg(0); break;
                }
                return;
            }
            case 0xDB:
                switch (reg) {
                    case 0: fpu.push(double(int32_t(read32(ea)))); break; // FILD m32
                    case 2: write32(ea, uint32_t(fist(fpu.reg(0), 32))); break; // FIST m32
                    case 3: write32(ea, uint32_t(fist(fpu.pop(), 32))); break;  // FISTP m32
                    case 5: { // FLD m80 (approximate from 80-bit extended)
                        uint64_t mant = read64(ea);
                        uint16_t exp_s = read16(ea + 8);
                        int sign = (exp_s >> 15) ? -1 : 1;
                        int exp = (exp_s & 0x7FFF) - 16383;
                        double d = (exp_s == 0 && mant == 0) ? 0.0 : sign * std::ldexp(double(mant) / 9223372036854775808.0, exp);
                        fpu.push(d);
                        break;
                    }
                    default: break;
                }
                return;
            case 0xDC: { // float64 memory ops
                double v = read_f64(ea);
                switch (reg) {
                    case 0: fpu.reg(0) += v; break;
                    case 1: fpu.reg(0) *= v; break;
                    case 2: set_fpu_cmp(fpu.reg(0), v); break;
                    case 3: set_fpu_cmp(fpu.reg(0), v); fpu.pop(); break;
                    case 4: fpu.reg(0) -= v; break;
                    case 5: fpu.reg(0) = v - fpu.reg(0); break;
                    case 6: fpu.reg(0) /= v; break;
                    case 7: fpu.reg(0) = v / fpu.reg(0); break;
                }
                return;
            }
            case 0xDD:
                switch (reg) {
                    case 0: fpu.push(read_f64(ea)); break; // FLD m64
                    case 2: write_f64(ea, fpu.reg(0)); break; // FST m64
                    case 3: write_f64(ea, fpu.pop()); break;  // FSTP m64
                    case 7: write16(ea, uint16_t((fpu.sw & ~0x3800u) | ((fpu.top & 7) << 11))); break; // FNSTSW m16
                    default: break;
                }
                return;
            case 0xDE: { // int16 memory ops
                double v = double(int16_t(read16(ea)));
                switch (reg) {
                    case 0: fpu.reg(0) += v; break;
                    case 1: fpu.reg(0) *= v; break;
                    case 2: set_fpu_cmp(fpu.reg(0), v); break;
                    case 3: set_fpu_cmp(fpu.reg(0), v); fpu.pop(); break;
                    case 4: fpu.reg(0) -= v; break;
                    case 5: fpu.reg(0) = v - fpu.reg(0); break;
                    case 6: fpu.reg(0) /= v; break;
                    case 7: fpu.reg(0) = v / fpu.reg(0); break;
                }
                return;
            }
            case 0xDF:
                switch (reg) {
                    case 0: fpu.push(double(int16_t(read16(ea)))); break; // FILD m16
                    case 2: write16(ea, uint16_t(fist(fpu.reg(0), 16))); break;
                    case 3: write16(ea, uint16_t(fist(fpu.pop(), 16))); break;
                    case 5: fpu.push(double(int64_t(read64(ea)))); break; // FILD m64
                    case 7: write64(ea, fist(fpu.pop(), 64)); break; // FISTP m64
                    default: break;
                }
                return;
        }
        return;
    }

    // Register-register x87 ops (mod == 3)
    switch (op) {
        case 0xD8:
            switch (reg) {
                case 0: fpu.reg(0) += fpu.reg(rm); break;
                case 1: fpu.reg(0) *= fpu.reg(rm); break;
                case 2: set_fpu_cmp(fpu.reg(0), fpu.reg(rm)); break;
                case 3: set_fpu_cmp(fpu.reg(0), fpu.reg(rm)); fpu.pop(); break;
                case 4: fpu.reg(0) -= fpu.reg(rm); break;
                case 5: fpu.reg(0) = fpu.reg(rm) - fpu.reg(0); break;
                case 6: fpu.reg(0) /= fpu.reg(rm); break;
                case 7: fpu.reg(0) = fpu.reg(rm) / fpu.reg(0); break;
            }
            return;
        case 0xD9:
            if (reg == 0) { fpu.push(fpu.reg(rm)); return; } // FLD ST(i)
            if (reg == 1) { double t = fpu.reg(0); fpu.reg(0) = fpu.reg(rm); fpu.reg(rm) = t; return; } // FXCH
            switch (m) {
                case 0xD0: return; // FNOP
                case 0xE0: fpu.reg(0) = -fpu.reg(0); return; // FCHS
                case 0xE1: fpu.reg(0) = std::fabs(fpu.reg(0)); return; // FABS
                case 0xE4: set_fpu_cmp(fpu.reg(0), 0.0); return; // FTST
                case 0xE5: { // FXAM
                    double v = fpu.reg(0);
                    fpu.sw &= ~0x4700u;
                    if (std::signbit(v)) fpu.sw |= 0x0200u;
                    if (std::isnan(v)) fpu.sw |= 0x0100u;
                    else if (std::isinf(v)) fpu.sw |= 0x0500u;
                    else if (v == 0.0) fpu.sw |= 0x4000u;
                    else fpu.sw |= 0x0400u;
                    return;
                }
                case 0xE8: fpu.push(1.0); return; // FLD1
                case 0xE9: fpu.push(3.32192809488736234787); return; // FLDL2T
                case 0xEA: fpu.push(1.44269504088896340736); return; // FLDL2E
                case 0xEB: fpu.push(3.14159265358979323846); return; // FLDPI
                case 0xEC: fpu.push(0.30102999566398119521); return; // FLDLG2
                case 0xED: fpu.push(0.69314718055994530942); return; // FLDLN2
                case 0xEE: fpu.push(0.0); return; // FLDZ
                case 0xF0: fpu.reg(0) = std::exp2(fpu.reg(0)) - 1.0; return; // F2XM1
                case 0xF1: { double x = fpu.pop(); fpu.reg(0) = fpu.reg(0) * std::log2(x); return; } // FYL2X
                case 0xF2: fpu.reg(0) = std::tan(fpu.reg(0)); fpu.push(1.0); return; // FPTAN
                case 0xF3: { double x = fpu.pop(); fpu.reg(0) = std::atan2(fpu.reg(0), x); return; } // FPATAN
                case 0xFA: fpu.reg(0) = std::sqrt(fpu.reg(0)); return; // FSQRT
                case 0xFB: { double a = fpu.reg(0); fpu.reg(0) = std::sin(a); fpu.push(std::cos(a)); return; } // FSINCOS
                case 0xFC: fpu.reg(0) = round_fpu(fpu.reg(0)); return; // FRNDINT
                case 0xFD: fpu.reg(0) = std::ldexp(fpu.reg(0), int(std::trunc(fpu.reg(1)))); return; // FSCALE
                case 0xFE: fpu.reg(0) = std::sin(fpu.reg(0)); return; // FSIN
                case 0xFF: fpu.reg(0) = std::cos(fpu.reg(0)); return; // FCOS
                default: return;
            }
        case 0xDA:
            if (m == 0xE9) { set_fpu_cmp(fpu.reg(0), fpu.reg(1)); fpu.pop(); fpu.pop(); }
            return;
        case 0xDB:
            if (m == 0xE2) { fpu.sw &= ~0x80FFu; } // FNCLEX
            else if (m == 0xE3) { fpu = X87State{}; } // FNINIT
            return;
        case 0xDC:
            switch (reg) {
                case 0: fpu.reg(rm) += fpu.reg(0); break;
                case 1: fpu.reg(rm) *= fpu.reg(0); break;
                case 4: fpu.reg(rm) = fpu.reg(0) - fpu.reg(rm); break; // FSUBR
                case 5: fpu.reg(rm) -= fpu.reg(0); break;              // FSUB
                case 6: fpu.reg(rm) = fpu.reg(0) / fpu.reg(rm); break; // FDIVR
                case 7: fpu.reg(rm) /= fpu.reg(0); break;              // FDIV
                default: break;
            }
            return;
        case 0xDD:
            switch (reg) {
                case 2: fpu.reg(rm) = fpu.reg(0); break; // FST ST(i)
                case 3: fpu.reg(rm) = fpu.reg(0); fpu.pop(); break; // FSTP ST(i)
                case 4: set_fpu_cmp(fpu.reg(0), fpu.reg(rm)); break; // FUCOM
                case 5: set_fpu_cmp(fpu.reg(0), fpu.reg(rm)); fpu.pop(); break; // FUCOMP
                default: break;
            }
            return;
        case 0xDE:
            if (m == 0xD9) { set_fpu_cmp(fpu.reg(0), fpu.reg(1)); fpu.pop(); fpu.pop(); return; }
            switch (reg) {
                case 0: fpu.reg(rm) += fpu.reg(0); fpu.pop(); break;
                case 1: fpu.reg(rm) *= fpu.reg(0); fpu.pop(); break;
                case 4: fpu.reg(rm) = fpu.reg(0) - fpu.reg(rm); fpu.pop(); break;
                case 5: fpu.reg(rm) -= fpu.reg(0); fpu.pop(); break;
                case 6: fpu.reg(rm) = fpu.reg(0) / fpu.reg(rm); fpu.pop(); break;
                case 7: fpu.reg(rm) /= fpu.reg(0); fpu.pop(); break;
                default: break;
            }
            return;
        case 0xDF:
            if (m == 0xE0) { // FNSTSW AX
                set_r16(REG_EAX, uint16_t((fpu.sw & ~0x3800u) | ((fpu.top & 7) << 11)));
            }
            return;
    }
}

bool X86Cpu::step_one() {
    if (eip >= HLE_STUB_BASE && eip < HLE_STUB_LIMIT) {
        if (eip == CALLBACK_RET_ADDR) {
            return false; // Callback finished
        }
        if (hle_dispatch) {
            hle_dispatch(*this, eip, hle_user);
            return !halted && !faulted && !yield_requested;
        }
        set_fault("Unregistered HLE stub", eip);
        return false;
    }

    if (!valid_addr(eip, 1)) {
        set_fault("Invalid EIP", eip);
        return false;
    }

    uint32_t insn_eip = eip;
    cur_insn_eip = insn_eip;
    trace_eip[trace_pos % 24] = insn_eip;
    ++trace_pos;
    bool op16 = false;
    bool addr16 = false;
    uint32_t seg_base = 0;
    int rep = 0; // 0=none, 1=REPZ/REP(F3), 2=REPNZ(F2)

    uint8_t op = 0;
    for (;;) {
        op = read8(eip++);
        if (op == 0x66) { op16 = true; continue; }
        if (op == 0x67) { addr16 = true; continue; }
        if (op == 0xF3) { rep = 1; continue; }
        if (op == 0xF2) { rep = 2; continue; }
        if (op == 0x64) { seg_base = fs_base; continue; }
        if (op == 0x26 || op == 0x2E || op == 0x36 || op == 0x3E || op == 0x65 || op == 0xF0) continue;
        break;
    }

    ++insn_count;

    // 00..3F (columns 0..5): ALU ops (ADD, OR, ADC, SBB, AND, SUB, XOR, CMP)
    if (op < 0x40 && (op & 7) < 6) {
        int aop = (op >> 3) & 7;
        switch (op & 7) {
            case 0: { // ALU r/m8, r8
                uint8_t m = read8(eip++);
                int reg = (m >> 3) & 7;
                if ((m >> 6) == 3) set_r8(m & 7, alu8(aop, get_r8(m & 7), get_r8(reg)));
                else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint8_t r = alu8(aop, read8(ea), get_r8(reg)); if (aop != 7) write8(ea, r); }
                return true;
            }
            case 1: { // ALU r/m, r
                uint8_t m = read8(eip++);
                int reg = (m >> 3) & 7;
                if (op16) {
                    if ((m >> 6) == 3) set_r16(m & 7, alu16(aop, get_r16(m & 7), get_r16(reg)));
                    else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint16_t r = alu16(aop, read16(ea), get_r16(reg)); if (aop != 7) write16(ea, r); }
                } else {
                    if ((m >> 6) == 3) regs[m & 7] = alu32(aop, regs[m & 7], regs[reg]);
                    else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint32_t r = alu32(aop, read32(ea), regs[reg]); if (aop != 7) write32(ea, r); }
                }
                return true;
            }
            case 2: { // ALU r8, r/m8
                uint8_t m = read8(eip++);
                int reg = (m >> 3) & 7;
                uint8_t v = ((m >> 6) == 3) ? get_r8(m & 7) : read8(decode_modrm_ea(m, addr16, seg_base));
                uint8_t r = alu8(aop, get_r8(reg), v);
                if (aop != 7) set_r8(reg, r);
                return true;
            }
            case 3: { // ALU r, r/m
                uint8_t m = read8(eip++);
                int reg = (m >> 3) & 7;
                if (op16) {
                    uint16_t v = ((m >> 6) == 3) ? get_r16(m & 7) : read16(decode_modrm_ea(m, addr16, seg_base));
                    uint16_t r = alu16(aop, get_r16(reg), v);
                    if (aop != 7) set_r16(reg, r);
                } else {
                    uint32_t v = ((m >> 6) == 3) ? regs[m & 7] : read32(decode_modrm_ea(m, addr16, seg_base));
                    uint32_t r = alu32(aop, regs[reg], v);
                    if (aop != 7) regs[reg] = r;
                }
                return true;
            }
            case 4: { // ALU AL, imm8
                uint8_t imm = read8(eip++);
                uint8_t r = alu8(aop, get_r8(0), imm);
                if (aop != 7) set_r8(0, r);
                return true;
            }
            case 5: { // ALU EAX/AX, imm
                if (op16) {
                    uint16_t imm = read16(eip); eip += 2;
                    uint16_t r = alu16(aop, get_r16(0), imm);
                    if (aop != 7) set_r16(0, r);
                } else {
                    uint32_t imm = read32(eip); eip += 4;
                    uint32_t r = alu32(aop, regs[0], imm);
                    if (aop != 7) regs[0] = r;
                }
                return true;
            }
        }
    }

    // 40..4F: INC/DEC r16/r32
    if ((op & 0xF0) == 0x40) {
        int r = op & 7;
        bool is_dec = (op & 8) != 0;
        uint32_t saved_cf = eflags & FLAG_CF;
        if (op16) set_r16(r, alu16(is_dec ? 5 : 0, get_r16(r), 1));
        else regs[r] = alu32(is_dec ? 5 : 0, regs[r], 1);
        eflags = (eflags & ~FLAG_CF) | saved_cf;
        return true;
    }

    // 50..5F: PUSH/POP r16/r32
    if ((op & 0xF8) == 0x50) {
        if (op16) push16(get_r16(op & 7)); else push32(regs[op & 7]);
        return true;
    }
    if ((op & 0xF8) == 0x58) {
        if (op16) set_r16(op & 7, pop16()); else regs[op & 7] = pop32();
        return true;
    }

    // 70..7F: Jcc rel8
    if ((op & 0xF0) == 0x70) {
        int8_t rel = int8_t(read8(eip++));
        if (eval_cc(op & 0xF)) eip += uint32_t(int32_t(rel));
        return true;
    }

    // 90..97: XCHG EAX, r
    if ((op & 0xF8) == 0x90) {
        int r = op & 7;
        if (r != 0) {
            if (op16) { uint16_t t = get_r16(0); set_r16(0, get_r16(r)); set_r16(r, t); }
            else { uint32_t t = regs[0]; regs[0] = regs[r]; regs[r] = t; }
        }
        return true;
    }

    // B0..B7: MOV r8, imm8
    if ((op & 0xF8) == 0xB0) {
        set_r8(op & 7, read8(eip++));
        return true;
    }
    // B8..BF: MOV r16/32, imm
    if ((op & 0xF8) == 0xB8) {
        if (op16) { set_r16(op & 7, read16(eip)); eip += 2; }
        else { regs[op & 7] = read32(eip); eip += 4; }
        return true;
    }

    // D8..DF: x87 FPU
    if (op >= 0xD8 && op <= 0xDF) {
        exec_fpu(op, addr16, seg_base);
        return true;
    }

    switch (op) {
        case 0x0F:
            exec_0f(op16, addr16, seg_base, rep);
            return true;

        // Flat-mode segment push/pop (harmless in Win32 flat memory)
        case 0x06: case 0x0E: case 0x16: case 0x1E:
            if (op16) push16(0); else push32(0);
            return true;
        case 0x07: case 0x17: case 0x1F:
            if (op16) (void)pop16(); else (void)pop32();
            return true;

        // BCD & Translate instructions (used by MSVC CRT math / trig tables)
        case 0x27: { // DAA
            uint8_t al = get_r8(0);
            bool old_cf = (eflags & FLAG_CF) != 0;
            bool af = (eflags & FLAG_AF) != 0;
            if ((al & 0x0F) > 9 || af) {
                uint16_t t = uint16_t(al) + 6;
                al = uint8_t(t);
                if (old_cf || (t > 0xFF)) eflags |= FLAG_CF;
                eflags |= FLAG_AF;
            } else eflags &= ~FLAG_AF;
            if (al > 0x99 || old_cf) { al += 0x60; eflags |= FLAG_CF; }
            set_r8(0, al); set_szp8(al);
            return true;
        }
        case 0x2F: { // DAS
            uint8_t al = get_r8(0);
            bool old_cf = (eflags & FLAG_CF) != 0;
            bool af = (eflags & FLAG_AF) != 0;
            if ((al & 0x0F) > 9 || af) {
                bool borrow = al < 6;
                al -= 6;
                if (old_cf || borrow) eflags |= FLAG_CF;
                eflags |= FLAG_AF;
            } else eflags &= ~FLAG_AF;
            if (al > 0x99 || old_cf) { al -= 0x60; eflags |= FLAG_CF; }
            set_r8(0, al); set_szp8(al);
            return true;
        }
        case 0x37: { // AAA
            uint8_t al = get_r8(0), ah = get_r8(4);
            if ((al & 0x0F) > 9 || (eflags & FLAG_AF)) {
                al = uint8_t((al + 6) & 0x0F); ah++;
                eflags |= (FLAG_CF | FLAG_AF);
            } else { al &= 0x0F; eflags &= ~(FLAG_CF | FLAG_AF); }
            set_r8(0, al); set_r8(4, ah);
            return true;
        }
        case 0x3F: { // AAS
            uint8_t al = get_r8(0), ah = get_r8(4);
            if ((al & 0x0F) > 9 || (eflags & FLAG_AF)) {
                al = uint8_t((al - 6) & 0x0F); ah--;
                eflags |= (FLAG_CF | FLAG_AF);
            } else { al &= 0x0F; eflags &= ~(FLAG_CF | FLAG_AF); }
            set_r8(0, al); set_r8(4, ah);
            return true;
        }
        case 0xD4: { // AAM imm8
            uint8_t base = read8(eip++);
            if (base == 0) { set_fault("AAM div0", insn_eip); return false; }
            uint8_t al = get_r8(0);
            set_r8(4, al / base);
            set_r8(0, al % base);
            set_szp8(get_r8(0));
            return true;
        }
        case 0xD5: { // AAD imm8
            uint8_t base = read8(eip++);
            uint8_t r = uint8_t(get_r8(0) + get_r8(4) * base);
            set_r8(0, r); set_r8(4, 0); set_szp8(r);
            return true;
        }
        case 0xD6: // SALC
            set_r8(0, (eflags & FLAG_CF) ? 0xFFu : 0x00u);
            return true;
        case 0xD7: { // XLAT / XLATB: AL = [EBX + AL]
            uint32_t ea = seg_base + regs[REG_EBX] + uint32_t(get_r8(0));
            set_r8(0, read8(ea));
            return true;
        }
        case 0xFA: case 0xFB: // CLI / STI (no-op in user mode)
            return true;

        case 0x60: { // PUSHA
            uint32_t sp = regs[REG_ESP];
            push32(regs[REG_EAX]); push32(regs[REG_ECX]); push32(regs[REG_EDX]); push32(regs[REG_EBX]);
            push32(sp); push32(regs[REG_EBP]); push32(regs[REG_ESI]); push32(regs[REG_EDI]);
            return true;
        }
        case 0x61: { // POPA
            regs[REG_EDI] = pop32(); regs[REG_ESI] = pop32(); regs[REG_EBP] = pop32();
            (void)pop32(); // skip ESP
            regs[REG_EBX] = pop32(); regs[REG_EDX] = pop32(); regs[REG_ECX] = pop32(); regs[REG_EAX] = pop32();
            return true;
        }
        case 0x68: { // PUSH imm16/32
            if (op16) { uint16_t v = read16(eip); eip += 2; push16(v); }
            else { uint32_t v = read32(eip); eip += 4; push32(v); }
            return true;
        }
        case 0x6A: { // PUSH imm8 (sign-extended)
            int8_t v = int8_t(read8(eip++));
            if (op16) push16(uint16_t(int16_t(v))); else push32(uint32_t(int32_t(v)));
            return true;
        }
        case 0x69: case 0x6B: { // IMUL r, r/m, imm
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                int16_t a = ((m >> 6) == 3) ? int16_t(get_r16(m & 7)) : int16_t(read16(decode_modrm_ea(m, addr16, seg_base)));
                int16_t b = (op == 0x6B) ? int16_t(int8_t(read8(eip++))) : (eip += 2, int16_t(read16(eip - 2)));
                int32_t r = int32_t(a) * int32_t(b);
                set_r16(reg, uint16_t(r));
                bool ov = (r != int32_t(int16_t(r)));
                eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
            } else {
                int32_t a = ((m >> 6) == 3) ? int32_t(regs[m & 7]) : int32_t(read32(decode_modrm_ea(m, addr16, seg_base)));
                int32_t b = (op == 0x6B) ? int32_t(int8_t(read8(eip++))) : (eip += 4, int32_t(read32(eip - 4)));
                int64_t r = int64_t(a) * int64_t(b);
                regs[reg] = uint32_t(r);
                bool ov = (r != int64_t(int32_t(r)));
                eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
            }
            return true;
        }

        case 0x80: case 0x82: { // ALU r/m8, imm8
            uint8_t m = read8(eip++);
            int aop = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t imm = read8(eip++);
            if ((m >> 6) == 3) { uint8_t r = alu8(aop, get_r8(m & 7), imm); if (aop != 7) set_r8(m & 7, r); }
            else { uint8_t r = alu8(aop, read8(ea), imm); if (aop != 7) write8(ea, r); }
            return true;
        }
        case 0x81: case 0x83: { // ALU r/m, imm
            uint8_t m = read8(eip++);
            int aop = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            if (op16) {
                uint16_t imm = (op == 0x83) ? uint16_t(int16_t(int8_t(read8(eip++)))) : (eip += 2, read16(eip - 2));
                if ((m >> 6) == 3) { uint16_t r = alu16(aop, get_r16(m & 7), imm); if (aop != 7) set_r16(m & 7, r); }
                else { uint16_t r = alu16(aop, read16(ea), imm); if (aop != 7) write16(ea, r); }
            } else {
                uint32_t imm = (op == 0x83) ? uint32_t(int32_t(int8_t(read8(eip++)))) : (eip += 4, read32(eip - 4));
                if ((m >> 6) == 3) { uint32_t r = alu32(aop, regs[m & 7], imm); if (aop != 7) regs[m & 7] = r; }
                else { uint32_t r = alu32(aop, read32(ea), imm); if (aop != 7) write32(ea, r); }
            }
            return true;
        }

        case 0x84: { // TEST r/m8, r8
            uint8_t m = read8(eip++);
            uint8_t a = ((m >> 6) == 3) ? get_r8(m & 7) : read8(decode_modrm_ea(m, addr16, seg_base));
            alu8(4, a, get_r8((m >> 3) & 7));
            return true;
        }
        case 0x85: { // TEST r/m, r
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                uint16_t a = ((m >> 6) == 3) ? get_r16(m & 7) : read16(decode_modrm_ea(m, addr16, seg_base));
                alu16(4, a, get_r16(reg));
            } else {
                uint32_t a = ((m >> 6) == 3) ? regs[m & 7] : read32(decode_modrm_ea(m, addr16, seg_base));
                alu32(4, a, regs[reg]);
            }
            return true;
        }

        case 0x86: { // XCHG r/m8, r8
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if ((m >> 6) == 3) { uint8_t t = get_r8(m & 7); set_r8(m & 7, get_r8(reg)); set_r8(reg, t); }
            else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint8_t t = read8(ea); write8(ea, get_r8(reg)); set_r8(reg, t); }
            return true;
        }
        case 0x87: { // XCHG r/m, r
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                if ((m >> 6) == 3) { uint16_t t = get_r16(m & 7); set_r16(m & 7, get_r16(reg)); set_r16(reg, t); }
                else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint16_t t = read16(ea); write16(ea, get_r16(reg)); set_r16(reg, t); }
            } else {
                if ((m >> 6) == 3) { uint32_t t = regs[m & 7]; regs[m & 7] = regs[reg]; regs[reg] = t; }
                else { uint32_t ea = decode_modrm_ea(m, addr16, seg_base); uint32_t t = read32(ea); write32(ea, regs[reg]); regs[reg] = t; }
            }
            return true;
        }

        case 0x88: { // MOV r/m8, r8
            uint8_t m = read8(eip++);
            uint8_t v = get_r8((m >> 3) & 7);
            if ((m >> 6) == 3) set_r8(m & 7, v); else write8(decode_modrm_ea(m, addr16, seg_base), v);
            return true;
        }
        case 0x89: { // MOV r/m, r
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                if ((m >> 6) == 3) set_r16(m & 7, get_r16(reg)); else write16(decode_modrm_ea(m, addr16, seg_base), get_r16(reg));
            } else {
                if ((m >> 6) == 3) regs[m & 7] = regs[reg]; else write32(decode_modrm_ea(m, addr16, seg_base), regs[reg]);
            }
            return true;
        }
        case 0x8A: { // MOV r8, r/m8
            uint8_t m = read8(eip++);
            uint8_t v = ((m >> 6) == 3) ? get_r8(m & 7) : read8(decode_modrm_ea(m, addr16, seg_base));
            set_r8((m >> 3) & 7, v);
            return true;
        }
        case 0x8B: { // MOV r, r/m
            uint8_t m = read8(eip++);
            int reg = (m >> 3) & 7;
            if (op16) {
                uint16_t v = ((m >> 6) == 3) ? get_r16(m & 7) : read16(decode_modrm_ea(m, addr16, seg_base));
                set_r16(reg, v);
            } else {
                uint32_t v = ((m >> 6) == 3) ? regs[m & 7] : read32(decode_modrm_ea(m, addr16, seg_base));
                regs[reg] = v;
            }
            return true;
        }
        case 0x8C: { // MOV r/m16, Sreg
            uint8_t m = read8(eip++);
            if ((m >> 6) == 3) set_r16(m & 7, 0); else write16(decode_modrm_ea(m, addr16, seg_base), 0);
            return true;
        }
        case 0x8D: { // LEA r, m
            uint8_t m = read8(eip++);
            uint32_t ea = decode_modrm_ea(m, addr16, 0);
            if (op16) set_r16((m >> 3) & 7, uint16_t(ea)); else regs[(m >> 3) & 7] = ea;
            return true;
        }
        case 0x8E: { // MOV Sreg, r/m16
            uint8_t m = read8(eip++);
            if ((m >> 6) != 3) decode_modrm_ea(m, addr16, seg_base);
            return true;
        }
        case 0x8F: { // POP r/m
            uint8_t m = read8(eip++);
            if (op16) {
                uint16_t v = pop16();
                if ((m >> 6) == 3) set_r16(m & 7, v); else write16(decode_modrm_ea(m, addr16, seg_base), v);
            } else {
                uint32_t v = pop32();
                if ((m >> 6) == 3) regs[m & 7] = v; else write32(decode_modrm_ea(m, addr16, seg_base), v);
            }
            return true;
        }

        case 0x98: // CBW / CWDE
            if (op16) set_r16(0, uint16_t(int16_t(int8_t(get_r8(0)))));
            else regs[0] = uint32_t(int32_t(int16_t(get_r16(0))));
            return true;
        case 0x99: // CWD / CDQ
            if (op16) set_r16(REG_EDX, (get_r16(0) & 0x8000u) ? 0xFFFFu : 0u);
            else regs[REG_EDX] = (regs[0] & 0x80000000u) ? 0xFFFFFFFFu : 0u;
            return true;
        case 0x9B: return true; // WAIT/FWAIT
        case 0x9C: // PUSHF
            if (op16) push16(uint16_t(eflags)); else push32(eflags);
            return true;
        case 0x9D: // POPF
            if (op16) eflags = (eflags & 0xFFFF0000u) | (pop16() & 0xFFFFu) | 2u;
            else eflags = (pop32() & 0x00257FD5u) | 2u;
            return true;
        case 0x9E: // SAHF
            eflags = (eflags & ~0xD5u) | (get_r8(4) & 0xD5u);
            return true;
        case 0x9F: // LAHF
            set_r8(4, uint8_t((eflags & 0xD5u) | 2u));
            return true;

        case 0xA0: { uint32_t a = read32(eip); eip += 4; set_r8(0, read8(seg_base + a)); return true; }
        case 0xA1: { uint32_t a = read32(eip); eip += 4; if (op16) set_r16(0, read16(seg_base + a)); else regs[0] = read32(seg_base + a); return true; }
        case 0xA2: { uint32_t a = read32(eip); eip += 4; write8(seg_base + a, get_r8(0)); return true; }
        case 0xA3: { uint32_t a = read32(eip); eip += 4; if (op16) write16(seg_base + a, get_r16(0)); else write32(seg_base + a, regs[0]); return true; }

        case 0xA4: { // MOVSB
            int32_t d = (eflags & FLAG_DF) ? -1 : 1;
            if (rep) {
                uint32_t n = regs[REG_ECX];
                if (n > 0 && d == 1 && seg_base == 0 && valid_addr(regs[REG_ESI], n) && valid_addr(regs[REG_EDI], n)) {
                    std::memmove(mem + regs[REG_EDI], mem + regs[REG_ESI], n);
                    regs[REG_ESI] += n; regs[REG_EDI] += n; regs[REG_ECX] = 0;
                } else {
                    while (regs[REG_ECX] > 0) {
                        write8(regs[REG_EDI], read8(seg_base + regs[REG_ESI]));
                        regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d); regs[REG_ECX]--;
                    }
                }
            } else {
                write8(regs[REG_EDI], read8(seg_base + regs[REG_ESI]));
                regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d);
            }
            return true;
        }
        case 0xA5: { // MOVSW / MOVSD
            int32_t step = op16 ? 2 : 4;
            int32_t d = (eflags & FLAG_DF) ? -step : step;
            if (rep) {
                uint32_t n = regs[REG_ECX];
                uint32_t bytes = n * uint32_t(step);
                if (n > 0 && d > 0 && seg_base == 0 && valid_addr(regs[REG_ESI], bytes) && valid_addr(regs[REG_EDI], bytes)) {
                    std::memmove(mem + regs[REG_EDI], mem + regs[REG_ESI], bytes);
                    regs[REG_ESI] += bytes; regs[REG_EDI] += bytes; regs[REG_ECX] = 0;
                } else {
                    while (regs[REG_ECX] > 0) {
                        if (op16) write16(regs[REG_EDI], read16(seg_base + regs[REG_ESI]));
                        else write32(regs[REG_EDI], read32(seg_base + regs[REG_ESI]));
                        regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d); regs[REG_ECX]--;
                    }
                }
            } else {
                if (op16) write16(regs[REG_EDI], read16(seg_base + regs[REG_ESI]));
                else write32(regs[REG_EDI], read32(seg_base + regs[REG_ESI]));
                regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d);
            }
            return true;
        }
        case 0xA6: { // CMPSB
            int32_t d = (eflags & FLAG_DF) ? -1 : 1;
            auto step = [&]() {
                alu8(7, read8(seg_base + regs[REG_ESI]), read8(regs[REG_EDI]));
                regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d);
            };
            if (rep) {
                while (regs[REG_ECX] > 0) {
                    step(); regs[REG_ECX]--;
                    if (rep == 1 && !(eflags & FLAG_ZF)) break;
                    if (rep == 2 && (eflags & FLAG_ZF)) break;
                }
            } else step();
            return true;
        }
        case 0xA7: { // CMPSW / CMPSD
            int32_t st = op16 ? 2 : 4;
            int32_t d = (eflags & FLAG_DF) ? -st : st;
            auto step = [&]() {
                if (op16) alu16(7, read16(seg_base + regs[REG_ESI]), read16(regs[REG_EDI]));
                else alu32(7, read32(seg_base + regs[REG_ESI]), read32(regs[REG_EDI]));
                regs[REG_ESI] += uint32_t(d); regs[REG_EDI] += uint32_t(d);
            };
            if (rep) {
                while (regs[REG_ECX] > 0) {
                    step(); regs[REG_ECX]--;
                    if (rep == 1 && !(eflags & FLAG_ZF)) break;
                    if (rep == 2 && (eflags & FLAG_ZF)) break;
                }
            } else step();
            return true;
        }
        case 0xA8: alu8(4, get_r8(0), read8(eip++)); return true; // TEST AL, imm8
        case 0xA9: // TEST EAX/AX, imm
            if (op16) { uint16_t imm = read16(eip); eip += 2; alu16(4, get_r16(0), imm); }
            else { uint32_t imm = read32(eip); eip += 4; alu32(4, regs[0], imm); }
            return true;
        case 0xAA: { // STOSB
            int32_t d = (eflags & FLAG_DF) ? -1 : 1;
            uint8_t v = get_r8(0);
            if (rep) {
                uint32_t n = regs[REG_ECX];
                if (n > 0 && d == 1 && valid_addr(regs[REG_EDI], n)) {
                    std::memset(mem + regs[REG_EDI], v, n);
                    regs[REG_EDI] += n; regs[REG_ECX] = 0;
                } else {
                    while (regs[REG_ECX] > 0) { write8(regs[REG_EDI], v); regs[REG_EDI] += uint32_t(d); regs[REG_ECX]--; }
                }
            } else {
                write8(regs[REG_EDI], v); regs[REG_EDI] += uint32_t(d);
            }
            return true;
        }
        case 0xAB: { // STOSW / STOSD
            int32_t st = op16 ? 2 : 4;
            int32_t d = (eflags & FLAG_DF) ? -st : st;
            if (rep) {
                while (regs[REG_ECX] > 0) {
                    if (op16) write16(regs[REG_EDI], get_r16(0)); else write32(regs[REG_EDI], regs[0]);
                    regs[REG_EDI] += uint32_t(d); regs[REG_ECX]--;
                }
            } else {
                if (op16) write16(regs[REG_EDI], get_r16(0)); else write32(regs[REG_EDI], regs[0]);
                regs[REG_EDI] += uint32_t(d);
            }
            return true;
        }
        case 0xAC: { // LODSB
            int32_t d = (eflags & FLAG_DF) ? -1 : 1;
            if (rep) {
                while (regs[REG_ECX] > 0) { set_r8(0, read8(seg_base + regs[REG_ESI])); regs[REG_ESI] += uint32_t(d); regs[REG_ECX]--; }
            } else { set_r8(0, read8(seg_base + regs[REG_ESI])); regs[REG_ESI] += uint32_t(d); }
            return true;
        }
        case 0xAD: { // LODSW / LODSD
            int32_t st = op16 ? 2 : 4;
            int32_t d = (eflags & FLAG_DF) ? -st : st;
            auto step = [&]() {
                if (op16) set_r16(0, read16(seg_base + regs[REG_ESI])); else regs[0] = read32(seg_base + regs[REG_ESI]);
                regs[REG_ESI] += uint32_t(d);
            };
            if (rep) { while (regs[REG_ECX] > 0) { step(); regs[REG_ECX]--; } } else step();
            return true;
        }
        case 0xAE: { // SCASB
            int32_t d = (eflags & FLAG_DF) ? -1 : 1;
            auto step = [&]() { alu8(7, get_r8(0), read8(regs[REG_EDI])); regs[REG_EDI] += uint32_t(d); };
            if (rep) {
                while (regs[REG_ECX] > 0) {
                    step(); regs[REG_ECX]--;
                    if (rep == 1 && !(eflags & FLAG_ZF)) break;
                    if (rep == 2 && (eflags & FLAG_ZF)) break;
                }
            } else step();
            return true;
        }
        case 0xAF: { // SCASW / SCASD
            int32_t st = op16 ? 2 : 4;
            int32_t d = (eflags & FLAG_DF) ? -st : st;
            auto step = [&]() {
                if (op16) alu16(7, get_r16(0), read16(regs[REG_EDI])); else alu32(7, regs[0], read32(regs[REG_EDI]));
                regs[REG_EDI] += uint32_t(d);
            };
            if (rep) {
                while (regs[REG_ECX] > 0) {
                    step(); regs[REG_ECX]--;
                    if (rep == 1 && !(eflags & FLAG_ZF)) break;
                    if (rep == 2 && (eflags & FLAG_ZF)) break;
                }
            } else step();
            return true;
        }

        case 0xC0: case 0xD0: case 0xD2: { // Shift r/m8
            uint8_t m = read8(eip++);
            int sop = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t cnt = (op == 0xC0) ? read8(eip++) : ((op == 0xD0) ? 1 : get_r8(1));
            if ((m >> 6) == 3) set_r8(m & 7, shift8(sop, get_r8(m & 7), cnt));
            else write8(ea, shift8(sop, read8(ea), cnt));
            return true;
        }
        case 0xC1: case 0xD1: case 0xD3: { // Shift r/m16/32
            uint8_t m = read8(eip++);
            int sop = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t cnt = (op == 0xC1) ? read8(eip++) : ((op == 0xD1) ? 1 : get_r8(1));
            if (op16) {
                if ((m >> 6) == 3) set_r16(m & 7, shift16(sop, get_r16(m & 7), cnt));
                else write16(ea, shift16(sop, read16(ea), cnt));
            } else {
                if ((m >> 6) == 3) regs[m & 7] = shift32(sop, regs[m & 7], cnt);
                else write32(ea, shift32(sop, read32(ea), cnt));
            }
            return true;
        }

        case 0xC2: { uint16_t imm = read16(eip); eip = pop32(); regs[REG_ESP] += imm; return true; }
        case 0xC3: { eip = pop32(); return true; }
        case 0xC6: { // MOV r/m8, imm8
            uint8_t m = read8(eip++);
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t imm = read8(eip++);
            if ((m >> 6) == 3) set_r8(m & 7, imm); else write8(ea, imm);
            return true;
        }
        case 0xC7: { // MOV r/m, imm
            uint8_t m = read8(eip++);
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            if (op16) {
                uint16_t imm = read16(eip); eip += 2;
                if ((m >> 6) == 3) set_r16(m & 7, imm); else write16(ea, imm);
            } else {
                uint32_t imm = read32(eip); eip += 4;
                if ((m >> 6) == 3) regs[m & 7] = imm; else write32(ea, imm);
            }
            return true;
        }
        case 0xC8: { // ENTER
            uint16_t sz = read16(eip); eip += 2;
            uint8_t lvl = read8(eip++) & 31;
            push32(regs[REG_EBP]);
            uint32_t ft = regs[REG_ESP];
            if (lvl > 0) {
                for (int i = 1; i < lvl; ++i) { regs[REG_EBP] -= 4; push32(read32(regs[REG_EBP])); }
                push32(ft);
            }
            regs[REG_EBP] = ft;
            regs[REG_ESP] -= sz;
            return true;
        }
        case 0xC9: // LEAVE
            regs[REG_ESP] = regs[REG_EBP];
            regs[REG_EBP] = pop32();
            return true;
        case 0xCC: // INT3
            set_fault("INT3 breakpoint", insn_eip);
            return false;

        case 0xE0: case 0xE1: case 0xE2: { // LOOPNE/LOOPE/LOOP
            int8_t rel = int8_t(read8(eip++));
            regs[REG_ECX]--;
            bool take = (regs[REG_ECX] != 0);
            if (op == 0xE0) take = take && !(eflags & FLAG_ZF);
            else if (op == 0xE1) take = take && (eflags & FLAG_ZF);
            if (take) eip += uint32_t(int32_t(rel));
            return true;
        }
        case 0xE3: { // JECXZ
            int8_t rel = int8_t(read8(eip++));
            if (regs[REG_ECX] == 0) eip += uint32_t(int32_t(rel));
            return true;
        }
        case 0xE8: { // CALL rel32
            int32_t rel = int32_t(read32(eip)); eip += 4;
            push32(eip);
            eip += uint32_t(rel);
            return true;
        }
        case 0xE9: { // JMP rel32
            int32_t rel = int32_t(read32(eip)); eip += 4;
            eip += uint32_t(rel);
            return true;
        }
        case 0xEB: { // JMP rel8
            int8_t rel = int8_t(read8(eip++));
            eip += uint32_t(int32_t(rel));
            return true;
        }

        case 0xF4: halted = true; return false; // HLT
        case 0xF5: eflags ^= FLAG_CF; return true; // CMC
        case 0xF8: eflags &= ~FLAG_CF; return true; // CLC
        case 0xF9: eflags |= FLAG_CF; return true;  // STC
        case 0xFC: eflags &= ~FLAG_DF; return true; // CLD
        case 0xFD: eflags |= FLAG_DF; return true;  // STD

        case 0xF6: { // Group 3 (8-bit)
            uint8_t m = read8(eip++);
            int sub = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t v = ((m >> 6) == 3) ? get_r8(m & 7) : read8(ea);
            switch (sub) {
                case 0: case 1: { uint8_t imm = read8(eip++); alu8(4, v, imm); break; }
                case 2: v = uint8_t(~v); if ((m >> 6) == 3) set_r8(m & 7, v); else write8(ea, v); break;
                case 3: { uint8_t r = alu8(5, 0, v); if ((m >> 6) == 3) set_r8(m & 7, r); else write8(ea, r); break; }
                case 4: { // MUL r/m8
                    uint16_t res = uint16_t(get_r8(0)) * uint16_t(v);
                    set_r16(0, res);
                    bool ov = (res >> 8) != 0;
                    eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                    break;
                }
                case 5: { // IMUL r/m8
                    int16_t res = int16_t(int8_t(get_r8(0))) * int16_t(int8_t(v));
                    set_r16(0, uint16_t(res));
                    bool ov = (res != int16_t(int8_t(res)));
                    eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                    break;
                }
                case 6: { // DIV r/m8
                    if (v == 0) { set_fault("DIV8 by zero", insn_eip); return false; }
                    uint16_t num = get_r16(0);
                    set_r8(0, uint8_t(num / v));
                    set_r8(4, uint8_t(num % v));
                    break;
                }
                case 7: { // IDIV r/m8
                    int8_t d = int8_t(v);
                    if (d == 0) { set_fault("IDIV8 by zero", insn_eip); return false; }
                    int16_t num = int16_t(get_r16(0));
                    set_r8(0, uint8_t(int8_t(num / d)));
                    set_r8(4, uint8_t(int8_t(num % d)));
                    break;
                }
            }
            return true;
        }

        case 0xF7: { // Group 3 (16/32-bit)
            uint8_t m = read8(eip++);
            int sub = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            if (op16) {
                uint16_t v = ((m >> 6) == 3) ? get_r16(m & 7) : read16(ea);
                switch (sub) {
                    case 0: case 1: { uint16_t imm = read16(eip); eip += 2; alu16(4, v, imm); break; }
                    case 2: v = uint16_t(~v); if ((m >> 6) == 3) set_r16(m & 7, v); else write16(ea, v); break;
                    case 3: { uint16_t r = alu16(5, 0, v); if ((m >> 6) == 3) set_r16(m & 7, r); else write16(ea, r); break; }
                    case 4: {
                        uint32_t res = uint32_t(get_r16(0)) * uint32_t(v);
                        set_r16(0, uint16_t(res)); set_r16(REG_EDX, uint16_t(res >> 16));
                        bool ov = (res >> 16) != 0;
                        eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                        break;
                    }
                    case 5: {
                        int32_t res = int32_t(int16_t(get_r16(0))) * int32_t(int16_t(v));
                        set_r16(0, uint16_t(res)); set_r16(REG_EDX, uint16_t(res >> 16));
                        bool ov = (res != int32_t(int16_t(res)));
                        eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                        break;
                    }
                    case 6: {
                        if (v == 0) { set_fault("DIV16 by zero", insn_eip); return false; }
                        uint32_t num = (uint32_t(get_r16(REG_EDX)) << 16) | get_r16(0);
                        set_r16(0, uint16_t(num / v)); set_r16(REG_EDX, uint16_t(num % v));
                        break;
                    }
                    case 7: {
                        int16_t d = int16_t(v);
                        if (d == 0) { set_fault("IDIV16 by zero", insn_eip); return false; }
                        int32_t num = int32_t((uint32_t(get_r16(REG_EDX)) << 16) | get_r16(0));
                        set_r16(0, uint16_t(int16_t(num / d))); set_r16(REG_EDX, uint16_t(int16_t(num % d)));
                        break;
                    }
                }
            } else {
                uint32_t v = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                switch (sub) {
                    case 0: case 1: { uint32_t imm = read32(eip); eip += 4; alu32(4, v, imm); break; }
                    case 2: v = ~v; if ((m >> 6) == 3) regs[m & 7] = v; else write32(ea, v); break;
                    case 3: { uint32_t r = alu32(5, 0, v); if ((m >> 6) == 3) regs[m & 7] = r; else write32(ea, r); break; }
                    case 4: {
                        uint64_t res = uint64_t(regs[0]) * uint64_t(v);
                        regs[0] = uint32_t(res); regs[REG_EDX] = uint32_t(res >> 32);
                        bool ov = (res >> 32) != 0;
                        eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                        break;
                    }
                    case 5: {
                        int64_t res = int64_t(int32_t(regs[0])) * int64_t(int32_t(v));
                        regs[0] = uint32_t(res); regs[REG_EDX] = uint32_t(res >> 32);
                        bool ov = (res != int64_t(int32_t(res)));
                        eflags = (eflags & ~(FLAG_CF | FLAG_OF)) | (ov ? (FLAG_CF | FLAG_OF) : 0);
                        break;
                    }
                    case 6: {
                        if (v == 0) { set_fault("DIV32 by zero", insn_eip); return false; }
                        uint64_t num = (uint64_t(regs[REG_EDX]) << 32) | regs[0];
                        regs[0] = uint32_t(num / v); regs[REG_EDX] = uint32_t(num % v);
                        break;
                    }
                    case 7: {
                        int32_t d = int32_t(v);
                        if (d == 0) { set_fault("IDIV32 by zero", insn_eip); return false; }
                        int64_t num = int64_t((uint64_t(regs[REG_EDX]) << 32) | regs[0]);
                        regs[0] = uint32_t(int32_t(num / d)); regs[REG_EDX] = uint32_t(int32_t(num % d));
                        break;
                    }
                }
            }
            return true;
        }

        case 0xFE: { // INC/DEC r/m8
            uint8_t m = read8(eip++);
            int sub = (m >> 3) & 7;
            uint32_t saved_cf = eflags & FLAG_CF;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            uint8_t v = ((m >> 6) == 3) ? get_r8(m & 7) : read8(ea);
            uint8_t r = alu8((sub == 1) ? 5 : 0, v, 1);
            eflags = (eflags & ~FLAG_CF) | saved_cf;
            if ((m >> 6) == 3) set_r8(m & 7, r); else write8(ea, r);
            return true;
        }

        case 0xFF: { // Group 5: INC/DEC/CALL/JMP/PUSH
            uint8_t m = read8(eip++);
            int sub = (m >> 3) & 7;
            uint32_t ea = ((m >> 6) == 3) ? 0 : decode_modrm_ea(m, addr16, seg_base);
            switch (sub) {
                case 0: case 1: {
                    uint32_t saved_cf = eflags & FLAG_CF;
                    if (op16) {
                        uint16_t v = ((m >> 6) == 3) ? get_r16(m & 7) : read16(ea);
                        uint16_t r = alu16((sub == 1) ? 5 : 0, v, 1);
                        if ((m >> 6) == 3) set_r16(m & 7, r); else write16(ea, r);
                    } else {
                        uint32_t v = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                        uint32_t r = alu32((sub == 1) ? 5 : 0, v, 1);
                        if ((m >> 6) == 3) regs[m & 7] = r; else write32(ea, r);
                    }
                    eflags = (eflags & ~FLAG_CF) | saved_cf;
                    return true;
                }
                case 2: { // CALL r/m32
                    uint32_t tgt = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                    push32(eip);
                    eip = tgt;
                    return true;
                }
                case 4: { // JMP r/m32
                    uint32_t tgt = ((m >> 6) == 3) ? regs[m & 7] : read32(ea);
                    eip = tgt;
                    return true;
                }
                case 6: { // PUSH r/m
                    if (op16) push16(((m >> 6) == 3) ? get_r16(m & 7) : read16(ea));
                    else push32(((m >> 6) == 3) ? regs[m & 7] : read32(ea));
                    return true;
                }
                default: {
                    char msg[128];
                    std::snprintf(msg, sizeof(msg), "Unsupported FF/%d opcode", sub);
                    set_fault(msg, insn_eip);
                    return false;
                }
            }
        }

        default: {
            char msg[128];
            std::snprintf(msg, sizeof(msg), "Unsupported opcode 0x%02X", op);
            set_fault(msg, insn_eip);
            return false;
        }
    }
}

uint64_t X86Cpu::run(uint64_t max_steps) {
    yield_requested = false;
    uint64_t ran = 0;
    while (ran < max_steps && !halted && !faulted && !yield_requested) {
        if (!step_one()) break;
        ++ran;
    }
    return ran;
}

uint32_t X86Cpu::call_stdcall(uint32_t func_addr, const std::vector<uint32_t>& args, uint64_t max_steps) {
    if (!func_addr || faulted || halted) return 0;
    uint32_t saved_eip = eip;
    uint32_t saved_esp = regs[REG_ESP];
    uint32_t saved_ebx = regs[REG_EBX];
    uint32_t saved_esi = regs[REG_ESI];
    uint32_t saved_edi = regs[REG_EDI];
    uint32_t saved_ebp = regs[REG_EBP];
    bool saved_yield = yield_requested;
    yield_requested = false;
    ++call_depth;

    for (int i = int(args.size()) - 1; i >= 0; --i) {
        push32(args[i]);
    }
    push32(CALLBACK_RET_ADDR);
    eip = func_addr;

    uint64_t steps = 0;
    while (steps < max_steps && !halted && !faulted) {
        if (eip == CALLBACK_RET_ADDR) break;
        if (!step_one()) {
            if (eip == CALLBACK_RET_ADDR) break;
            if (yield_requested) {
                yield_requested = false;
                steps += 50000;
                continue;
            }
            break;
        }
        ++steps;
    }

    --call_depth;
    uint32_t ret = regs[REG_EAX];
    if (eip != CALLBACK_RET_ADDR) regs[REG_ESP] = saved_esp;
    eip = saved_eip;
    regs[REG_EBX] = saved_ebx;
    regs[REG_ESI] = saved_esi;
    regs[REG_EDI] = saved_edi;
    regs[REG_EBP] = saved_ebp;
    yield_requested = saved_yield;
    return ret;
}

uint32_t X86Cpu::call_cdecl(uint32_t func_addr, const std::vector<uint32_t>& args, uint64_t max_steps) {
    if (!func_addr || faulted || halted) return 0;
    uint32_t saved_eip = eip;
    uint32_t saved_eflags = eflags;
    uint32_t saved_regs[8];
    std::memcpy(saved_regs, regs, sizeof(saved_regs));
    bool saved_yield = yield_requested;
    yield_requested = false;
    ++call_depth;

    for (int i = int(args.size()) - 1; i >= 0; --i) {
        push32(args[i]);
    }
    push32(CALLBACK_RET_ADDR);
    eip = func_addr;

    uint64_t steps = 0;
    while (steps < max_steps && !halted && !faulted) {
        if (eip == CALLBACK_RET_ADDR) break;
        if (!step_one()) {
            if (eip == CALLBACK_RET_ADDR) break;
            if (yield_requested) {
                yield_requested = false;
                steps += 50000;
                continue;
            }
            break;
        }
        ++steps;
    }

    --call_depth;
    uint32_t ret = regs[REG_EAX];
    std::memcpy(regs, saved_regs, sizeof(saved_regs));
    eip = saved_eip;
    eflags = saved_eflags;
    yield_requested = saved_yield;
    return ret;
}

} // namespace ftorig
