#include "host.h"
#include <gtk/gtk.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    ZvRef ref;
    uint64_t attachment;
} Stamp;

typedef struct {
    Stamp target;
    uint32_t kind;
} Notice;

enum { REGION_START, REGION_CENTER, REGION_END, REGIONS };

/* A header bar's children in the document's order, and the box each region lives in. */
typedef struct {
    GtkWidget *box[REGIONS];
    GPtrArray *children;
} Header;

/* One native counterpart of a document node. Its address is stable. */
typedef struct {
    ZvGtk *host;
    /* Null for a text node until something other than a label shows it. */
    GtkWidget *widget;
    Stamp stamp;
    uint32_t kind;
    ZvRef parent;
    GtkEventController *keys;
    char *text;
    char *label;     /* The accessible name the document gave. */
    char **classes;  /* The style names the document added, and only those. */
    int min_width, min_height;
    int focusable;   /* -1 when not given. */
    uint32_t justify;
    bool grow, grow_given;
    bool open;       /* Popover: what the document wants, or the user last did. */
    bool ready;      /* Popover: the window it hangs from has been drawn. */
    GdkFrameClock *clock; /* Popover: set while waiting for that. */
    gulong clock_handler;
    guint ready_source;
    Header *header;
    GtkWidget *guest_widget;
    void *guest;
    ZvGtkSurface surface;
} Node;

struct ZvGtk {
    GtkWindow *window; /* Null when embedded, as is the loop. */
    GMainLoop *loop;
    Node **nodes;
    size_t len, capacity;
    ZvDispatchInput dispatch;
    void *user;
    bool writing, stopped;
    ZvRef root;
    GHashTable *surfaces;
    /*
     * GTK reports a focus change while it is still walking the tree, and a
     * popover's closing while it is still closing it. A handler may change
     * that tree or destroy that popover, so these wait here until GTK is done.
     */
    GArray *notices;
    guint notice_source;
    Stamp focused;
    GtkRoot *focus_root;
    gulong focus_handler;
    size_t batches, edits, toggles, suppressed, clicks, keys, focuses, blurs;
};

static Node *lookup(ZvGtk *host, ZvRef ref) {
    if (!ref.generation || ref.slot >= host->len) return NULL;
    Node *node = host->nodes[ref.slot];
    return node && node->stamp.ref.generation == ref.generation ? node : NULL;
}

static bool same(ZvRef a, ZvRef b) {
    return a.slot == b.slot && a.generation == b.generation;
}

static void stop(ZvGtk *host) {
    host->stopped = true;
    if (host->loop) g_main_loop_quit(host->loop);
}

static gboolean close_window(GtkWindow *window, gpointer user) {
    (void)window;
    stop(user);
    return TRUE;
}

static ZvGtk *new_host(uint32_t version, ZvDispatchInput dispatch, void *user) {
    if (version != ZV_ABI_VERSION || !gtk_init_check()) return NULL;
    /* GTK can report itself initialized after a failed display open. */
    if (!gdk_display_get_default()) return NULL;
    ZvGtk *host = g_new0(ZvGtk, 1);
    host->dispatch = dispatch;
    host->user = user;
    host->notices = g_array_new(FALSE, FALSE, sizeof(Notice));
    host->surfaces = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    return host;
}

ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput dispatch, void *user, const char *title, int width, int height) {
    ZvGtk *host = new_host(version, dispatch, user);
    if (!host) return NULL;
    host->window = g_object_ref(GTK_WINDOW(gtk_window_new()));
    host->loop = g_main_loop_new(NULL, FALSE);
    gtk_window_set_title(host->window, title);
    gtk_window_set_default_size(host->window, width, height);
    g_signal_connect(host->window, "close-request", G_CALLBACK(close_window), host);
    return host;
}

ZvGtk *zv_gtk_new_embedded(uint32_t version, ZvDispatchInput dispatch, void *user) {
    return new_host(version, dispatch, user);
}

GtkWidget *zv_gtk_root(ZvGtk *host) {
    const Node *root = lookup(host, host->root);
    return root ? root->widget : NULL;
}

void zv_gtk_present(ZvGtk *host) {
    if (host->window) gtk_window_present(host->window);
}

void zv_gtk_run(ZvGtk *host) {
    if (host->loop && !host->stopped) g_main_loop_run(host->loop);
}

void zv_gtk_style(const char *css) {
    GtkCssProvider *provider = gtk_css_provider_new();
    gtk_css_provider_load_from_string(provider, css);
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(provider),
                                               GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(provider);
}

void zv_gtk_register_surface(ZvGtk *host, const char *kind, ZvGtkSurface surface) {
    g_hash_table_replace(host->surfaces, g_strdup(kind), g_memdup2(&surface, sizeof(surface)));
}

/* Input. */

static void send(ZvGtk *host, Stamp target, uint32_t kind, uint32_t checked, const char *text,
                 uint32_t key, uint32_t modifiers) {
    const ZvInput input = {
        .kind = kind,
        .checked = checked,
        .target = target.ref,
        .attachment = target.attachment,
        .bytes = (const uint8_t *)text,
        .len = text ? strlen(text) : 0,
        .key = key,
        .modifiers = modifiers,
        .source = ZV_SOURCE_NATIVE,
    };
    if (host->dispatch(host->user, ZV_ABI_VERSION, &input)) stop(host);
}

/* Delivers what was waiting on entry. A handler that moves the focus adds more for the next turn. */
static void drain_notices(ZvGtk *host) {
    for (guint left = host->notices->len; left && host->notices->len && !host->stopped; --left) {
        const Notice event = g_array_index(host->notices, Notice, 0);
        g_array_remove_index(host->notices, 0);
        send(host, event.target, event.kind, 0, NULL, ZV_KEY_NONE, 0);
    }
    if (!host->notices->len) g_clear_handle_id(&host->notice_source, g_source_remove);
}

