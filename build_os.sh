#!/usr/bin/env bash
# Usage: ./build_os.sh        build the Ark OS disk image into debug/arkos/
#        ./build_os.sh run    build it, then boot it in QEMU (quit: Ctrl-A then X)
#        ./build_os.sh debug  build it, then start QEMU paused, waiting for GDB
#                             on port 1234. Connect from VS Code ("Debug Ark OS")
#                             or from a terminal:
#                               gdb debug/arkos/kernel.elf -ex "target remote :1234"
#
# Put "asm" first to use the pure assembly kernel (kernel.asm) instead of
# the C one (kernel.c):
#        ./build_os.sh asm
#        ./build_os.sh asm run
#        ./build_os.sh asm debug
set -euo pipefail

cd "$(dirname "$0")"

SRC="src/platform/arkos"
OUT="debug/arkos"
mkdir -p "$OUT"

KERNEL_LANGUAGE="c"
if [[ "${1:-}" == "asm" ]]; then
    KERNEL_LANGUAGE="asm"
    shift
fi

# Freestanding 64-bit kernel: no C library, no OS underneath.
#   -O0                  no optimizing, so a debugger steps line by line
#                        (like build.sh's debug build)
#   -mno-red-zone        interrupts will write below the stack pointer, so the
#                        compiler must not keep data there
#   -mgeneral-regs-only  no SSE/float registers: they are off until we enable them
#   -fno-pic, -static    fixed addresses, set by kernel.ld
#   -fno-tree-loop-distribute-patterns
#                        don't turn loops into memset/memcpy calls; our own
#                        memset is such a loop and would end up calling itself
KERNEL_FLAGS=(-std=c89 -Wall -Wextra -Wpedantic -g -O0 -Iinclude
              -fno-tree-loop-distribute-patterns
              -ffreestanding -nostdinc -isystem "$(gcc -print-file-name=include)"
              -fno-pic -fno-stack-protector -fno-asynchronous-unwind-tables
              -mno-red-zone -mgeneral-regs-only
              -nostdlib -static -no-pie -Wl,--build-id=none
              # The kernel is loaded as one raw block that is writable and
              # runnable. True, but known: our own page tables will fix it.
              -Wl,--no-warn-rwx-segments
              -T "$SRC/kernel.ld")

