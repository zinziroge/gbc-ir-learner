; =====================================================================
;  GBC / Chromatic 赤外線 学習リモコン
;  - 32KB ROM（MBCなし）。CGB 専用、倍速モード (CPU 8.39MHz, 1 M-cycle = 0.4768us)
;  - リモコン 8 台 × ボタン 12 個。学習したコードは RP2350B カート（firmware/）が
;    A000-BFFF の窓を通して預かり、カートのフラッシュに保存する（src/cart.inc）
;  - ADHOC TEST: 前の版と同じく 1 信号だけ学習して、値を見て、送る（保存しない）。
;    カートがないとき（エミュレータなど）は ADHOC TEST とキャリア試験だけ使える
;
;  記録単位 1 unit = 28 M-cycles = 13.35us (= 38kHz搬送波の約半周期)
;  作業バッファ: WRAM の D000-DFFF（バンク切替）。D000 にエントリ数、D002- に 16bit LE で
;  mark, space, mark, ... を交互に格納。ADHOC TEST はバンク 2、ボタンの操作はバンク 3 を使い、
;  ボタンを使っても ADHOC TEST の信号は消えない
; =====================================================================
INCLUDE "hw.inc"
INCLUDE "cart.inc"

DEF GAP        EQU 8      ; 受光なしが 8 unit (約107us) 続いたら mark 終了
; 長さの上限は、数えている BC の B のビットで見る（学習ループでは A がふさがっているので bit 命令で）
DEF TIMEOUT_BIT  EQU 5    ; space が $2000 unit (約109ms) 続いたら記録終了（6 = 219ms, 7 = 437ms）
DEF MARK_MAX_BIT EQU 7    ; mark が $8000 unit (約437ms) 続いたら異常終了
DEF wCount     EQU $D000  ; 作業バッファのエントリ数（バンクごと）
DEF BUF_START  EQU $D002
DEF BUF_END    EQU BUF_START + MAX_ENTRIES * 2   ; $E000
DEF BUF_END_HI EQU HIGH(BUF_END)
ASSERT BUF_END == $E000
DEF BANK_ADHOC EQU 2      ; ADHOC TEST の作業バッファ
DEF BANK_WORK  EQU 3      ; ボタンの操作の作業バッファ
DEF PAGE_ENTRIES EQU 48   ; ダンプ画面 1ページ = 16行 x 3

DEF SHADOW_SIZE EQU 32*18
DEF STATUS_ROW  EQU 14

; 画面 (wView)
DEF V_HOME    EQU 0       ; リモコンの一覧と道具
DEF V_REMOTE  EQU 1       ; 1 台のボタンの一覧
DEF V_MENU    EQU 2       ; ボタンの操作メニュー
DEF V_REPEAT  EQU 3       ; 連続送信
DEF V_NAME    EQU 4       ; 名前の入力
DEF V_DUMP    EQU 5       ; 作業バッファの16進表示
DEF V_MONITOR EQU 6       ; ADHOC TEST: 受光の様子と、1 信号の学習・送信（保存しない）
DEF V_CARRIER EQU 7       ; キャリア試験

DEF HOME_MONITOR EQU N_REMOTES          ; ホームの項目: リモコン 8 台のあとに道具 2 つ
DEF HOME_CARRIER EQU N_REMOTES + 1
DEF HOME_ITEMS   EQU N_REMOTES + 2

DEF MENU_SEND    EQU 0
DEF MENU_REPEAT  EQU 1
DEF MENU_LEARN   EQU 2
DEF MENU_NAME    EQU 3
DEF MENU_DUMP    EQU 4
DEF MENU_ERASE   EQU 5
DEF MENU_ITEMS   EQU 6

; ジョイパッドのビット（ReadJoy）
DEF PAD_A      EQU 0
DEF PAD_B      EQU 1
DEF PAD_SELECT EQU 2
DEF PAD_START  EQU 3
DEF PAD_RIGHT  EQU 4
DEF PAD_LEFT   EQU 5
DEF PAD_UP     EQU 6
DEF PAD_DOWN   EQU 7

DEF REPEAT_DELAY EQU 20   ; 十字キーを押し続けたときのリピート開始 (フレーム)
DEF REPEAT_RATE  EQU 4    ; リピートの間隔 (フレーム)

DEF GAP_DEFAULT  EQU 6    ; 連続送信の間隔 (フレーム、約100ms)
DEF GAP_MAX      EQU 99

DEF BURST_ON     EQU 23   ; キャリア試験のバースト: 23 周期 (614us) 点灯
DEF BURST_OFF    EQU 90   ;                         90 unit (1.2ms) 消灯

DEF CMD_WAIT     EQU 23   ; カートの応答待ち 23 x 0.44s ≒ 10s（フラッシュの消去を含む）

DEF CHARSET_LEN  EQU 48   ; 名前に使える文字の数 (CharSet)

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
wRepTimer:  ds 1                  ; 十字キーのリピート
wView:      ds 1
wHomeCur:   ds 1                  ; ホームのカーソル
wMenuCur:   ds 1                  ; メニューのカーソル
wRemote:    ds 1                  ; 選んでいるリモコン 0-7
wButton:    ds 1                  ; 選んでいるボタン 0-11
wDumpBack:  ds 1                  ; ダンプ画面から戻る画面
wNameBack:  ds 1                  ; 名前の入力から戻る画面
wNameKind:  ds 1                  ; 0=リモコンの名前 1=ボタンの名前
wNamePos:   ds 1
wNameBuf:   ds NAME_LEN
wCart:      ds 1                  ; 1=カートに保存できる
wSeq:       ds 1                  ; カートへの命令の通し番号
wConfirm:   ds 1                  ; 1=消去の確認待ち
wGap:       ds 1                  ; 連続送信の間隔 (フレーム)
wGapLeft:   ds 1
wRepeatCnt: ds 2                  ; 連続送信した回数
wPattern:   ds 1                  ; キャリア試験 0=出しっぱなし 1=バースト
wLight:     ds 2                  ; 1フレーム中の受光サンプル数
wTrans:     ds 2                  ; 1フレーム中の受光状態変化回数
wPageStart: ds 2
wIdx:       ds 2
wStatus:    ds 2                  ; ステータス文字列ポインタ (0=なし)

