; RP2350B カート（firmware/）とのやりとりの取り決め。A000-BFFF の窓を使う。
; firmware/cart_regs.h と同じ値にしておくこと。
;
; - GB が CART_DATA とレジスタ（引数、名前）に書いた値は、カートがそのまま窓に写す
;   （読み返せる）。CART_CMD を最後に書くと、カートが命令を実行する
; - 命令の手順：引数を書く → CART_SEQ に通し番号 → CART_CMD に命令。
;   カートは終わったら CART_RESULT を書いてから CART_DONE に同じ通し番号を書く
; - CART_DIR はカートが常に最新にしておく（GB は読むだけ）

DEF CART_VERSION     EQU 1

DEF N_REMOTES        EQU 8
DEF N_BUTTONS        EQU 12
DEF NAME_LEN         EQU 8           ; ASCII、空白で埋める
DEF MAX_ENTRIES      EQU 2047        ; 1 コードの最大エントリ数（GB の作業バッファ 1 バンク分）

DEF CART_DATA        EQU $A000       ; A000-AFFF: コードの受け渡し (16bit LE の unit、mark/space 交互)
DEF CART_DATA_END    EQU $B000
DEF CART_DIR         EQU $BB00       ; BB00-BEFF: 一覧。リモコン 1 台 $80 バイト
DEF DIR_REMOTE_SIZE  EQU $80         ;   +0: リモコンの名前 (8)
DEF DIR_BTN          EQU 8           ;   +8 + ボタン*10: ボタンの名前 (8)、長さ (2、エントリ数、0=未学習)
DEF DIR_BTN_SIZE     EQU 10

DEF CART_MAGIC       EQU $BF00       ; "IRLC"（カートが準備できたら書く）
DEF CART_VER         EQU $BF04       ; CART_VERSION
DEF CART_STORE       EQU $BF05       ; 0=フラッシュから読んだ 1=保存なし（新規） 2=保存が壊れていた（空で始めた）
DEF CART_FREE        EQU $BF06       ; 空き容量 (%)
DEF CART_CMD         EQU $BF10       ; W: 命令（最後に書く）
DEF CART_ARG_R       EQU $BF11       ; W: リモコン番号 0-7
DEF CART_ARG_B       EQU $BF12       ; W: ボタン番号 0-11
DEF CART_ARG_LEN     EQU $BF13       ; W: エントリ数 (2)
DEF CART_SEQ         EQU $BF15       ; W: 通し番号
DEF CART_DONE        EQU $BF16       ; R: 終わった命令の通し番号
DEF CART_RESULT      EQU $BF17       ; R: 結果 (RES_*)
DEF CART_RES_LEN     EQU $BF18       ; R: CMD_LOAD で読み出したエントリ数 (2)
DEF CART_NAME        EQU $BF20       ; W: 名前 (8)

; 命令
DEF CMD_SAVE         EQU $01         ; CART_DATA のコード (ARG_LEN エントリ) を (R, B) に保存
DEF CMD_LOAD         EQU $02         ; (R, B) のコードを CART_DATA へ。長さは CART_RES_LEN
DEF CMD_ERASE        EQU $03         ; (R, B) のコードと名前を消す
DEF CMD_NAME_REMOTE  EQU $04         ; リモコン R の名前 = CART_NAME
DEF CMD_NAME_BUTTON  EQU $05         ; (R, B) の名前 = CART_NAME

; 結果。カートが返すのは RES_OK〜RES_BADCMD、そのあとは GB 側で決めるもの
DEF RES_OK           EQU 0
DEF RES_BADARG       EQU 1
DEF RES_NOSPACE      EQU 2
DEF RES_FLASH        EQU 3           ; フラッシュへの保存に失敗（カートの RAM 上は変わっている）
DEF RES_EMPTY        EQU 4           ; 未学習のボタン
DEF RES_BADCMD       EQU 5
DEF RES_TIMEOUT      EQU 6           ; GB: カートが答えない
DEF RES_VERIFY       EQU 7           ; GB: 窓に書いた値を読み返すと違う
DEF RES_TOOBIG       EQU 8           ; GB: 長さがおかしい
DEF RES_COUNT        EQU 9
