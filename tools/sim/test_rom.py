#!/usr/bin/env python3
"""irlearn.gbc を PC のシミュレータ（gbsim.py）とファームの保管（libcart.so）で動かして確かめる。

    make && tools/sim/build.sh && python3 tools/sim/test_rom.py [-v]

-v で、途中の画面を表示する。赤外線は「受光部が包絡線を返す」場合と「搬送波をそのまま
返す」場合の両方を作る。送信は LED の点滅の時刻から mark/space の長さを測って比べる。
"""

import bisect
from collections import Counter
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gbsim import (GB, KEY_A, KEY_B, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_SELECT,  # noqa: E402
                   KEY_START, KEY_UP, Cart)

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
ROM = open(os.path.join(ROOT, "irlearn.gbc"), "rb").read()
VERBOSE = "-v" in sys.argv

MHZ = 2.097152          # 倍速の M サイクル
UNIT_US = 28 / MHZ      # 13.35us
CART_DIR = 0xBB00
failures = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures.append(what)


def show(gb, title=""):
    if VERBOSE:
        print(f"---- {title}")
        for row in gb.screen():
            print("  |" + row)


def text(gb):
    return "\n".join(gb.screen())


def tap(gb, keys, hold=3, after=4):
    gb.keys = keys
    gb.frames(hold)
    gb.keys = 0
    gb.frames(after)


def boot(cart):
    if cart:
        cart.boot()
    gb = GB(ROM, cart)
    gb.frames(8)
    return gb


class Signal:
    """mark/space (us) の並びを、t0 (M サイクル) から受光させる"""

    def __init__(self, t0, pattern_us, carrier=None):
        """carrier = (周波数 kHz, 点灯の割合)。None なら受光部が包絡線を返す"""
        self.starts, self.ends = [], []
        t = t0
        for i, d in enumerate(pattern_us):
            c = round(d * MHZ)
            if i % 2 == 0:
                self.starts.append(t)
                self.ends.append(t + c)
            t += c
        self.end = t
        self.carrier = None
        if carrier:
            khz, duty = carrier
            period = MHZ * 1000 / khz  # M サイクル
            self.carrier = (period, period * duty)

    def __call__(self, cyc):
        i = bisect.bisect_right(self.starts, cyc) - 1
        if i < 0 or cyc >= self.ends[i]:
            return False
        if self.carrier:  # 受光部が搬送波の点滅をそのまま返す
            period, on = self.carrier
            return (cyc - self.starts[i]) % period < on
        return True


def nec(addr, cmd):
    bits = []
    for byte in (addr, addr ^ 0xFF, cmd, cmd ^ 0xFF):
        bits += [(byte >> k) & 1 for k in range(8)]
    p = [9000, 4500]
    for b in bits:
        p += [560, 1690 if b else 560]
    p += [560]
    return p


def learn(gb, start_keys, pattern, carrier=None, offset=0):
    """start_keys で学習を始め、リモコンの信号を見せて、終わるまで回す。
    offset (M サイクル) で、学習ループと信号の位相をずらす"""
    gb.keys = start_keys
    gb.frames(3)
    gb.keys = 0
    gb.frames(3)  # WaitRelease のあと、受光待ち
    sig = Signal(gb.cycles + 20000 + offset, pattern, carrier)
    gb.ir = sig
    gb.run(sig.end - gb.cycles + int(0.15 * MHZ * 1e6))  # 信号 + 終わりの判定 (109ms)
    gb.frames(10)  # 保存など
    gb.ir = None


def waveform(gb, since):
    """LED のログ → [mark_us, space_us, ...]、搬送波の周期と ON の長さ"""
    log = [(c, v) for c, v in gb.led_log if c >= since]
    ons = [c for c, v in log if v == 1]
    on_len = {c2 - c1 for (c1, v1), (c2, v2) in zip(log, log[1:]) if v1 == 1 and v2 == 0}
    periods = {b - a for a, b in zip(ons, ons[1:]) if b - a < 100}
    groups = []
    for c in ons:
        if groups and c - groups[-1][-1] <= 60:
            groups[-1].append(c)
        else:
            groups.append([c])
    out = []
    for i, gp in enumerate(groups):
        out.append((gp[-1] - gp[0] + 56) / MHZ)
        if i + 1 < len(groups):
            out.append((groups[i + 1][0] - gp[-1] - 56) / MHZ)
    return out, periods, on_len


def same_wave(got, want, tol_us):
    if len(got) != len(want):
        return False, f"{len(got)} entries, want {len(want)}"
    worst = max(abs(a - b) for a, b in zip(got, want))
    return worst <= tol_us, f"worst error {worst:.1f}us"