; ---------------------------------------------------------------------
SECTION "Header", ROM0[$100]
    nop
    jp Start
    ds $150 - @, 0

SECTION "Main", ROM0[$150]
Start:
    di
    ld sp, $D000            ; スタックは WRAM バンク 0 の C300-CFFF（バンク切替の外）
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

    ; --- WRAM 変数クリア（影マップと変数、2 つの作業バッファのエントリ数） ---
    ld hl, $C000
    ld bc, $300
    call ZeroMem
    ld a, BANK_ADHOC
    ldh [rSVBK], a
    xor a
    ld [wCount], a
    ld [wCount + 1], a
    ld a, BANK_WORK
    ldh [rSVBK], a
    xor a
    ld [wCount], a
    ld [wCount + 1], a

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
    ld a, GAP_DEFAULT
    ld [wGap], a

    call DetectCart
    ld hl, 0                ; カートがなければ下の行に出るので、ステータスはなし
    ld a, [wCart]
    and a
    jr z, .status
    ld hl, StrReady
    ld a, [CART_STORE]
    cp 2                    ; 保存が壊れていて、空で始めた
    jr nz, .status
    ld hl, StrStoreBroken
.status:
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

HandleInput:
    ld a, [wView]
    ld hl, InputTable
    jp JumpTable

DrawScreen:
    ld hl, wShadow
    ld bc, SHADOW_SIZE
    call ZeroMem
    ld a, [wView]
    ld hl, DrawTable
    jp JumpTable

InputTable:
    dw InHome, InRemote, InMenu, InRepeat, InName, InDump, InMonitor, InCarrier
DrawTable:
    dw DrawHome, DrawRemote, DrawMenu, DrawRepeat, DrawName, DrawDump, DrawMonitor, DrawCarrier

; HL = dw の表, A = 番号 → その番地へ飛ぶ
JumpTable:
    add a
    add l
    ld l, a
    adc h
    sub l
    ld h, a
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    jp hl

; A = 画面。作業バッファのバンクを選び、ステータスと消去の確認を消す
SetView:
    ld [wView], a
    ld b, BANK_WORK
    cp V_MONITOR
    jr z, .adhoc
    cp V_DUMP
    jr nz, .bank
    ld a, [wDumpBack]       ; ADHOC TEST から開いたダンプ
    cp V_MONITOR
    jr nz, .bank
.adhoc:
    ld b, BANK_ADHOC
.bank:
    ld a, b
    ldh [rSVBK], a
    xor a
    ld [wConfirm], a
    ld [wStatus], a
    ld [wStatus + 1], a
    ret

; カートの窓に "IRLC" があれば wCart=1
DetectCart:
    xor a
    ld [wCart], a
    ld hl, CART_MAGIC
    ld de, StrMagic
    ld b, 4
.cmp:
    ld a, [de]
    cp [hl]
    ret nz
    inc de
    inc hl
    dec b
    jr nz, .cmp
    ld a, [CART_VER]
    cp CART_VERSION
    ret nz
    ld a, [CART_DONE]       ; 前の命令の通し番号から続ける
    ld [wSeq], a
    ld a, 1
    ld [wCart], a
    ret

; カートがなければステータスを出して carry=1
NeedCart:
    ld a, [wCart]
    and a                   ; carry=0
    ret nz
    ld hl, StrNoCart
    call SetStatus
    scf
    ret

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
; wJoyNew: 押された瞬間。十字キーは押し続けるとリピートする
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
    ld c, a                 ; 前のフレーム
    cpl
    and b
    ld [wJoyNew], a
    ld a, b
    ld [wJoyCur], a
    cp c
    jr nz, .resetRep
    and $F0                 ; 押し続けている十字キー
    ret z
    ld hl, wRepTimer
    dec [hl]
    ret nz
    ld [hl], REPEAT_RATE
    ld c, a
    ld a, [wJoyNew]
    or c
    ld [wJoyNew], a
    ret
.resetRep:
    ld a, REPEAT_DELAY
    ld [wRepTimer], a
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

; [HL] のカーソルを上下キーで動かす (0..B-1、端で回り込む)
MoveCursor:
    ld a, [wJoyNew]
    bit PAD_UP, a
    jr z, .noUp
    ld a, [hl]
    and a
    jr nz, .dec
    ld a, b
.dec:
    dec a
    jr .store
.noUp:
    bit PAD_DOWN, a
    ret z
    ld a, [hl]
    inc a
    cp b
    jr c, .store
    xor a
.store:
    ld [hl], a
    xor a
    ld [wConfirm], a
    ret

; =====================================================================
;  画面ごとの入力
; =====================================================================
InHome:
    ld hl, wHomeCur
    ld b, HOME_ITEMS
    call MoveCursor
    ld a, [wJoyNew]
    bit PAD_A, a
    jr nz, .open
    bit PAD_START, a
    ret z
    ; START: リモコンの名前を変える
    ld a, [wHomeCur]
    cp N_REMOTES
    ret nc
    ld [wRemote], a
    call NeedCart
    ret c
    ld a, [wRemote]
    call DirRemote
    xor a                   ; リモコンの名前
    jp StartName
.open:
    ld a, [wHomeCur]
    cp HOME_MONITOR
    jr z, .monitor
    cp HOME_CARRIER
    jr z, .carrier
    ld [wRemote], a
    call NeedCart
    ret c
    xor a
    ld [wButton], a
    ld a, V_REMOTE
    jp SetView
.monitor:
    ld a, V_MONITOR
    jp SetView
.carrier:
    ld a, V_CARRIER
    jp SetView

