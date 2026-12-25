#include "host.h"
#include <gtk/gtk.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    GtkWidget *widget;
    uint32_t generation;
    uint32_t kind;
} Mapping;

typedef struct {
    ZvGtk *host;
    ZvRef target;
    uint64_t attachment;
    uint32_t echo_kind;
    GtkEventController *keys;
    GtkEventController *focus;
} Binding;

struct ZvGtk {
    GtkWindow *window;
    GMainLoop *loop;
    Mapping *mappings;
    size_t len, capacity;
    ZvDispatchInput dispatch;
    void *user;
    bool writing, stopped;
    size_t batches, edits, toggles, suppressed, clicks, keys, focuses, blurs;
};

static Mapping *lookup(ZvGtk *host, ZvRef ref) {
    if (!ref.generation || ref.slot >= host->len) return NULL;
    Mapping *mapping = &host->mappings[ref.slot];
    return mapping->generation == ref.generation ? mapping : NULL;
}

static void stop(ZvGtk *host) {
    host->stopped = true;
    g_main_loop_quit(host->loop);
}

static gboolean close_window(GtkWindow *window, gpointer user) {
    (void)window;
    stop(user);
    return TRUE;
}

ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput dispatch, void *user) {
    if (version != ZV_ABI_VERSION || !gtk_init_check()) return NULL;
    /* GTK can report itself initialized after a failed display open. */
    if (!gdk_display_get_default()) return NULL;
    ZvGtk *host = g_new0(ZvGtk, 1);
    host->window = g_object_ref(GTK_WINDOW(gtk_window_new()));
    host->loop = g_main_loop_new(NULL, FALSE);
    host->dispatch = dispatch;
    host->user = user;
    gtk_window_set_title(host->window, "Z-Kit Todo");
    gtk_window_set_default_size(host->window, 680, 480);
    g_signal_connect(host->window, "close-request", G_CALLBACK(close_window), host);
    return host;
}

void zv_gtk_present(ZvGtk *host) {
    gtk_window_present(host->window);
}

void zv_gtk_run(ZvGtk *host) {
    if (!host->stopped) g_main_loop_run(host->loop);
}

static void emit(GtkWidget *widget, Binding *binding, uint32_t kind, uint32_t checked,
                 const char *text, uint32_t key, uint32_t modifiers) {
    ZvGtk *host = binding->host;
    if (binding->echo_kind == kind) {
        host->suppressed++;
        return;
    }
    if (host->stopped || gtk_widget_get_root(widget) != GTK_ROOT(host->window)) return;
    /* A callback may destroy the widget or alter its text. */
    char *owned = g_strdup(text);
    const ZvInput input = {
        .kind = kind,
        .checked = checked,
        .target = binding->target,
        .attachment = binding->attachment,
        .bytes = (const uint8_t *)owned,
        .len = owned ? strlen(owned) : 0,
        .key = key,
        .modifiers = modifiers,
        .source = ZV_SOURCE_NATIVE,
    };
    if (host->dispatch(host->user, ZV_ABI_VERSION, &input)) stop(host);
    g_free(owned);
}

static void clicked(GtkWidget *widget, Binding *binding) {
    binding->host->clicks++;
    emit(widget, binding, ZV_CLICK, 0, NULL, ZV_KEY_NONE, 0);
}

static void changed(GtkEditable *editable, Binding *binding) {
    binding->host->edits++;
    emit(GTK_WIDGET(editable), binding, ZV_EDIT, 0, gtk_editable_get_text(editable), ZV_KEY_NONE, 0);
}

static void toggled(GtkCheckButton *button, Binding *binding) {
    binding->host->toggles++;
    emit(GTK_WIDGET(button), binding, ZV_TOGGLE, gtk_check_button_get_active(button), NULL, ZV_KEY_NONE, 0);
}