static gboolean notice_turn(gpointer user) {
    ZvGtk *host = user;
    host->notice_source = 0;
    drain_notices(host);
    if (host->notices->len && !host->notice_source && !host->stopped)
        host->notice_source = g_idle_add_full(G_PRIORITY_HIGH, notice_turn, host, NULL);
    return G_SOURCE_REMOVE;
}

static void queue_notice(ZvGtk *host, uint32_t kind, Stamp target) {
    const Notice event = {.target = target, .kind = kind};
    g_array_append_val(host->notices, event);
    if (!host->notice_source) host->notice_source = g_idle_add_full(G_PRIORITY_HIGH, notice_turn, host, NULL);
}

static bool reports_focus(const Node *node) {
    return node->kind == ZV_FIELD || node->kind == ZV_BUTTON || node->kind == ZV_CHECKBOX ||
           node->kind == ZV_TOGGLE_BUTTON;
}

/*
 * The window's own word on where the keyboard is. A controller on each widget
 * is told nothing when its widget is disabled, and is then out of step for good.
 */
static void follow_focus(ZvGtk *host) {
    Stamp now = {0};
    GtkWidget *widget = host->focus_root ? gtk_root_get_focus(host->focus_root) : NULL;
    for (; widget; widget = gtk_widget_get_parent(widget)) {
        const Node *node = g_object_get_data(G_OBJECT(widget), "zv-node");
        if (!node) continue;
        if (node->host == host && reports_focus(node)) now = node->stamp;
        break;
    }
    if (same(now.ref, host->focused.ref) && now.attachment == host->focused.attachment) return;
    const Stamp before = host->focused;
    host->focused = now;
    if (before.ref.generation) {
        host->blurs++;
        queue_notice(host, ZV_BLUR, before);
    }
    if (now.ref.generation) {
        host->focuses++;
        queue_notice(host, ZV_FOCUS, now);
    }
}

static void focus_moved(GObject *root, GParamSpec *property, gpointer user) {
    (void)root, (void)property;
    follow_focus(user);
}

static void follow_root(ZvGtk *host, GtkRoot *root) {
    if (root == host->focus_root) return;
    if (host->focus_root) g_signal_handler_disconnect(host->focus_root, host->focus_handler);
    g_set_weak_pointer(&host->focus_root, root);
    if (root) host->focus_handler = g_signal_connect(root, "notify::focus-widget", G_CALLBACK(focus_moved), host);
    follow_focus(host);
}

static void root_changed(GObject *widget, GParamSpec *property, gpointer user) {
    (void)property;
    follow_root(user, gtk_widget_get_root(GTK_WIDGET(widget)));
}

static void emit(Node *node, uint32_t kind, uint32_t checked, const char *text, uint32_t key, uint32_t modifiers) {
    ZvGtk *host = node->host;
    /*
     * Writing one widget can change another: setting one radio button clears
     * the rest of its group. None of it is the user's doing.
     */
    if (host->writing && (kind == ZV_EDIT || kind == ZV_TOGGLE)) {
        host->suppressed++;
        return;
    }
    if (host->stopped || !gtk_widget_get_root(node->widget)) return;
    /* A handler may destroy the widget or alter its text. */
    const Stamp target = node->stamp;
    char *owned = g_strdup(text);
    drain_notices(host);
    if (!host->stopped && lookup(host, target.ref)) send(host, target, kind, checked, owned, key, modifiers);
    g_free(owned);
}

static void clicked(GtkWidget *widget, Node *node) {
    (void)widget;
    node->host->clicks++;
    emit(node, ZV_CLICK, 0, NULL, ZV_KEY_NONE, 0);
}

static void changed(GtkEditable *editable, Node *node) {
    node->host->edits++;
    emit(node, ZV_EDIT, 0, gtk_editable_get_text(editable), ZV_KEY_NONE, 0);
}

static bool active(GtkWidget *widget) {
    return GTK_IS_CHECK_BUTTON(widget) ? gtk_check_button_get_active(GTK_CHECK_BUTTON(widget))
                                       : gtk_toggle_button_get_active(GTK_TOGGLE_BUTTON(widget));
}

static void toggled(GtkWidget *widget, Node *node) {
    node->host->toggles++;
    emit(node, ZV_TOGGLE, active(widget), NULL, ZV_KEY_NONE, 0);
}

static void popover_closed(GtkPopover *popover, Node *node) {
    ZvGtk *host = node->host;
    (void)popover;
    if (!node->open) return;
    host->toggles++;
    if (host->writing) {
        host->suppressed++;
        return;
    }
    node->open = false;
    if (!host->stopped) queue_notice(host, ZV_TOGGLE, node->stamp);
}

/* The document has since said whether it is open, so an earlier closing is no longer news. */
static void forget_closing(ZvGtk *host, const Node *node) {
    for (guint i = host->notices->len; i-- > 0;) {
        const Notice *notice = &g_array_index(host->notices, Notice, i);
        if (notice->kind == ZV_TOGGLE && same(notice->target.ref, node->stamp.ref)) g_array_remove_index(host->notices, i);
    }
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
                            GdkModifierType state, Node *node) {
    (void)controller, (void)keycode;
    node->host->keys++;
    emit(node, ZV_KEYDOWN, 0, NULL, map_key(keyval), map_modifiers(state));
    return FALSE;
}

/* Widgets. */

static char *copy_payload(const ZvOp *op) {
    return op->len ? g_strndup((const char *)op->bytes, op->len) : g_strdup("");
}

