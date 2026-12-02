/* Minimal C bridge for stb_truetype so Zig can call it without @cImport. */

#define STB_TRUETYPE_IMPLEMENTATION
#define STBTT_STATIC
#include "stb_truetype.h"

#include <stddef.h>

size_t pbt_font_info_size(void) {
    return sizeof(stbtt_fontinfo);
}

size_t pbt_font_info_align(void) {
    return _Alignof(stbtt_fontinfo);
}

int pbt_font_init(void *info, const unsigned char *data, int font_index) {
    int offset = stbtt_GetFontOffsetForIndex(data, font_index);
    if (offset < 0) {
        return 0;
    }
    return stbtt_InitFont((stbtt_fontinfo *)info, data, offset);
}

void pbt_font_metrics(
    const void *info,
    float pixel_height,
    float *scale_out,
    int *ascent_out,
    int *descent_out,
    int *line_gap_out,
    int *advance_out
) {
    const stbtt_fontinfo *font = (const stbtt_fontinfo *)info;
    float scale = stbtt_ScaleForPixelHeight(font, pixel_height);
    int ascent = 0;
    int descent = 0;
    int line_gap = 0;
    int advance = 0;
    int left_bearing = 0;

    stbtt_GetFontVMetrics(font, &ascent, &descent, &line_gap);
    stbtt_GetCodepointHMetrics(font, 'M', &advance, &left_bearing);

    *scale_out = scale;
    *ascent_out = ascent;
    *descent_out = descent;
    *line_gap_out = line_gap;
    *advance_out = advance;
}

int pbt_font_find_glyph(const void *info, int codepoint) {
    return stbtt_FindGlyphIndex((const stbtt_fontinfo *)info, codepoint);
}

void pbt_font_glyph_box(
    const void *info,
    int glyph_index,
    float scale,
    int *x0_out,
    int *y0_out,
    int *x1_out,
    int *y1_out
) {
    stbtt_GetGlyphBitmapBox(
        (const stbtt_fontinfo *)info,
        glyph_index,
        scale,
        scale,
        x0_out,
        y0_out,
        x1_out,
        y1_out
    );
}

void pbt_font_rasterize_glyph(
    const void *info,
    int glyph_index,
    float scale,
    unsigned char *output,
    int output_width,
    int output_height,
    int output_stride
) {
    stbtt_MakeGlyphBitmap(
        (const stbtt_fontinfo *)info,
        output,
        output_width,
        output_height,
        output_stride,
        scale,
        scale,
        glyph_index
    );
}
