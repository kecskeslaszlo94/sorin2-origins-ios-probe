/* Own public probe. GIFLIB 5.2.2, memory-only; no device/UI or file access. */
#include <gif_lib.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#if GIFLIB_MAJOR != 5 || GIFLIB_MINOR != 2 || GIFLIB_RELEASE != 2
#error This probe requires the pinned GIFLIB 5.2.2 public header
#endif

/* Upstream quantize.c is a utility unit; its exported API is not in gif_lib.h.
 * Exact declaration from the pinned 5.2.2 source, compiled in this archive. */
extern int GifQuantizeBuffer(unsigned int, unsigned int, int *,
                            const GifByteType *, const GifByteType *,
                            const GifByteType *, GifByteType *, GifColorType *);

typedef struct {
    const unsigned char *data;
    size_t size;
    size_t offset;
} Reader;

typedef struct {
    unsigned char data[1024];
    size_t size;
} Writer;

/* Own 1x1 GIF89a: black/white global palette, white pixel, LZW 4,1,5. */
static const unsigned char known_gif[] = {
    'G','I','F','8','9','a', 1,0,1,0, 0x80,0,0,
    0,0,0, 255,255,255, 0x2c, 0,0,0,0,1,0,1,0,0,
    2,2,0x4c,0x01,0,0x3b
};

static int read_memory(GifFileType *gif, GifByteType *buffer, int count)
{
    Reader *reader = (Reader *)gif->UserData;
    size_t amount;
    if (count < 0 || reader->offset > reader->size) return 0;
    amount = (size_t)count;
    if (amount > reader->size - reader->offset)
        amount = reader->size - reader->offset;
    memcpy(buffer, reader->data + reader->offset, amount);
    reader->offset += amount;
    return (int)amount;
}

static int write_memory(GifFileType *gif, const GifByteType *buffer, int count)
{
    Writer *writer = (Writer *)gif->UserData;
    if (count < 0 || writer->size > sizeof(writer->data) ||
        (size_t)count > sizeof(writer->data) - writer->size) return 0;
    memcpy(writer->data + writer->size, buffer, (size_t)count);
    writer->size += (size_t)count;
    return count;
}

static int decode(const unsigned char *bytes, size_t size)
{
    Reader reader = {bytes, size, 0};
    int error = 0, ok;
    GifFileType *gif = DGifOpen(&reader, read_memory, &error);
    if (!gif) return 0;
    ok = DGifSlurp(gif) == GIF_OK && gif->SWidth == 1 && gif->SHeight == 1 &&
         gif->ImageCount == 1 && gif->SColorMap && gif->SColorMap->ColorCount == 2;
    if (ok) {
        const SavedImage *image = &gif->SavedImages[0];
        const GifColorType *colors = gif->SColorMap->Colors;
        ok = image->ImageDesc.Left == 0 && image->ImageDesc.Top == 0 &&
             image->ImageDesc.Width == 1 && image->ImageDesc.Height == 1 &&
             image->RasterBits && image->RasterBits[0] == 1 &&
             colors[0].Red == 0 && colors[0].Green == 0 && colors[0].Blue == 0 &&
             colors[1].Red == 255 && colors[1].Green == 255 && colors[1].Blue == 255;
    }
    if (DGifCloseFile(gif, &error) != GIF_OK) ok = 0;
    return ok;
}

static int encode_roundtrip(void)
{
    const GifColorType colors[2] = {{0,0,0}, {255,255,255}};
    Writer writer = {{0}, 0};
    GifPixelType pixel = 1;
    int error = 0, ok;
    ColorMapObject *map = GifMakeMapObject(2, colors);
    GifFileType *gif;
    if (!map) return 0;
    gif = EGifOpen(&writer, write_memory, &error);
    if (!gif) { GifFreeMapObject(map); return 0; }
    EGifSetGifVersion(gif, true);
    ok = EGifPutScreenDesc(gif, 1, 1, 1, 0, map) == GIF_OK &&
         EGifPutImageDesc(gif, 0, 0, 1, 1, false, NULL) == GIF_OK &&
         EGifPutLine(gif, &pixel, 1) == GIF_OK;
    if (EGifCloseFile(gif, &error) != GIF_OK) ok = 0;
    GifFreeMapObject(map);
    return ok && decode(writer.data, writer.size);
}

static int quantize_smoke(void)
{
    const GifByteType values[2] = {0, 255};
    GifByteType pixels[2] = {255, 255};
    GifColorType colors[2] = {{0,0,0}, {0,0,0}};
    int size = 2;
    return GifQuantizeBuffer(2, 1, &size, values, values, values, pixels, colors) == GIF_OK &&
           size == 2 && pixels[0] < 2 && pixels[1] < 2 && pixels[0] != pixels[1];
}

int main(void)
{
    if (!decode(known_gif, sizeof(known_gif))) {
        fputs("GIF known decode/palette/pixel FAIL\n", stderr); return 1;
    }
    if (decode(known_gif, sizeof(known_gif) - 3)) {
        fputs("GIF truncated input accepted FAIL\n", stderr); return 2;
    }
    if (!encode_roundtrip()) {
        fputs("GIF memory encode/decode FAIL\n", stderr); return 3;
    }
    if (!quantize_smoke()) {
        fputs("GIF quantize API FAIL\n", stderr); return 4;
    }
    puts("GIFLIB 5.2.2 known decode, palette/pixel, truncated rejection, encode roundtrip, quantize PASS");
    return 0;
}
