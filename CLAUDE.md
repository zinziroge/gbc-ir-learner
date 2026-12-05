# gbc-ir-learner

GBC互換機 ModRetro Chromatic の赤外線ポートで学習リモコンを作るプロジェクト。
最終的に RP2350B 内蔵カートリッジ（ROMイメージを RP2350B の SRAM に置いて供給）で動かす。

## 前提・制約
- 32KB の ROM ONLY（MBCなし、カートリッジRAMなし）。CGB専用（ヘッダ $143=$C0）。MBC への書き込みはしない
- 倍速モード（8.39MHz、1 M-cycle = 0.4768µs）で動作。カートリッジ側の倍速アクセス対応が前提
- 画面：ホーム（リモコン 8 台、ADHOC TEST、CARRIER TEST）→ リモコン（ボタン 12 個）→ メニュー（SEND / REPEAT SEND / LEARN / NAME / DUMP / ERASE）。
  ADHOC TEST は前の版の画面（1 信号、保存しない）。表示ごとに InputTable / DrawTable で振り分ける
- 学習データ（16bit LE、mark/space 交互、最大 2047 エントリ）の作業バッファは WRAM の $D002〜$DFFF（件数は $D000）。
  SVBK でバンクを切り替え、バンク 2 = ADHOC TEST、バンク 3 = ボタン用（SetView が選ぶ）。SP は $D000 から下（バンク 0 の C300〜CFFF）
- 保存は RP2350B カートのフラッシュ。GB は A000〜BFFF の窓でやりとりする（下）。窓が読めないカートでは ADHOC / CARRIER だけ使える

## カートとのやりとり（A000〜BFFF の窓）
- 取り決めは `src/cart.inc` と `firmware/cart_regs.h` の 2 か所にある。**変えるときは両方をそろえる**
- A000〜AFFF：信号の受け渡し。BB00〜：一覧（リモコンごとに $80 バイト：名前 8、ボタン 12 ×（名前 8、エントリ数 2））。BF00〜：magic "IRLC"、版、保存の状態、空き%、命令の欄
- 命令：引数 → CART_SEQ → CART_CMD の順に書く。カートは結果を書いてから CART_DONE = seq にする。GB は約 10 秒待つ
- GB は書いた値を読み返して確かめる（違えば ERR: CART WRITE）
- RP ($FF56)：bit0=LED点灯、bit1=受信（0=受光中）、bit6-7=11で読み取り有効

## 信号の扱い
- mark = 38kHz搬送波で点滅している区間、space = 消灯区間
- 記録単位 1 unit = 28 M-cycles = 13.35µs
- 学習：1 unit (28 サイクル) に RP を 3 回（0, 9, 18 サイクル目）読み、どれかで受光ならその unit は受光（3 回の値の AND の bit1）。
  HL=rRP として `ld a,[hl]` / `and [hl]`（2 サイクル）で読む。書込先は DE、長さは BC。
  受光なしの unit が GAP(8unit≒107µs) 続いたら mark 終了。連続無受光の回数はコードの位置で数える（MARK_UNIT を GAP 段並べる）。
  受光待ち (.arm) も 9 サイクルおきに読み、ボタンは 256 回に 1 回見る。
  受光部が搬送波をそのまま返す場合と包絡線を返す場合のどちらでも動く。点灯が 10 サイクルより長ければ必ず拾える（38kHz なら duty 1/5 まで）
- 学習の終了：space が $2000 unit (≒109ms) 続いたとき。mark が $8000 unit を超えたらエラー。
  ループでは A がふさがっているので、上限は B のビット（TIMEOUT_BIT、MARK_MAX_BIT）を bit 命令で見る
- 2026-12-05 までの版は 1 unit に 1 回だけ読んでいたので、搬送波をそのまま返す受光部で duty 1/3 だと学習できなかった
  （28 サイクルの 2 倍が 38kHz の周期とほぼ同じなので、消えているところを読み続ける）。シミュレータのテストで再発を見張っている
