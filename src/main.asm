; =====================================================================
;  GBC / Chromatic 赤外線 学習リモコン
;  - 32KB ROM のみ（MBCなし・カートリッジRAMなし）
;  - CGB 専用、倍速モード (CPU 8.39MHz, 1 M-cycle = 0.4768us)
;
;  記録単位 1 unit = 28 M-cycles = 13.35us (= 38kHz搬送波の約半周期)
;  バッファ: $C300-$DFFF に 16bit LE で mark, space, mark, ... を交互に格納
; =====================================================================
INCLUDE "hw.inc"

DEF GAP        EQU 8      ; 受光なしが 8 unit (約107us) 続いたら mark 終了
DEF TIMEOUT_HI EQU $20    ; space が $2000 unit (約109ms) 続いたら記録終了
DEF MARK_MAX_HI EQU $80   ; mark が $8000 unit (約437ms) 続いたら異常終了
DEF BUF_START  EQU $C300
DEF BUF_END_HI EQU $E0
DEF PAGE_ENTRIES EQU 48   ; ダンプ画面 1ページ = 16行 x 3

DEF SHADOW_SIZE EQU 32*18

MACRO NOPS
    REPT \1
        nop
    ENDR
ENDM

; ---------------------------------------------------------------------
SECTION "Shadow", WRAM0[$C000]
wShadow:    ds SHADOW_SIZE        ; BGマップの影 (GDMAでVRAMへ転送)

SECTION "Vars", WRAM0[$C240]
wJoyCur:    ds 1
wJoyNew:    ds 1
wView:      ds 1                  ; 0=メイン 1=ダンプ
wLight:     ds 2                  ; 1フレーム中の受光サンプル数
wTrans:     ds 2                  ; 1フレーム中の受光状態変化回数
wCount:     ds 2                  ; 記録エントリ数
wPageStart: ds 2
wIdx:       ds 2
wStatus:    ds 2                  ; ステータス文字列ポインタ

; ---------------------------------------------------------------------
SECTION "Header", ROM0[$100]
    nop
    jp Start
    ds $150 - @, 0

SECTION "Main", ROM0[$150]
Start:
    di
    ld sp, $FFFE
    cp $11                  ; CGB/Chromatic なら A=$11
    jr z, .isCGB
.lock:
    halt
    jr .lock
.isCGB:
    ; --- 倍速モードへ ---
    ldh a, [rKEY1]
    bit 7, a
    jr nz, .fast
    ld a, $30
    ldh [rP1], a
    ld a, 1
    ldh [rKEY1], a
    stop
.fast:
    ; --- VBlankを待ってLCDオフ ---
.waitVB:
    ldh a, [rLY]
    cp 144
    jr c, .waitVB
    xor a
    ldh [rLCDC], a

    ; --- フォント (1bpp→2bpp) を $8000 へ ---
    ld hl, $8000
    ld de, Font
    ld bc, 64 * 8
.font:
    ld a, [de]
    inc de
    ld [hl+], a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .font

    ; --- BGマップ属性(VRAMバンク1)とマップをクリア ---
    ld a, 1
    ldh [rVBK], a
    ld hl, $9800
    ld bc, $400
    call ZeroMem
    xor a
    ldh [rVBK], a
    ld hl, $9800
    ld bc, $400
    call ZeroMem

    ; --- WRAM 変数クリア ---
    ld hl, $C000
    ld bc, BUF_START - $C000
    call ZeroMem

    ; --- BGパレット0 ---
    ld a, $80
    ldh [rBCPS], a
    ld hl, Palette
    ld b, 8
.pal:
    ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .pal

    xor a
    ldh [rSCX], a
    ldh [rSCY], a
    ld a, RP_IDLE
    ldh [rRP], a
    ld a, $FF
    ld [wJoyCur], a         ; 起動時に押されていたボタンは無視

    ld hl, StrReady
    call SetStatus
    call DrawScreen
    call ShowShadow

    ld a, %10010001         ; LCD on, BGタイル$8000, BGマップ$9800, BG on
    ldh [rLCDC], a

MainLoop:
    call SampleFrame        ; 受光状態をサンプリングしつつVBlank開始まで待つ
    call ShowShadow         ; 前フレームで作った画面を転送
    call ReadJoy
    call HandleInput
    call DrawScreen
    jr MainLoop

