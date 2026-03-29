# x86_64 自作OS

x86_64向け自作OSの開発リポジトリ。GRUBをブートローダーとして使用し、それ以降（64bitモード移行・カーネル本体）をすべて自作する。

---

## ディレクトリ構成

```
os_dev/
├── Makefile               # ビルド・実行スクリプト
├── linker.ld              # リンカスクリプト
├── src/
│   ├── boot/
│   │   └── boot.asm       # Multiboot2ヘッダ + 64bitモード移行コード
│   └── kernel/
│       └── kernel.c       # カーネル本体
└── iso/
    └── boot/
        ├── kernel.elf     # ビルド後に生成されるカーネルバイナリ
        └── grub/
            └── grub.cfg   # GRUB設定ファイル
```

---

## ビルド・実行方法

```bash
# カーネルのビルドのみ
make

# ISOイメージの作成（GRUB込み）
make iso

# QEMUで起動（GUIウィンドウ + シリアル出力）
make run

# デバッグモードで起動（割り込み・リセットのログを出力）
make run-debug

# 生成物の削除
make clean
```

### シリアル出力だけ確認したい場合（WSL2/GUI不要）

```bash
make iso && qemu-system-x86_64 -cdrom os.iso -m 256M -boot d -no-reboot -display none -serial stdio
```

---

## ブートシーケンスの全体像

```
電源ON
  └─ BIOS / UEFI
       └─ GRUB (ISOからロード)
            └─ multiboot2ヘッダを読み取りkernel.elfをロード
                 └─ _start (boot.asm, 32bitプロテクトモード)
                      ├─ CPUID確認
                      ├─ ロングモード対応確認
                      ├─ ページテーブル設定（4MB恒等マップ）
                      ├─ GDTロード
                      ├─ PAE / EFER.LME / CR0.PG をセット
                      └─ long_mode_start (64bitモード)
                           └─ kernel_main (kernel.c)
                                ├─ シリアルポート初期化
                                └─ VGAテキスト出力
```

---

## 各ファイルの詳細説明

---

### `src/boot/boot.asm`

GRUBから制御を受け取り、64bitロングモードに移行してカーネルへジャンプするアセンブリコード。

#### 1. Multiboot2ヘッダ（`.multiboot2` セクション）

```nasm
section .multiboot2
align 8
multiboot2_header_start:
    dd  0xE85250D6        ; magic number
    dd  0                 ; architecture: i386 (32bit protected mode)
    dd  <header length>
    dd  <checksum>
    ; 終端タグ
    dw  0, 0
    dd  8
multiboot2_header_end:
```

GRUBはELFファイルの先頭32KB以内にこのヘッダを探す。見つけると、32bitプロテクトモードでカーネルのエントリポイント（`_start`）にジャンプする。このとき：
- `EAX` = `0x36D76289`（Multiboot2マジック）
- `EBX` = Multiboot2情報構造体の物理アドレス

#### 2. メモリレイアウト（`.bss` セクション）

BSS内のシンボル配置は以下の順序で設計されている。**ページテーブルをスタックより先に置くことで、スタック操作によるページテーブルの破壊を防いでいる。**

| シンボル | アドレス | サイズ | 用途 |
|---|---|---|---|
| `pml4_table` | 0x104000 | 4KB | 4段ページテーブルのLevel4 |
| `pdpt_table` | 0x105000 | 4KB | Level3 (Page Directory Pointer Table) |
| `pd_table`   | 0x106000 | 4KB | Level2 (Page Directory) |
| `stack_bottom` | 0x107000 | 32KB | スタック底部 |
| `stack_top`  | 0x10F000 | - | スタック先頭（初期RSP） |
| `mb2_info_ptr` | 0x10F000 | 8B | Multiboot2ポインタ保存用 |

> **なぜスタックとページテーブルを分けるか**
>
> 最初の実装では `stack_top` と `pml4_table` が同じアドレス（0x108000）にあった。
> 64bitモードに移行後、`call kernel_main` 命令がリターンアドレス（8バイト）をスタックにプッシュする際、
> スタックポインタが `pml4_table` のアドレス範囲に食い込み、`pml4_table[0]` が上書きされてしまった。
> 結果、仮想アドレス0x0〜0x7FFFFFFFFFFFのエントリが消え、カーネルの全メモリアクセスがページフォルトになり
> トリプルフォルト（即リセット）が発生していた。
> 現在の構成ではページテーブルをスタックより下位アドレスに置き、この問題を完全に回避している。

