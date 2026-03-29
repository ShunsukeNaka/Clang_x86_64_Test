TARGET   := kernel.elf
ISO      := os.iso

CC       := gcc
AS       := nasm
LD       := ld

CFLAGS   := -m64 -ffreestanding -fno-stack-protector -fno-pic \
            -mno-red-zone -mno-mmx -mno-sse -mno-sse2 \
            -nostdlib -O2 -Wall -Wextra
ASFLAGS  := -f elf64
LDFLAGS  := -T linker.ld -nostdlib

SRC_C    := $(wildcard src/kernel/*.c)
SRC_ASM  := $(wildcard src/boot/*.asm)
OBJ_C    := $(SRC_C:src/%.c=build/%.o)
OBJ_ASM  := $(SRC_ASM:src/%.asm=build/%.o)
OBJS     := $(OBJ_ASM) $(OBJ_C)

.PHONY: all iso run clean

all: $(TARGET)

$(TARGET): $(OBJS)
	$(LD) $(LDFLAGS) -o $@ $^

build/%.o: src/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c -o $@ $<

build/%.o: src/%.asm
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

iso: $(TARGET)
	cp $(TARGET) iso/boot/$(TARGET)
	grub-mkrescue -o $(ISO) iso

run: iso
	qemu-system-x86_64 -cdrom $(ISO) -m 256M -serial stdio

run-debug: iso
	qemu-system-x86_64 -cdrom $(ISO) -m 256M -serial stdio \
		-d int,cpu_reset -no-reboot

clean:
	rm -rf build $(TARGET) $(ISO) iso/boot/$(TARGET)
