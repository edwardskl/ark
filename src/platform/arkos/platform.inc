; The structs from include/ark/platform.h, as byte offsets and sizes, so the
; assembly kernel can fill them in for the app.
;
; The C compiler decides the real layout. platform_check.c compares every
; number here against it, and build_os.sh fails if one is wrong. So if you
; change platform.h, the build tells you what to fix here.
;
; Keep each line as "NAME equ NUMBER": build_os.sh turns these lines into
; C #defines (named ASM_NAME) for that check.

; ArkAppMemory
ARK_APP_MEMORY_IS_INITIALIZED equ 0     ; int
ARK_APP_MEMORY_PERMANENT      equ 8     ; void *
ARK_APP_MEMORY_PERMANENT_SIZE equ 16    ; size_t
ARK_APP_MEMORY_TRANSIENT      equ 24    ; void *
ARK_APP_MEMORY_TRANSIENT_SIZE equ 32    ; size_t
ARK_APP_MEMORY_LOG            equ 40    ; platform.log, a function pointer
ARK_APP_MEMORY_CONFIG         equ 48    ; ArkConfig (endpoints)
ARK_APP_MEMORY_SIZE           equ 856

; ArkInput
ARK_INPUT_NOW_MS      equ 0             ; unsigned long
ARK_INPUT_EVENTS      equ 8             ; const ArkEvent *
ARK_INPUT_EVENT_COUNT equ 16            ; size_t
ARK_INPUT_SIZE        equ 24

; ArkOutput
ARK_OUTPUT_SENDS            equ 0       ; ArkSend *
ARK_OUTPUT_SEND_COUNT       equ 8       ; size_t
ARK_OUTPUT_SEND_CAPACITY    equ 16      ; size_t
ARK_OUTPUT_CONNECTS         equ 24      ; ArkConnect *
ARK_OUTPUT_CONNECT_COUNT    equ 32      ; size_t
ARK_OUTPUT_CONNECT_CAPACITY equ 40      ; size_t
ARK_OUTPUT_SIZE             equ 48

ARK_SEND_SIZE    equ 32
ARK_CONNECT_SIZE equ 24

; Constants from platform.h.
ARK_MAX_UPSTREAMS equ 128
