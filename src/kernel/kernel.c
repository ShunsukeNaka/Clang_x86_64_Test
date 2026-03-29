/* kernel.c - カーネルエントリポイント */
#include <stdint.h>
#include <stddef.h>

/* =============================================
 * シリアルポート出力（COM1 = 0x3F8）デバッグ用
 * ============================================= */
static inline void outb(uint16_t port, uint8_t val) {
    __asm__ volatile("outb %0, %1" : : "a"(val), "Nd"(port));
}
static inline uint8_t inb(uint16_t port) {
    uint8_t ret;
    __asm__ volatile("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

#define COM1 0x3F8

static void serial_init(void) {
    outb(COM1 + 1, 0x00); /* 割り込み無効 */
    outb(COM1 + 3, 0x80); /* DLAB セット */
    outb(COM1 + 0, 0x03); /* 115200 baud (divisor=3→38400, 1→115200) */
    outb(COM1 + 1, 0x00);
    outb(COM1 + 3, 0x03); /* 8bit, no parity, 1stop */
    outb(COM1 + 2, 0xC7); /* FIFO enable */
    outb(COM1 + 4, 0x03); /* RTS/DTR */
}

static void serial_putchar(char c) {
    while (!(inb(COM1 + 5) & 0x20));
    outb(COM1, (uint8_t)c);
}

static void serial_puts(const char *s) {
    while (*s) {
        if (*s == '\n') serial_putchar('\r');
        serial_putchar(*s++);
    }
}

/* =============================================
 * VGA テキストモード出力（80x25, 0xB8000）
 * ============================================= */
#define VGA_WIDTH  80
#define VGA_HEIGHT 25
#define VGA_ADDR   ((uint16_t *)0xB8000)

#define VGA_COLOR(fg, bg) ((bg) << 4 | (fg))
#define VGA_ENTRY(c, color) ((uint16_t)(c) | ((uint16_t)(color) << 8))

typedef enum {
    VGA_BLACK = 0, VGA_BLUE, VGA_GREEN, VGA_CYAN,
    VGA_RED, VGA_MAGENTA, VGA_BROWN, VGA_LIGHT_GREY,
    VGA_DARK_GREY, VGA_LIGHT_BLUE, VGA_LIGHT_GREEN, VGA_LIGHT_CYAN,
    VGA_LIGHT_RED, VGA_LIGHT_MAGENTA, VGA_LIGHT_BROWN, VGA_WHITE,
} vga_color;

static size_t vga_row = 0;
static size_t vga_col = 0;
static uint8_t vga_attr = 0;

void vga_init(void) {
    vga_row  = 0;
    vga_col  = 0;
    vga_attr = VGA_COLOR(VGA_WHITE, VGA_BLACK);
    for (size_t y = 0; y < VGA_HEIGHT; y++)
        for (size_t x = 0; x < VGA_WIDTH; x++)
            VGA_ADDR[y * VGA_WIDTH + x] = VGA_ENTRY(' ', vga_attr);
}

static void vga_scroll(void) {
    for (size_t y = 1; y < VGA_HEIGHT; y++)
        for (size_t x = 0; x < VGA_WIDTH; x++)
            VGA_ADDR[(y-1) * VGA_WIDTH + x] = VGA_ADDR[y * VGA_WIDTH + x];
    for (size_t x = 0; x < VGA_WIDTH; x++)
        VGA_ADDR[(VGA_HEIGHT-1) * VGA_WIDTH + x] = VGA_ENTRY(' ', vga_attr);
}

void vga_putchar(char c) {
    if (c == '\n') {
        vga_col = 0;
        if (++vga_row == VGA_HEIGHT) { vga_scroll(); vga_row = VGA_HEIGHT - 1; }
        return;
    }
    VGA_ADDR[vga_row * VGA_WIDTH + vga_col] = VGA_ENTRY(c, vga_attr);
    if (++vga_col == VGA_WIDTH) {
        vga_col = 0;
        if (++vga_row == VGA_HEIGHT) { vga_scroll(); vga_row = VGA_HEIGHT - 1; }
    }
}

void vga_puts(const char *s) {
    while (*s) vga_putchar(*s++);
}

/* =============================================
 * カーネルメイン
 * rdi = Multiboot2情報構造体ポインタ
 * ============================================= */
void kernel_main(uint64_t multiboot2_info) {
    (void)multiboot2_info;  /* 後で使用 */

    serial_init();
    serial_puts("[serial] kernel_main reached\n");

    vga_init();
    serial_puts("[serial] vga_init done\n");
    vga_puts("kernel booted.\n");
    vga_puts("x86_64 OS dev starting...\n");
    serial_puts("[serial] vga output done\n");

    /* ここから先を実装していく:
     *   - GDT 再設定
     *   - IDT / 割り込みハンドラ
     *   - 物理メモリマネージャ
     *   - 仮想メモリ / ページング
     *   - プロセス管理
     */

    for (;;) __asm__("hlt");
}