- 送信：搬送波 56 M-cycles 周期（37.45kHz）、ON 19 cycles（duty≒1/3）。周期数 = (unit+1)/2
- CARRIER TEST：STEADY は CarrierCont（56 サイクル、消灯中に P1 を見る）、BURST は 23 周期点灯 + 90 unit 消灯（TSOP 系の受光モジュール用）
- タイミングが重要なループ（MARK_UNIT / spaceLoop / .arm / Carrier / CarrierCont / Delay28）はサイクル数をコメントで管理している。
  変更するときは合計サイクル数を保つこと

## ビルド
- RGBDS 0.9.x：`make` → `irlearn.gbc`（docker の RGBDS 1.0.4 でもバイト単位で同じ）。
  RGBDS 1.0 は文字列を数として使うと警告が出るので、文字コードは `$31 - $20` のように 16 進で書く
- フォントは `tools/mkfont.py` が `src/font.inc` を生成（タイル番号 = ASCII - $20、'[' は塗りつぶしブロック）
- カートのファーム：`firmware/build.sh`（docker、イメージ `gbc-ir-learner-fw`）→ `out/irlearn.uf2`（HM0360 版の基板）、`out/ov7675/irlearn.uf2`（OV7675 版の基板）
- シミュレータ：`tools/sim/build.sh`（ファームの store.c / cart.c を PC 向けに `build/sim/libcart.so` へ）→ `python3 tools/sim/test_rom.py [-v]`。
  ROM かファームの保存処理を変えたら通すこと。`gbsim.py` は SM83 を M サイクル単位で数え、RP の受光と LED の点灯をサイクル単位で扱う

## RP2350B カート（firmware/）
- chromatic_cam の基板用。`irlearn.gbc` をフラッシュに埋め込み（`rom.S.in` の .incbin）、起動時に SRAM の `gb_mem`（64KB 境界）へ写す
- 応答は PIO0＋DMA（`common/gbbus.*`）。アドレスを常時追いかける方式で、CPU は関わらない
- GB の書き込みは core1（`core1_main`、RAM で動く。フラッシュのコードを呼ばないこと）が取り込み、窓なら gb_mem に写す（`cart_window_write`）。
  CART_CMD への書き込みで core0 が命令を実行（`cart_do_command`）し、フラッシュに書く（`store.c`）
- 保存はフラッシュの 1MB から 128KB × 2 面（magic "IRS1"、seq、CRC32）。交互に書き、読むときは正しい面のうち seq の大きいほう。
  プログラムは 1MB より手前に収まること（store_init で確かめ、はみ出すと保存しない）
- `common/`、`boards/`、`docker/Dockerfile` は `~/work/chromatic_cam/firmware/` の写し。直すなら本家と揃える
- core0 はバスを 20ms 見張って倍速かどうか（アドレス変化 > 1300kHz または PHI > 1500kHz）と、ROM の読まれた範囲を USB コンソールの `stat` と LED2 で知らせる
- ROM のプログラムは 0150〜（いまは 14CA まで）。ファームは「$00 でも $FF でもない最後のバイト」をプログラムの終わりとみなす（rgblink は 0000-3FFF の空きを $00、rgbfix は 4000-7FFF を $FF で埋める）

## 状況
- ROM、ファームともビルドは成功（警告なし）
- **実機で確認済み（2026-12-05）**：Chromatic＋RP2350B カート（firmware/）で、照明のリモコンの ON/OFF を学習して送り返せた
  - カートの応答は倍速の読み出しに間に合っている
  - Chromatic の RP で受信できる（学習が成功する）
  - 送信は約 2m まで届く。指向性が高く、向きを合わせる必要がある
- 複数リモコン・ボタン、カートのフラッシュへの保存、REPEAT SEND、CARRIER TEST、ADHOC TEST を追加した（2026-12-05）。
  シミュレータ（tools/sim）では全部通るが、**実機では未確認**：GB → カートの書き込み（倍速での取り込み）、フラッシュへの保存、電源を入れ直したあとの読み出し
- **未確認**：受光部が搬送波をそのまま返すか包絡線を返すか（EDGES の値）、受信の感度・反応速度の詳細
- 今後やりたいこと：
  - 到達距離を測る基準受信機（Pico + TSOP38238）用のファームウェア
  - 形式ごとの搬送波周波数の切替（SONY SIRC は 40kHz）