if [[ "$KERNEL_LANGUAGE" == "asm" ]]; then
    echo "Checking platform.inc against platform.h..."
    # Each "NAME equ 8" line in platform.inc becomes "#define ASM_NAME 8",
    # and platform_check.c fails to compile if any of them is wrong.
    sed -n 's/^\([A-Z0-9_]*\)[[:space:]]*equ[[:space:]]*\([0-9]*\).*/#define ASM_\1 \2/p' \
        "$SRC/platform.inc" > "$OUT/platform_layout.h"
    gcc -std=c89 -Wall -Wextra -Wpedantic -Werror -Iinclude -I"$OUT" -fsyntax-only \
        -ffreestanding -nostdinc -isystem "$(gcc -print-file-name=include)" \
        "$SRC/platform_check.c"

    echo "Building app..."
    # The app is linked straight into the kernel: there is no loader to open
    # a .so file. Same freestanding rules as build.sh, plus what a kernel needs:
    #   -fno-pic             fixed addresses, set by kernel.ld
    #   -mno-red-zone        interrupts will write below the stack pointer
    #   -fno-stack-protector the checks call a libc function we don't have
    APP_FLAGS=(-std=c89 -Wall -Wextra -Wpedantic -g -O0 -Iinclude
               -ffreestanding -nostdinc -isystem "$(gcc -print-file-name=include)"
               -fno-pic -fno-stack-protector -fno-asynchronous-unwind-tables
               -mno-red-zone)
    mapfile -t APP_SOURCES < <(find src -path src/platform -prune -o -type f -name '*.c' -print | sort)
    APP_OBJECTS=()
    mkdir -p "$OUT/app"
    for source in "${APP_SOURCES[@]}"; do
        object="$OUT/app/$(basename "${source%.c}").o"
        gcc "${APP_FLAGS[@]}" -c "$source" -o "$object"
        APP_OBJECTS+=("$object")
    done

    echo "Building kernel (assembly)..."
    # Every .asm file except the boot sector, which is built on its own below.
    KERNEL_OBJECTS=()
    for source in "$SRC"/*.asm; do
        [[ "$(basename "$source")" == "boot.asm" ]] && continue
        object="$OUT/$(basename "${source%.asm}").o"
        nasm -f elf64 -g -F dwarf -I "$SRC/" "$source" -o "$object"
        KERNEL_OBJECTS+=("$object")
    done
    # Same linker script as the C kernel, so it lands at 0x10000 too.
    # It puts kernel_start (in .text.start) first, whatever the file order.
    ld -m elf_x86_64 -T "$SRC/kernel.ld" -z noexecstack --build-id=none --no-warn-rwx-segments \
        "${KERNEL_OBJECTS[@]}" "${APP_OBJECTS[@]}" -o "$OUT/kernel.elf"
else
    echo "Building kernel (C)..."
    gcc "${KERNEL_FLAGS[@]}" "$SRC/kernel.c" -o "$OUT/kernel.elf"
fi
# The boot sector can't read ELF files, so keep only the raw bytes.
objcopy -O binary "$OUT/kernel.elf" "$OUT/kernel.bin"

KERNEL_SECTORS=$(( ($(stat -c %s "$OUT/kernel.bin") + 511) / 512 ))
# The kernel goes at 0x10000 and must stay below 0x80000 (BIOS data is above).
if ((KERNEL_SECTORS > 896)); then
    echo "ERROR: kernel is $KERNEL_SECTORS sectors, the boot sector loads at most 896"
    exit 1
fi
# The BSS (zeroed globals, like the stack) comes after the loaded bytes and
# isn't in kernel.bin, so check where it ends too.
KERNEL_END=$(nm "$OUT/kernel.elf" | awk '$3 == "kernel_bss_end" { print $1 }')
if (( 16#$KERNEL_END > 0x80000 )); then
    echo "ERROR: kernel ends at 0x$KERNEL_END, past 0x80000 where BIOS data starts"
    exit 1
fi

echo "Building boot sector..."
# Same idea as the kernel: build an ELF file with debug info (-g -F dwarf),
# so GDB can show boot.asm lines, then keep only the raw 512 bytes.
# The linker places it at 0x7C00, where the BIOS loads it.
nasm -f elf64 -g -F dwarf -D KERNEL_SECTORS="$KERNEL_SECTORS" "$SRC/boot.asm" -o "$OUT/boot.o"
ld -m elf_x86_64 -Ttext=0x7C00 -e 0x7C00 -z noexecstack "$OUT/boot.o" -o "$OUT/boot.elf"
objcopy -O binary -j .text "$OUT/boot.elf" "$OUT/boot.bin"

if (($(stat -c %s "$OUT/boot.bin") != 512)); then
    echo "ERROR: boot sector is $(stat -c %s "$OUT/boot.bin") bytes, it must be exactly 512"
    exit 1
fi

# Disk image: boot sector, then the kernel, padded to whole sectors.
cat "$OUT/boot.bin" "$OUT/kernel.bin" > "$OUT/ark.img"
truncate -s $(( (1 + KERNEL_SECTORS) * 512 )) "$OUT/ark.img"

echo "Built $OUT/ark.img (kernel: $KERNEL_SECTORS sectors)"

# -nographic: no window; the serial port prints to this terminal.
QEMU=(qemu-system-x86_64 -nographic -m 256M -drive file="$OUT/ark.img",format=raw)

case "${1:-}" in
    run)
        exec "${QEMU[@]}"
        ;;
    debug)
        # -s: listen for GDB on port 1234. -S: don't start the CPU until GDB says so.
        # VS Code waits for this exact line before it connects.
        echo "QEMU is waiting for the debugger on port 1234"
        exec "${QEMU[@]}" -s -S
        ;;
esac
