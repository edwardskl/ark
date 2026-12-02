; The Ark OS kernel, pure assembly version.
;
; The boot sector loads this at 0x10000, already in 64-bit mode, and calls
; kernel_start. The app (app.c and the modules) is linked into the same file,
; so we call ark_app_update directly, like any C function.
;
; For now it:
;   1. Clears the BSS (zeroed globals) and moves to its own stack.
;   2. Sets up the serial port, so the app can log.
;   3. Turns on SSE, which compiled C code may use.
;   4. Gives the app its permanent and transient memory.
;   5. Calls ark_app_update once, with no events.
;
; Calling C: the System V convention, which GCC uses.
;   - Arguments go in rdi, rsi, rdx, rcx, r8, r9 (in that order).
;   - The callee may overwrite rax, rcx, rdx, rsi, rdi, r8-r11.
;     It must keep rbx, rbp, r12-r15 and rsp as they were.
;   - rsp must be a multiple of 16 right before the call instruction.
; The functions below follow the same rules, so C could call them too.

[bits 64]

%include "platform.inc"

COM1 equ 0x3F8                  ; The first serial port. QEMU prints what we send.

; Register offsets from COM1.
SERIAL_DATA        equ 0        ; Write a byte to send it.
SERIAL_IRQ_ENABLE  equ 1
SERIAL_FIFO        equ 2
SERIAL_LINE_CTRL   equ 3
SERIAL_MODEM_CTRL  equ 4
SERIAL_LINE_STATUS equ 5
SERIAL_TX_EMPTY    equ 0x20     ; Line status bit: ready for the next byte.

; The memory map the boot sector got from the BIOS. Must match boot.asm.
;   0x4000: 2-byte count of entries
;   0x4008: the entries, 24 bytes each
MEMORY_MAP_ADDRESS equ 0x4000
MEMORY_MAP_ENTRIES equ MEMORY_MAP_ADDRESS + 8
E820_ENTRY_SIZE    equ 24
E820_START         equ 0        ; Offsets inside one entry.
E820_LENGTH        equ 8
E820_TYPE          equ 16
E820_EXTRA         equ 20
E820_FREE          equ 1        ; Type: free RAM.

MIB equ 1024 * 1024
PERMANENT_MEMORY_SIZE equ 64 * MIB  ; Same sizes the Linux platform uses.
TRANSIENT_MEMORY_SIZE equ 64 * MIB
APP_MEMORY_SIZE       equ PERMANENT_MEMORY_SIZE + TRANSIENT_MEMORY_SIZE
LOW_MEMORY_END        equ 1 * MIB    ; Below: BIOS leftovers and the kernel.
MAPPED_MEMORY_END     equ 1024 * MIB ; boot.asm's page tables stop here.
PAGE_SIZE             equ 4096

STACK_SIZE         equ 64 * 1024
MAX_SENDS_PER_TICK equ 1024     ; Same as the Linux platform.

extern ark_app_update           ; In app.c.
extern kernel_bss_start         ; Set by kernel.ld.
extern kernel_bss_end

; kernel.ld puts .text.start first, at 0x10000, where the boot sector jumps.
section .text.start progbits alloc exec nowrite align=16

global kernel_start
kernel_start:

; --- 1. BSS and stack ---------------------------------------------------------

    ; The disk image holds code and data, but not the BSS: globals that start
    ; as zero, like our stack and the app's structs. Zero that memory now.
    ; rep stosb: store al at [rdi], rcx times.
    cld
    mov rdi, kernel_bss_start
    mov rcx, kernel_bss_end
    sub rcx, rdi
    xor eax, eax
    rep stosb

    ; The boot sector's stack (below 0x7C00) is small, and the app may need
    ; a lot. Use ours. It grows down, so start at its top. stack_top is a
    ; multiple of 16, so rsp is aligned for calls into C.
    mov rsp, stack_top