InRemote:
    ld hl, wButton
    ld b, N_BUTTONS
    call MoveCursor
    ld a, [wJoyNew]
    bit PAD_B, a
    jr nz, .back
    bit PAD_LEFT, a
    jr nz, .prev
    bit PAD_RIGHT, a
    jr nz, .next
    bit PAD_START, a
    jr nz, .menu
    bit PAD_A, a
    ret z
    ; A: 学習済みなら送信、まだなら学習
    call CurButtonLen
    ld a, d
    or e
    jp z, ActLearn
    jp ActSend
.back:
    ld a, [wRemote]
    ld [wHomeCur], a
    ld a, V_HOME
    jp SetView
.prev:
    ld a, [wRemote]
    and a
    jr nz, .p
    ld a, N_REMOTES
.p:
    dec a
    ld [wRemote], a
    ret
.next:
    ld a, [wRemote]
    inc a
    cp N_REMOTES
    jr c, .n
    xor a
.n:
    ld [wRemote], a
    ret
.menu:
    xor a
    ld [wMenuCur], a
    ld a, V_MENU
    jp SetView

InMenu:
    ld hl, wMenuCur
    ld b, MENU_ITEMS
    call MoveCursor
    ld a, [wJoyNew]
    bit PAD_B, a
    jr nz, .back
    bit PAD_A, a
    ret z
    ld a, [wMenuCur]
    cp MENU_ERASE
    jr nz, .run
    ld a, [wConfirm]        ; 消去はもう一度 A を押したときだけ
    and a
    jr nz, .run
    inc a
    ld [wConfirm], a
    ld hl, StrConfirm
    jp SetStatus
.run:
    ld a, V_REMOTE
    call SetView
    ld a, [wMenuCur]
    ld hl, MenuActions
    jp JumpTable
.back:
    ld a, V_REMOTE
    jp SetView

MenuActions:
    dw ActSend, ActRepeat, ActLearn, ActRename, ActDump, ActErase

InRepeat:
    ld a, [wJoyCur]
    bit PAD_B, a            ; B を押している間に止める（送信中の押下も拾う）
    jr nz, .stop
    ld a, [wJoyNew]
    ld b, a
    ld hl, wGap
    bit PAD_UP, b
    jr z, .noUp
    ld a, [hl]
    cp GAP_MAX
    jr nc, .noUp
    inc [hl]
.noUp:
    bit PAD_DOWN, b
    jr z, .noDown
    ld a, [hl]
    cp 2
    jr c, .noDown
    dec [hl]
.noDown:
    ld hl, wGapLeft
    dec [hl]
    ret nz
    ld a, [wGap]
    ld [hl], a
    call SendBuf
    ld hl, wRepeatCnt
    inc [hl]
    ret nz
    inc hl
    inc [hl]
    ret
.stop:
    ld a, V_REMOTE
    call SetView
    ld hl, StrRepeatStop
    call SetStatus
    jp WaitRelease

InName:
    ld a, [wJoyNew]
    bit PAD_B, a
    jr nz, .cancel
    bit PAD_A, a
    jr nz, .ok
    bit PAD_LEFT, a
    jr nz, .left
    bit PAD_RIGHT, a
    jr nz, .right
    bit PAD_UP, a
    jr nz, .up
    bit PAD_DOWN, a
    ret z
    ld c, CHARSET_LEN - 1   ; 1 つ前の文字 (= +len-1)
    jr .change
.up:
    ld c, 1
.change:
    ld a, [wNamePos]
    add LOW(wNameBuf)
    ld l, a
    ld a, HIGH(wNameBuf)
    adc 0
    ld h, a
    ld a, [hl]
    call CharIndex
    add c
    cp CHARSET_LEN
    jr c, .in
    sub CHARSET_LEN
.in:
    push hl
    ld hl, CharSet
    add l
    ld l, a
    adc h
    sub l
    ld h, a
    ld a, [hl]
    pop hl
    ld [hl], a
    ret
.left:
    ld a, [wNamePos]
    and a
    ret z
    dec a
    ld [wNamePos], a
    ret
.right:
    ld a, [wNamePos]
    cp NAME_LEN - 1
    ret nc
    inc a
    ld [wNamePos], a
    ret
.cancel:
    ld a, [wNameBack]
    jp SetView
.ok:
    ld hl, wNameBuf
    ld de, CART_NAME
    ld bc, NAME_LEN
    call CopyVerify
    push af
    ld a, [wNameBack]
    call SetView
    pop af
    ld a, RES_VERIFY
    jp c, CmdError
    call SetArgsRB
    ld hl, StrSaving
    call SetStatus
    call ShowNow
    ld a, [wNameKind]
    and a
    ld a, CMD_NAME_REMOTE
    jr z, .cmd
    ld a, CMD_NAME_BUTTON
.cmd:
    call CartCmd
    jp c, CmdError
    ld hl, StrSaved
    jp SetStatus

InDump:
    ld a, [wJoyNew]
    ld b, a
    and (1 << PAD_B) | (1 << PAD_SELECT)
    jr z, .page
    ld a, [wDumpBack]
    jp SetView
.page:
    bit PAD_DOWN, b         ; 下: 次ページ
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
    bit PAD_UP, b           ; 上: 前ページ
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

; ADHOC TEST: キーは前の版と同じ (A 学習、B 送信、SELECT ダンプ)。START でホームへ
InMonitor:
    ld a, [wJoyNew]
    bit PAD_START, a
    jr nz, .back
    bit PAD_SELECT, a
    jr nz, .dump
    bit PAD_B, a
    jp nz, SendScratch
    bit PAD_A, a
    ret z
    jp LearnCode            ; 保存はしない
.dump:
    ld a, V_MONITOR
    jp OpenDump
.back:
    ld a, HOME_MONITOR
    ld [wHomeCur], a
    ld a, V_HOME
    jp SetView

InCarrier:
    ld a, [wJoyNew]
    bit PAD_B, a
    jr nz, .back
    and (1 << PAD_LEFT) | (1 << PAD_RIGHT)
    jr z, .noLR
    ld a, [wPattern]
    xor 1
    ld [wPattern], a
    ret