def dir_entry(cart, r, b):
    e = CART_DIR + r * 0x80 + 8 + b * 10
    name = bytes(cart.win[e + i] for i in range(8)).decode()
    return name, cart.win[e + 8] | cart.win[e + 9] << 8


def remote_name(cart, r):
    e = CART_DIR + r * 0x80
    return bytes(cart.win[e + i] for i in range(8)).decode()


def type_name(gb, name):
    """名前の入力画面で、空白から name を入れる（上キーで文字を進める）"""
    charset = " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-+./:!?#*()"
    for i, ch in enumerate(name):
        for _ in range(charset.index(ch)):
            tap(gb, KEY_UP, 1, 1)
        if i < len(name) - 1:
            tap(gb, KEY_RIGHT, 1, 1)


def main():
    pat = nec(0x00, 0x45)

    # ---- カートなし：ADHOC TEST（前の版と同じ操作）----
    gb = boot(None)
    show(gb, "boot, no cart")
    check("NO CART STORAGE" in text(gb), "no cart: home says NO CART STORAGE")
    tap(gb, KEY_A)  # リモコン 1 を開く → カートがないので開かない
    check(gb.screen()[0].strip() == "IR REMOTE LEARNER", "no cart: a remote does not open")
    for _ in range(8):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    show(gb, "adhoc")
    check("ADHOC TEST" in gb.screen()[0], "adhoc screen opens")
    learn(gb, KEY_A, pat)
    show(gb, "adhoc learned")
    t = text(gb)
    check("LEARNED!" in t, "adhoc: learned")
    check("CODE : 0043" in t, "adhoc: 67 entries (0043)")
    lead = [r for r in gb.screen() if r.startswith("LEAD")]
    check(bool(lead) and lead[0].startswith("LEAD : 02A"), f"adhoc: leader mark ~02A2 ({lead})")
    since = gb.cycles
    tap(gb, KEY_B, 3, 10)  # B: 送信
    w, periods, on_len = waveform(gb, since)
    ok, msg = same_wave(w, pat, 60)
    check(ok, f"adhoc: sent waveform matches the NEC code ({msg})")
    check(periods == {56} and on_len == {19}, f"adhoc: carrier 56 cycles, on 19 ({periods}, {on_len})")
    tap(gb, KEY_SELECT)
    show(gb, "adhoc dump")
    check(gb.screen()[0].startswith("DUMP 0000/0043"), "adhoc: dump view")
    tap(gb, KEY_SELECT)
    tap(gb, KEY_START)
    check(gb.screen()[0].strip() == "IR REMOTE LEARNER", "adhoc: START goes home")

    # 学習ループが RP を読む間隔：1 unit (28) に 3 回、9〜10 サイクルおき
    tap(gb, KEY_A)
    reads = []
    gb.keys = KEY_A
    gb.frames(3)
    gb.keys = 0
    gb.frames(3)
    sig = Signal(gb.cycles + 20000, pat)
    gb.ir = lambda c: (reads.append(c), sig(c))[1]
    gb.run(sig.end - gb.cycles + int(0.15 * MHZ * 1e6))
    gb.frames(10)
    gb.ir = None
    # 学習の間（最初の受光から、信号の終わり + 終わりの判定 109ms まで）だけを見る
    t_end = sig.end + int(0.109 * MHZ * 1e6)
    lr = [c for c in reads if sig.starts[0] <= c < t_end]
    gaps = Counter(b - a for a, b in zip(lr, lr[1:]))
    loop_gaps = {g for g, n in gaps.items() if n > len(lr) // 100}
    check(loop_gaps == {9, 10}, f"learn loop reads RP every 9-10 cycles ({sorted(gaps.most_common(5))})")
    check(sum(n for g, n in gaps.items() if g > 10) <= 2 * len(pat),
          f"longer gaps only at the mark/space changes ({sorted(g for g in gaps if g > 10)})")

    # 搬送波の点滅をそのまま返す受光部でも、点灯が短くても、位相がどうでも同じ値になる
    cases = [((38, 1 / 2), 0), ((40, 1 / 3), 0), ((36, 1 / 3), 0)]
    cases += [((38, d), off) for d in (1 / 3, 1 / 4, 1 / 5) for off in (0, 5, 9, 14, 19, 23)]
    for (khz, duty), off in cases:
        name = f"{khz}kHz duty 1/{round(1 / duty)} offset {off}"
        learn(gb, KEY_A, pat, carrier=(khz, duty), offset=off)
        lead2 = [r for r in gb.screen() if r.startswith("LEAD")]
        since = gb.cycles
        tap(gb, KEY_B, 3, 10)
        w, _, _ = waveform(gb, since)
        ok, msg = same_wave(w, pat, 60)
        check("CODE : 0043" in text(gb) and ok, f"raw carrier {name}: {lead2[0] if lead2 else '?'}, sent {msg}")
    # 受光を待っている間は、ボタンでやめられる
    gb.keys = KEY_A
    gb.frames(3)
    gb.keys = 0
    gb.frames(3)
    check("AIM REMOTE" in text(gb), "learning waits for light")
    gb.keys = KEY_B
    gb.frames(2)
    gb.keys = 0
    gb.frames(3)
    check("CANCELLED" in text(gb) and "CODE : 0043" in text(gb), "a key cancels learning, the code is kept")
    tap(gb, KEY_START)

    # ---- カートあり（フラッシュは空）----
    cart = Cart()
    cart.lib.sim_flash_wipe()
    gb = boot(cart)
    show(gb, "boot, cart")
    check("STORAGE FREE 100%" in text(gb), "cart: storage 100% free")
    check(" 0 KEYS" in gb.screen()[2], "cart: remote 1 has no keys")

    # リモコン 1 の名前
    tap(gb, KEY_START)
    show(gb, "rename remote")
    check("REMOTE NAME" in gb.screen()[0], "rename remote screen")
    type_name(gb, "LIGHT")
    tap(gb, KEY_A, 3, 8)
    check(remote_name(cart, 0) == "LIGHT   ", f"remote 1 named LIGHT ({remote_name(cart, 0)!r})")
    show(gb, "home after rename")

    # リモコン 1 → ボタン 1 を学習（未学習なので A で学習）
    tap(gb, KEY_A)
    show(gb, "remote 1")
    check(gb.screen()[0].startswith("REMOTE 1: LIGHT"), "remote 1 opens")
    learn(gb, KEY_A, pat)
    show(gb, "after learning button 1")
    check("SAVED" in text(gb), "button 1: learned and saved")
    name, n = dir_entry(cart, 0, 0)
    check(n == 67, f"button 1: 67 entries in the cart ({n})")
    check(gb.screen()[2].endswith("0043"), "button 1: list shows 0043")
    check(cart.lib.sim_flash_writes() >= 2, "flash written")

    # ボタン 2 に別のコード（長め：エアコン風 300 ビット）
    long_pat = [3400, 1750] + [x for i in range(300) for x in (430, 1300 if i % 3 == 0 else 430)] + [430]
    tap(gb, KEY_DOWN, 1, 1)
    learn(gb, KEY_A, long_pat)
    name, n2 = dir_entry(cart, 0, 1)
    check(n2 == len(long_pat), f"button 2: {len(long_pat)} entries ({n2})")

    # ボタン 1 を送る（A）。カートから読み出して送る
    tap(gb, KEY_UP, 1, 1)
    since = gb.cycles
    tap(gb, KEY_A, 3, 12)
    w, periods, on_len = waveform(gb, since)
    ok, msg = same_wave(w, pat, 60)
    check(ok, f"button 1: sent waveform matches ({msg})")

    # メニュー → NAME で "ON"
    tap(gb, KEY_START)
    show(gb, "menu")
    check("REPEAT SEND" in text(gb), "menu opens")
    for _ in range(3):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    type_name(gb, "ON")
    tap(gb, KEY_A, 3, 8)
    check(dir_entry(cart, 0, 0)[0] == "ON      ", f"button 1 named ON ({dir_entry(cart, 0, 0)[0]!r})")
    show(gb, "after naming button 1")

    # メニュー → REPEAT SEND：間隔 6 フレームで何回か送り、B を押している間に止まる
    tap(gb, KEY_START)
    tap(gb, KEY_DOWN, 1, 1)
    since = gb.cycles
    tap(gb, KEY_A, 3, 2)
    gb.frames(60)
    show(gb, "repeat")
    row = [r for r in gb.screen() if r.startswith("SENT")]
    sent = int(row[0].split(":")[1]) if row else -1
    w, _, _ = waveform(gb, since)
    frames_sent = len(w) // 68 + 1
    check(sent >= 3 and abs(sent - frames_sent) <= 1, f"repeat: SENT {sent}, LED bursts for {frames_sent} codes")
    gb.keys = KEY_B
    gb.frames(12)
    gb.keys = 0
    gb.frames(4)
    check("REPEAT STOPPED" in text(gb), "repeat: B stops")

    # ボタン 3 を消す（中身なし）→ ボタン 2 を消す：確認のあと
    tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_START)
    for _ in range(5):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    check("A AGAIN TO ERASE" in text(gb), "erase asks for confirmation")
    tap(gb, KEY_A, 3, 8)
    check(dir_entry(cart, 0, 1)[1] == 0, "button 2 erased")
    check(dir_entry(cart, 0, 0)[1] == 67, "button 1 kept after erasing button 2")

    # ダンプ（メニュー → DUMP）
    tap(gb, KEY_UP, 1, 1)
    tap(gb, KEY_START)
    for _ in range(4):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    show(gb, "dump of button 1")
    check(gb.screen()[0].startswith("DUMP 0000/0043"), "dump of button 1")
    tap(gb, KEY_B)

    # ADHOC TEST の信号はボタンを使っても残る（WRAM バンクが別）
    tap(gb, KEY_B)  # ホームへ
    for _ in range(8):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    learn(gb, KEY_A, pat[:3])  # 短い信号
    check("CODE : 0003" in text(gb), "adhoc with cart: 3 entries")
    tap(gb, KEY_START)
    for _ in range(8):
        tap(gb, KEY_UP, 1, 1)
    tap(gb, KEY_A)
    tap(gb, KEY_A, 3, 12)  # ボタン 1 を送る（バンク 3 に読み出す）
    tap(gb, KEY_B)
    for _ in range(8):
        tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    check("CODE : 0003" in text(gb), "adhoc code survives using a button")
    tap(gb, KEY_START)

    # キャリア試験：出しっぱなし → どれかのキーで止まる
    tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_A)
    show(gb, "carrier")
    since = gb.cycles
    gb.keys = KEY_A
    gb.frames(3)
    gb.keys = 0
    gb.run(int(0.02 * MHZ * 1e6))
    log = [c for c, v in gb.led_log if c >= since and v == 1]
    on_len = {b - a for (a, va), (b, vb) in zip(gb.led_log, gb.led_log[1:]) if a >= since and va == 1 and vb == 0}
    per = {b - a for a, b in zip(log, log[1:])}
    check(per == {56} and on_len == {19} and len(log) > 600, f"steady carrier: {len(log)} periods, {per}, on {on_len}")
    gb.keys = KEY_B
    gb.frames(2)
    gb.keys = 0
    gb.frames(4)
    n_after = len(gb.led_log)
    gb.frames(4)
    check(len(gb.led_log) == n_after and gb.rp & 1 == 0, "steady carrier stops on a key, LED off")
    check("CARRIER OFF" in text(gb), "carrier off status")
    tap(gb, KEY_RIGHT)
    check("BURST" in text(gb), "burst pattern selected")
    since = gb.cycles
    gb.keys = KEY_A
    gb.frames(3)
    gb.keys = 0
    gb.run(int(0.02 * MHZ * 1e6))
    gb.keys = KEY_B
    gb.frames(2)
    gb.keys = 0
    gb.frames(4)
    w, per, on_len = waveform(gb, since)
    marks, spaces = w[0::2][1:-1], w[1::2][1:-1]
    check(marks and all(abs(m - 614) < 30 for m in marks) and all(abs(s - 1200) < 40 for s in spaces),
          f"burst: marks {sorted(set(round(m) for m in marks))}us, spaces {sorted(set(round(s) for s in spaces))}us")

    # ---- 電源を入れ直す：名前とコードが残る ----
    gb = boot(cart)
    show(gb, "after reboot")
    check(gb.screen()[2].startswith(">1 LIGHT") and " 1 KEYS" in gb.screen()[2], "reboot: LIGHT with 1 key")
    tap(gb, KEY_A)
    check(gb.screen()[2].endswith("0043") and " ON " in gb.screen()[2], "reboot: button 1 ON 0043")

    # ---- 保存の途中で電源が切れた：前の状態が残る ----
    tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_DOWN, 1, 1)
    cart.lib.sim_fail_next_program()
    learn(gb, KEY_A, pat)
    check("ERR: FLASH WRITE" in text(gb), "failed flash write is reported")
    gb = boot(cart)
    tap(gb, KEY_A)
    check(gb.screen()[4].endswith("----") and gb.screen()[2].endswith("0043"),
          "after a broken write the previous save is loaded")

    # ---- 1 つのコードの上限（2047 エントリ）----
    tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_DOWN, 1, 1)
    tap(gb, KEY_DOWN, 1, 1)
    huge = [500, 500] * 1100 + [500]
    learn(gb, KEY_A, huge)
    check(dir_entry(cart, 0, 3)[1] == 2047, f"a code longer than the buffer stops at 2047 ({dir_entry(cart, 0, 3)[1]})")

    print(f"lowest SP {gb.min_sp:04X}")
    print("FAILED: " + "; ".join(failures) if failures else "all passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