#### 3. エントリポイント `_start`

GRUBから呼ばれる32bitコード。以下の順序で処理する。

```
1. ESP = stack_top に設定
2. EBX（Multiboot2ポインタ）を mb2_info_ptr に保存
   （スタックを使わない理由：後でpush/popがページテーブルを破壊するリスクを避けるため）
3. check_cpuid     — CPUID命令の存在確認
4. check_long_mode — ロングモード対応確認
5. setup_paging    — ページテーブル構築 + CR3設定
6. lgdt            — 64bit用GDTのロード
7. CR4.PAE = 1     — Physical Address Extension 有効化
8. EFER.LME = 1    — Long Mode Enable セット
9. CR0.PG = 1      — ページング有効化（この瞬間にロングモード確定）
10. jmp gdt64.code:long_mode_start  — 64bitコードセグメントへ遠距離ジャンプ
```

#### 4. CPUID確認 `check_cpuid`

EFLAGSレジスタのビット21（ID flag）が変更できるかどうかで、CPUID命令のサポートを確認する。

```
EFLAGSのbit21を反転 → EFLAGSに書き戻す → 読み直す → 変化したか？
  変化した → CPUID対応
  変化しない → CPUID非対応 → boot_error('C')
```

#### 5. ロングモード確認 `check_long_mode`

```
CPUID(0x80000000) → EAXに拡張CPUID最大値が返る
  >= 0x80000001 でなければロングモード非対応

CPUID(0x80000001) → EDXのbit29 (LM bit) を確認
  1 = ロングモード対応
  0 = 非対応 → boot_error('L')
```

#### 6. ページング設定 `setup_paging`

x86_64のページングは4段構成（PML4 → PDPT → PD → PT）。
今回は2MBヒュージページを使い、3段で済ませている（PTを省略）。

```
仮想アドレス構造（48bit有効アドレス）:
  [47:39] PML4インデックス (9bit)
  [38:30] PDPTインデックス (9bit)
  [29:21] PDインデックス   (9bit)
  [20:0]  ページ内オフセット (21bit = 2MB)

マッピング:
  PML4[0] → pdpt_table  (P=1, R/W=1)
  PDPT[0] → pd_table    (P=1, R/W=1)
  PD[0]   → 物理 0x000000〜0x1FFFFF (P=1, R/W=1, PS=1)  ← 2MB
  PD[1]   → 物理 0x200000〜0x3FFFFF (P=1, R/W=1, PS=1)  ← 2MB
  合計: 仮想0x0〜0x3FFFFF → 物理0x0〜0x3FFFFF の恒等マップ
```

PDエントリのビット構造（2MBヒュージページ）：

| ビット | 値 | 意味 |
|---|---|---|
| 0 | 1 | P (Present) |
| 1 | 1 | R/W (Writable) |
| 7 | 1 | PS (Page Size = 1 で2MBページ) |
| 51:21 | 物理アドレス >> 21 | 2MB境界の物理アドレス |

カーネル全体（コード・データ・スタック・ページテーブル）は物理1MB〜1.06MB付近に収まり、4MBマップに完全に含まれる。

> 注意: このページングは暫定。カーネルが起動した後、正式なページング（カーネル空間を高位アドレスにマップ等）に置き換えることを想定している。

#### 7. 仮GDT（`.data` セクション）

```
gdt64[0] = 0x0000000000000000  ← null descriptor（必須）
gdt64[1] = 64bitコードセグメント記述子
gdt64[2] = 64bitデータセグメント記述子
```

コードセグメント記述子のビット：

| ビット | 意味 |
|---|---|
| 43 | C = 1 (Executable) |
| 44 | S = 1 (Code/Data segment, not system) |
| 47 | P = 1 (Present) |
| 53 | L = 1 (64-bit code segment) |

64bitモードではセグメントのベースアドレスとリミットは無視され、アドレス変換はページングのみで行われる。GS/FSのベースアドレスだけは有効（スレッドローカルストレージ等に使用）。

> 注意: このGDTは暫定。将来的にカーネルでDPL0/DPL3（カーネル/ユーザー特権レベル）を持つ正式なGDTに再設定する。

#### 8. 64bitモード開始 `long_mode_start`

`jmp gdt64.code:long_mode_start` の遠距離ジャンプにより、CSレジスタが64bitコードセグメントに切り替わり、CPUは64bit命令デコードを開始する。