static uint32_t map_key(guint keyval) {
    switch (keyval) {
        case GDK_KEY_Return:
        case GDK_KEY_KP_Enter:
        case GDK_KEY_ISO_Enter: return ZV_KEY_ENTER;
        case GDK_KEY_Escape: return ZV_KEY_ESCAPE;
        case GDK_KEY_Tab:
        case GDK_KEY_ISO_Left_Tab: return ZV_KEY_TAB;
        case GDK_KEY_BackSpace: return ZV_KEY_BACKSPACE;
        case GDK_KEY_Up: return ZV_KEY_UP;
        case GDK_KEY_Down: return ZV_KEY_DOWN;
        case GDK_KEY_Left: return ZV_KEY_LEFT;
        case GDK_KEY_Right: return ZV_KEY_RIGHT;
        default: return ZV_KEY_OTHER;
    }
}

static uint32_t map_modifiers(GdkModifierType state) {
    uint32_t mods = 0;
    if (state & GDK_SHIFT_MASK) mods |= ZV_MOD_SHIFT;
    if (state & GDK_CONTROL_MASK) mods |= ZV_MOD_CTRL;
    if (state & GDK_ALT_MASK) mods |= ZV_MOD_ALT;
    if (state & GDK_SUPER_MASK) mods |= ZV_MOD_SUPER;
    return mods;
}

static gboolean key_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode,
                            GdkModifierType state, Binding *binding) {
    (void)keycode;
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
    binding->host->keys++;
    emit(widget, binding, ZV_KEYDOWN, 0, NULL, map_key(keyval), map_modifiers(state));
    return FALSE;
}

static void focus_enter(GtkEventControllerFocus *controller, Binding *binding) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
    binding->host->focuses++;
    emit(widget, binding, ZV_FOCUS, 0, NULL, ZV_KEY_NONE, 0);
}

static void focus_leave(GtkEventControllerFocus *controller, Binding *binding) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
    binding->host->blurs++;
    emit(widget, binding, ZV_BLUR, 0, NULL, ZV_KEY_NONE, 0);
}

static char *copy_payload(const ZvOp *op) {
    return op->len ? g_strndup((const char *)op->bytes, op->len) : g_strdup("");
}

static bool create(ZvGtk *host, const ZvOp *op) {
    const size_t slot = op->target.slot;
    if (!op->target.generation || (slot < host->len && host->mappings[slot].widget)) return false;
    if (slot >= host->capacity) {
        size_t capacity = MAX(slot + 1, MAX(16, host->capacity * 2));
        Mapping *mappings = g_try_realloc_n(host->mappings, capacity, sizeof(*mappings));
        if (!mappings) return false;
        memset(mappings + host->capacity, 0, (capacity - host->capacity) * sizeof(*mappings));
        host->capacity = capacity;
        host->mappings = mappings;
    }
    GtkWidget *widget;
    switch (op->detail) {
        case ZV_COLUMN: widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10); break;
        case ZV_ROW: widget = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8); break;
        case ZV_BUTTON: widget = gtk_button_new(); break;
        case ZV_FIELD:
            widget = gtk_entry_new();
            gtk_widget_set_hexpand(widget, TRUE);
            break;
        case ZV_CHECKBOX: widget = gtk_check_button_new(); break;
        case ZV_SCROLL:
            widget = gtk_scrolled_window_new();
            gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(widget), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
            gtk_widget_set_vexpand(widget, TRUE);
            break;
        case ZV_HEADING: widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0); break;
        case ZV_LABEL: {
            char *text = copy_payload(op);
            widget = gtk_label_new(text);
            gtk_label_set_xalign(GTK_LABEL(widget), 0);
            g_free(text);
            break;
        }
        default: return false;
    }
    host->len = MAX(host->len, slot + 1);
    host->mappings[slot] = (Mapping){g_object_ref_sink(widget), op->target.generation, op->detail};
    Binding *binding = g_new0(Binding, 1);
    *binding = (Binding){.host = host, .target = op->target, .attachment = op->attachment};
    g_object_set_data_full(G_OBJECT(widget), "zv-binding", binding, g_free);
    switch (op->detail) {
        case ZV_BUTTON: g_signal_connect(widget, "clicked", G_CALLBACK(clicked), binding); break;
        case ZV_FIELD:
            g_signal_connect(widget, "changed", G_CALLBACK(changed), binding);
            binding->keys = gtk_event_controller_key_new();
            gtk_event_controller_set_propagation_phase(binding->keys, GTK_PHASE_CAPTURE);
            g_signal_connect(binding->keys, "key-pressed", G_CALLBACK(key_pressed), binding);
            gtk_widget_add_controller(widget, binding->keys);
            break;
        case ZV_CHECKBOX: g_signal_connect(widget, "toggled", G_CALLBACK(toggled), binding); break;
    }
    if (op->detail == ZV_BUTTON || op->detail == ZV_FIELD || op->detail == ZV_CHECKBOX) {
        binding->focus = gtk_event_controller_focus_new();
        g_signal_connect(binding->focus, "enter", G_CALLBACK(focus_enter), binding);
        g_signal_connect(binding->focus, "leave", G_CALLBACK(focus_leave), binding);
        gtk_widget_add_controller(widget, binding->focus);
    }
    return true;
}

