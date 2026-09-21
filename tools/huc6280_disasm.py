#!/usr/bin/env python3
"""HuC6280 (65C02 superset) disassembler -- #129: written to trace roms/game.pce
against jcapture2's o_rom_a captures rather than hand-reading hex. Covers the
base 65C02 set plus HuC6280's own opcodes (TAM/TMA, TAI/TII/TDD/TIN/TIA block
transfer -- 6 operand bytes: src16, dst16, len16, not 4 -- got this wrong on
the first pass and it silently misaligned everything after the first TAI),
ST0-2, CLA/CLX/CLY, SAX/SAY/SXY, BSR.

Usage: huc6280_disasm.py <rom_file> <physical_start_hex> <count> [logical_start_hex]
  physical_start: byte offset into the ROM file (o_rom_a is already physical/flat)
  logical_start:  what to print as the $-address (defaults to physical_start) --
                  pass this when physical_start sits behind an MPR mapping you've
                  confirmed (e.g. reset with MPR7=0 maps logical $E000-FFFF onto
                  physical page 0, so physical 0x23d -> logical $e23d)."""
import sys

# addressing mode -> operand byte length (not counting opcode)
MODES = {
    'imp': 0, 'acc': 0, 'imm': 1, 'zp': 1, 'zpx': 1, 'zpy': 1,
    'izx': 1, 'izy': 1, 'zpind': 1, 'ind': 2, 'abs': 2, 'absx': 2, 'absy': 2,
    'iax': 2, 'rel': 1, 'zprel': 2, 'block': 6, 'imm2': 2,
}

