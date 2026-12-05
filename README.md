# GBC / Chromatic 赤外線 学習リモコン（試作）

ゲームボーイカラー互換機（ModRetro Chromatic など）の赤外線ポート `RP ($FF56)` を使い、
家電リモコンの信号を学習して送り返すテスト用ROMです。

## ROMの仕様
- 32KB の ROM のみ（**MBCなし・カートリッジRAMなし**）。カートリッジヘッダは ROM ONLY ($00)、CGB専用 ($C0)
- 倍速モード (CPU 8.39MHz) で動作します。カートリッジ側は倍速アクセスに対応している必要があります
- 学習データは本体のWRAM（$C300〜$DFFF、最大3712エントリ）に置くので、**電源を切ると消えます**

## 操作
| ボタン | 動作 |
|---|---|
| A | 学習。押して離したあとにリモコンを数cmまで近づけてボタンを押す。他のボタンでキャンセル |
| B | 学習した信号を送信 |
| SELECT | ダンプ画面（記録値の16進表示）とメイン画面の切替 |
| 上/下 | ダンプ画面でページ送り |

## メイン画面の見方
- `RP`    : レジスタの生の値。bit1 が 0 になっていれば受光中
- `LIGHT` : 1フレーム中に受光していたサンプル数（0以外なら `[[ IR [[` を表示）
- `EDGES` : 1フレーム中に受光状態が変わった回数
  - リモコンのボタンを押し続けたときに、この値が**数百以上**になれば、受光部が38kHzの搬送波の点滅をそのまま拾っています
  - **数十程度**なら、受光部が点滅をならした信号（包絡線）を返しています
  - どちらでも学習処理は動くように作っています
- `CODE`  : 記録したエントリ数（mark と space を交互に記録）
- `LEAD`  : 先頭の mark と space（リーダー部）

値はすべて16進です。1 unit = 28 M-cycles = **13.35µs** です。
例：NEC形式のリーダー部は 9000µs / 4500µs なので、およそ `02A2` / `0151` と表示されるはずです。

## 動作確認の手順
1. 起動したら、まず何もせずに `LIGHT` が `0000` のままになるか確認する（照明のノイズを拾っていないか）
2. リモコンを受光部に向けて押し、`LIGHT` と `EDGES` が反応するか確認する（どの距離まで反応するかも見る）
3. A で学習する。`LEAD` の値がその形式で想定される値と近いか確認する
4. B で送信し、家電が反応するか確認する。送信は本体のLEDなので、まずは近い距離で試す

## 仕組みとパラメータ（`src/main.asm`）
- 学習：1周 28 M-cycles のポーリングループで `RP` の bit1 を読みます。受光なしが `GAP`（8 unit ≒ 107µs）続いたら mark の終わりと判定します。そのため、受光部が搬送波の点滅をそのまま返しても、点滅をならして返しても学習できます
- 学習の終了：space が `TIMEOUT_HI`（$2000 unit ≒ 109ms）続くと終了します。リピートを含む長い信号を取りたい場合はこの値を大きくしてください（最大 $FF = 約875ms）
- 送信：搬送波は 56 M-cycles 周期（37.45kHz）、ON の割合は約1/3。mark の長さ (unit) / 2 を周期数として送ります
- 誤差：mark と space の切り替わりごとに、1 unit（13µs）程度ずれます。一般的なリモコン形式の許容範囲には十分収まります

## ビルド
```
make        # RGBDS が必要 (rgbasm / rgblink / rgbfix)
```
出力は `irlearn.gbc`（32KB）です。

## RP2350B カートで動かす（chromatic_cam の基板）

[firmware/](firmware/) は、chromatic_cam の基板（RP2350B。HM0360 版と OV7675 版）を `irlearn.gbc` のカートにするファームです。

- `irlearn.gbc` をフラッシュに入れておき、起動時に SRAM の 64KB の表へ写します。Chromatic の読み出しには PIO0＋DMA が答え、CPU は関わりません（[firmware/common/gbbus.pio](firmware/common/gbbus.pio)）。
- アドレスの変化を常に追いかけ、表から 1 バイト取って D0〜D7 に出します。1 周は 100ns 前後の見込みで、倍速の応答期限（約 400ns）に間に合います。実機（Chromatic）で、照明のリモコンの ON/OFF を学習して送り返せました（約 2m まで。指向性が高いので向きを合わせる必要があります）。
- ROM はカートに書き込まず、カート RAM もないので、ファームはカート RAM も SD カードも使いません。カメラは止めたままにします。