.noLR:
    ld a, [wJoyNew]
    bit PAD_A, a
    ret z
    ld hl, StrCarrierOn
    call SetStatus
    call ShowNow
    call WaitRelease
    xor a
    ldh [rP1], a            ; 停止判定用に全ボタン選択
    ld a, [wPattern]
    and a
    jr nz, .burst
    call CarrierCont
    jr .done
.burst:
    call CarrierBurst
.done:
    ld a, RP_IDLE
    ldh [rRP], a
    ld hl, StrCarrierOff
    call SetStatus
    jp WaitRelease
.back:
    ld a, HOME_CARRIER
    ld [wHomeCur], a
    ld a, V_HOME
    jp SetView

; =====================================================================
;  ボタンの操作
; =====================================================================
ActSend:
    call LoadCur
    ret c
SendWithStatus:
    ld hl, StrSending
    call SetStatus
    call ShowNow
    call SendBuf
    ld hl, StrSent
    call SetStatus
    jp WaitRelease

; ADHOC TEST: 作業バッファをそのまま送る
SendScratch:
    ld a, [wCount]
    ld b, a
    ld a, [wCount + 1]
    or b
    jr nz, SendWithStatus
    ld hl, StrEmpty
    jp SetStatus

ActRepeat:
    call LoadCur
    ret c
    xor a
    ld [wRepeatCnt], a
    ld [wRepeatCnt + 1], a
    inc a
    ld [wGapLeft], a        ; 次のフレームで 1 回目
    call WaitRelease
    ld a, V_REPEAT
    jp SetView

ActLearn:
    call NeedCart
    ret c
    call LearnCode
    and a
    ret nz
    jp SaveCur

ActRename:
    call NeedCart
    ret c
    call CurButtonEntry
    ld a, 1                 ; ボタンの名前
    ; fallthrough
; HL = 今の名前 (カートの一覧の中)、A = 0 リモコン / 1 ボタン
StartName:
    ld [wNameKind], a
    ld de, wNameBuf
    ld bc, NAME_LEN
    call CopyMem
    xor a
    ld [wNamePos], a
    ld a, [wView]
    ld [wNameBack], a
    ld a, V_NAME
    jp SetView

ActDump:
    call LoadCur
    ret c
    ld a, V_REMOTE
    ; fallthrough
; A = 戻る画面
OpenDump:
    ld [wDumpBack], a
    xor a
    ld [wPageStart], a
    ld [wPageStart + 1], a
    ld a, V_DUMP
    jp SetView

ActErase:
    call SetArgsRB
    ld hl, StrErasing
    call SetStatus
    call ShowNow
    ld a, CMD_ERASE
    call CartCmd
    jp c, CmdError
    ld hl, StrErased
    jp SetStatus

; =====================================================================
;  カートとのやりとり（src/cart.inc）
; =====================================================================
SetArgsRB:
    ld a, [wRemote]
    ld [CART_ARG_R], a
    ld a, [wButton]
    ld [CART_ARG_B], a
    ret

; A = 命令（引数は書いておく）。カートが OK と答えたら carry=0。
; それ以外は carry=1、A = 結果 (答えがなければ RES_TIMEOUT)
CartCmd:
    ld e, a
    ld a, [wSeq]
    inc a
    jr nz, .seq
    inc a                   ; 0 は使わない
.seq:
    ld [wSeq], a
    ld b, a
    ld [CART_SEQ], a
    ld a, e
    ld [CART_CMD], a
    ld c, CMD_WAIT
.outer:
    ld de, 0
.poll:
    ld a, [CART_DONE]       ; 4
    cp b                    ; 1
    jr z, .done             ; 2
    dec de                  ; 2
    ld a, d                 ; 1
    or e                    ; 1
    jr nz, .poll            ; 3  → 14 x 65536 ≒ 0.44s
    dec c
    jr nz, .outer
    ld a, RES_TIMEOUT
    scf
    ret
.done:
    ld a, [CART_RESULT]
    and a                   ; carry=0
    ret z
    scf
    ret

; A = 結果 → ステータスにエラーを出して carry=1
CmdError:
    cp RES_COUNT
    jr c, .ok
    ld a, RES_BADCMD
.ok:
    ld hl, ErrTable
    add a
    add l
    ld l, a
    adc h
    sub l
    ld h, a
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    call SetStatus
    scf
    ret

; 選んでいるボタンのコードを作業バッファへ読み出す。失敗したら carry=1
LoadCur:
    call NeedCart
    ret c
    call SetArgsRB
    ld a, CMD_LOAD
    call CartCmd
    jp c, CmdError
    ld a, [CART_RES_LEN]
    ld c, a
    ld a, [CART_RES_LEN + 1]
    ld b, a
    or c
    jr z, .bad
    ld a, c
    sub LOW(MAX_ENTRIES + 1)
    ld a, b
    sbc HIGH(MAX_ENTRIES + 1)
    jr nc, .bad             ; 長すぎる
    ld a, c
    ld [wCount], a
    ld a, b
    ld [wCount + 1], a
    sla c
    rl b
    ld hl, CART_DATA
    ld de, BUF_START
    call CopyMem
    and a                   ; carry=0
    ret
.bad:
    ld a, RES_TOOBIG
    jp CmdError

; 作業バッファ (wCount エントリ) を選んでいるボタンに保存する
SaveCur:
    ld hl, StrSaving
    call SetStatus
    call ShowNow
    ld a, [wCount]
    ld c, a
    ld [CART_ARG_LEN], a
    ld a, [wCount + 1]
    ld b, a
    ld [CART_ARG_LEN + 1], a
    or c
    jr z, .empty
    sla c
    rl b
    ld hl, BUF_START
    ld de, CART_DATA
    call CopyVerify
    ld a, RES_VERIFY
    jp c, CmdError
    call SetArgsRB
    ld a, CMD_SAVE
    call CartCmd
    jp c, CmdError
    ld hl, StrSaved
    jp SetStatus
.empty:
    ld hl, StrEmpty
    jp SetStatus

; HL = (wRemote, wButton) の一覧の項目 (名前 8, 長さ 2)
CurButtonEntry:
    ld a, [wButton]
    ld c, a
    ld a, [wRemote]
    ; fallthrough