```nasm
; 全セグメントレジスタを64bitデータセグメントに設定
mov ax, gdt64.data
mov ss, ax  ; スタックセグメント
mov ds, ax  ; etc.

; RSPを明示的に64bitアドレスで再設定
; （32bitモードのESP=stack_topは上位32bitがゼロだが、明示的に設定する）
mov rsp, stack_top

; Multiboot2ポインタをRDIに（System V AMD64 ABI: 第1引数 = RDI）
mov edi, dword [mb2_info_ptr]

call kernel_main
```

`kernel_main` が返ってきた場合（通常は返らない）は `hlt` ループで停止する。

---

### `src/kernel/kernel.c`

カーネル本体。現時点ではシリアルポート出力とVGAテキスト出力を実装している。

#### インクルードについて

```c
#include <stdint.h>   // uint8_t, uint16_t, uint64_t 等
#include <stddef.h>   // size_t
```

`-ffreestanding` フラグにより、標準ライブラリ（libc）は一切使用しない。`stdint.h` と `stddef.h` はコンパイラが提供するフリースタンディング環境用ヘッダであり、OSカーネルからでも使用できる。

#### I/Oポートアクセス `outb` / `inb`

```c
static inline void outb(uint16_t port, uint8_t val) {
    __asm__ volatile("outb %0, %1" : : "a"(val), "Nd"(port));
}
static inline uint8_t inb(uint16_t port) {
    uint8_t ret;
    __asm__ volatile("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}
```

x86のI/Oポートへの読み書きはメモリマップドではなく、専用命令 `IN`/`OUT` を使う。GCCインラインアセンブリで実装。

- `"a"(val)` : AL/AXレジスタに値をセット
- `"Nd"(port)` : ポート番号を定数または DX レジスタで指定
- `volatile` : コンパイラによる命令の並べ替え・省略を禁止

#### シリアルポート出力（COM1 = 0x3F8）

デバッグ用。QEMU の `-serial stdio` オプションでホスト端末に出力できる。

**初期化 `serial_init`:**

| レジスタオフセット | 設定値 | 意味 |
|---|---|---|
| COM1+1 (IER) | 0x00 | 割り込みすべて無効 |
| COM1+3 (LCR) | 0x80 | DLAB=1（ボーレート設定モード） |
| COM1+0 (DLL) | 0x03 | ボーレート除数 下位バイト（38400 baud） |
| COM1+1 (DLH) | 0x00 | ボーレート除数 上位バイト |
| COM1+3 (LCR) | 0x03 | 8bit, パリティなし, ストップビット1（DLAB=0） |
| COM1+2 (FCR) | 0xC7 | FIFOバッファ有効・クリア |
| COM1+4 (MCR) | 0x03 | RTS/DTR アサート |

**送信 `serial_putchar`:**

```c
while (!(inb(COM1 + 5) & 0x20));  // LSRのTHRE bit(5)が1になるまで待機
outb(COM1, c);                     // 送信バッファに書き込み
```

COM1+5 はLine Status Register (LSR)。bit5 (THRE = Transmitter Holding Register Empty) が1になると次の文字を送れる。

#### VGAテキストモード出力（0xB8000）

VGAテキストモード（80列×25行）のフレームバッファは物理アドレス `0xB8000` に固定されている。GRUBがこのモードで起動するため、特別なハードウェア初期化は不要。

**フレームバッファの構造:**

```
0xB8000: [char][attr][char][attr]...
           1バイト  1バイト  = 1セルあたり2バイト
```

1セル = 2バイト（uint16_t）:

| ビット | 意味 |
|---|---|
| 7:0 | ASCIIコード |
| 11:8 | 前景色（4bit, 16色） |
| 15:12 | 背景色（4bit） |

**色の定義:**

```c
typedef enum {
    VGA_BLACK=0, VGA_BLUE, VGA_GREEN, VGA_CYAN,
    VGA_RED, VGA_MAGENTA, VGA_BROWN, VGA_LIGHT_GREY,
    VGA_DARK_GREY, VGA_LIGHT_BLUE, VGA_LIGHT_GREEN, VGA_LIGHT_CYAN,
    VGA_LIGHT_RED, VGA_LIGHT_MAGENTA, VGA_LIGHT_BROWN, VGA_WHITE,
} vga_color;
```

**`vga_init`:** 画面全体をスペースでクリアし、カーソルを(0,0)にリセット。色属性を白文字/黒背景に設定。