; ---------------------------------------------------------------------
; 1フレームの間 RP をポーリングし、受光サンプル数と変化回数を数える
; 戻ったときは VBlank 開始直後 (LY=144)
; ---------------------------------------------------------------------
MACRO SAMPLE
    ldh a, [rRP]
    and 2
    jr nz, .d\@
    inc hl
.d\@:
    cp b
    jr z, .s\@
    ld b, a
    inc de
.s\@:
ENDM

SampleFrame:
    ld hl, 0
    ld de, 0
    ldh a, [rRP]
    and 2
    ld b, a
.inVB:
    SAMPLE
    ldh a, [rLY]
    cp 144
    jr nc, .inVB
.active:
    SAMPLE
    ldh a, [rLY]
    cp 144
    jr c, .active
    ld a, l
    ld [wLight], a
    ld a, h
    ld [wLight + 1], a
    ld a, e
    ld [wTrans], a
    ld a, d
    ld [wTrans + 1], a
    ret

; ---------------------------------------------------------------------
; 影マップ → VRAM $9800 (GDMA, VBlank中に呼ぶこと)
; ---------------------------------------------------------------------
ShowShadow:
    ld a, HIGH(wShadow)
    ldh [rHDMA1], a
    ld a, LOW(wShadow)
    ldh [rHDMA2], a
    ld a, HIGH($9800)
    ldh [rHDMA3], a
    ld a, LOW($9800)
    ldh [rHDMA4], a
    ld a, SHADOW_SIZE / 16 - 1
    ldh [rHDMA5], a
    ret

; 画面を描いて、次のVBlankで即表示（長い処理の前に使う）
ShowNow:
    call DrawScreen
.w:
    ldh a, [rLY]
    cp 144
    jr nz, .w
    jp ShowShadow

; ---------------------------------------------------------------------
; ジョイパッド: bit0 A,1 B,2 Select,3 Start,4 右,5 左,6 上,7 下
; ---------------------------------------------------------------------
ReadJoy:
    ld a, $20               ; 十字キー
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld b, a
    ld a, $10               ; ボタン
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    or b
    ld b, a
    ld a, $30
    ldh [rP1], a
    ld a, [wJoyCur]
    cpl
    and b
    ld [wJoyNew], a
    ld a, b
    ld [wJoyCur], a
    ret

; 全ボタンが離されるまで待ち、押下状態をリセット
WaitRelease:
    xor a
    ldh [rP1], a            ; 十字キー・ボタン両方を選択
.loop:
    ldh a, [rP1]
    ldh a, [rP1]
    and $0F
    cp $0F
    jr nz, .loop
    ld a, $30
    ldh [rP1], a
    xor a
    ld [wJoyCur], a
    ld [wJoyNew], a
    ret

; ---------------------------------------------------------------------
HandleInput:
    ld a, [wJoyNew]
    ld b, a
    bit 2, b                ; SELECT: 画面切替
    jr z, .noSel
    ld a, [wView]
    xor 1
    ld [wView], a
    xor a
    ld [wPageStart], a
    ld [wPageStart + 1], a
    ret
.noSel:
    ld a, [wView]
    and a
    jr nz, .dump
    bit 0, b
    jp nz, DoLearn
    bit 1, b
    jp nz, DoSend
    ret
.dump:
    bit 7, b                ; 下: 次ページ
    jr z, .noDown
    ld a, [wPageStart]
    add PAGE_ENTRIES
    ld e, a
    ld a, [wPageStart + 1]
    adc 0
    ld d, a
    ld a, [wCount]
    ld c, a
    ld a, e
    sub c
    ld a, [wCount + 1]
    ld c, a
    ld a, d
    sbc c                   ; carry = (新開始 < 件数)
    ret nc
    ld a, e
    ld [wPageStart], a
    ld a, d
    ld [wPageStart + 1], a
    ret
.noDown:
    bit 6, b                ; 上: 前ページ
    ret z
    ld a, [wPageStart]
    sub PAGE_ENTRIES
    ld e, a
    ld a, [wPageStart + 1]
    sbc 0
    ret c
    ld [wPageStart + 1], a
    ld a, e
    ld [wPageStart], a
    ret

