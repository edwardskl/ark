/*
 * Build-time check that platform.inc matches the real struct layout.
 *
 * The assembly kernel writes the app's structs using byte offsets typed by
 * hand in platform.inc. A wrong one wouldn't crash the build, only the app,
 * in a confusing way. So here the C compiler, which knows the real layout,
 * compares each number. build_os.sh turns platform.inc into
 * platform_layout.h before compiling this: each "NAME equ 8" line becomes
 * "#define ASM_NAME 8". The ASM_ prefix keeps them apart from platform.h's
 * own names, like ARK_MAX_UPSTREAMS.
 *
 * Nothing here ends up in the kernel: build_os.sh only compiles it to check.
 *
 * How a check works: it declares an array type of size 1 if the numbers
 * match, and of size -1 if not. A negative size is illegal, so the build
 * stops with an error naming the wrong value, like
 *   "size of array 'check_ARK_APP_MEMORY_PERMANENT' is negative".
 */

#include <stddef.h>

#include <ark/platform.h>

#include "platform_layout.h"

#define CHECK(name, actual) typedef char check_##name[(ASM_##name) == (actual) ? 1 : -1]

CHECK(ARK_APP_MEMORY_IS_INITIALIZED, offsetof(ArkAppMemory, is_initialized));
CHECK(ARK_APP_MEMORY_PERMANENT, offsetof(ArkAppMemory, permanent));
CHECK(ARK_APP_MEMORY_PERMANENT_SIZE, offsetof(ArkAppMemory, permanent_size));
CHECK(ARK_APP_MEMORY_TRANSIENT, offsetof(ArkAppMemory, transient));
CHECK(ARK_APP_MEMORY_TRANSIENT_SIZE, offsetof(ArkAppMemory, transient_size));
CHECK(ARK_APP_MEMORY_LOG, offsetof(ArkAppMemory, platform.log));
CHECK(ARK_APP_MEMORY_CONFIG, offsetof(ArkAppMemory, config));
CHECK(ARK_APP_MEMORY_SIZE, sizeof(ArkAppMemory));

CHECK(ARK_INPUT_NOW_MS, offsetof(ArkInput, now_ms));
CHECK(ARK_INPUT_EVENTS, offsetof(ArkInput, events));
CHECK(ARK_INPUT_EVENT_COUNT, offsetof(ArkInput, event_count));
CHECK(ARK_INPUT_SIZE, sizeof(ArkInput));

CHECK(ARK_OUTPUT_SENDS, offsetof(ArkOutput, sends));
CHECK(ARK_OUTPUT_SEND_COUNT, offsetof(ArkOutput, send_count));
CHECK(ARK_OUTPUT_SEND_CAPACITY, offsetof(ArkOutput, send_capacity));
CHECK(ARK_OUTPUT_CONNECTS, offsetof(ArkOutput, connects));
CHECK(ARK_OUTPUT_CONNECT_COUNT, offsetof(ArkOutput, connect_count));
CHECK(ARK_OUTPUT_CONNECT_CAPACITY, offsetof(ArkOutput, connect_capacity));
CHECK(ARK_OUTPUT_SIZE, sizeof(ArkOutput));

CHECK(ARK_SEND_SIZE, sizeof(ArkSend));
CHECK(ARK_CONNECT_SIZE, sizeof(ArkConnect));

/* platform.inc's copy of the constant must match too, not just layouts. */
CHECK(ARK_MAX_UPSTREAMS, ARK_MAX_UPSTREAMS);