# name, mode  (65C02 base set)
OPC = {
0x00:('BRK','imp'),0x01:('ORA','izx'),0x04:('TSB','zp'),0x05:('ORA','zp'),
0x06:('ASL','zp'),0x07:('RMB0','zp'),0x08:('PHP','imp'),0x09:('ORA','imm'),
0x0A:('ASL','acc'),0x0C:('TSB','abs'),0x0D:('ORA','abs'),0x0E:('ASL','abs'),
0x0F:('BBR0','zprel'),
0x10:('BPL','rel'),0x11:('ORA','izy'),0x12:('ORA','zpind'),0x14:('TRB','zp'),
0x15:('ORA','zpx'),0x16:('ASL','zpx'),0x17:('RMB1','zp'),0x18:('CLC','imp'),
0x19:('ORA','absy'),0x1A:('INC','acc'),0x1C:('TRB','abs'),0x1D:('ORA','absx'),
0x1E:('ASL','absx'),0x1F:('BBR1','zprel'),
0x20:('JSR','abs'),0x21:('AND','izx'),0x22:('SXY','imp'),0x23:('ST0','imm'),
0x24:('BIT','zp'),0x25:('AND','zp'),0x26:('ROL','zp'),0x27:('RMB2','zp'),
0x28:('PLP','imp'),0x29:('AND','imm'),0x2A:('ROL','acc'),0x2C:('BIT','abs'),
0x2D:('AND','abs'),0x2E:('ROL','abs'),0x2F:('BBR2','zprel'),
0x30:('BMI','rel'),0x31:('AND','izy'),0x32:('AND','zpind'),0x33:('ST1','imm'),
0x34:('BIT','zpx'),0x35:('AND','zpx'),0x36:('ROL','zpx'),0x37:('RMB3','zp'),
0x38:('SEC','imp'),0x39:('AND','absy'),0x3A:('DEC','acc'),0x3C:('BIT','absx'),
0x3D:('AND','absx'),0x3E:('ROL','absx'),0x3F:('BBR3','zprel'),
0x40:('RTI','imp'),0x41:('EOR','izx'),0x43:('TMA','imm'),0x44:('BSR','rel'),
0x45:('EOR','zp'),0x46:('LSR','zp'),0x47:('RMB4','zp'),0x48:('PHA','imp'),
0x49:('EOR','imm'),0x4A:('LSR','acc'),0x4C:('JMP','abs'),0x4D:('EOR','abs'),
0x4E:('LSR','abs'),0x4F:('BBR4','zprel'),
0x50:('BVC','rel'),0x51:('EOR','izy'),0x52:('EOR','zpind'),0x53:('TAM','imm'),
0x54:('CSL','imp'),0x55:('EOR','zpx'),0x56:('LSR','zpx'),0x57:('RMB5','zp'),
0x58:('CLI','imp'),0x59:('EOR','absy'),0x5A:('PHY','imp'),0x5D:('EOR','absx'),
0x5E:('LSR','absx'),0x5F:('BBR5','zprel'),
0x60:('RTS','imp'),0x61:('ADC','izx'),0x62:('CLA','imp'),0x64:('STZ','zp'),
0x65:('ADC','zp'),0x66:('ROR','zp'),0x67:('RMB6','zp'),0x68:('PLA','imp'),
0x69:('ADC','imm'),0x6A:('ROR','acc'),0x6C:('JMP','ind'),0x6D:('ADC','abs'),
0x6E:('ROR','abs'),0x6F:('BBR6','zprel'),
0x70:('BVS','rel'),0x71:('ADC','izy'),0x72:('ADC','zpind'),0x73:('TII','block'),
0x74:('STZ','zpx'),0x75:('ADC','zpx'),0x76:('ROR','zpx'),0x77:('RMB7','zp'),
0x78:('SEI','imp'),0x79:('ADC','absy'),0x7A:('PLY','imp'),0x7C:('JMP','iax'),
0x7D:('ADC','absx'),0x7E:('ROR','absx'),0x7F:('BBR7','zprel'),
0x80:('BRA','rel'),0x81:('STA','izx'),0x82:('CLX','imp'),0x83:('TST','imm2'),
0x84:('STY','zp'),0x85:('STA','zp'),0x86:('STX','zp'),0x87:('SMB0','zp'),
0x88:('DEY','imp'),0x89:('BIT','imm'),0x8A:('TXA','imp'),0x8C:('STY','abs'),
0x8D:('STA','abs'),0x8E:('STX','abs'),0x8F:('BBS0','zprel'),
0x90:('BCC','rel'),0x91:('STA','izy'),0x92:('STA','zpind'),0x93:('TST','imm2'),
0x94:('STY','zpx'),0x95:('STA','zpx'),0x96:('STX','zpy'),0x97:('SMB1','zp'),
0x98:('TYA','imp'),0x99:('STA','absy'),0x9A:('TXS','imp'),0x9B:('TST','imm2'),
0x9C:('STZ','abs'),0x9D:('STA','absx'),0x9E:('STZ','absx'),0x9F:('BBS1','zprel'),
0xA0:('LDY','imm'),0xA1:('LDA','izx'),0xA2:('LDX','imm'),0xA3:('TST','imm2'),
0xA4:('LDY','zp'),0xA5:('LDA','zp'),0xA6:('LDX','zp'),0xA7:('SMB2','zp'),
0xA8:('TAY','imp'),0xA9:('LDA','imm'),0xAA:('TAX','imp'),0xAC:('LDY','abs'),
0xAD:('LDA','abs'),0xAE:('LDX','abs'),0xAF:('BBS2','zprel'),
0xB0:('BCS','rel'),0xB1:('LDA','izy'),0xB2:('LDA','zpind'),0xB3:('TST','imm2'),
0xB4:('LDY','zpx'),0xB5:('LDA','zpx'),0xB6:('LDX','zpy'),0xB7:('SMB3','zp'),
0xB8:('CLV','imp'),0xB9:('LDA','absy'),0xBA:('TSX','imp'),0xBC:('LDY','absx'),
0xBD:('LDA','absx'),0xBE:('LDX','absy'),0xBF:('BBS3','zprel'),
0xC0:('CPY','imm'),0xC1:('CMP','izx'),0xC2:('CLY','imp'),0xC3:('TDD','block'),
0xC4:('CPY','zp'),0xC5:('CMP','zp'),0xC6:('DEC','zp'),0xC7:('SMB4','zp'),
0xC8:('INY','imp'),0xC9:('CMP','imm'),0xCA:('DEX','imp'),0xCC:('CPY','abs'),
0xCD:('CMP','abs'),0xCE:('DEC','abs'),0xCF:('BBS4','zprel'),
0xD0:('BNE','rel'),0xD1:('CMP','izy'),0xD2:('CMP','zpind'),0xD3:('TIN','block'),
0xD4:('CSH','imp'),0xD5:('CMP','zpx'),0xD6:('DEC','zpx'),0xD7:('SMB5','zp'),
0xD8:('CLD','imp'),0xD9:('CMP','absy'),0xDA:('PHX','imp'),0xDD:('CMP','absx'),
0xDE:('DEC','absx'),0xDF:('BBS5','zprel'),
0xE0:('CPX','imm'),0xE1:('SBC','izx'),0xE3:('TIA','block'),0xE4:('CPX','zp'),
0xE5:('SBC','zp'),0xE6:('INC','zp'),0xE7:('SMB6','zp'),0xE8:('INX','imp'),
0xE9:('SBC','imm'),0xEA:('NOP','imp'),0xEC:('CPX','abs'),0xED:('SBC','abs'),
0xEE:('INC','abs'),0xEF:('BBS6','zprel'),
0xF0:('BEQ','rel'),0xF1:('SBC','izy'),0xF2:('SBC','zpind'),0xF3:('TAI','block'),
0xF4:('SET','imp'),0xF5:('SBC','zpx'),0xF6:('INC','zpx'),0xF7:('SMB7','zp'),
0xF8:('SED','imp'),0xF9:('SBC','absy'),0xFA:('PLX','imp'),0xFD:('SBC','absx'),
0xFE:('INC','absx'),0xFF:('BBS7','zprel'),
}