; ---------------------------------------------------------------------
; 学習: 最初の受光を待って mark/space の長さを記録する
;   ループは1周 28 M-cycles ちょうどになるよう調整してある
;   レジスタ: HL=書込先, BC=現在の長さ, D=連続非受光カウント
; ---------------------------------------------------------------------
DoLearn:
    ld hl, StrWaiting
    call SetStatus
    call ShowNow
    call WaitRelease        ; Aボタンを離すまで待つ

    ld a, RP_IDLE
    ldh [rRP], a
    xor a
    ldh [rP1], a            ; キャンセル判定用に全ボタン選択
    ld hl, BUF_START
.arm:
    ldh a, [rRP]
    and 2
    jr z, .go
    ldh a, [rP1]
    and $0F
    cp $0F
    jr z, .arm
    ; ボタンでキャンセル
    ld hl, StrCancel
    call SetStatus
    jp WaitRelease

.go:
    ld bc, 1
    ld d, 0
.markLoop:
    ldh a, [rRP]            ; 3
    and 2                   ; 2
    jr nz, .mDark           ; 2 / 3
    ld d, 0                 ; 2  受光 → 無受光カウンタをリセット
    nop                     ; 1
    nop                     ; 1
    jr .mCommon             ; 3  (受光パス 14)
.mDark:
    inc d                   ; 1
    ld a, d                 ; 1
    cp GAP                  ; 2
    jr nc, .markEnd         ; 2  (無受光パス 14)
.mCommon:
    inc bc                  ; 2
    ld a, b                 ; 1
    cp MARK_MAX_HI          ; 2
    jr nc, .tooLong         ; 2
    NOPS 4                  ; 4
    jr .markLoop            ; 3  → 計 28

.spaceLoop:
    ldh a, [rRP]            ; 3
    and 2                   ; 2
    jr z, .spaceEnd         ; 2
    inc bc                  ; 2
    ld a, b                 ; 1
    cp TIMEOUT_HI           ; 2
    jr nc, .finish          ; 2
    NOPS 11                 ; 11
    jr .spaceLoop           ; 3  → 計 28

.markEnd:
    ; mark長 = BC - (GAP-1)  （末尾の無受光ぶんを差し引く）
    ld a, c
    sub GAP - 1
    ld c, a
    ld a, b
    sbc 0
    ld b, a
    ld a, c
    ld [hl+], a
    ld a, b
    ld [hl+], a
    ld a, h
    cp BUF_END_HI
    jr z, .finish
    ld bc, GAP              ; 差し引いたぶんは space 側へ
    jr .spaceLoop

.spaceEnd:
    ld a, c
    ld [hl+], a
    ld a, b
    ld [hl+], a
    ld a, h
    cp BUF_END_HI
    jr z, .finish
    ld bc, 1
    ld d, 0
    jr .markLoop

.tooLong:
    xor a
    ld [wCount], a
    ld [wCount + 1], a
    ld hl, StrTooLong
    call SetStatus
    jp WaitRelease

.finish:
    ; 件数 = (HL - BUF_START) / 2
    ld a, l
    sub LOW(BUF_START)
    ld l, a
    ld a, h
    sbc HIGH(BUF_START)
    ld h, a
    srl h
    rr l
    ; 最後は mark で終わるように（件数を奇数に）
    bit 0, l
    jr nz, .odd
    ld a, l
    or h
    jr z, .odd
    dec hl
.odd:
    ld a, l
    ld [wCount], a
    ld a, h
    ld [wCount + 1], a
    ld hl, StrLearned
    call SetStatus
    jp WaitRelease

; ---------------------------------------------------------------------
; 送信: 記録した mark/space を 37.45kHz (56 M-cycles周期, duty 約1/3) で再生
; ---------------------------------------------------------------------
DoSend:
    ld a, [wCount]
    ld e, a
    ld a, [wCount + 1]
    ld d, a
    or e
    jr nz, .ok
    ld hl, StrEmpty
    jp SetStatus
.ok:
    push de
    ld hl, StrSending
    call SetStatus
    call ShowNow
    pop de
    ld hl, BUF_START