static bool create(ZvGtk *host, const ZvOp *op) {
    const size_t slot = op->target.slot;
    if (!op->target.generation || (slot < host->len && host->nodes[slot])) return false;
    if (slot >= host->capacity) {
        size_t capacity = MAX(slot + 1, MAX(16, host->capacity * 2));
        Node **nodes = g_try_realloc_n(host->nodes, capacity, sizeof(*nodes));
        if (!nodes) return false;
        memset(nodes + host->capacity, 0, (capacity - host->capacity) * sizeof(*nodes));
        host->capacity = capacity;
        host->nodes = nodes;
    }
    GtkWidget *widget = NULL;
    switch (op->detail) {
        case ZV_TEXT_NODE: break;
        case ZV_COLUMN:
        case ZV_HEADING:
        case ZV_SURFACE: widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0); break;
        case ZV_ROW: widget = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0); break;
        case ZV_BUTTON: widget = gtk_button_new(); break;
        case ZV_TOGGLE_BUTTON: widget = gtk_toggle_button_new(); break;
        case ZV_FIELD: widget = gtk_entry_new(); break;
        case ZV_CHECKBOX: widget = gtk_check_button_new(); break;
        case ZV_SCROLL:
            widget = gtk_scrolled_window_new();
            gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(widget), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
            break;
        case ZV_LABEL:
            widget = gtk_label_new("");
            gtk_label_set_xalign(GTK_LABEL(widget), 0);
            break;
        /* Turned upright when it is put in a row. */
        case ZV_SEPARATOR: widget = gtk_separator_new(GTK_ORIENTATION_HORIZONTAL); break;
        case ZV_SPINNER:
            widget = gtk_spinner_new();
            gtk_spinner_start(GTK_SPINNER(widget));
            break;
        case ZV_ICON: widget = gtk_image_new(); break;
        case ZV_OVERLAY: widget = gtk_overlay_new(); break;
        case ZV_SPLIT:
            widget = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL);
            gtk_paned_set_shrink_start_child(GTK_PANED(widget), FALSE);
            gtk_paned_set_shrink_end_child(GTK_PANED(widget), FALSE);
            break;
        case ZV_POPOVER: widget = gtk_popover_new(); break;
        case ZV_HEADER: widget = gtk_header_bar_new(); break;
        default: return false;
    }
    host->len = MAX(host->len, slot + 1);
    Node *node = g_new0(Node, 1);
    *node = (Node){.host = host, .widget = widget, .kind = op->detail, .focusable = -1,
                   .stamp = {op->target, op->attachment}, .min_width = -1, .min_height = -1};
    host->nodes[slot] = node;
    if (!widget) {
        node->text = copy_payload(op);
        return true;
    }
    g_object_ref_sink(widget);
    g_object_set_data(G_OBJECT(widget), "zv-node", node);
    switch (op->detail) {
        case ZV_BUTTON: g_signal_connect(widget, "clicked", G_CALLBACK(clicked), node); break;
        case ZV_FIELD:
            g_signal_connect(widget, "changed", G_CALLBACK(changed), node);
            node->keys = gtk_event_controller_key_new();
            gtk_event_controller_set_propagation_phase(node->keys, GTK_PHASE_CAPTURE);
            g_signal_connect(node->keys, "key-pressed", G_CALLBACK(key_pressed), node);
            gtk_widget_add_controller(widget, node->keys);
            break;
        case ZV_CHECKBOX:
        case ZV_TOGGLE_BUTTON: g_signal_connect(widget, "toggled", G_CALLBACK(toggled), node); break;
        case ZV_POPOVER: g_signal_connect(widget, "closed", G_CALLBACK(popover_closed), node); break;
        /* The room it takes is its own affair, whatever the guest inside asks for. */
        case ZV_SURFACE:
            gtk_widget_set_hexpand(widget, FALSE);
            gtk_widget_set_vexpand(widget, FALSE);
            break;
        case ZV_HEADER:
            node->header = g_new0(Header, 1);
            node->header->children = g_ptr_array_new();
            for (int i = 0; i < REGIONS; ++i)
                node->header->box[i] = g_object_ref_sink(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6));
            gtk_header_bar_pack_start(GTK_HEADER_BAR(widget), node->header->box[REGION_START]);
            gtk_header_bar_pack_end(GTK_HEADER_BAR(widget), node->header->box[REGION_END]);
            break;
    }
    return true;
}

/* The accessible name. A button without one of its own is named by the text it shows. */
static void apply_label(Node *node) {
    GtkWidget *widget = node->guest_widget ? node->guest_widget : node->widget;
    const char *name = node->label;
    if (!name && GTK_IS_BUTTON(widget)) {
        GtkWidget *child = gtk_button_get_child(GTK_BUTTON(widget));
        if (GTK_IS_LABEL(child)) name = gtk_label_get_text(GTK_LABEL(child));
    }
    if (name) gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, name, -1);
    else gtk_accessible_reset_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL);
}

static void apply_focusable(Node *node) {
    GtkWidget *widget = node->guest_widget ? node->guest_widget : node->widget;
    gtk_widget_set_can_focus(widget, node->focusable != 0);
    if (node->focusable == 1) gtk_widget_set_focusable(widget, TRUE);
    else if (node->guest_widget && node->focusable == 0) gtk_widget_set_focusable(widget, FALSE);
}