static void detach(GtkWidget *widget) {
    GtkWidget *parent = gtk_widget_get_parent(widget);
    if (!parent) return;
    if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), widget);
    else if (GTK_IS_BUTTON(parent)) gtk_button_set_child(GTK_BUTTON(parent), NULL);
    else if (GTK_IS_WINDOW(parent)) gtk_window_set_child(GTK_WINDOW(parent), NULL);
    else if (GTK_IS_VIEWPORT(parent) && GTK_IS_SCROLLED_WINDOW(gtk_widget_get_parent(parent)))
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(gtk_widget_get_parent(parent)), NULL);
}

static void value(GtkEditable *editable, const char *text) {
    if (!strcmp(gtk_editable_get_text(editable), text)) return;
    int cursor, anchor;
    g_object_get(editable, "cursor-position", &cursor, "selection-bound", &anchor, NULL);
    const glong before = g_utf8_strlen(gtk_editable_get_text(editable), -1);
    const glong after = g_utf8_strlen(text, -1);
    gtk_editable_set_text(editable, text);
    if (cursor == anchor && cursor == before) {
        gtk_editable_set_position(editable, -1);
    } else {
        gtk_editable_select_region(editable, (int)MIN(anchor, after), (int)MIN(cursor, after));
    }
}

static bool place(ZvGtk *host, GtkWidget *child, const ZvOp *op) {
    const Mapping *parent = lookup(host, op->parent);
    const Mapping *after = lookup(host, op->after);
    if (!parent || (op->after.generation && !after)) return false;
    GtkWidget *box = parent->widget;
    GtkWidget *sibling = after ? after->widget : NULL;
    if (sibling && (sibling == child || gtk_widget_get_parent(sibling) != box)) return false;
    if (GTK_IS_BOX(box)) {
        if (gtk_widget_get_parent(child) == box) {
            gtk_box_reorder_child_after(GTK_BOX(box), child, sibling);
        } else {
            detach(child);
            gtk_box_insert_child_after(GTK_BOX(box), child, sibling);
        }
        if (parent->kind == ZV_HEADING && GTK_IS_LABEL(child))
            gtk_widget_add_css_class(child, "title-3");
    } else if (GTK_IS_BUTTON(box) && !sibling) {
        GtkWidget *current = gtk_button_get_child(GTK_BUTTON(box));
        if (current == child) return true;
        if (current) return false;
        detach(child);
        gtk_button_set_child(GTK_BUTTON(box), child);
        /* The visible label also supplies the accessible button name. */
        if (GTK_IS_LABEL(child)) {
            gtk_accessible_update_property(GTK_ACCESSIBLE(box), GTK_ACCESSIBLE_PROPERTY_LABEL,
                                           gtk_label_get_text(GTK_LABEL(child)), -1);
        }
    } else if (GTK_IS_SCROLLED_WINDOW(box) && !sibling) {
        GtkWidget *current = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(box));
        if (current == child || (current && gtk_widget_get_parent(child) == current)) return true;
        if (current) return false;
        detach(child);
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(box), child);
        GtkWidget *viewport = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(box));
        if (GTK_IS_VIEWPORT(viewport)) gtk_viewport_set_scroll_to_focus(GTK_VIEWPORT(viewport), TRUE);
    } else {
        return false;
    }
    return true;
}

