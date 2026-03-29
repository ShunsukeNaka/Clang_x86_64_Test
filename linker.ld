/* linker.ld - カーネルリンカスクリプト */
OUTPUT_FORMAT(elf64-x86-64)
OUTPUT_ARCH(i386:x86-64)
ENTRY(_start)

SECTIONS {
    /* カーネルを 1MB 以降に配置（GRUBの慣例） */
    . = 1M;

    /* Multiboot2ヘッダは先頭に必ず置く */
    .multiboot2 : {
        KEEP(*(.multiboot2))
    }

    /* コードセクション */
    .text ALIGN(4K) : {
        *(.text)
        *(.text.*)
    }

    /* 読み取り専用データ */
    .rodata ALIGN(4K) : {
        *(.rodata)
        *(.rodata.*)
    }

    /* 初期化済みデータ */
    .data ALIGN(4K) : {
        *(.data)
        *(.data.*)
    }

    /* 未初期化データ（BSSはファイルサイズに含めない） */
    .bss ALIGN(4K) : {
        *(COMMON)
        *(.bss)
        *(.bss.*)
    }

    /* デバッグ情報（任意） */
    /DISCARD/ : {
        *(.comment)
        *(.eh_frame)
    }
}