.next:
    push de
    ld a, [hl+]             ; mark (unit)
    ld c, a
    ld a, [hl+]
    ld b, a
    inc bc                  ; 搬送波周期数 = (unit+1)/2
    srl b
    rr c
    ld d, b
    ld e, c
    call Carrier
    pop de
    dec de
    ld a, d
    or e
    jr z, .end
    push de
    ld a, [hl+]             ; space (unit)
    ld e, a
    ld a, [hl+]
    ld d, a
    dec de                  ; 呼び出しオーバーヘッド分を1unit差し引く
    call Delay28
    pop de
    dec de
    ld a, d
    or e
    jr nz, .next
.end:
    ld a, RP_IDLE
    ldh [rRP], a
    ld hl, StrSent
    call SetStatus
    jp WaitRelease

; DE 周期ぶん搬送波を出す (DE>=1)。1周期 56 M-cycles
Carrier:
    ld a, RP_LED            ; 2
    ldh [rRP], a            ; 3  LED ON
    NOPS 14                 ; 14
    ld a, RP_IDLE           ; 2
    ldh [rRP], a            ; 3  LED OFF (ON時間 19 cycles ≒ 9us)
    dec de                  ; 2
    ld a, d                 ; 1
    or e                    ; 1
    ret z                   ; 2
    NOPS 23                 ; 23
    jr Carrier              ; 3  → 計 56

; DE unit (28 M-cycles) 待つ。DE=0 なら即戻る (DE=$FFFF も 0 扱い)
Delay28:
    ld a, d
    and e
    inc a
    ret z                   ; DE=$FFFF
    ld a, d
    or e
    ret z
.loop:
    dec de                  ; 2
    ld a, d                 ; 1
    or e                    ; 1
    ret z                   ; 2
    NOPS 19                 ; 19
    jr .loop                ; 3  → 計 28

; ---------------------------------------------------------------------
; 画面描画（影マップへ）
; ---------------------------------------------------------------------
DrawScreen:
    ld hl, wShadow
    ld bc, SHADOW_SIZE
    call ZeroMem
    ld a, [wView]
    and a
    jp nz, DrawDump
    ; fallthrough
DrawMain:
    ld hl, wShadow + 0 * 32 + 1
    ld de, StrTitle
    call PrintStr

    ld hl, wShadow + 2 * 32
    ld de, StrRP
    call PrintStr
    ldh a, [rRP]
    call PrintHex8

    ld hl, wShadow + 3 * 32
    ld de, StrLight
    call PrintStr
    ld a, [wLight + 1]
    ld d, a
    ld a, [wLight]
    ld e, a
    call PrintHex16
    inc hl
    ld a, d
    or e
    ld de, StrNoIR
    jr z, .pl
    ld de, StrIR
.pl:
    call PrintStr

    ld hl, wShadow + 4 * 32
    ld de, StrEdges
    call PrintStr
    ld a, [wTrans + 1]
    ld d, a
    ld a, [wTrans]
    ld e, a
    call PrintHex16

    ld hl, wShadow + 6 * 32
    ld de, StrCode
    call PrintStr
    ld a, [wCount + 1]
    ld d, a
    ld a, [wCount]
    ld e, a
    call PrintHex16

    ; 先頭の mark/space (リーダー) を表示
    ld a, d
    or e
    jr z, .noLead
    ld hl, wShadow + 7 * 32
    ld de, StrLead
    call PrintStr
    push hl
    ld hl, BUF_START
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]
    ld c, a
    ld b, [hl]
    pop hl
    call PrintHex16
    ld a, [wCount + 1]
    and a
    jr nz, .hasSpace
    ld a, [wCount]
    cp 2
    jr c, .noLead
.hasSpace:
    inc hl
    ld d, b
    ld e, c
    call PrintHex16
.noLead:

    ld a, [wStatus]
    ld e, a
    ld a, [wStatus + 1]
    ld d, a
    or e
    jr z, .noStatus
    ld hl, wShadow + 9 * 32
    call PrintStr
.noStatus:

    ld hl, wShadow + 12 * 32
    ld de, StrHelp1
    call PrintStr
    ld hl, wShadow + 13 * 32
    ld de, StrHelp2
    call PrintStr
    ld hl, wShadow + 15 * 32
    ld de, StrUnit
    call PrintStr
    ld hl, wShadow + 16 * 32
    ld de, StrUnit2
    jp PrintStr