/* `grow` is along the parent: across in a row, down in a column, both where children fill the parent. */
static void apply_grow(ZvGtk *host, Node *node) {
    if (!node->widget) return;
    const Node *parent = lookup(host, node->parent);
    const uint32_t kind = parent ? parent->kind : 0;
    const bool given = node->grow_given || node->kind == ZV_SURFACE;
    gtk_widget_set_hexpand(node->widget, node->grow && kind != ZV_COLUMN);
    gtk_widget_set_vexpand(node->widget, node->grow && kind != ZV_ROW && kind != ZV_HEADER);
    if (!given) {
        gtk_widget_set_hexpand_set(node->widget, FALSE);
        gtk_widget_set_vexpand_set(node->widget, FALSE);
    }
}

static void lay_out_header(Header *header) {
    GtkWidget *last[REGIONS] = {0};
    for (guint i = 0; i < header->children->len; ++i) {
        const Node *child = g_ptr_array_index(header->children, i);
        const int region = child->justify == ZV_ALIGN_CENTER ? REGION_CENTER
                         : child->justify == ZV_ALIGN_END    ? REGION_END
                                                             : REGION_START;
        GtkWidget *box = header->box[region], *parent = gtk_widget_get_parent(child->widget);
        if (parent != box) {
            if (parent) gtk_box_remove(GTK_BOX(parent), child->widget);
            gtk_box_insert_child_after(GTK_BOX(box), child->widget, last[region]);
        } else if (gtk_widget_get_prev_sibling(child->widget) != last[region]) {
            gtk_box_reorder_child_after(GTK_BOX(box), child->widget, last[region]);
        }
        last[region] = child->widget;
    }
}

/* Without a title of its own a header bar shows the window's. */
static void title_header(Node *node) {
    GtkWidget *center = node->header->box[REGION_CENTER];
    GtkWidget *title = gtk_widget_get_first_child(center) ? center : NULL;
    if (gtk_header_bar_get_title_widget(GTK_HEADER_BAR(node->widget)) != title)
        gtk_header_bar_set_title_widget(GTK_HEADER_BAR(node->widget), title);
}

/*
 * Every child is an overlay, the first one measured, so that changing which is
 * first never takes a widget out of the tree and the focus out of it.
 */
static void measure_overlay(GtkWidget *overlay) {
    bool first = true;
    for (GtkWidget *child = gtk_widget_get_first_child(overlay); child; child = gtk_widget_get_next_sibling(child)) {
        if (GTK_IS_NATIVE(child)) continue;
        gtk_overlay_set_measure_overlay(GTK_OVERLAY(overlay), child, first);
        first = false;
    }
}

/* Opens once its window is ready for it, and follows the document after that. */
static void show_popover(Node *node) {
    if (!node->open) gtk_popover_popdown(GTK_POPOVER(node->widget));
    else if (node->ready) gtk_popover_popup(GTK_POPOVER(node->widget));
}

static void stop_waiting(Node *node) {
    if (node->clock) g_signal_handler_disconnect(node->clock, node->clock_handler);
    g_clear_object(&node->clock);
    g_clear_handle_id(&node->ready_source, g_source_remove);
}

static gboolean anchor_ready(gpointer user) {
    Node *node = user;
    node->ready_source = 0;
    node->ready = true;
    if (node->open) show_popover(node);
    return G_SOURCE_REMOVE;
}

/* Between frames is a better time to put up another surface than the end of one. */
static void anchor_painted(GdkFrameClock *clock, Node *node) {
    (void)clock;
    stop_waiting(node);
    node->ready_source = g_idle_add_full(G_PRIORITY_HIGH, anchor_ready, node, NULL);
}

/*
 * A widget is mapped before its window has been given a size and drawn. On
 * Wayland a popup put up in between is never answered, and GTK waits for that
 * answer for good. The clock stands still until the window has its size, so
 * the first frame to be painted is the sign that it can take one.
 */
static void anchor_mapped(GtkWidget *anchor, Node *node) {
    stop_waiting(node);
    node->clock = g_object_ref(gtk_widget_get_frame_clock(anchor));
    node->clock_handler = g_signal_connect(node->clock, "after-paint", G_CALLBACK(anchor_painted), node);
    gdk_frame_clock_request_phase(node->clock, GDK_FRAME_CLOCK_PHASE_PAINT);
}

static void anchor_unmapped(GtkWidget *anchor, Node *node) {
    (void)anchor;
    stop_waiting(node);
    node->ready = false;
}

/* Takes a widget out of any container it can be in, the document's or an embedder's. */
static void unparent(GtkWidget *widget) {
    GtkWidget *parent = gtk_widget_get_parent(widget);
    if (!parent) return;
    GtkWidget *outer = gtk_widget_get_parent(parent);
    if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), widget);
    else if (GTK_IS_BUTTON(parent)) gtk_button_set_child(GTK_BUTTON(parent), NULL);
    else if (GTK_IS_WINDOW(parent)) {
        if (gtk_window_get_titlebar(GTK_WINDOW(parent)) == widget) gtk_window_set_titlebar(GTK_WINDOW(parent), NULL);
        else gtk_window_set_child(GTK_WINDOW(parent), NULL);
    } else if (GTK_IS_OVERLAY(parent)) {
        if (gtk_overlay_get_child(GTK_OVERLAY(parent)) == widget) gtk_overlay_set_child(GTK_OVERLAY(parent), NULL);
        else gtk_overlay_remove_overlay(GTK_OVERLAY(parent), widget);
    } else if (GTK_IS_PANED(parent)) {
        if (gtk_paned_get_start_child(GTK_PANED(parent)) == widget) gtk_paned_set_start_child(GTK_PANED(parent), NULL);
        else gtk_paned_set_end_child(GTK_PANED(parent), NULL);
    } else if (GTK_IS_SCROLLED_WINDOW(parent)) gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(parent), NULL);
    else if (GTK_IS_VIEWPORT(parent) && GTK_IS_SCROLLED_WINDOW(outer))
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(outer), NULL);
    else if (GTK_IS_POPOVER(outer) && gtk_popover_get_child(GTK_POPOVER(outer)) == widget)
        gtk_popover_set_child(GTK_POPOVER(outer), NULL);
    else gtk_widget_unparent(widget);
}