def disasm(data, start, count, base_logical):
    a = start
    out = []
    for _ in range(count):
        op = data[a]
        if op not in OPC:
            out.append((a, base_logical + (a-start), f".byte ${op:02x}", 1))
            a += 1
            continue
        name, mode = OPC[op]
        ln = MODES[mode]
        operand = data[a+1:a+1+ln]
        pc_after = a + 1 + ln
        logical = base_logical + (a - start)
        if mode == 'imp' or mode == 'acc':
            txt = name
        elif mode == 'imm':
            txt = f"{name} #${operand[0]:02x}"
        elif mode == 'zp':
            txt = f"{name} ${operand[0]:02x}"
        elif mode == 'zpx':
            txt = f"{name} ${operand[0]:02x},x"
        elif mode == 'zpy':
            txt = f"{name} ${operand[0]:02x},y"
        elif mode == 'izx':
            txt = f"{name} (${operand[0]:02x},x)"
        elif mode == 'izy':
            txt = f"{name} (${operand[0]:02x}),y"
        elif mode == 'zpind':
            txt = f"{name} (${operand[0]:02x})"
        elif mode == 'ind':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} (${v:04x})"
        elif mode == 'abs':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} ${v:04x}"
        elif mode == 'absx':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} ${v:04x},x"
        elif mode == 'absy':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} ${v:04x},y"
        elif mode == 'ind_abs':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} (${v:04x})"
        elif mode == 'iax':
            v = operand[0] | (operand[1]<<8)
            txt = f"{name} (${v:04x},x)"
        elif mode == 'rel':
            off = operand[0]
            if off >= 0x80: off -= 0x100
            target = (base_logical + (pc_after - start)) + off
            txt = f"{name} ${target:04x}"
        elif mode == 'zprel':
            zp = operand[0]; off = operand[1]
            if off >= 0x80: off -= 0x100
            target = (base_logical + (pc_after - start)) + off
            txt = f"{name} ${zp:02x},${target:04x}"
        elif mode == 'imm2':
            txt = f"{name} #${operand[0]:02x},${operand[1]:02x}"
        elif mode == 'block':
            v1 = operand[0] | (operand[1]<<8)
            v2 = operand[2] | (operand[3]<<8)
            v3 = operand[4] | (operand[5]<<8)
            txt = f"{name} src=${v1:04x} dst=${v2:04x} len=${v3:04x}"
        else:
            txt = f"{name} ???"
        out.append((a, logical, txt, 1+ln))
        a = pc_after
    return out

if __name__ == '__main__':
    romfile = sys.argv[1]
    phys_start = int(sys.argv[2], 0)
    count = int(sys.argv[3])
    logical_start = int(sys.argv[4], 0) if len(sys.argv) > 4 else phys_start
    data = open(romfile, 'rb').read()
    for phys, log, txt, ln in disasm(data, phys_start, count, logical_start):
        raw = ' '.join(f'{b:02x}' for b in data[phys:phys+ln])
        print(f'{phys:06x}  ${log:04x}: {raw:<10} {txt}')