DrawDump:
    ld hl, wShadow
    ld de, StrDump
    call PrintStr
    ld a, [wPageStart + 1]
    ld d, a
    ld a, [wPageStart]
    ld e, a
    call PrintHex16
    ld a, $2F - $20         ; '/'
    ld [hl+], a
    ld a, [wCount + 1]
    ld d, a
    ld a, [wCount]
    ld e, a
    call PrintHex16

    ld a, [wPageStart]
    ld [wIdx], a
    ld a, [wPageStart + 1]
    ld [wIdx + 1], a
    ld hl, wShadow + 1 * 32
    ld b, 16
.row:
    push bc
    push hl
    call IdxLessCount
    jr nc, .rowDone
    ld a, [wIdx + 1]
    ld d, a
    ld a, [wIdx]
    ld e, a
    call PrintHex16
    ld c, 3
.col:
    inc hl                  ; 空白
    call IdxLessCount
    jr nc, .rowDone
    push hl
    ld a, [wIdx]
    ld l, a
    ld a, [wIdx + 1]
    ld h, a
    add hl, hl
    ld de, BUF_START
    add hl, de
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    pop hl
    call PrintHex16
    ld a, [wIdx]
    add 1
    ld [wIdx], a
    ld a, [wIdx + 1]
    adc 0
    ld [wIdx + 1], a
    dec c
    jr nz, .col
.rowDone:
    pop hl
    ld de, 32
    add hl, de
    pop bc
    dec b
    jr nz, .row
    ld hl, wShadow + 17 * 32
    ld de, StrDumpHelp
    jp PrintStr

; carry = (wIdx < wCount)。D を破壊
IdxLessCount:
    ld a, [wCount + 1]
    ld d, a
    ld a, [wIdx + 1]
    cp d
    ret nz
    ld a, [wCount]
    ld d, a
    ld a, [wIdx]
    cp d
    ret

; ---------------------------------------------------------------------
; 小物
; ---------------------------------------------------------------------
; HL=先頭, BC=バイト数 を 0 埋め
ZeroMem:
    xor a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, ZeroMem
    ret

; HL=文字列ポインタ をステータスに設定
SetStatus:
    ld a, l
    ld [wStatus], a
    ld a, h
    ld [wStatus + 1], a
    ret

; DE=文字列(0終端) を HL へ
PrintStr:
    ld a, [de]
    inc de
    and a
    ret z
    sub $20
    ld [hl+], a
    jr PrintStr

; DE を16進4桁で HL へ
PrintHex16:
    ld a, d
    call PrintHex8
    ld a, e
    ; fallthrough
; A を16進2桁で HL へ
PrintHex8:
    push af
    swap a
    call PrintNib
    pop af
PrintNib:
    and $0F
    cp 10
    jr c, .dig
    add 7                   ; 'A'-'0'-10
.dig:
    add $30 - $20           ; '0' のタイル番号
    ld [hl+], a
    ret

; ---------------------------------------------------------------------
SECTION "Data", ROM0
Palette:
    dw $7FFF, $56B5, $294A, $0000

StrTitle:    db "CHROMATIC IR LEARN", 0
StrRP:       db "RP   : ", 0
StrLight:    db "LIGHT: ", 0
StrIR:       db "[[ IR [[", 0
StrNoIR:     db "--", 0
StrEdges:    db "EDGES: ", 0
StrCode:     db "CODE : ", 0
StrLead:     db "LEAD : ", 0
StrHelp1:    db "A:LEARN  B:SEND", 0
StrHelp2:    db "SELECT:DUMP VIEW", 0
StrUnit:     db "VALUES ARE HEX", 0
StrUnit2:    db "1 UNIT = 13.35US", 0
StrDump:     db "DUMP ", 0
StrDumpHelp: db "UP/DN:PAGE SEL:BACK", 0
StrReady:    db "READY", 0
StrWaiting:  db "AIM REMOTE+PRESS..", 0
StrCancel:   db "CANCELLED", 0
StrTooLong:  db "ERR: LIGHT TOO LONG", 0
StrLearned:  db "LEARNED!", 0
StrEmpty:    db "NOTHING LEARNED", 0
StrSending:  db "SENDING...", 0
StrSent:     db "SENT", 0

INCLUDE "font.inc"