static void release(Mapping *mapping, bool unparent) {
    GtkWidget *widget = mapping->widget;
    Binding *binding = g_object_get_data(G_OBJECT(widget), "zv-binding");
    g_signal_handlers_disconnect_by_data(widget, binding);
    if (binding->keys) {
        g_signal_handlers_disconnect_by_data(binding->keys, binding);
        gtk_widget_remove_controller(widget, binding->keys);
    }
    if (binding->focus) {
        g_signal_handlers_disconnect_by_data(binding->focus, binding);
        gtk_widget_remove_controller(widget, binding->focus);
    }
    g_object_set_data(G_OBJECT(widget), "zv-binding", NULL);
    if (unparent) detach(widget);
    *mapping = (Mapping){0};
    g_object_unref(widget);
}

static bool apply(ZvGtk *host, const ZvOp *op) {
    if (op->code == ZV_CREATE) return create(host, op);
    Mapping *target = lookup(host, op->target);
    if (!target) return false;
    GtkWidget *widget = target->widget;
    Binding *binding = g_object_get_data(G_OBJECT(widget), "zv-binding");
    switch (op->code) {
        case ZV_PLACE: return place(host, widget, op);
        case ZV_MOUNT:
            if (gtk_window_get_child(host->window) || gtk_widget_get_parent(widget)) return false;
            gtk_widget_set_margin_start(widget, 18);
            gtk_widget_set_margin_end(widget, 18);
            gtk_widget_set_margin_top(widget, 18);
            gtk_widget_set_margin_bottom(widget, 18);
            gtk_window_set_child(host->window, widget);
            break;
        case ZV_TEXT: {
            if (!GTK_IS_LABEL(widget)) return false;
            char *text = copy_payload(op);
            gtk_label_set_text(GTK_LABEL(widget), text);
            GtkWidget *parent = gtk_widget_get_parent(widget);
            if (GTK_IS_BUTTON(parent))
                gtk_accessible_update_property(GTK_ACCESSIBLE(parent), GTK_ACCESSIBLE_PROPERTY_LABEL, text, -1);
            g_free(text);
            break;
        }
        case ZV_VALUE: {
            if (!GTK_IS_EDITABLE(widget)) return false;
            char *text = copy_payload(op);
            binding->echo_kind = ZV_EDIT;
            value(GTK_EDITABLE(widget), text);
            binding->echo_kind = 0;
            g_free(text);
            break;
        }
        case ZV_DISABLED: gtk_widget_set_sensitive(widget, !op->detail); break;
        case ZV_CHECKED:
            if (!GTK_IS_CHECK_BUTTON(widget)) return false;
            binding->echo_kind = ZV_TOGGLE;
            gtk_check_button_set_active(GTK_CHECK_BUTTON(widget), op->detail != 0);
            binding->echo_kind = 0;
            break;
        case ZV_REMOVE: detach(widget); break;
        case ZV_DESTROY: release(target, true); break;
        case ZV_ATTACHMENT: binding->attachment = op->attachment; break;
        default: return false;
    }
    return true;
}

