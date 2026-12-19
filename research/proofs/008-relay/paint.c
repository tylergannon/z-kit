/* Consume one borrowed drawing batch. No model, state or layout code. */
#include <cairo.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t kind, rgb;
    int32_t x, y, w, h, size;
    uint32_t style;
    char text[96];
} Draw;
_Static_assert(sizeof(Draw) == 128 && offsetof(Draw, text) == 32, "Zig draw layout");

static void round_box(cairo_t *c, double x, double y, double w, double h, double r) {
    const double q = 1.5707963267948966;
    cairo_new_sub_path(c);
    cairo_arc(c, x+w-r, y+r, r, -q, 0);
    cairo_arc(c, x+w-r, y+h-r, r, 0, q);
    cairo_arc(c, x+r, y+h-r, r, q, 2*q);
    cairo_arc(c, x+r, y+r, r, 2*q, 3*q);
    cairo_close_path(c);
}

int relay_paint(cairo_t *c, const Draw *cmds, size_t count) {
    cairo_set_line_cap(c, CAIRO_LINE_CAP_ROUND);
    for (size_t i = 0; i < count; i++) {
        const Draw *d = &cmds[i];
        uint32_t rgb = d->rgb;
        cairo_set_source_rgb(c, (rgb >> 16) / 255., (rgb >> 8 & 255) / 255., (rgb & 255) / 255.);
        switch (d->kind) {
        case 4:
            /* Also fill the partial pixel at a fractional scaled edge. */
            cairo_paint(c);
            break;
        case 0:
            if (d->size == 0) {
                /* Opaque region clears must not accumulate antialias coverage. */
                cairo_save(c);
                cairo_set_antialias(c, CAIRO_ANTIALIAS_NONE);
                cairo_rectangle(c, d->x, d->y, d->w, d->h);
                cairo_fill(c);
                cairo_restore(c);
                break;
            }
            round_box(c, d->x, d->y, d->w, d->h, d->size);
            cairo_fill(c);
            break;
        case 1:
            round_box(c, d->x+.5, d->y+.5, d->w-1, d->h-1, d->size);
            cairo_set_line_width(c, 1);
            cairo_stroke(c);
            break;
        case 2:
            cairo_move_to(c, d->x+.5, d->y+.5);
            cairo_line_to(c, d->w+.5, d->h+.5);
            cairo_set_line_width(c, d->size);
            cairo_stroke(c);
            break;
        case 3: {
            cairo_select_font_face(c, d->style & 2 ? "monospace" : "sans-serif",
                CAIRO_FONT_SLANT_NORMAL, d->style & 1 ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL);
            cairo_set_font_size(c, d->size);
            cairo_text_extents_t bounds;
            cairo_text_extents(c, d->text, &bounds);
            double x = d->x;
            if (d->style & 4) x -= bounds.x_advance * .5;
            if (d->style & 8) x -= bounds.x_advance;
            cairo_move_to(c, x, d->y);
            cairo_show_text(c, d->text);
            break;
        }
        default: return 0;
        }
    }
    return cairo_status(c) == CAIRO_STATUS_SUCCESS;
}