; A = リモコン, C = ボタン → HL = 一覧の項目。B を壊す
DirButton:
    call DirRemote
    ld a, c
    add a                   ; x2
    ld b, a
    add a
    add a                   ; x8
    add b                   ; x10
    add DIR_BTN
    add l
    ld l, a
    ret

; A = リモコン → HL = 一覧のリモコンの項目 (CART_DIR + A * $80)
DirRemote:
    ld l, 0
    srl a
    rr l
    add HIGH(CART_DIR)
    ld h, a
    ret

; DE = 選んでいるボタンのエントリ数 (カートがなければ 0)
CurButtonLen:
    ld de, 0
    ld a, [wCart]
    and a
    ret z
    call CurButtonEntry
    ld de, NAME_LEN
    add hl, de
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    ret

; A = リモコン → A = 学習済みのボタンの数。HL, BC を保つ
CountLearned:
    push hl
    push bc
    call DirRemote
    ld de, DIR_BTN + NAME_LEN
    add hl, de
    ld bc, N_BUTTONS << 8   ; B = 数える回数, C = 学習済み
    ld de, DIR_BTN_SIZE
.l:
    ld a, [hl+]
    or [hl]
    dec hl
    jr z, .z
    inc c
.z:
    add hl, de
    dec b
    jr nz, .l
    ld a, c
    pop bc
    pop hl
    ret

; BC バイト (>=1) を HL から DE (カートの窓) へ写し、読み返して比べる。違えば carry=1
CopyVerify:
    push hl
    push de
    push bc
    call CopyMem
    pop bc
    pop de
    pop hl
.v:
    ld a, [de]
    cp [hl]
    jr nz, .bad
    inc hl
    inc de
    dec bc
    ld a, b
    or c                    ; carry=0
    jr nz, .v
    ret
.bad:
    scf
    ret

; A = 文字 → A = CharSet の中の番号 (なければ 0)。HL, C を保つ
CharIndex:
    push hl
    ld b, a
    ld hl, CharSet
    ld e, 0
.l:
    ld a, [hl+]
    cp b
    jr z, .found
    inc e
    ld a, e
    cp CHARSET_LEN
    jr c, .l
    ld e, 0
.found:
    ld a, e
    pop hl
    ret

; ---------------------------------------------------------------------
; 学習: 最初の受光を待って mark/space の長さを作業バッファに記録する
;   戻り値 A: 0=学習した 1=キャンセル 2=長すぎる（ステータスも出す）
;   1 unit = 28 M-cycles。その間に RP を 9〜10 サイクルおきに 3 回読み、1 回でも受光して
;   いればその unit は受光とする（受光で bit1 = 0 なので、3 回の値の AND の bit1 を見る）。
;   受光部が搬送波の点滅をそのまま返しても、点灯が 10 サイクル (約4.8us) より長ければ必ず拾える
;   （38kHz なら duty 1/5 まで）。1 回だけ読むと、28 サイクルの 2 倍が 38kHz の周期と
;   ほぼ同じなので、点灯の短い搬送波では消えているところを読み続けることがある
;   レジスタ: HL=rRP（ld a,[hl] / and [hl] で 2 サイクルずつ読む）, DE=書込先, BC=現在の長さ
;   mark の連続無受光の回数はレジスタに持たず、コードの位置で数える（.mark0 から GAP 段）
; ---------------------------------------------------------------------

; mark の 1 unit（28 M-cycles）。RP を 0, 9, 18 サイクル目に読む（次の unit の 1 回目まで 10）
MACRO MARK_UNIT
    ld a, [hl]              ; 2  読み 1
    inc bc                  ; 2  (フラグは変わらない)
    NOPS 5                  ; 5
    and [hl]                ; 2  読み 2
    bit MARK_MAX_BIT, b     ; 2
    jp nz, LearnCode.tooLong ; 3
    NOPS 2                  ; 2
    and [hl]                ; 2  読み 3
    and 2                   ; 2  0 なら 3 回のどれかで受光
    NOPS 2                  ; 2
    jp z, LearnCode.mark0   ; 4  受光 → 無受光の回数を 0 に → 計 28
                            ; 3  無受光 → 次の段へ（次の段の先頭の nop と合わせて 4）
ENDM

LearnCode:
    ld hl, StrWaiting
    call SetStatus
    call ShowNow
    call WaitRelease        ; 押したボタンを離すまで待つ

    ld a, RP_IDLE
    ldh [rRP], a
    xor a
    ldh [rP1], a            ; キャンセル判定用に全ボタン選択
    ld de, BUF_START
    ld hl, rRP
    ld b, 2                 ; 受光の bit
.arm:                       ; 9 サイクルおきに受光を見る（点灯の短い搬送波も逃さない）
    ld a, [hl]              ; 2
    and b                   ; 1
    jr z, .go               ; 2
    dec c                   ; 1
    jr nz, .arm             ; 3
    ldh a, [rP1]            ; ボタンは 256 回に 1 回（約 1ms ごと）見る
    and $0F
    cp $0F
    jr z, .arm
    ; ボタンでキャンセル
    ld hl, StrCancel
    call SetStatus
    call WaitRelease
    ld a, 1
    ret

.go:
    ld bc, 1                ; 受光を見つけた unit が mark の 1 つ目
.mark0:                     ; 無受光 0 回
    MARK_UNIT
    REPT GAP - 1            ; 無受光 1 〜 GAP-1 回
    nop                     ; 1  無受光で落ちてきたとき、受光の jp (4) とそろえる
    MARK_UNIT
    ENDR
    ; 無受光が GAP 回続いた → mark の終わり。BC には無受光の GAP 回も入っている
.markEnd:
    ld a, c
    sub GAP
    ld [de], a
    inc de                  ; (フラグは変わらない)
    ld a, b
    sbc 0
    ld [de], a
    inc de
    ld a, d
    cp BUF_END_HI
    jr z, .finish
    ld bc, GAP              ; 無受光の GAP 回は space 側へ