static void detach(ZvGtk *host, Node *node) {
    Node *parent = lookup(host, node->parent);
    node->parent = (ZvRef){0};
    GtkWidget *widget = node->widget;
    if (!widget) return;
    if (node->kind == ZV_POPOVER) {
        GtkWidget *anchor = gtk_widget_get_parent(widget);
        if (!anchor) return;
        g_signal_handlers_disconnect_by_func(anchor, anchor_mapped, node);
        g_signal_handlers_disconnect_by_func(anchor, anchor_unmapped, node);
        anchor_unmapped(anchor, node);
        gtk_widget_unparent(widget);
        return;
    }
    unparent(widget);
    if (!parent) return;
    switch (parent->kind) {
        case ZV_HEADING: gtk_widget_remove_css_class(widget, "title-3"); break;
        case ZV_OVERLAY: measure_overlay(parent->widget); break;
        case ZV_HEADER:
            g_ptr_array_remove(parent->header->children, node);
            title_header(parent);
            break;
        case ZV_BUTTON:
        case ZV_TOGGLE_BUTTON: apply_label(parent); break;
    }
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

static bool place_split(ZvGtk *host, GtkPaned *paned, Node *node, GtkWidget *sibling) {
    GtkWidget *child = node->widget;
    if (gtk_widget_get_parent(child) == GTK_WIDGET(paned) &&
        gtk_widget_get_prev_sibling(child) == sibling) return true;
    detach(host, node);
    GtkWidget *start = gtk_paned_get_start_child(paned), *end = gtk_paned_get_end_child(paned);
    if (start && end) return false;
    /* What is already there moves over to keep the order. */
    GtkWidget *kept = start ? start : end;
    if (kept != sibling && sibling) return false;
    if (kept && kept != (sibling ? start : end)) {
        g_object_ref(kept);
        unparent(kept);
        if (sibling) gtk_paned_set_start_child(paned, kept);
        else gtk_paned_set_end_child(paned, kept);
        g_object_unref(kept);
    }
    if (sibling) gtk_paned_set_end_child(paned, child);
    else gtk_paned_set_start_child(paned, child);
    return true;
}

static bool place_in(ZvGtk *host, Node *parent, Node *node, const Node *after) {
    GtkWidget *into = parent->widget, *child = node->widget;
    GtkWidget *sibling = after ? after->widget : NULL;
    switch (parent->kind) {
        case ZV_COLUMN:
        case ZV_ROW:
        case ZV_HEADING:
            if (node->kind == ZV_SEPARATOR)
                gtk_orientable_set_orientation(GTK_ORIENTABLE(child), parent->kind == ZV_ROW
                    ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL);
            if (gtk_widget_get_parent(child) == into) {
                gtk_box_reorder_child_after(GTK_BOX(into), child, sibling);
            } else {
                detach(host, node);
                gtk_box_insert_child_after(GTK_BOX(into), child, sibling);
            }
            if (parent->kind == ZV_HEADING) gtk_widget_add_css_class(child, "title-3");
            return true;
        case ZV_BUTTON:
        case ZV_TOGGLE_BUTTON: {
            GtkWidget *current = gtk_button_get_child(GTK_BUTTON(into));
            if (sibling || (current && current != child)) return false;
            if (current == child) return true;
            detach(host, node);
            gtk_button_set_child(GTK_BUTTON(into), child);
            apply_label(parent);
            return true;
        }
        case ZV_SCROLL: {
            GtkWidget *current = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(into));
            if (sibling) return false;
            if (current && (current == child || gtk_widget_get_parent(child) == current)) return true;
            if (current) return false;
            detach(host, node);
            gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(into), child);
            GtkWidget *viewport = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(into));
            if (GTK_IS_VIEWPORT(viewport)) gtk_viewport_set_scroll_to_focus(GTK_VIEWPORT(viewport), TRUE);
            return true;
        }
        case ZV_OVERLAY:
            if (gtk_widget_get_parent(child) != into) {
                detach(host, node);
                gtk_overlay_add_overlay(GTK_OVERLAY(into), child);
            }
            gtk_widget_insert_after(child, into, sibling);
            measure_overlay(into);
            return true;
        case ZV_SPLIT: return place_split(host, GTK_PANED(into), node, sibling);
        case ZV_POPOVER: {
            GtkWidget *current = gtk_popover_get_child(GTK_POPOVER(into));
            if (sibling || (current && current != child)) return false;
            if (current == child) return true;
            detach(host, node);
            gtk_popover_set_child(GTK_POPOVER(into), child);
            return true;
        }
        case ZV_HEADER: {
            GPtrArray *children = parent->header->children;
            if (same(node->parent, parent->stamp.ref)) g_ptr_array_remove(children, node);
            else detach(host, node);
            guint at = 0;
            if (after && !g_ptr_array_find(children, after, &at)) return false;
            g_ptr_array_insert(children, after ? (gint)at + 1 : 0, node);
            lay_out_header(parent->header);
            title_header(parent);
            return true;
        }
        default: return false;
    }
}

