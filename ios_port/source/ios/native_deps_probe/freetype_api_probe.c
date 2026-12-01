/* Own link-only probe. No font file or runtime result is supplied. */
#include <ft2build.h>
#include FT_FREETYPE_H

#if FREETYPE_MAJOR != 2 || FREETYPE_MINOR != 13 || FREETYPE_PATCH != 3
#error The probe requires the pinned FreeType 2.13.3 headers
#endif

int main(void)
{
    static const FT_Byte invalid_font[] = {0};
    FT_Library library = NULL;
    FT_Face face = NULL;
    FT_Error error = FT_Init_FreeType(&library);
    if (error)
        return 1;

    /* A deliberate invalid fixture keeps this a link probe, not font E2E. */
    error = FT_New_Memory_Face(library, invalid_font,
                               (FT_Long)sizeof(invalid_font), 0, &face);
    if (!error)
        FT_Done_Face(face);
    return FT_Done_FreeType(library) ? 2 : 0;
}
