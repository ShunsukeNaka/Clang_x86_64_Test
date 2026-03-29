; boot.asm - Multiboot2 エントリポイント + 64bitモード移行
; GRUBがここにジャンプしてくる（32bitプロテクトモード）

bits 32

; =============================================
; Multiboot2 ヘッダ
; =============================================
section .multiboot2
align 8
multiboot2_header_start:
    dd  0xE85250D6                          ; magic number
    dd  0                                   ; architecture: i386 protected mode
    dd  multiboot2_header_end - multiboot2_header_start
    dd  -(0xE85250D6 + 0 + (multiboot2_header_end - multiboot2_header_start))  ; checksum

    align 8
    dw  0       ; type: end tag
    dw  0       ; flags
    dd  8       ; size
multiboot2_header_end:

; =============================================
; BSS: ページテーブル → スタック の順に配置
; （スタックがページテーブルを上書きしないよう）
; =============================================
section .bss
align 4096
pml4_table: resb 4096   ; 0x104000
pdpt_table:  resb 4096  ; 0x105000
pd_table:    resb 4096  ; 0x106000

align 4096
stack_bottom:            ; 0x107000
    resb 32768           ; 32KB
stack_top:               ; 0x10F000

; Multiboot2 情報ポインタ保存用（スタックを使わない）
align 8
mb2_info_ptr: resb 8

; =============================================
; 64bitモード用 GDT（仮、後でカーネルが再設定）
; =============================================
section .data
align 8
gdt64:
    dq 0                        ; null descriptor
.code: equ $ - gdt64
    dq (1 << 43) | (1 << 44) | (1 << 47) | (1 << 53)  ; code segment (L=1)
.data: equ $ - gdt64
    dq (1 << 44) | (1 << 47) | (1 << 41)               ; data segment
gdt64_end:

gdt64_ptr:
    dw gdt64_end - gdt64 - 1
    dq gdt64

; =============================================
; 32bitエントリポイント
; =============================================
section .text
global _start
_start:
    ; スタック設定（ページテーブルより上位に確保）
    mov esp, stack_top

    ; Multiboot2 情報ポインタをメモリに保存（スタック不使用）
    ; EBX = Multiboot2 info struct pointer (32bit)
    mov [mb2_info_ptr], ebx
    mov dword [mb2_info_ptr + 4], 0

    call check_cpuid
    call check_long_mode
    call setup_paging

    ; GDT ロード
    lgdt [gdt64_ptr]

    ; PAE 有効化
    mov eax, cr4
    or  eax, (1 << 5)
    mov cr4, eax

    ; EFER.LME セット
    mov ecx, 0xC0000080
    rdmsr
    or  eax, (1 << 8)
    wrmsr

    ; PG | PE セット → ロングモード有効
    mov eax, cr0
    or  eax, (1 << 31) | (1 << 0)
    mov cr0, eax

    ; 64bitコードセグメントへジャンプ
    jmp gdt64.code:long_mode_start

; =============================================
; CPUIDサポート確認
; =============================================
check_cpuid:
    pushfd
    pop  eax
    mov  ecx, eax
    xor  eax, (1 << 21)
    push eax
    popfd
    pushfd
    pop  eax
    push ecx
    popfd
    cmp  eax, ecx
    je   .no_cpuid
    ret
.no_cpuid:
    mov al, 'C'
    jmp boot_error

; =============================================
; ロングモードサポート確認
; =============================================
check_long_mode:
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000001
    jb  .no_long_mode
    mov eax, 0x80000001
    cpuid
    test edx, (1 << 29)
    jz  .no_long_mode
    ret
.no_long_mode:
    mov al, 'L'
    jmp boot_error

; =============================================
; ページング設定（先頭 4MB 恒等マップ）
; PML4[0] → PDPT[0] → PD[0],[1] (各2MB page)
; =============================================
setup_paging:
    ; PML4[0] → PDPT
    mov eax, pdpt_table
    or  eax, 0b11
    mov [pml4_table], eax

    ; PDPT[0] → PD
    mov eax, pd_table
    or  eax, 0b11
    mov [pdpt_table], eax

    ; PD[0] = 0x000000 (2MB, huge page)
    mov dword [pd_table + 0], 0b10000011
    mov dword [pd_table + 4], 0

    ; PD[1] = 0x200000 (2MB, huge page) → 計4MBをマップ
    mov dword [pd_table + 8], (0x200000 | 0b10000011)
    mov dword [pd_table + 12], 0

    ; CR3 = PML4
    mov eax, pml4_table
    mov cr3, eax
    ret

; =============================================
; ブートエラー（AL = エラーコード文字）
; =============================================
boot_error:
    mov dword [0xB8000], 0x4F454F45  ; 'EE' 赤背景
    hlt

; =============================================
; 64bitロングモード開始
; =============================================
bits 64
long_mode_start:
    ; セグメントレジスタ初期化
    mov ax, gdt64.data
    mov ss, ax
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax

    ; スタックを明示的に再設定（上位32bitをゼロクリア）
    mov rsp, stack_top

    ; Multiboot2 情報ポインタを第一引数（rdi）に（ゼロ拡張で64bit化）
    mov edi, dword [mb2_info_ptr]

    ; カーネルへジャンプ
    extern kernel_main
    call kernel_main

.halt:
    hlt
    jmp .halt