.spaceLoop:
    ld a, [hl]              ; 2  読み 1
    inc bc                  ; 2
    NOPS 5                  ; 5
    and [hl]                ; 2  読み 2
    bit TIMEOUT_BIT, b      ; 2
    jr nz, .finish          ; 2
    NOPS 3                  ; 3
    and [hl]                ; 2  読み 3
    and 2                   ; 2  0 なら 3 回のどれかで受光
    jr z, .spaceEnd         ; 2
    nop                     ; 1
    jr .spaceLoop           ; 3  → 計 28

.spaceEnd:
    dec bc                  ; 受光した unit も数えたので引く（それは mark の 1 つ目）
    ld a, c
    ld [de], a
    inc de
    ld a, b
    ld [de], a
    inc de
    ld a, d
    cp BUF_END_HI
    jr z, .finish
    ld bc, 1
    jp .mark0

.tooLong:
    xor a
    ld [wCount], a
    ld [wCount + 1], a
    ld hl, StrTooLong
    call SetStatus
    call WaitRelease
    ld a, 2
    ret

.finish:
    ; 件数 = (DE - BUF_START) / 2
    ld a, e
    sub LOW(BUF_START)
    ld l, a
    ld a, d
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
    call WaitRelease
    xor a
    ret

; ---------------------------------------------------------------------
; 送信: 作業バッファの mark/space を 37.45kHz (56 M-cycles周期, duty 約1/3) で再生
; ---------------------------------------------------------------------
SendBuf:
    ld a, [wCount]
    ld e, a
    ld a, [wCount + 1]
    ld d, a
    or e
    ret z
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
    ret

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

; キャリア試験: 送信と同じ搬送波 (56 M-cycles 周期, ON 19) を、どれかのボタンが
; 押されるまで出し続ける。呼ぶ前に rP1=0（全ボタン選択）にしておくこと
CarrierCont:
    ld a, RP_LED            ; 2
    ldh [rRP], a            ; 3  LED ON
    NOPS 14                 ; 14
    ld a, RP_IDLE           ; 2
    ldh [rRP], a            ; 3  LED OFF (ON時間 19)
    ldh a, [rP1]            ; 3
    and $0F                 ; 2
    cp $0F                  ; 2
    ret nz                  ; 2  ボタンが押された
    NOPS 20                 ; 20
    jr CarrierCont          ; 3  → 計 56

; キャリア試験 (バースト): BURST_ON 周期点灯、BURST_OFF unit 消灯をくり返す
; TSOP などの受光モジュールは出しっぱなしの搬送波を抑えてしまうので、こちらで測る
CarrierBurst:
    ld de, BURST_ON
    call Carrier
    ld de, BURST_OFF
    call Delay28
    ldh a, [rP1]
    and $0F
    cp $0F
    jr z, CarrierBurst
    ret

; =====================================================================
;  画面描画（影マップへ）
; =====================================================================
DrawHome:
    ld hl, wShadow + 0 * 32 + 1
    ld de, StrTitle
    call PrintStr
    ld c, 0
    ld hl, wShadow + 2 * 32 + 1
.remote:
    push hl
    push bc
    ld a, c
    add $31 - $20
    ld [hl+], a
    inc hl
    ld a, [wCart]
    and a
    jr z, .noCart
    push hl
    ld a, c
    call DirRemote
    ld d, h
    ld e, l
    pop hl
    call PrintName
    ld a, c
    call CountLearned
    call PrintDec8
    inc hl
    ld de, StrKeys
    call PrintStr
    jr .next
.noCart:
    ld de, StrDashes
    call PrintStr
.next:
    pop bc
    pop hl
    ld de, 32
    add hl, de
    inc c
    ld a, c
    cp N_REMOTES
    jr c, .remote

    ld hl, wShadow + 11 * 32 + 1
    ld de, StrMonitor
    call PrintStr
    ld hl, wShadow + 12 * 32 + 1
    ld de, StrCarrierTest
    call PrintStr
    ld a, [wHomeCur]        ; 行: リモコン 2-9、道具 11-12
    cp N_REMOTES
    jr c, .row
    inc a
.row:
    add 2
    call PutCursor

    call DrawStatus
    ld hl, wShadow + 15 * 32
    ld de, StrHomeHelp
    call PrintStr
    ld hl, wShadow + 16 * 32
    ld a, [wCart]
    and a
    ld de, StrNoCart
    jp z, PrintStr
    ld de, StrFree
    call PrintStr
    ld a, [CART_FREE]
    call PrintDec8
    ld [hl], $25 - $20
    ret

DrawRemote:
    call DrawRemoteTitle

    ld c, 0
    ld hl, wShadow + 2 * 32
.button:
    push hl
    push bc
    ld a, c
    inc a
    call PrintDec8          ; 列 0-2
    inc hl
    push hl
    ld a, [wRemote]
    call DirButton
    ld d, h
    ld e, l
    pop hl
    call PrintName          ; 列 4-11
    inc hl
    inc hl
    ld a, [de]              ; 長さ
    ld b, a
    inc de
    ld a, [de]
    ld d, a
    ld e, b
    or e
    jr z, .empty
    call PrintHex16         ; 列 14-17
    jr .next
.empty:
    ld de, StrNone
    call PrintStr
.next:
    pop bc
    pop hl
    ld de, 32
    add hl, de
    inc c
    ld a, c
    cp N_BUTTONS
    jr c, .button
    ld a, [wButton]
    add 2
    call PutCursor

    call DrawStatus
    ld hl, wShadow + 15 * 32
    ld de, StrRemoteHelp
    jp PrintLines

DrawMenu:
    call DrawButtonTitle
    ld hl, wShadow + 3 * 32 + 2
    ld de, StrMenuItems
    call PrintLines
    ld a, [wMenuCur]
    add 3
    call PutCursor
    call DrawStatus
    ld hl, wShadow + 16 * 32
    ld de, StrMenuHelp
    jp PrintStr