; --- 2. Serial port -----------------------------------------------------------

    call serial_init
    mov rdi, hello_message
    mov rsi, hello_message_length
    call platform_log

; --- 3. SSE -------------------------------------------------------------------

    ; GCC uses the SSE registers (xmm0-15) for copying memory and for floats.
    ; They start switched off, and the first SSE instruction would crash.
    mov rax, cr0
    and rax, ~(1 << 2)          ; CR0.EM off: there is a real FPU, don't fake it.
    or rax, 1 << 1              ; CR0.MP on: needed for the FPU's wait instruction.
    mov cr0, rax
    mov rax, cr4
    or rax, (1 << 9) | (1 << 10); CR4.OSFXSR + OSXMMEXCPT: the kernel handles SSE.
    mov cr4, rax
    fninit                      ; Put the FPU in its standard starting state.

; --- 4. App memory ------------------------------------------------------------

    call find_app_memory        ; rax = where the app's memory starts, or 0.
    test rax, rax
    jnz .found
    mov rdi, no_memory_message
    mov rsi, no_memory_message_length
    call platform_log
    jmp halt_forever
.found:
    ; The app expects both blocks to start as zeros.
    mov rdi, rax
    mov rcx, APP_MEMORY_SIZE
    mov rbx, rax                ; rbx survives the rep stosb (and C calls).
    xor eax, eax
    rep stosb

    ; Fill in ArkAppMemory. is_initialized and config (no endpoints yet)
    ; stay zero from the BSS clear.
    mov rdi, app_memory
    mov [rdi + ARK_APP_MEMORY_PERMANENT], rbx
    mov qword [rdi + ARK_APP_MEMORY_PERMANENT_SIZE], PERMANENT_MEMORY_SIZE
    lea rax, [rbx + PERMANENT_MEMORY_SIZE]
    mov [rdi + ARK_APP_MEMORY_TRANSIENT], rax
    mov qword [rdi + ARK_APP_MEMORY_TRANSIENT_SIZE], TRANSIENT_MEMORY_SIZE
    mov qword [rdi + ARK_APP_MEMORY_LOG], platform_log

; --- 5. Call the app ----------------------------------------------------------

    ; ArkInput: no events yet, and time starts at 0. All zero from the BSS.
    ; ArkOutput: where the app may put sends and connects.
    mov rdi, app_output
    mov qword [rdi + ARK_OUTPUT_SENDS], sends
    mov qword [rdi + ARK_OUTPUT_SEND_CAPACITY], MAX_SENDS_PER_TICK
    mov qword [rdi + ARK_OUTPUT_CONNECTS], connects
    mov qword [rdi + ARK_OUTPUT_CONNECT_CAPACITY], ARK_MAX_UPSTREAMS

    ; ark_app_update(&app_memory, &app_input, &app_output)
    mov rdi, app_memory
    mov rsi, app_input
    mov rdx, app_output
    call ark_app_update

    mov rdi, app_returned_message
    mov rsi, app_returned_message_length
    call platform_log

halt_forever:
    cli                         ; No interrupts...
    hlt                         ; ...and stop the CPU.
    jmp halt_forever            ; If something wakes it anyway, stop again.

section .text

; --- Serial port --------------------------------------------------------------
; The simplest way to get text out of the machine. QEMU shows it in the
; terminal, and clouds show it in their "serial console".

; serial_init(): set the port to 115200 baud, 8 bits, no parity, 1 stop bit.
serial_init:
    mov dx, COM1 + SERIAL_IRQ_ENABLE
    mov al, 0x00                ; No interrupts, we poll.
    out dx, al
    mov dx, COM1 + SERIAL_LINE_CTRL
    mov al, 0x80                ; The next two writes set the speed.
    out dx, al
    mov dx, COM1 + 0
    mov al, 0x01                ; Divisor 1 = 115200 baud...
    out dx, al
    mov dx, COM1 + 1
    mov al, 0x00                ; ...(high byte).
    out dx, al
    mov dx, COM1 + SERIAL_LINE_CTRL
    mov al, 0x03                ; 8 bits, no parity, 1 stop bit.
    out dx, al
    mov dx, COM1 + SERIAL_FIFO
    mov al, 0xC7                ; Turn on and clear the buffers.
    out dx, al
    mov dx, COM1 + SERIAL_MODEM_CTRL
    mov al, 0x03                ; Tell the other side we're ready.
    out dx, al
    ret

