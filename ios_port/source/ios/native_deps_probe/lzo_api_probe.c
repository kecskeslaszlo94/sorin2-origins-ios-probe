/* Own LZO1X API/link probe. This file is compiled and linked, never run by CI. */
#include <TargetConditionals.h>
#include <lzo/lzo1x.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(__APPLE__) || !defined(__arm64__)
#error This probe requires Apple ARM64.
#endif
#if !TARGET_OS_IPHONE || TARGET_OS_MACCATALYST
#error This probe requires iOS or iOS Simulator, not macOS/Catalyst.
#endif
#if LZO_VERSION != 0x20a0
#error This probe requires the pinned LZO 2.10 headers.
#endif
_Static_assert(sizeof(void *) == 8, "ARM64 pointer ABI");
_Static_assert(sizeof(lzo_uint) == 8, "LZO LP64 length ABI");

typedef int (*compress_fn)(const lzo_bytep, lzo_uint, lzo_bytep,
                          lzo_uintp, lzo_voidp);

static int round_trip(compress_fn compress, lzo_uint work_size)
{
    unsigned char input[4096], packed[4096 + 4096 / 16 + 64 + 3];
    unsigned char restored[4096];
    lzo_uint packed_size = sizeof(packed), restored_size = sizeof(restored);
    lzo_voidp work = malloc((size_t)work_size);
    size_t i;
    int result = 1;
    if (!work) return 1;
    for (i = 0; i < sizeof(input); ++i)
        input[i] = (unsigned char)((i % 31) ^ ((i / 97) & 7));
    if (compress(input, sizeof(input), packed, &packed_size, work) != LZO_E_OK)
        goto done;
    if (lzo1x_decompress_safe(packed, packed_size, restored, &restored_size,
                            NULL) != LZO_E_OK ||
        restored_size != sizeof(input) || memcmp(input, restored, sizeof(input)))
        goto done;
    /* The unchecked API is exercised only on our own valid compressed buffer. */
    memset(restored, 0, sizeof(restored));
    restored_size = sizeof(restored);
    if (lzo1x_decompress(packed, packed_size, restored, &restored_size, NULL)
            != LZO_E_OK || restored_size != sizeof(input) ||
        memcmp(input, restored, sizeof(input)))
        goto done;
    result = 0;
done:
    free(work);
    return result;
}

int main(void)
{
    if (lzo_init() != LZO_E_OK || lzo_version() != LZO_VERSION) return 2;
    if (round_trip(lzo1x_1_compress, LZO1X_1_MEM_COMPRESS)) return 3;
    if (round_trip(lzo1x_999_compress, LZO1X_999_MEM_COMPRESS)) return 4;
    puts("LZO1X round-trip completed");
    return 0;
}