; 行 0: リモコンの名前/ボタンの名前、行 1: 番号
; 0 行目「REMOTE 1: LIGHT」
DrawRemoteTitle:
    ld hl, wShadow + 0 * 32
    ld de, StrRemoteNo
    call PrintStr
    ld a, [wRemote]
    add $31 - $20
    ld [hl+], a
    ld a, $3A - $20
    ld [hl+], a
    inc hl
    push hl
    ld a, [wRemote]
    call DirRemote
    ld d, h
    ld e, l
    pop hl
    jp PrintName

; 0 行目「REMOTE 1: LIGHT」、1 行目「BUTTON  1: ON」
DrawButtonTitle:
    call DrawRemoteTitle
    ld hl, wShadow + 1 * 32
    ld de, StrButtonNo
    call PrintStr
    ld a, [wButton]
    inc a
    call PrintDec8
    ld a, $3A - $20
    ld [hl+], a
    inc hl
    push hl
    call CurButtonEntry
    ld d, h
    ld e, l
    pop hl
    jp PrintName

DrawRepeat:
    call DrawButtonTitle
    ld hl, wShadow + 3 * 32
    ld de, StrRepeatTitle
    call PrintStr
    ld hl, wShadow + 5 * 32
    ld de, StrSentCnt
    call PrintStr
    ld a, [wRepeatCnt]
    ld e, a
    ld a, [wRepeatCnt + 1]
    ld d, a
    call PrintDec16
    ld hl, wShadow + 6 * 32
    ld de, StrGap
    call PrintStr
    ld a, [wGap]
    call PrintDec8
    inc hl
    ld de, StrFrames
    call PrintStr
    ld hl, wShadow + 7 * 32
    ld de, StrCode
    call PrintStr
    ld a, [wCount + 1]
    ld d, a
    ld a, [wCount]
    ld e, a
    call PrintHex16
    ld hl, wShadow + 9 * 32
    ld de, StrFrameMs
    call PrintStr
    call DrawStatus
    ld hl, wShadow + 15 * 32
    ld de, StrRepeatHelp
    jp PrintLines

DrawName:
    ld hl, wShadow + 0 * 32 + 1
    ld a, [wNameKind]
    and a
    ld de, StrNameRemote
    jr z, .kind
    ld de, StrNameButton
.kind:
    call PrintStr
    ld hl, wShadow + 3 * 32 + 5
    ld de, wNameBuf
    call PrintName
    ld a, [wNamePos]
    add LOW(wShadow + 4 * 32 + 5)
    ld l, a
    ld a, HIGH(wShadow + 4 * 32 + 5)
    adc 0
    ld h, a
    ld [hl], $5E - $20
    call DrawStatus
    ld hl, wShadow + 7 * 32 + 1
    ld de, StrNameHelp
    jp PrintLines

DrawCarrier:
    ld hl, wShadow + 0 * 32 + 1
    ld de, StrCarrierTest
    call PrintStr
    ld hl, wShadow + 2 * 32
    ld de, StrPattern
    call PrintStr
    ld a, [wPattern]
    and a
    ld de, StrSteady
    jr z, .p
    ld de, StrBurst
.p:
    call PrintStr
    ld hl, wShadow + 4 * 32
    ld de, StrCarrierFreq
    call PrintStr
    ld hl, wShadow + 5 * 32
    ld a, [wPattern]
    and a
    ld de, StrSteadyInfo
    jr z, .i
    ld de, StrBurstInfo
.i:
    call PrintStr
    ld hl, wShadow + 7 * 32
    ld de, StrTsopNote
    call PrintStr
    call DrawStatus
    ld hl, wShadow + 15 * 32
    ld de, StrCarrierHelp
    jp PrintLines

DrawMonitor:
    ld hl, wShadow + 0 * 32 + 1
    ld de, StrAdhocTitle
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

    ld hl, wShadow + 9 * 32
    ld de, StrUnit
    call PrintLines
    call DrawStatus
    ld hl, wShadow + 15 * 32
    ld de, StrMonitorHelp
    jp PrintLines

DrawDump:
    ld hl, wShadow
    ld de, StrDump
    call PrintStr
    ld a, [wPageStart + 1]
    ld d, a
    ld a, [wPageStart]
    ld e, a
    call PrintHex16
    ld a, $2F - $20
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

; ステータスを STATUS_ROW 行目に
DrawStatus:
    ld a, [wStatus]
    ld e, a
    ld a, [wStatus + 1]
    ld d, a
    or e
    ret z
    ld hl, wShadow + STATUS_ROW * 32
    jp PrintStr

; A = 行 → 0 列目にカーソル '>'
PutCursor:
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld de, wShadow
    add hl, de
    ld [hl], $3E - $20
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

; BC バイト (>=1) を HL から DE へ
CopyMem:
    ld a, [hl+]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, CopyMem
    ret

; HL=文字列ポインタ をステータスに設定（フラグは変えない）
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

; DE=0終端の文字列を並べたもの (空の文字列で終わり) を HL から 1 行ずつ
PrintLines:
    ld a, [de]
    and a
    ret z
    push hl
    call PrintStr
    pop hl
    ld bc, 32
    add hl, bc
    jr PrintLines

; DE=名前 (NAME_LEN 文字) を HL へ。フォントにない文字は '?'
PrintName:
    ld b, NAME_LEN
.l:
    ld a, [de]
    inc de
    sub $20
    cp $40
    jr c, .ok
    ld a, $3F - $20
.ok:
    ld [hl+], a
    dec b
    jr nz, .l
    ret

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

; A (0-255) を10進3桁（上の桁の0は空白）で HL へ。BC, DE を保つ
PrintDec8:
    push bc
    push de
    ld e, 0                 ; 0 以外の桁を出したら 0 以外
    ld b, 100
    call .digit
    ld b, 10
    call .digit
    add $30 - $20
    ld [hl+], a
    pop de
    pop bc
    ret
; A = 値, B = 桁の重み → 1 桁出して A = 余り
.digit:
    ld c, -1