static bool place(ZvGtk *host, Node *node, const ZvOp *op) {
    Node *parent = lookup(host, op->parent);
    const Node *after = lookup(host, op->after);
    if (!parent || !parent->widget || (op->after.generation && !after) || after == node) return false;
    if (after && !same(after->parent, op->parent)) return false;
    if (parent->kind == ZV_LABEL) {
        /* The label shows the words itself. */
        if (node->kind != ZV_TEXT_NODE) return false;
        detach(host, node);
        node->parent = op->parent;
        return true;
    }
    if (node->kind == ZV_POPOVER) {
        if (after) return false;
        if (gtk_widget_get_parent(node->widget) == parent->widget) return true;
        detach(host, node);
        gtk_widget_set_parent(node->widget, parent->widget);
        g_signal_connect(parent->widget, "map", G_CALLBACK(anchor_mapped), node);
        g_signal_connect(parent->widget, "unmap", G_CALLBACK(anchor_unmapped), node);
        node->parent = op->parent;
        if (gtk_widget_get_mapped(parent->widget)) anchor_mapped(parent->widget, node);
        return true;
    }
    if (!node->widget) {
        node->widget = g_object_ref_sink(gtk_label_new(node->text));
        gtk_label_set_xalign(GTK_LABEL(node->widget), 0);
        g_object_set_data(G_OBJECT(node->widget), "zv-node", node);
    }
    if (!place_in(host, parent, node, after)) return false;
    node->parent = op->parent;
    apply_grow(host, node);
    return true;
}

static void drop_guest(Node *node) {
    if (!node->guest_widget) return;
    gtk_box_remove(GTK_BOX(node->widget), node->guest_widget);
    if (node->surface.destroy) node->surface.destroy(node->surface.context, node->guest);
    g_clear_object(&node->guest_widget);
    node->guest = NULL;
}

static bool show_surface(ZvGtk *host, Node *node, const char *kind) {
    drop_guest(node);
    if (!kind) return true;
    const ZvGtkSurface *surface = g_hash_table_lookup(host->surfaces, kind);
    GtkWidget *widget = surface ? surface->create(surface->context, node->stamp.ref, kind, &node->guest) : NULL;
    if (!widget) {
        fprintf(stderr, "GTK surface \"%s\" %s\n", kind, surface ? "could not be created" : "is not registered");
        return false;
    }
    node->surface = *surface;
    node->guest_widget = g_object_ref_sink(widget);
    gtk_widget_set_hexpand(widget, TRUE);
    gtk_widget_set_vexpand(widget, TRUE);
    gtk_box_append(GTK_BOX(node->widget), widget);
    if (node->label) apply_label(node);
    if (node->focusable != -1) apply_focusable(node);
    return true;
}

static void unmount(ZvGtk *host, Node *node) {
    if (!same(host->root, node->stamp.ref)) return;
    g_signal_handlers_disconnect_by_func(node->widget, root_changed, host);
    host->root = (ZvRef){0};
    follow_root(host, NULL);
}

static void release(ZvGtk *host, Node *node) {
    if (node->widget) {
        unmount(host, node);
        g_signal_handlers_disconnect_by_data(node->widget, node);
        if (node->keys) {
            g_signal_handlers_disconnect_by_data(node->keys, node);
            gtk_widget_remove_controller(node->widget, node->keys);
        }
        g_object_set_data(G_OBJECT(node->widget), "zv-node", NULL);
    }
    detach(host, node);
    drop_guest(node);
    if (node->header) {
        for (int i = 0; i < REGIONS; ++i) g_object_unref(node->header->box[i]);
        g_ptr_array_unref(node->header->children);
        g_free(node->header);
    }
    host->nodes[node->stamp.ref.slot] = NULL;
    g_clear_object(&node->widget);
    g_strfreev(node->classes);
    g_free(node->text);
    g_free(node->label);
    g_free(node);
}

static bool listed(char **names, const char *name) {
    return names && g_strv_contains((const char *const *)names, name);
}

/* Changes only what differs, and leaves alone the names GTK gives its own widgets. */
static void apply_classes(Node *node, const char *text) {
    char **wanted = g_strsplit_set(text ? text : "", " \t\r\n", -1);
    GStrvBuilder *kept = g_strv_builder_new();
    for (char **name = wanted; *name; ++name) {
        if (!**name) continue;
        const bool ours = listed(node->classes, *name);
        if (!ours && gtk_widget_has_css_class(node->widget, *name)) continue;
        if (!ours) gtk_widget_add_css_class(node->widget, *name);
        g_strv_builder_add(kept, *name);
    }
    for (char **name = node->classes; name && *name; ++name)
        if (!listed(wanted, *name)) gtk_widget_remove_css_class(node->widget, *name);
    g_strfreev(node->classes);
    node->classes = g_strv_builder_end(kept);
    g_strv_builder_unref(kept);
    g_strfreev(wanted);
}

static GtkAlign alignment(uint32_t value) {
    switch (value) {
        case ZV_ALIGN_START: return GTK_ALIGN_START;
        case ZV_ALIGN_CENTER: return GTK_ALIGN_CENTER;
        case ZV_ALIGN_END: return GTK_ALIGN_END;
        default: return GTK_ALIGN_FILL;
    }
}

static void apply_justify(ZvGtk *host, Node *node, uint32_t value) {
    node->justify = value;
    Node *parent = lookup(host, node->parent);
    if (parent && parent->kind == ZV_HEADER) {
        lay_out_header(parent->header);
        title_header(parent);
    }
    gtk_widget_set_halign(node->widget, alignment(value));
    if (node->kind != ZV_LABEL) return;
    /* The lines of a wrapped label stand the same way as the label. */
    GtkLabel *label = GTK_LABEL(node->widget);
    gtk_label_set_xalign(label, value == ZV_ALIGN_END ? 1 : value == ZV_ALIGN_CENTER ? 0.5f : 0);
    gtk_label_set_justify(label, value == ZV_ALIGN_END      ? GTK_JUSTIFY_RIGHT
                                 : value == ZV_ALIGN_CENTER ? GTK_JUSTIFY_CENTER
                                                            : GTK_JUSTIFY_LEFT);
}

