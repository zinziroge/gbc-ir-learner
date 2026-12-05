"""irlearn.gbc を PC で動かすための最小の CGB シミュレータ。

- CPU は SM83 の全命令（割り込みなし。この ROM は割り込みを使わない）。M サイクルを数える
- ハードウェアは ROM が使うものだけ：LY、ジョイパッド (P1)、赤外線ポート (RP)、倍速の切替
  (KEY1 + STOP)、VRAM/WRAM のバンク、GDMA。画面は描かず、BG マップを文字として読む
- カートの窓 (A000-BFFF) は、ファームの store.c と cart.c を PC 用にした libcart.so
  （tools/sim/build.sh）に任せる。cart=None ならカートなし（窓は $FF）

使い方は tools/sim/test_rom.py を見る。
"""

import ctypes
import os

ZF, NF, HF, CF = 0x80, 0x40, 0x20, 0x10
B, C, D, E, H, L, F, A = range(8)

DOTS_PER_LINE = 456
LINES = 154

# ReadJoy のビット
KEY_A, KEY_B, KEY_SELECT, KEY_START = 0x01, 0x02, 0x04, 0x08
KEY_RIGHT, KEY_LEFT, KEY_UP, KEY_DOWN = 0x10, 0x20, 0x40, 0x80


class SimError(Exception):
    pass


class Cart:
    """libcart.so（ファームの store.c + cart.c）を使うカート"""

    def __init__(self, lib_path=None):
        if lib_path is None:
            here = os.path.dirname(os.path.abspath(__file__))
            lib_path = os.path.join(here, "..", "..", "build", "sim", "libcart.so")
        self.lib = ctypes.CDLL(lib_path)
        self.lib.sim_window.restype = ctypes.POINTER(ctypes.c_uint8)
        self.lib.sim_flash.restype = ctypes.POINTER(ctypes.c_uint8)
        self.lib.sim_write.argtypes = [ctypes.c_uint16, ctypes.c_uint8]
        self.win = self.lib.sim_window()
        self.results = []  # 命令の結果

    def boot(self):
        self.lib.sim_boot()

    def read(self, a):
        return self.win[a]

    def write(self, a, v):
        r = self.lib.sim_write(a, v)
        if r & 0x100:
            self.results.append(r & 0xFF)


