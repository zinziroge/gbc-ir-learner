; 必要なハードウェアレジスタだけ定義（hardware.inc 相当の最小版）
DEF rP1    EQU $FF00
DEF rLCDC  EQU $FF40
DEF rSCY   EQU $FF42
DEF rSCX   EQU $FF43
DEF rLY    EQU $FF44
DEF rKEY1  EQU $FF4D
DEF rVBK   EQU $FF4F
DEF rHDMA1 EQU $FF51
DEF rHDMA2 EQU $FF52
DEF rHDMA3 EQU $FF53
DEF rHDMA4 EQU $FF54
DEF rHDMA5 EQU $FF55
DEF rRP    EQU $FF56   ; 赤外線ポート
DEF rBCPS  EQU $FF68
DEF rBCPD  EQU $FF69

; rRP の値
;  bit0   : 1=LED点灯
;  bit1   : 読み取り 0=赤外線受光中 / 1=受光なし
;  bit6-7 : 11 で読み取り有効
DEF RP_IDLE EQU $C0
DEF RP_LED  EQU $C1