### ビルド
docker が要ります。
```
firmware/build.sh         # irlearn.gbc を make してから、2 種類の基板のファームを作る
firmware/build.sh shell   # コンテナの中でシェル
```
| 出力 | 基板 |
|---|---|
| `out/irlearn.uf2` | HM0360 版（chromatic_cam の `hardware/`。GPIO の LED あり） |
| `out/ov7675/irlearn.uf2` | OV7675 版（`hardware_ov7675/`。GPIO の LED なし） |

イメージ `gbc-ir-learner-fw`（pico-sdk 2.3.1、RGBDS 1.0.4）は、初回に [firmware/docker/Dockerfile](firmware/docker/Dockerfile) から作ります。RGBDS 1.0.4 で作り直しても `irlearn.gbc` はバイト単位で同じです。

載せられるのは 32KB・MBC なし・RAM なしの ROM だけです（違うとビルドが止まります）。

### 書き込み
BOOTSEL（SW1）を押しながら USB-C をつなぐと `RP2350` というドライブが出るので、基板に合った `.uf2` をコピーします。ファームが動いていれば、USB コンソールで `usbboot` と打っても書き込みモードになります。書いてから Chromatic に挿して電源を入れます。

### 動いているかの確かめ方
タイトル（`CHROMATIC IR LEARN`）が出て `LIGHT` などの値が毎フレーム変われば、倍速でもカートの応答が間に合っています。

LED（HM0360 版の基板だけ）：
| LED | 意味 |
|---|---|
| LED1 点灯 | アドレスバスが動いている（Chromatic がカートのコードを実行中） |
| LED2 ゆっくり点滅（1 秒周期） | ファームは動いている。バスは止まっているか通常速度 |
| LED2 速い点滅（0.25 秒周期） | バスが倍速で動いている |

USB コンソール（USB CDC。つないだときに一度 `stat` を出します）：
| コマンド | 内容 |
|---|---|
| `stat` | ROM のタイトルとチェックサム、バスの状態（20ms 測る）、書き込みの数 |
| `usbboot` | 書き込みモード（BOOTSEL）に入る |
| `reset` | ファームをリセット |

`stat` の行の読み方：
- `bus running, DOUBLE speed: address N kHz, PHI M kHz`：アドレスが 1 秒に何千回変わったか。1 M サイクルに多くて 1 回なので、通常速度では 1050 kHz を超えず、倍速なら超えます（1300 kHz を超えたら倍速と判定）。Chromatic が倍速で PHI も速くするかは分からないので、PHI は参考値です（1500 kHz を超えていれば倍速と判定）。
- `ROM reads XXXX-YYYY: inside the program`：測っている間に読まれた ROM の番地の範囲。この ROM は 0150 から始まり、0100 より前は使いません（プログラムの終わりは `stat` の 1 行目の `program 0000-XXXX`。いまは 090C）。`OUTSIDE` なら GB のプログラムが暴走している疑いがあります（`$FF` の `RST 38h` で 0038 に来るなど）。
- `writes N, to cartridge M`：この ROM はカート（0000〜7FFF、A000〜BFFF）に書き込まないので、M が 0 でなければ暴走の疑いがあります。

### 画面が出ないとき
| `stat` | 考えられること |
|---|---|
| `bus idle` | カートが読まれていない（接触、スロットの電源）。Chromatic のロゴのあとで止まるなら、ヘッダの読み出しから失敗している |
| `normal speed` で `OUTSIDE` | 倍速に切り替える前に暴走している。通常速度の応答から間に合っていない |
| `DOUBLE speed` で `OUTSIDE`、または `to cartridge` が 0 でない | 倍速に切り替えたあとで暴走している。倍速の応答が間に合っていない疑い |

応答が間に合っていない疑いのときは、ロジアナで PHI、/RD、A0、D0 を見て、アドレスが変わってからデータが出るまでの時間を測ります。

### chromatic_cam から写したファイル
次のファイルは `~/work/chromatic_cam/firmware/` からの写しです。向こうで直したら、必要に応じてこちらにも写してください。

| ここ | chromatic_cam の | 内容 |
|---|---|---|
| `firmware/common/gbbus.*` | `firmware/common/` | カートバスの応答（PIO0＋DMA） |
| `firmware/common/board.*`、`console.*` | `firmware/common/` | ピンと初期化、USB コンソール |
| `firmware/boards/` | `firmware/boards/` | pico-sdk のボード定義（HM0360 版、OV7675 版） |
| `firmware/docker/Dockerfile` | `firmware/docker/` | ビルド環境（先頭のコメントだけ変えた） |
