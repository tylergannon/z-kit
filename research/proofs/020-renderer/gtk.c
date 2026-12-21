// GTK 4 consumer of the private Tier 1 batch. No example or application state.
#include "zvelte_sdk.h"
#include <gtk/gtk.h>
#include <string.h>

typedef struct {
    GtkWindow *window;
    GPtrArray *widgets;
    void *ctx;
    ZvDispatch dispatch;
    gboolean applying, closed;
    unsigned events, echoes, batches;
} Host;

static GtkWidget *get(Host *h, uint32_t id) {
    return id < h->widgets->len ? g_ptr_array_index(h->widgets, id) : NULL;
}

static uint32_t id_of(GtkWidget *w) {
    return w ? GPOINTER_TO_UINT(g_object_get_data(G_OBJECT(w), "zv-id")) : 0;
}

static void clicked(GtkButton *w, Host *h) {
    if (h->applying || !gtk_widget_get_root(GTK_WIDGET(w))) return;
    h->events++;
    h->dispatch(h->ctx, id_of(GTK_WIDGET(w)), "click", "");
}

static void changed(GtkEditable *w, Host *h) {
    if (h->applying) {
        h->echoes++;
        return;
    }
    if (!gtk_widget_get_root(GTK_WIDGET(w))) return;
    // The callback can synchronously change this same entry.
    char *value = g_strdup(gtk_editable_get_text(w));
    h->events++;
    h->dispatch(h->ctx, id_of(GTK_WIDGET(w)), "edit", value);
    g_free(value);
}

static gboolean close_window(GtkWindow *window, Host *h) {
    (void)window;
    h->closed = TRUE;
    return TRUE; // The owner destroys the window after leaving the loop.
}

Host *zgtk_new(void *ctx, ZvDispatch dispatch) {
    if (!gtk_init_check()) return NULL;
    Host *h = g_new0(Host, 1);
    h->ctx = ctx;
    h->dispatch = dispatch;
    h->widgets = g_ptr_array_new();
    h->window = GTK_WINDOW(gtk_window_new());
    gtk_window_set_title(h->window, "Z-Kit · Renderer study");
    gtk_window_set_default_size(h->window, 440, 440);
    g_signal_connect(h->window, "close-request", G_CALLBACK(close_window), h);
    return h;
}

void zgtk_free(Host *h) {
    for (guint i = 0; i < h->widgets->len; i++) {
        GtkWidget *w = get(h, i);
        if (w) g_signal_handlers_disconnect_by_data(w, h);
    }
    gtk_window_destroy(h->window);
    for (guint i = 0; i < h->widgets->len; i++) {
        GtkWidget *w = get(h, i);
        if (w) g_object_unref(w);
    }
    g_ptr_array_free(h->widgets, TRUE);
    g_free(h);
}

static int create(Host *h, const ZvOp *op) {
    GtkWidget *w;
    if (op->kind == ZV_TEXT) {
        w = gtk_label_new(op->text);
        gtk_label_set_xalign(GTK_LABEL(w), 0);
        gtk_label_set_ellipsize(GTK_LABEL(w), PANGO_ELLIPSIZE_END);
    } else if (!strcmp(op->name, "column")) {
        w = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8);
    } else if (!strcmp(op->name, "row") || !strcmp(op->name, "label")) {
        // Q027's label contains a text node, itself a GtkLabel.
        w = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
    } else if (!strcmp(op->name, "textfield")) {
        w = gtk_entry_new();
        gtk_widget_set_hexpand(w, TRUE);
        g_signal_connect(w, "changed", G_CALLBACK(changed), h);
    } else if (!strcmp(op->name, "button")) {
        w = gtk_button_new();
        g_signal_connect(w, "clicked", G_CALLBACK(clicked), h);
    } else return 0;

    // Hold our own reference across detach and reparent. Comment ids leave holes.
    if (op->node >= h->widgets->len) g_ptr_array_set_size(h->widgets, op->node + 1);
    g_object_set_data(G_OBJECT(w), "zv-id", GUINT_TO_POINTER(op->node));
    g_ptr_array_index(h->widgets, op->node) = g_object_ref_sink(w);
    return 1;
}

static void set_value(GtkEditable *e, const char *value) {
    const char *old = gtk_editable_get_text(e);
    // An accepted keystroke already changed the widget. Rewriting it resets the caret.
    if (!strcmp(old, value)) return;
    // For a same-length substitution, retain character offsets (never byte offsets).
    // A general edit needs a mapping policy. Leave different lengths to GTK here.
    gboolean same_length = g_utf8_strlen(old, -1) == g_utf8_strlen(value, -1);
    int cursor = gtk_editable_get_position(e);
    int start, end;
    gboolean selected = gtk_editable_get_selection_bounds(e, &start, &end);
    gtk_editable_set_text(e, value);
    if (!same_length) return;
    if (selected) gtk_editable_select_region(e, cursor == start ? end : start, cursor);
    else gtk_editable_set_position(e, cursor);
}

static int attribute(GtkWidget *w, const ZvOp *op) {
    gboolean unset = op->kind == ZV_REMOVE_ATTRIBUTE;
    if (!strcmp(op->name, "sensitive") && (unset || op->kind == ZV_BOOLEAN)) {
        gtk_widget_set_sensitive(w, unset || op->number);
    } else if (GTK_IS_BOX(w) && !strcmp(op->name, "spacing") && (unset || op->kind == ZV_INTEGER)) {
        gtk_box_set_spacing(GTK_BOX(w), unset ? 8 : op->number);
    } else if (GTK_IS_ENTRY(w) && !strcmp(op->name, "placeholder") && (unset || op->kind == ZV_STRING)) {
        gtk_entry_set_placeholder_text(GTK_ENTRY(w), unset ? NULL : op->text);
    } else if (GTK_IS_ENTRY(w) && !strcmp(op->name, "value") && (unset || op->kind == ZV_STRING)) {
        set_value(GTK_EDITABLE(w), unset ? "" : op->text);
    } else return 0;
    return 1;
}