**`vga_putchar`:** 1文字書き込み。`\n` は改行処理。列が80に達すると自動で次の行へ。行が25に達すると `vga_scroll` でスクロール。

**`vga_scroll`:** 全行を1行上にコピーし、最終行をスペースでクリア。

---

### `linker.ld`

リンカスクリプト。オブジェクトファイルをどの仮想アドレスにどの順序で配置するかを指定する。

```
出力形式: ELF64 (x86-64)
エントリポイント: _start
ロードアドレス: 1MB (0x100000) から開始
```

**セクション配置順:**

```
0x100000  .multiboot2   Multiboot2ヘッダ（GRUBが先頭32KB内に探す）
0x101000  .text         実行コード（4KBアライン）
0x102000  .rodata       読み取り専用データ（文字列リテラル等）
0x103000  .data         初期値あり変数（GDTテーブル等）
0x104000  .bss          未初期化変数（ページテーブル・スタック等）
```

- `KEEP(*(.multiboot2))` : 最適化でセクションが消されないよう強制的に保持
- `.bss` は `NOBITS` タイプなので、ELFファイルのサイズには含まれないが、GRUBがロード時にゼロ埋めする
- `.comment` と `.eh_frame` は `/DISCARD/` で破棄（不要なデバッグ・例外情報）

**1MBから開始する理由:**

x86 PC のメモリマップで 0〜1MB は BIOS・VGA・ハードウェアが使用する予約領域。
GRUBの慣例として、カーネルは1MB（`0x100000`）以降に配置する。

---

### `Makefile`

#### コンパイルフラグ（`CFLAGS`）

| フラグ | 意味 |
|---|---|
| `-m64` | 64bitコードを生成 |
| `-ffreestanding` | 標準ライブラリに依存しない（OSカーネル用） |
| `-fno-stack-protector` | スタックカナリア機能を無効化（libc不使用のため） |
| `-fno-pic` | 位置独立コード（PIC）を無効化（カーネルは固定アドレスにロード） |
| `-mno-red-zone` | 128バイトのレッドゾーンを無効化（割り込みハンドラでの破壊を防ぐ） |
| `-mno-mmx -mno-sse -mno-sse2` | SIMD命令を無効化（カーネルはFPU/SIMD状態を保存しないため） |
| `-nostdlib` | 標準ライブラリをリンクしない |
| `-O2` | 最適化レベル2 |
| `-Wall -Wextra` | 警告を最大限有効化 |

> **`-mno-red-zone` について**
>
> System V AMD64 ABIでは、RSPより128バイト下の領域（レッドゾーン）を関数が一時的に使用できる。
> しかし割り込みが発生するとCPUはRSPをそのまま使うため、レッドゾーンに置いたデータが破壊される。
> カーネルでは割り込みを扱うため、このオプションで無効化する。

#### ビルドターゲット

```makefile
make        # kernel.elf をビルド
make iso    # kernel.elf を iso/ にコピーして grub-mkrescue で os.iso を作成
make run    # iso + QEMU起動（GUI + シリアルをstdioに表示）
make run-debug  # iso + QEMU起動（割り込み・リセットのデバッグログ付き）
make clean  # 生成物を削除
```

---

## 現在の実装状態

| 機能 | 状態 |
|---|---|
| Multiboot2ヘッダ | 完了 |
| 64bitモード移行 | 完了 |
| 初期ページング（4MB恒等マップ） | 完了（暫定） |
| 仮GDT | 完了（暫定） |
| VGAテキスト出力 | 完了 |
| シリアルポート出力 | 完了（デバッグ用） |
| GDT 正式設定 | 未実装 |
| IDT / 割り込みハンドラ | 未実装 |
| 物理メモリマネージャ | 未実装 |
| 仮想メモリ管理 | 未実装 |
| プロセス管理 | 未実装 |

---

## 必要な環境

```bash
sudo apt install -y nasm qemu-system-x86 grub-pc-bin grub-common xorriso mtools gcc
```

| ツール | 用途 |
|---|---|
| `gcc` | Cコードのコンパイル |
| `nasm` | アセンブリのアセンブル |
| `ld` | リンク（gccに付属） |
| `grub-mkrescue` | GRUBブータブルISOの作成 |
| `xorriso` | grub-mkrescueが内部で使用するISO作成ツール |
| `qemu-system-x86_64` | x86_64エミュレータ（動作確認用） |