class GB:
    def __init__(self, rom, cart=None):
        self.rom = bytes(rom)
        self.cart = cart
        self.vram = [bytearray(0x2000), bytearray(0x2000)]
        self.wram = [bytearray(os.urandom(0x1000)) for _ in range(8)]  # 電源投入時はでたらめ
        self.hram = bytearray(0x7F)
        self.io = bytearray(0x80)
        self.io[0x40] = 0x91  # 起動 ROM のあとは LCD オン
        self.ie = 0
        # CGB の起動 ROM のあと
        self.r = [0x00, 0x00, 0xFF, 0x56, 0x00, 0x0D, 0x80, 0x11]
        self.sp = 0xFFFE
        self.pc = 0x0100
        self.cycles = 0  # M サイクル
        self.dots = 0
        self.double = False
        self.key1 = 0
        self.vbk = 0
        self.svbk = 1
        self.p1sel = 0x30
        self.keys = 0  # 押しているキー（KEY_*）
        self.rp = 0
        self.ir = None  # ir(cycles) -> True なら受光中
        self.led_log = []  # (cycles, 0/1) LED が変わったとき
        self.hdma = [0, 0, 0, 0]
        self.min_sp = 0xFFFF
        self.ops = [None] * 256
        self.cbops = [None] * 256
        self._build()

    # ---- メモリ ----
    def rd(self, a):
        if a < 0x8000:
            return self.rom[a]
        if a < 0xA000:
            return self.vram[self.vbk][a - 0x8000]
        if a < 0xC000:
            return self.cart.read(a) if self.cart else 0xFF
        if a < 0xD000:
            return self.wram[0][a - 0xC000]
        if a < 0xE000:
            return self.wram[self.svbk][a - 0xD000]
        if a < 0xFE00:
            return self.rd(a - 0x2000)
        if a < 0xFF00:
            return 0xFF
        if a < 0xFF80:
            return self.io_rd(a)
        if a < 0xFFFF:
            return self.hram[a - 0xFF80]
        return self.ie

    def wr(self, a, v):
        if a < 0x8000:
            raise SimError(f"write {v:02X} to ROM {a:04X} at PC {self.pc:04X}")
        if a < 0xA000:
            self.vram[self.vbk][a - 0x8000] = v
        elif a < 0xC000:
            if self.cart:
                self.cart.write(a, v)
        elif a < 0xD000:
            self.wram[0][a - 0xC000] = v
        elif a < 0xE000:
            self.wram[self.svbk][a - 0xD000] = v
        elif a < 0xFE00:
            self.wr(a - 0x2000, v)
        elif a < 0xFF00:
            pass
        elif a < 0xFF80:
            self.io_wr(a, v)
        elif a < 0xFFFF:
            self.hram[a - 0xFF80] = v
        else:
            self.ie = v

    def lcd_on(self):
        return bool(self.io[0x40] & 0x80)

    def ly(self):
        if not self.lcd_on():
            return 0
        return (self.dots // DOTS_PER_LINE) % LINES

    def io_rd(self, a):
        if a == 0xFF00:
            low = 0x0F
            if not self.p1sel & 0x10:
                low &= ~(self.keys >> 4) & 0x0F
            if not self.p1sel & 0x20:
                low &= ~self.keys & 0x0F
            return 0xC0 | self.p1sel | low
        if a == 0xFF44:
            return self.ly()
        if a == 0xFF4D:
            return 0x7E | self.key1 | (0x80 if self.double else 0)
        if a == 0xFF4F:
            return 0xFE | self.vbk
        if a == 0xFF56:
            v = (self.rp & 0xC1) | 0x3C | 0x02
            if (self.rp & 0xC0) == 0xC0 and self.ir and self.ir(self.cycles):
                v &= ~0x02
            return v
        if a == 0xFF70:
            return 0xF8 | self.svbk
        return self.io[a - 0xFF00]

    def io_wr(self, a, v):
        if a == 0xFF00:
            self.p1sel = v & 0x30
        elif a == 0xFF4D:
            self.key1 = v & 1
        elif a == 0xFF4F:
            self.vbk = v & 1
        elif 0xFF51 <= a <= 0xFF54:
            self.hdma[a - 0xFF51] = v
        elif a == 0xFF55:
            if v & 0x80:
                raise SimError("HBlank DMA is not simulated")
            n = ((v & 0x7F) + 1) * 16
            src = (self.hdma[0] << 8 | self.hdma[1]) & 0xFFF0
            dst = (self.hdma[2] << 8 | self.hdma[3]) & 0x1FF0
            if self.lcd_on() and self.ly() < 144:
                raise SimError(f"GDMA outside VBlank (LY {self.ly()}) at PC {self.pc:04X}")
            for i in range(n):
                self.vram[self.vbk][(dst + i) & 0x1FFF] = self.rd((src + i) & 0xFFFF)
        elif a == 0xFF56:
            if (v ^ self.rp) & 1:
                self.led_log.append((self.cycles, v & 1))
            self.rp = v
        elif a == 0xFF70:
            self.svbk = (v & 7) or 1
        elif a == 0xFF40:
            if v & 0x80 and not self.lcd_on():
                self.dots = 0  # LCD を入れると LY=0 から
            self.io[0x40] = v
        else:
            self.io[a - 0xFF00] = v

    # ---- 実行 ----
    def run(self, mcycles):
        end = self.cycles + mcycles
        ops, rd = self.ops, self.rd
        while self.cycles < end:
            pc = self.pc
            if pc >= 0x8000:
                raise SimError(f"PC left the ROM: {pc:04X}")
            op = rd(pc)
            self.pc = (pc + 1) & 0xFFFF
            c = ops[op]()
            self.cycles += c
            self.dots += c * (2 if self.double else 4)
            if self.sp < self.min_sp:
                self.min_sp = self.sp

    def frame_cycles(self):
        return LINES * DOTS_PER_LINE // (2 if self.double else 4)

    def frames(self, n):
        self.run(n * self.frame_cycles())

    def screen(self):
        """BG マップ（VRAM バンク 0 の 9800）を 18 行の文字列に"""
        rows = []
        for y in range(18):
            s = ""
            for x in range(20):
                t = self.vram[0][0x1800 + y * 32 + x]
                s += "#" if t == 0x3B else chr(t + 0x20) if t < 0x40 else "?"
            rows.append(s.rstrip())
        return rows

    def us(self, cycles):
        """M サイクル → us（倍速 2.097152MHz）"""
        return cycles * 1e6 / (2 * 1048576)

    # ---- 命令 ----
    def _build(self):
        r = self.r
        rd, wr = self.rd, self.wr
        g = self

        def imm8():
            v = rd(g.pc)
            g.pc = (g.pc + 1) & 0xFFFF
            return v

        def imm16():
            lo = imm8()
            return lo | imm8() << 8

        def hl():
            return r[H] << 8 | r[L]

        def get(i):
            return rd(r[H] << 8 | r[L]) if i == 6 else r[i]

        def put(i, v):
            if i == 6:
                wr(r[H] << 8 | r[L], v)
            else:
                r[i] = v

        def rp_get(p):
            return g.sp if p == 3 else r[2 * p] << 8 | r[2 * p + 1]

        def rp_set(p, v):
            v &= 0xFFFF
            if p == 3:
                g.sp = v
            else:
                r[2 * p], r[2 * p + 1] = v >> 8, v & 0xFF

        def rp2_get(p):
            return r[A] << 8 | r[F] if p == 3 else rp_get(p)

        def rp2_set(p, v):
            if p == 3:
                r[A], r[F] = (v >> 8) & 0xFF, v & 0xF0
            else:
                rp_set(p, v)

        def push(v):
            g.sp = (g.sp - 1) & 0xFFFF
            wr(g.sp, v >> 8)
            g.sp = (g.sp - 1) & 0xFFFF
            wr(g.sp, v & 0xFF)

        def pop():
            lo = rd(g.sp)
            g.sp = (g.sp + 1) & 0xFFFF
            hi = rd(g.sp)
            g.sp = (g.sp + 1) & 0xFFFF
            return lo | hi << 8

        def cond(k):
            f = r[F]
            return (not f & ZF, bool(f & ZF), not f & CF, bool(f & CF))[k]

        def alu(k, v):
            a = r[A]
            if k <= 1:  # ADD, ADC
                c = 1 if k == 1 and r[F] & CF else 0
                res = a + v + c
                f = (HF if (a & 0xF) + (v & 0xF) + c > 0xF else 0) | (CF if res > 0xFF else 0)
                res &= 0xFF
                r[A] = res
            elif k in (2, 3, 7):  # SUB, SBC, CP
                c = 1 if k == 3 and r[F] & CF else 0
                res = a - v - c
                f = NF | (HF if (a & 0xF) - (v & 0xF) - c < 0 else 0) | (CF if res < 0 else 0)
                res &= 0xFF
                if k != 7:
                    r[A] = res
            elif k == 4:
                res, f = a & v, HF
                r[A] = res
            elif k == 5:
                res, f = a ^ v, 0
                r[A] = res
            else:
                res, f = a | v, 0
                r[A] = res
            r[F] = f | (ZF if res == 0 else 0)

        def sp_plus_imm():
            d = imm8()
            sd = d - 256 if d & 0x80 else d
            sp = g.sp
            f = (HF if (sp & 0xF) + (d & 0xF) > 0xF else 0) | (CF if (sp & 0xFF) + d > 0xFF else 0)
            r[F] = f
            return (sp + sd) & 0xFFFF

        def make(op):
            x, y, z = op >> 6, (op >> 3) & 7, op & 7
            p, q = y >> 1, y & 1
            if x == 0:
                if z == 0:
                    if y == 0:
                        return lambda: 1
                    if y == 1:
                        def f():
                            a = imm16()
                            wr(a, g.sp & 0xFF)
                            wr((a + 1) & 0xFFFF, g.sp >> 8)
                            return 5
                        return f
                    if y == 2:
                        def f():
                            imm8()
                            if g.key1 & 1:
                                g.double = not g.double
                                g.key1 = 0
                                return 1
                            raise SimError(f"STOP without a speed switch at {g.pc:04X}")
                        return f
                    if y == 3:
                        def f():
                            d = imm8()
                            g.pc = (g.pc + (d - 256 if d & 0x80 else d)) & 0xFFFF
                            return 3
                        return f
                    k = y - 4
                    def f():
                        d = imm8()
                        if cond(k):
                            g.pc = (g.pc + (d - 256 if d & 0x80 else d)) & 0xFFFF
                            return 3
                        return 2
                    return f
                if z == 1:
                    if q == 0:
                        def f():
                            rp_set(p, imm16())
                            return 3
                        return f
                    def f():
                        a, b = hl(), rp_get(p)
                        s = a + b
                        r[F] = (r[F] & ZF) | (HF if (a & 0xFFF) + (b & 0xFFF) > 0xFFF else 0) | (CF if s > 0xFFFF else 0)
                        rp_set(2, s)
                        return 2
                    return f
                if z == 2:
                    def addr():
                        if p == 0:
                            return rp_get(0)
                        if p == 1:
                            return rp_get(1)
                        a = hl()
                        rp_set(2, a + (1 if p == 2 else -1))
                        return a
                    if q == 0:
                        def f():
                            wr(addr(), r[A])
                            return 2
                        return f
                    def f():
                        r[A] = rd(addr())
                        return 2
                    return f
                if z == 3:
                    dd = 1 if q == 0 else -1
                    def f():
                        rp_set(p, rp_get(p) + dd)
                        return 2
                    return f
                if z == 4:
                    def f():
                        v = get(y)
                        n = (v + 1) & 0xFF
                        put(y, n)
                        r[F] = (r[F] & CF) | (ZF if n == 0 else 0) | (HF if (v & 0xF) == 0xF else 0)
                        return 3 if y == 6 else 1
                    return f
                if z == 5:
                    def f():
                        v = get(y)
                        n = (v - 1) & 0xFF
                        put(y, n)
                        r[F] = (r[F] & CF) | NF | (ZF if n == 0 else 0) | (HF if (v & 0xF) == 0 else 0)
                        return 3 if y == 6 else 1
                    return f
                if z == 6:
                    def f():
                        put(y, imm8())
                        return 3 if y == 6 else 2
                    return f
                # z == 7
                def f():
                    a, fl = r[A], r[F]
                    if y == 0:
                        c = a >> 7
                        r[A] = ((a << 1) | c) & 0xFF
                        r[F] = CF if c else 0
                    elif y == 1:
                        c = a & 1
                        r[A] = (a >> 1) | (c << 7)
                        r[F] = CF if c else 0
                    elif y == 2:
                        c = a >> 7
                        r[A] = ((a << 1) | (1 if fl & CF else 0)) & 0xFF
                        r[F] = CF if c else 0
                    elif y == 3:
                        c = a & 1
                        r[A] = (a >> 1) | (0x80 if fl & CF else 0)
                        r[F] = CF if c else 0
                    elif y == 4:  # DAA
                        if not fl & NF:
                            if fl & CF or a > 0x99:
                                a += 0x60
                                fl |= CF
                            if fl & HF or (a & 0x0F) > 0x09:
                                a += 0x06
                        else:
                            if fl & CF:
                                a -= 0x60
                            if fl & HF:
                                a -= 0x06
                        a &= 0xFF
                        r[A] = a
                        r[F] = (fl & (NF | CF)) | (ZF if a == 0 else 0)
                    elif y == 5:
                        r[A] = a ^ 0xFF
                        r[F] = fl | NF | HF
                    elif y == 6:
                        r[F] = (fl & ZF) | CF
                    else:
                        r[F] = (fl & ZF) | (0 if fl & CF else CF)
                    return 1
                return f
            if x == 1:
                if y == 6 and z == 6:
                    def f():
                        raise SimError(f"HALT at {g.pc - 1:04X} (no interrupts in this ROM)")
                    return f
                cyc = 2 if y == 6 or z == 6 else 1
                def f():
                    put(y, get(z))
                    return cyc
                return f
            if x == 2:
                cyc = 2 if z == 6 else 1
                def f():
                    alu(y, get(z))
                    return cyc
                return f
            # x == 3
            if z == 0:
                if y < 4:
                    def f():
                        if cond(y):
                            g.pc = pop()
                            return 5
                        return 2
                    return f
                if y == 4:
                    def f():
                        wr(0xFF00 | imm8(), r[A])
                        return 3
                    return f
                if y == 5:
                    def f():
                        g.sp = sp_plus_imm()
                        return 4
                    return f
                if y == 6:
                    def f():
                        r[A] = rd(0xFF00 | imm8())
                        return 3
                    return f
                def f():
                    rp_set(2, sp_plus_imm())
                    return 3
                return f
            if z == 1:
                if q == 0:
                    def f():
                        rp2_set(p, pop())
                        return 3
                    return f
                if p <= 1:
                    def f():
                        g.pc = pop()
                        return 4
                    return f
                if p == 2:
                    def f():
                        g.pc = hl()
                        return 1
                    return f
                def f():
                    g.sp = hl()
                    return 2
                return f
            if z == 2:
                if y < 4:
                    def f():
                        a = imm16()
                        if cond(y):
                            g.pc = a
                            return 4
                        return 3
                    return f
                if y == 4:
                    def f():
                        wr(0xFF00 | r[C], r[A])
                        return 2
                    return f
                if y == 5:
                    def f():
                        wr(imm16(), r[A])
                        return 4
                    return f
                if y == 6:
                    def f():
                        r[A] = rd(0xFF00 | r[C])
                        return 2
                    return f
                def f():
                    r[A] = rd(imm16())
                    return 4
                return f
            if z == 3:
                if y == 0:
                    def f():
                        g.pc = imm16()
                        return 4
                    return f
                if y == 1:
                    def f():
                        return g.cbops[imm8()]()
                    return f
                if y in (6, 7):
                    return lambda: 1  # DI / EI（割り込みは使わない）
            if z == 4 and y < 4:
                def f():
                    a = imm16()
                    if cond(y):
                        push(g.pc)
                        g.pc = a
                        return 6
                    return 3
                return f
            if z == 5:
                if q == 0:
                    def f():
                        push(rp2_get(p))
                        return 4
                    return f
                if p == 0:
                    def f():
                        a = imm16()
                        push(g.pc)
                        g.pc = a
                        return 6
                    return f
            if z == 6:
                def f():
                    alu(y, imm8())
                    return 2
                return f
            if z == 7:
                def f():
                    push(g.pc)
                    g.pc = y * 8
                    return 4
                return f

            def bad():
                raise SimError(f"illegal opcode {op:02X} at {g.pc - 1:04X}")
            return bad

        def make_cb(op):
            x, y, z = op >> 6, (op >> 3) & 7, op & 7
            if x == 0:
                def f():
                    v = get(z)
                    c_in = 1 if r[F] & CF else 0
                    if y == 0:
                        c = v >> 7
                        n = ((v << 1) | c) & 0xFF
                    elif y == 1:
                        c = v & 1
                        n = (v >> 1) | (c << 7)
                    elif y == 2:
                        c = v >> 7
                        n = ((v << 1) | c_in) & 0xFF
                    elif y == 3:
                        c = v & 1
                        n = (v >> 1) | (c_in << 7)
                    elif y == 4:
                        c = v >> 7
                        n = (v << 1) & 0xFF
                    elif y == 5:
                        c = v & 1
                        n = (v >> 1) | (v & 0x80)
                    elif y == 6:
                        c = 0
                        n = ((v << 4) | (v >> 4)) & 0xFF
                    else:
                        c = v & 1
                        n = v >> 1
                    put(z, n)
                    r[F] = (ZF if n == 0 else 0) | (CF if c else 0)
                    return 4 if z == 6 else 2
                return f
            if x == 1:
                def f():
                    v = get(z)
                    r[F] = (r[F] & CF) | HF | (0 if v & (1 << y) else ZF)
                    return 3 if z == 6 else 2
                return f
            mask = 1 << y

            def f():
                v = get(z)
                put(z, v & ~mask & 0xFF if x == 2 else v | mask)
                return 4 if z == 6 else 2
            return f

        for op in range(256):
            self.ops[op] = make(op)
            self.cbops[op] = make_cb(op)