; serial_write(rdi = text, rsi = length)
serial_write:
    test rsi, rsi
    jz .done
.next:
    mov dx, COM1 + SERIAL_LINE_STATUS
.wait:                          ; Wait until the port can take another byte.
    in al, dx
    test al, SERIAL_TX_EMPTY
    jz .wait
    mov dx, COM1 + SERIAL_DATA
    mov al, [rdi]
    out dx, al
    inc rdi
    dec rsi
    jnz .next
.done:
    ret

; platform_log(rdi = message, rsi = length): ArkPlatformApi.log.
; Prints one line, like the Linux platform does.
platform_log:
    call serial_write
    mov rdi, newline
    mov rsi, 2
    jmp serial_write            ; serial_write's ret returns to our caller.

; --- App memory ---------------------------------------------------------------

; find_app_memory() -> rax: the start of APP_MEMORY_SIZE bytes of free RAM,
; or 0 if no piece of the memory map is big enough.
;
; Only memory between LOW_MEMORY_END and MAPPED_MEMORY_END counts. Below
; 1 MiB is small and full of BIOS leftovers, the kernel and the page tables.
; Above 1 GiB isn't in the page tables yet: touching it would crash.
find_app_memory:
    movzx ecx, word [MEMORY_MAP_ADDRESS] ; rcx = entries left to look at.
    mov rsi, MEMORY_MAP_ENTRIES          ; rsi = the current entry.
.next_entry:
    test rcx, rcx
    jz .not_found
    cmp dword [rsi + E820_TYPE], E820_FREE
    jne .skip
    test dword [rsi + E820_EXTRA], 1     ; Bit 0 clear: ignore this entry.
    jz .skip

    mov rax, [rsi + E820_START]          ; rax = start
    mov rdx, rax
    add rdx, [rsi + E820_LENGTH]         ; rdx = end (one past the last byte)

    mov r8, LOW_MEMORY_END               ; start = max(start, 1 MiB)
    cmp rax, r8
    cmovb rax, r8
    add rax, PAGE_SIZE - 1               ; Round start up to a whole page.
    and rax, ~(PAGE_SIZE - 1)
    mov r8, MAPPED_MEMORY_END            ; end = min(end, 1 GiB)
    cmp rdx, r8
    cmova rdx, r8

    cmp rax, rdx                         ; Nothing left of this piece?
    jae .skip
    sub rdx, rax                         ; rdx = size of what's left
    cmp rdx, APP_MEMORY_SIZE
    jae .found                           ; Big enough: rax is the answer.
.skip:
    add rsi, E820_ENTRY_SIZE
    dec rcx
    jmp .next_entry
.not_found:
    xor eax, eax
.found:
    ret

section .rodata

newline: db 13, 10              ; Go to the start of a new line.

hello_message: db "ark os: hello"
hello_message_length equ $ - hello_message

no_memory_message: db "ark os: not enough free memory for the app"
no_memory_message_length equ $ - no_memory_message

app_returned_message: db "ark os: the app's update returned"
app_returned_message_length equ $ - app_returned_message

section .bss

alignb 16
stack: resb STACK_SIZE
stack_top:

alignb 8
app_memory: resb ARK_APP_MEMORY_SIZE
app_input:  resb ARK_INPUT_SIZE
app_output: resb ARK_OUTPUT_SIZE
sends:      resb MAX_SENDS_PER_TICK * ARK_SEND_SIZE
connects:   resb ARK_MAX_UPSTREAMS * ARK_CONNECT_SIZE