int zv_gtk_apply(void *context, uint32_t version, const ZvOp *ops, size_t count) {
    ZvGtk *host = context;
    if (version != ZV_ABI_VERSION || host->writing || host->stopped) return 1;
    host->writing = true;
    host->batches++;
    for (size_t i = 0; i < count; ++i) {
        if (!apply(host, &ops[i])) {
            fprintf(stderr, "GTK rejected operation %zu (code %u, slot %u, generation %u)\n",
                    i, ops[i].code, ops[i].target.slot, ops[i].target.generation);
            host->writing = false;
            stop(host);
            return 1;
        }
    }
    host->writing = false;
    return 0;
}

void zv_gtk_free(ZvGtk *host) {
    host->stopped = true;
    for (size_t i = 0; i < host->len; ++i) {
        if (host->mappings[i].widget) release(&host->mappings[i], false);
    }
    gtk_window_destroy(host->window);
    g_object_unref(host->window);
    g_main_loop_unref(host->loop);
    g_free(host->mappings);
    g_free(host);
}

/* Inspection helpers for the native tests. */
GtkWidget *zv_gtk_widget(ZvGtk *host, ZvRef ref) {
    const Mapping *mapping = lookup(host, ref);
    return mapping ? mapping->widget : NULL;
}
void zv_gtk_tick(void) {
    while (g_main_context_iteration(NULL, FALSE)) {}
    g_usleep(1000);
}
bool zv_gtk_mapped(GtkWidget *widget) {
    return gtk_widget_get_mapped(widget);
}
bool zv_gtk_focused(ZvGtk *host, GtkWidget *widget) {
    GtkWidget *focused = gtk_window_get_focus(host->window);
    return focused && (focused == widget || gtk_widget_is_ancestor(focused, widget));
}
void zv_gtk_select(GtkWidget *widget, int start, int end) {
    gtk_widget_grab_focus(widget);
    gtk_editable_select_region(GTK_EDITABLE(widget), start, end);
}
bool zv_gtk_selection(GtkWidget *widget, int *start, int *end) {
    return gtk_editable_get_selection_bounds(GTK_EDITABLE(widget), start, end);
}
int zv_gtk_caret(GtkWidget *widget) {
    return gtk_editable_get_position(GTK_EDITABLE(widget));
}
const char *zv_gtk_text(GtkWidget *widget) {
    return GTK_IS_LABEL(widget) ? gtk_label_get_text(GTK_LABEL(widget))
                               : gtk_editable_get_text(GTK_EDITABLE(widget));
}
GtkWidget *zv_gtk_first(GtkWidget *parent) {
    return gtk_widget_get_first_child(parent);
}
GtkWidget *zv_gtk_next(GtkWidget *widget) {
    return gtk_widget_get_next_sibling(widget);
}
bool zv_gtk_sensitive(GtkWidget *widget) {
    return gtk_widget_is_sensitive(widget);
}
bool zv_gtk_checked(GtkWidget *widget) {
    return gtk_check_button_get_active(GTK_CHECK_BUTTON(widget));
}
void zv_gtk_watch(GtkWidget **widget) {
    g_object_add_weak_pointer(G_OBJECT(*widget), (gpointer *)widget);
}
void zv_gtk_unwatch(GtkWidget **widget) {
    if (*widget) g_object_remove_weak_pointer(G_OBJECT(*widget), (gpointer *)widget);
}

typedef struct {
    size_t slots, capacity, live;
    size_t batches, edits, toggles, suppressed, clicks, keys, focuses, blurs;
} ZvGtkStats;

ZvGtkStats zv_gtk_stats(ZvGtk *host) {
    size_t live = 0;
    for (size_t i = 0; i < host->len; ++i) live += host->mappings[i].widget != NULL;
    return (ZvGtkStats){host->len, host->capacity, live, host->batches,
                        host->edits, host->toggles, host->suppressed,
                        host->clicks, host->keys, host->focuses, host->blurs};
}
