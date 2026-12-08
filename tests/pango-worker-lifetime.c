#include <pango/pangocairo.h>
#include <pango/pangofc-fontmap.h>

int main(void) {
    for (int i = 0; i < 32; ++i) {
        PangoFontMap *map = pango_cairo_font_map_new();
        PangoContext *context = pango_font_map_create_context(map);
        PangoFontDescription *description = pango_font_description_from_string("Noto Sans 12");
        PangoFontset *fonts = pango_font_map_load_fontset(map, context, description, pango_language_from_string("en"));
        
        g_assert_nonnull(fonts);

        if (i % 2 == 0) pango_fc_font_map_cache_clear(PANGO_FC_FONT_MAP(map));
        g_object_unref(fonts);

        pango_font_description_free(description);
        
        g_object_unref(context);
        g_object_unref(map);
    }

    return 0;
}