.sub:
    inc c
    sub b
    jr nc, .sub
    add b
    ld d, a
    ld a, c
    or e
    ld e, a
    ld a, c
    jr z, .space
    add $30 - $20
    jr .put
.space:
    xor a
.put:
    ld [hl+], a
    ld a, d
    ret

; DE を10進5桁で HL へ。BC を保つ
PrintDec16:
    push bc
    ld bc, -10000
    call .digit
    ld bc, -1000
    call .digit
    ld bc, -100
    call .digit
    ld bc, -10
    call .digit
    ld a, e
    add $30 - $20
    ld [hl+], a
    pop bc
    ret
; DE = 値, BC = -(桁の重み) → 1 桁出して DE = 余り
.digit:
    push hl
    ld h, d
    ld l, e
    ld a, $30 - $20 - 1
.sub:
    inc a
    ld d, h
    ld e, l
    add hl, bc
    jr c, .sub
    pop hl
    ld [hl+], a
    ret

; ---------------------------------------------------------------------
SECTION "Data", ROM0
Palette:
    dw $7FFF, $56B5, $294A, $0000

StrMagic:    db "IRLC"

; 名前に使える文字（上下キーでこの順に回る）
CharSet:     db " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-+./:!?#*()"
CharSetEnd:
ASSERT CharSetEnd - CharSet == CHARSET_LEN

; CmdError の文字列（RES_*）
ErrTable:
    dw StrErrCmd, StrErrArg, StrErrFull, StrErrFlash, StrNotLearned
    dw StrErrCmd, StrErrTimeout, StrErrWrite, StrErrTooBig
ASSERT (@ - ErrTable) / 2 == RES_COUNT

StrTitle:       db "IR REMOTE LEARNER", 0
StrKeys:        db "KEYS", 0
StrDashes:      db "--------", 0
StrMonitor:     db "ADHOC TEST", 0
StrAdhocTitle:  db "ADHOC TEST (1 CODE)", 0
StrCarrierTest: db "CARRIER TEST", 0
StrHomeHelp:    db "A:OPEN START:NAME", 0
StrFree:        db "STORAGE FREE ", 0
StrRemoteNo:    db "REMOTE ", 0
StrButtonNo:    db "BUTTON", 0
StrNone:        db "----", 0
StrRemoteHelp:  db "A:SEND/LEARN B:BACK", 0
                db "START:MENU <>:REMOTE", 0
                db 0
StrMenuItems:   db "SEND", 0
                db "REPEAT SEND", 0
                db "LEARN", 0
                db "NAME", 0
                db "DUMP", 0
                db "ERASE", 0
                db 0
StrMenuHelp:    db "A:OK  B:BACK", 0
StrRepeatTitle: db "REPEAT SEND", 0
StrSentCnt:     db "SENT : ", 0
StrGap:         db "GAP  :", 0
StrFrames:      db "FRAMES", 0
StrFrameMs:     db "1 FRAME = 16.7MS", 0
StrRepeatHelp:  db "UP/DN:GAP", 0
                db "HOLD B:STOP", 0
                db 0
StrNameRemote:  db "REMOTE NAME", 0
StrNameButton:  db "BUTTON NAME", 0
StrNameHelp:    db "UP/DN:LETTER", 0
                db "<>:MOVE", 0
                db "A:SAVE B:CANCEL", 0
                db 0
StrPattern:     db "PATTERN: ", 0
StrSteady:      db "STEADY", 0
StrBurst:       db "BURST", 0
StrCarrierFreq: db "37.45KHZ DUTY 1/3", 0
StrSteadyInfo:  db "LED ON UNTIL A KEY", 0
StrBurstInfo:   db "614US ON 1.2MS OFF", 0
StrTsopNote:    db "TSOP: USE BURST", 0
StrCarrierHelp: db "<>:PATTERN A:START", 0
                db "ANY KEY:STOP B:BACK", 0
                db 0
StrRP:          db "RP   : ", 0
StrLight:       db "LIGHT: ", 0
StrIR:          db "[[ IR [[", 0
StrNoIR:        db "--", 0
StrEdges:       db "EDGES: ", 0
StrCode:        db "CODE : ", 0
StrLead:        db "LEAD : ", 0
StrUnit:        db "VALUES ARE HEX", 0
                db "1 UNIT = 13.35US", 0
                db "(NOT SAVED HERE)", 0
                db 0
StrMonitorHelp: db "A:LEARN B:SEND", 0
                db "SEL:DUMP START:BACK", 0
                db 0
StrDump:        db "DUMP ", 0
StrDumpHelp:    db "UP/DN:PAGE B:BACK", 0

StrReady:       db "READY", 0
StrNoCart:      db "NO CART STORAGE", 0
StrStoreBroken: db "SAVED DATA BROKEN", 0
StrWaiting:     db "AIM REMOTE+PRESS..", 0
StrCancel:      db "CANCELLED", 0
StrTooLong:     db "ERR: LIGHT TOO LONG", 0
StrLearned:     db "LEARNED!", 0
StrEmpty:       db "NOTHING LEARNED", 0
StrSending:     db "SENDING...", 0
StrSent:        db "SENT", 0
StrSaving:      db "SAVING...", 0
StrSaved:       db "SAVED", 0
StrErasing:     db "ERASING...", 0
StrErased:      db "ERASED", 0
StrConfirm:     db "A AGAIN TO ERASE", 0
StrRepeatStop:  db "REPEAT STOPPED", 0
StrCarrierOn:   db "CARRIER ON", 0
StrCarrierOff:  db "CARRIER OFF", 0
StrNotLearned:  db "NOT LEARNED YET", 0
StrErrArg:      db "ERR: BAD ARGUMENT", 0
StrErrFull:     db "ERR: CART FULL", 0
StrErrFlash:    db "ERR: FLASH WRITE", 0
StrErrCmd:      db "ERR: CART COMMAND", 0
StrErrTimeout:  db "ERR: CART TIMEOUT", 0
StrErrWrite:    db "ERR: CART WRITE", 0
StrErrTooBig:   db "ERR: CODE TOO LONG", 0

INCLUDE "font.inc"