/* `text` is null, and the operation's value zero, for an attribute taken away. */
static bool apply_attribute(ZvGtk *host, Node *node, const ZvOp *op, char *text) {
    GtkWidget *widget = node->widget;
    const uint32_t number = op->present ? op->value : 0;
    if (!widget) return false;
    switch (op->detail) {
        case ZV_ATTR_VALUE:
            if (!GTK_IS_EDITABLE(widget)) return false;
            value(GTK_EDITABLE(widget), text ? text : "");
            break;
        case ZV_ATTR_CHECKED:
            if (node->kind == ZV_CHECKBOX) gtk_check_button_set_active(GTK_CHECK_BUTTON(widget), number != 0);
            else if (node->kind == ZV_TOGGLE_BUTTON) gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(widget), number != 0);
            else return false;
            break;
        case ZV_ATTR_DISABLED: gtk_widget_set_sensitive(widget, !number); break;
        case ZV_ATTR_CLASS: apply_classes(node, text); break;
        case ZV_ATTR_HIDDEN: gtk_widget_set_visible(widget, !number); break;
        case ZV_ATTR_TOOLTIP: gtk_widget_set_tooltip_text(widget, text && *text ? text : NULL); break;
        case ZV_ATTR_A11Y_LABEL:
            g_free(node->label);
            node->label = g_strdup(text);
            apply_label(node);
            break;
        case ZV_ATTR_GAP:
            if (node->header) {
                for (int i = 0; i < REGIONS; ++i)
                    gtk_box_set_spacing(GTK_BOX(node->header->box[i]), op->present ? (int)number : 6);
            } else if (GTK_IS_BOX(widget)) {
                gtk_box_set_spacing(GTK_BOX(widget), (int)number);
            } else return false;
            break;
        case ZV_ATTR_ALIGN: gtk_widget_set_valign(widget, alignment(number)); break;
        case ZV_ATTR_JUSTIFY: apply_justify(host, node, number); break;
        case ZV_ATTR_GROW:
            node->grow = number != 0;
            node->grow_given = op->present != 0;
            apply_grow(host, node);
            break;
        case ZV_ATTR_MIN_WIDTH:
        case ZV_ATTR_MIN_HEIGHT:
            *(op->detail == ZV_ATTR_MIN_WIDTH ? &node->min_width : &node->min_height) = op->present ? (int)number : -1;
            gtk_widget_set_size_request(widget, node->min_width, node->min_height);
            break;
        case ZV_ATTR_PLACEHOLDER:
            if (!GTK_IS_ENTRY(widget)) return false;
            gtk_entry_set_placeholder_text(GTK_ENTRY(widget), text);
            break;
        case ZV_ATTR_OPEN:
            if (node->kind != ZV_POPOVER) return false;
            node->open = number != 0;
            forget_closing(host, node);
            show_popover(node);
            break;
        case ZV_ATTR_FOCUSABLE:
            node->focusable = op->present ? number != 0 : -1;
            apply_focusable(node);
            break;
        case ZV_ATTR_SELECTABLE:
            if (!GTK_IS_LABEL(widget)) return false;
            gtk_label_set_selectable(GTK_LABEL(widget), number != 0);
            break;
        case ZV_ATTR_WRAP:
            if (!GTK_IS_LABEL(widget)) return false;
            gtk_label_set_wrap(GTK_LABEL(widget), number != ZV_WRAP_NONE);
            gtk_label_set_wrap_mode(GTK_LABEL(widget), number == ZV_WRAP_WORD_CHAR ? PANGO_WRAP_WORD_CHAR : PANGO_WRAP_WORD);
            break;
        case ZV_ATTR_ELLIPSIZE:
            if (!GTK_IS_LABEL(widget)) return false;
            gtk_label_set_ellipsize(GTK_LABEL(widget), number == ZV_ELLIPSIZE_START    ? PANGO_ELLIPSIZE_START
                                                       : number == ZV_ELLIPSIZE_MIDDLE ? PANGO_ELLIPSIZE_MIDDLE
                                                       : number == ZV_ELLIPSIZE_END    ? PANGO_ELLIPSIZE_END
                                                                                       : PANGO_ELLIPSIZE_NONE);
            break;
        case ZV_ATTR_SURFACE_KIND: return node->kind == ZV_SURFACE && show_surface(host, node, text);
        case ZV_ATTR_NAME:
            if (node->kind != ZV_ICON) return false;
            gtk_image_set_from_icon_name(GTK_IMAGE(widget), text);
            break;
        default: return false;
    }
    return true;
}

/*
 * A row may only just have been shown or moved. A frame's tick callbacks run
 * before it is laid out, so this waits for the second one.
 */
static gboolean reveal(GtkWidget *widget, GdkFrameClock *clock, gpointer user) {
    (void)clock;
    int *frames = user;
    if (--*frames) return G_SOURCE_CONTINUE;
    GtkWidget *viewport = gtk_widget_get_ancestor(widget, GTK_TYPE_VIEWPORT);
    if (viewport && gtk_widget_get_mapped(widget)) gtk_viewport_scroll_to(GTK_VIEWPORT(viewport), widget, NULL);
    return G_SOURCE_REMOVE;
}