static int detach(GtkWidget *w) {
    GtkWidget *old = gtk_widget_get_parent(w);
    if (!old) return 1;
    if (GTK_IS_BOX(old)) gtk_box_remove(GTK_BOX(old), w);
    else if (GTK_IS_BUTTON(old)) gtk_button_set_child(GTK_BUTTON(old), NULL);
    else return 0;
    return 1;
}

static int apply(Host *h, const ZvOp *op) {
    if (op->kind == ZV_ELEMENT || op->kind == ZV_TEXT) return create(h, op);
    GtkWidget *w = get(h, op->node);
    if (!w) return 0;
    switch (op->kind) {
    case ZV_INSERT: {
        GtkWidget *p = get(h, op->parent);
        GtkWidget *prev = get(h, op->after);
        if (!p || (op->after && (!prev || gtk_widget_get_parent(prev) != p))) return 0;
        if (gtk_widget_get_parent(w) == p) {
            if (GTK_IS_BOX(p)) gtk_box_reorder_child_after(GTK_BOX(p), w, prev);
            return 1;
        }
        if (!detach(w)) return 0;
        if (GTK_IS_BOX(p)) gtk_box_insert_child_after(GTK_BOX(p), w, prev);
        else if (GTK_IS_BUTTON(p) && !gtk_button_get_child(GTK_BUTTON(p))) gtk_button_set_child(GTK_BUTTON(p), w);
        else return 0;
        return 1;
    }
    case ZV_REMOVE: return detach(w);
    case ZV_DESTROY:
        g_signal_handlers_disconnect_by_data(w, h);
        g_ptr_array_index(h->widgets, op->node) = NULL;
        g_object_unref(w);
        return 1;
    case ZV_SET_TEXT:
        if (!GTK_IS_LABEL(w)) return 0;
        gtk_label_set_text(GTK_LABEL(w), op->text);
        return 1;
    default: return attribute(w, op);
    }
}

int zgtk_apply(void *ctx, const ZvOp *ops, size_t count) {
    Host *h = ctx;
    h->batches++;
    h->applying = TRUE;
    for (size_t i = 0; i < count; i++) {
        if (!apply(h, ops + i)) {
            h->applying = FALSE;
            return 0;
        }
    }
    h->applying = FALSE;
    return 1;
}

void zgtk_show(Host *h, uint32_t root) {
    GtkWidget *w = get(h, root);
    gtk_widget_set_margin_top(w, 24);
    gtk_widget_set_margin_bottom(w, 24);
    gtk_widget_set_margin_start(w, 24);
    gtk_widget_set_margin_end(w, 24);
    gtk_window_set_child(h->window, w);
    gtk_window_present(h->window);
}

int zgtk_step(Host *h) {
    g_main_context_iteration(NULL, TRUE);
    return !h->closed;
}

// Test adapter. Read actual GTK objects, without consulting Zig's logical tree.
void zgtk_frame(Host *h) { gtk_test_widget_wait_for_draw(GTK_WIDGET(h->window)); }
unsigned zgtk_events(Host *h) { return h->events; }
unsigned zgtk_echoes(Host *h) { return h->echoes; }
unsigned zgtk_batches(Host *h) { return h->batches; }
void *zgtk_widget(Host *h, uint32_t id) { return get(h, id); }
int zgtk_sensitive(Host *h, uint32_t id) { return gtk_widget_get_sensitive(get(h, id)); }
const char *zgtk_text(Host *h, uint32_t id) {
    GtkWidget *w = get(h, id);
    return GTK_IS_LABEL(w) ? gtk_label_get_text(GTK_LABEL(w)) : gtk_editable_get_text(GTK_EDITABLE(w));
}
uint32_t zgtk_first(Host *h, uint32_t id) { return id_of(gtk_widget_get_first_child(get(h, id))); }
uint32_t zgtk_next(Host *h, uint32_t id) { return id_of(gtk_widget_get_next_sibling(get(h, id))); }
int zgtk_mapped(Host *h, uint32_t id) { return gtk_widget_get_mapped(get(h, id)); }
void zgtk_click(Host *h, uint32_t id) { g_signal_emit_by_name(get(h, id), "clicked"); }
void zgtk_type(Host *h, uint32_t id, const char *s, int pos) {
    GtkEditable *e = GTK_EDITABLE(get(h, id));
    gtk_editable_insert_text(e, s, -1, &pos);
    gtk_editable_set_position(e, pos);
}
void zgtk_select(Host *h, uint32_t id, int start, int end) {
    GtkWidget *w = get(h, id);
    gtk_widget_grab_focus(w);
    gtk_editable_select_region(GTK_EDITABLE(w), start, end);
}
int zgtk_focused(Host *h, uint32_t id) {
    GtkWidget *w = get(h, id);
    GtkWidget *focus = gtk_window_get_focus(h->window);
    return focus && (focus == w || gtk_widget_is_ancestor(focus, w));
}
int zgtk_selected(Host *h, uint32_t id, int start, int end) {
    int a, b;
    return gtk_editable_get_selection_bounds(GTK_EDITABLE(get(h, id)), &a, &b)
        && a == start && b == end;
}
int zgtk_cursor(Host *h, uint32_t id) {
    return gtk_editable_get_position(GTK_EDITABLE(get(h, id)));
}
