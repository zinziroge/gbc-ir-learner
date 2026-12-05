# gbc-ir-learner

GBC互換機 ModRetro Chromatic の赤外線ポートで学習リモコンを作るプロジェクト。
最終的に RP2350B 内蔵カートリッジ（ROMイメージを RP2350B の SRAM に置いて供給）で動かす。

## 前提・制約
- 32KB の ROM ONLY（MBCなし、カートリッジRAMなし）。CGB専用（ヘッダ $143=$C0）。カートへの書き込みもしない
- 倍速モード（8.39MHz、1 M-cycle = 0.4768µs）で動作。カートリッジ側の倍速アクセス対応が前提
- 学習データは WRAM の $C300〜$DFFF（16bit LE、mark/space 交互、最大3712エントリ）。電源OFFで消える
- RP ($FF56)：bit0=LED点灯、bit1=受信（0=受光中）、bit6-7=11で読み取り有効

## 信号の扱い
- mark = 38kHz搬送波で点滅している区間、space = 消灯区間
- 記録単位 1 unit = 28 M-cycles = 13.35µs
- 学習：1周28サイクルのポーリングループ。受光なしが GAP(8unit≒107µs) 続いたら mark 終了。
  受光部が搬送波をそのまま返す場合と包絡線を返す場合のどちらでも動く設計
- 学習の終了：space が $2000 unit (≒109ms) 続いたとき。mark が $8000 unit を超えたらエラー
- 送信：搬送波 56 M-cycles 周期（37.45kHz）、ON 19 cycles（duty≒1/3）。周期数 = (unit+1)/2
- タイミングが重要なループ（markLoop / spaceLoop / Carrier / Delay28）はサイクル数をコメントで管理している。
  変更するときは合計サイクル数を保つこと

## ビルド
- RGBDS 0.9.x：`make` → `irlearn.gbc`（docker の RGBDS 1.0.4 でもバイト単位で同じ）
- フォントは `tools/mkfont.py` が `src/font.inc` を生成（タイル番号 = ASCII - $20、'[' は塗りつぶしブロック）
- カートのファーム：`firmware/build.sh`（docker、イメージ `gbc-ir-learner-fw`）→ `out/irlearn.uf2`（HM0360 版の基板）、`out/ov7675/irlearn.uf2`（OV7675 版の基板）

## RP2350B カート（firmware/）
- chromatic_cam の基板用。`irlearn.gbc` をフラッシュに埋め込み（`rom.S.in` の .incbin）、起動時に SRAM の `gb_mem`（64KB 境界）へ写す
- 応答は PIO0＋DMA（`common/gbbus.*`）。アドレスを常時追いかける方式で、CPU は関わらない
- `common/`、`boards/`、`docker/Dockerfile` は `~/work/chromatic_cam/firmware/` の写し。直すなら本家と揃える
- core0 はバスを 20ms 見張って倍速かどうか（アドレス変化 > 1300kHz または PHI > 1500kHz）と、ROM の読まれた範囲を USB コンソールの `stat` と LED2 で知らせる
- ROM のプログラムは 0150〜（いまは 090C まで）。ファームは「$00 でも $FF でもない最後のバイト」をプログラムの終わりとみなす（rgblink は 0000-3FFF の空きを $00、rgbfix は 4000-7FFF を $FF で埋める）

## 状況
- ROM、ファームともビルドは成功（警告なし）
- **実機で確認済み（2026-12-05）**：Chromatic＋RP2350B カート（firmware/）で、照明のリモコンの ON/OFF を学習して送り返せた
  - カートの応答は倍速の読み出しに間に合っている
  - Chromatic の RP で受信できる（学習が成功する）
  - 送信は約 2m まで届く。指向性が高く、向きを合わせる必要がある
- **未確認**：受光部が搬送波をそのまま返すか包絡線を返すか（EDGES の値）、受信の感度・反応速度の詳細
- 今後やりたいこと：
  - STARTを押している間の連続送信モード、キャリアを出しっぱなしにするモード（到達距離の測定用）
  - 到達距離を測る基準受信機（Pico + TSOP38238）用のファームウェア
  - 形式ごとの搬送波周波数の切替（SONY SIRC は 40kHz）