static bool perform(Node *node, uint32_t command) {
    GtkWidget *widget = node->guest_widget ? node->guest_widget : node->widget;
    if (!widget) return false;
    switch (command) {
        case ZV_DO_FOCUS:
            /* Taking the keyboard must not select what is written there. */
            if (GTK_IS_ENTRY(widget)) gtk_entry_grab_focus_without_selecting(GTK_ENTRY(widget));
            else gtk_widget_grab_focus(widget);
            return true;
        case ZV_DO_SELECT_ALL:
            if (!GTK_IS_EDITABLE(widget)) return false;
            gtk_editable_select_region(GTK_EDITABLE(widget), 0, -1);
            return true;
        case ZV_DO_SCROLL_INTO_VIEW: {
            int *frames = g_new(int, 1);
            *frames = 2;
            gtk_widget_add_tick_callback(node->widget, reveal, frames, g_free);
            return true;
        }
        case ZV_DO_INVALIDATE: gtk_widget_queue_draw(widget); return true;
        default: return false;
    }
}

static bool mount(ZvGtk *host, Node *node) {
    if (lookup(host, host->root) || !node->widget || gtk_widget_get_parent(node->widget)) return false;
    if (host->window) {
        if (gtk_window_get_child(host->window)) return false;
        gtk_window_set_child(host->window, node->widget);
    }
    host->root = node->stamp.ref;
    apply_grow(host, node);
    g_signal_connect(node->widget, "notify::root", G_CALLBACK(root_changed), host);
    follow_root(host, gtk_widget_get_root(node->widget));
    return true;
}

static bool apply(ZvGtk *host, const ZvOp *op) {
    if (op->code == ZV_CREATE) return create(host, op);
    Node *node = lookup(host, op->target);
    if (!node) return false;
    switch (op->code) {
        case ZV_PLACE: return place(host, node, op);
        case ZV_MOUNT: return mount(host, node);
        case ZV_TEXT: {
            if (node->kind != ZV_TEXT_NODE && node->kind != ZV_LABEL) return false;
            char *text = copy_payload(op);
            if (node->widget) gtk_label_set_text(GTK_LABEL(node->widget), text);
            if (node->kind == ZV_TEXT_NODE) {
                g_free(node->text);
                node->text = g_steal_pointer(&text);
                Node *parent = lookup(host, node->parent);
                if (parent && GTK_IS_BUTTON(parent->widget)) apply_label(parent);
            }
            g_free(text);
            return true;
        }
        case ZV_ATTR: {
            char *text = op->present && op->bytes ? copy_payload(op) : NULL;
            const bool done = apply_attribute(host, node, op, text);
            g_free(text);
            return done;
        }
        case ZV_PERFORM: return perform(node, op->detail);
        case ZV_REMOVE:
            unmount(host, node);
            detach(host, node);
            return true;
        case ZV_DESTROY: release(host, node); return true;
        case ZV_ATTACHMENT: node->stamp.attachment = op->attachment; return true;
        default: return false;
    }
}

int zv_gtk_apply(void *context, uint32_t version, const ZvOp *ops, size_t count) {
    ZvGtk *host = context;
    if (version != ZV_ABI_VERSION || host->writing || host->stopped) return 1;
    host->writing = true;
    host->batches++;
    for (size_t i = 0; i < count; ++i) {
        if (!apply(host, &ops[i])) {
            fprintf(stderr, "GTK rejected operation %zu (code %u, detail %u, slot %u, generation %u)\n",
                    i, ops[i].code, ops[i].detail, ops[i].target.slot, ops[i].target.generation);
            host->writing = false;
            stop(host);
            return 1;
        }
    }
    host->writing = false;
    follow_focus(host);
    return 0;
}

void zv_gtk_free(ZvGtk *host) {
    host->stopped = true;
    /* Letting go of the window can queue one last blur. */
    follow_root(host, NULL);
    g_clear_handle_id(&host->notice_source, g_source_remove);
    host->writing = true;
    /*
     * A popover is not among its anchor's own children, so GTK does not let go
     * of it when the anchor ends. It must be gone by then.
     */
    for (size_t i = 0; i < host->len; ++i) {
        if (host->nodes[i] && host->nodes[i]->kind == ZV_POPOVER) detach(host, host->nodes[i]);
    }
    /* The root first, so the rest comes apart off screen. */
    Node *root = lookup(host, host->root);
    if (root) {
        unmount(host, root);
        detach(host, root);
    }
    for (size_t i = 0; i < host->len; ++i) {
        if (host->nodes[i]) release(host, host->nodes[i]);
    }
    if (host->window) {
        gtk_window_destroy(host->window);
        g_object_unref(host->window);
        g_main_loop_unref(host->loop);
    }
    g_array_unref(host->notices);
    g_hash_table_unref(host->surfaces);
    g_free(host->nodes);
    g_free(host);
}

/* Inspection helpers for the native tests. */
GtkWidget *zv_gtk_widget(ZvGtk *host, ZvRef ref) {
    const Node *node = lookup(host, ref);
    return node ? node->widget : NULL;
}
void zv_gtk_tick(void) {
    while (g_main_context_iteration(NULL, FALSE)) {}
    g_usleep(1000);
}
bool zv_gtk_mapped(GtkWidget *widget) {
    return gtk_widget_get_mapped(widget);
}
bool zv_gtk_focused(ZvGtk *host, GtkWidget *widget) {
    GtkWidget *focused = host->focus_root ? gtk_root_get_focus(host->focus_root) : NULL;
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
    return active(widget);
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
    for (size_t i = 0; i < host->len; ++i) live += host->nodes[i] != NULL;
    return (ZvGtkStats){host->len, host->capacity, live, host->batches,
                        host->edits, host->toggles, host->suppressed,
                        host->clicks, host->keys, host->focuses, host->blurs};
}
