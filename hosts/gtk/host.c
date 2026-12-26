#include "host.h"
#include <gtk/gtk.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    ZvRef ref;
    uint64_t attachment;
} Stamp;

typedef struct {
    Stamp target;
    uint32_t kind, value;
    double real;
    char *text; /* The notice's own. */
} Notice;

/* Where the keyboard is in one window. */
typedef struct {
    ZvGtk *host;
    GtkRoot *root;
    gulong handler;
    Stamp focused;
} Watch;

enum { REGION_START, REGION_CENTER, REGION_END, REGIONS };

/* The box each region of a header bar lives in. */
typedef struct {
    GtkWidget *box[REGIONS];
} Header;

/* What a number field has been given. GTK would clamp to a range not yet complete. */
typedef struct {
    double amount, min, max, step;
    double heard; /* What the document knows of, while a change waits to be heard. */
} Number;

/* One native counterpart of a document node. Its address is stable. */
typedef struct {
    ZvGtk *host;
    /* Null for a text node until something other than a label shows it. */
    GtkWidget *widget;
    Stamp stamp;
    uint32_t kind;
    ZvRef parent;
    GtkEventController *keys; /* A window's, a popover's, or an embedded root's. */
    char *text;
    char *label;     /* The accessible name the document gave. */
    char **classes;  /* The style names the document added, and only those. */
    int min_width, min_height;
    int focusable;   /* -1 when not given. */
    bool focusable_default;
    bool composing;  /* An input method is still putting its text together. */
    gint64 max_bytes; /* -1 when not given. */
    int max_width, width, height; /* -1 when not given. */
    char *group, *icon, *icon_fallback;
    uint32_t justify;
    bool justify_given;
    bool grow, grow_given;
    GPtrArray *children; /* Header, list: in the document's order. */
    guint order;     /* List item: its place in that. */
    bool selected;   /* List item. */
    Stamp chosen;    /* List: the selected one. */
    uint32_t selected_index, columns;
    uint32_t heard_index; /* Select: what the document knows of, while a pick waits to be heard. */
    int position;
    Number number;
    GdkRectangle anchor_rect;
    unsigned anchor_given;
    Watch *watch;    /* Window. */
    GtkWidget *anchor; /* Popover, window: what it hangs from. */
    bool open;       /* Popover, window: what the document wants, or the user last did. */
    bool open_given;
    bool ready;      /* Popover, window: the window it hangs from has been drawn. */
    GdkFrameClock *clock; /* Popover, window: set while waiting for that. */
    gulong clock_handler;
    guint ready_source;
    GtkWidget *before; /* Popover: what had the keyboard when it opened, while that lasts. */
    Header *header;
    GtkEventController *motion, *drag, *drop;
    bool hears_enter, hears_leave, pointer_in;
    char *drag_text;
    double drag_x, drag_y;
    GtkWidget *guest_widget;
    void *guest;
    ZvGtkSurface surface;
} Node;

struct ZvGtk {
    GtkWindow *window; /* Null when embedded, as is the loop. Not used while the root is a window itself. */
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
    Watch watch;
    GPtrArray *windows; /* The window elements. */
    GPtrArray *gaps;    /* The windows a header has just left. */
    bool presented;
    guint quit_source;
    GPtrArray *untidy;  /* What waits for the end of this batch: lists and grids to lay out, popovers to open. */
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

static bool floats(const Node *node) {
    return node->kind == ZV_POPOVER || node->kind == ZV_WINDOW;
}

static bool is_text(const Node *node) {
    return node->kind == ZV_FIELD || node->kind == ZV_SEARCH;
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

static void clear_notice(void *notice) {
    g_free(((Notice *)notice)->text);
}

/*
 * The last word on a drop that nothing under the pointer has taken, as when
 * the target has gone or moved away since. GTK leaves it unfinished, and the
 * one it came from waiting.
 */
static gboolean drop_missed(GtkEventControllerLegacy *controller, GdkEvent *event, gpointer user) {
    (void)controller, (void)user;
    if (gdk_event_get_event_type(event) != GDK_DROP_START) return FALSE;
    gdk_drop_finish(gdk_dnd_event_get_drop(event), GDK_ACTION_NONE);
    return TRUE;
}

static void finish_drops(GtkWidget *widget) {
    if (g_object_get_data(G_OBJECT(widget), "zv-drops")) return;
    g_object_set_data(G_OBJECT(widget), "zv-drops", widget);
    GtkEventController *last = gtk_event_controller_legacy_new();
    gtk_event_controller_set_propagation_phase(last, GTK_PHASE_BUBBLE);
    g_signal_connect(last, "event", G_CALLBACK(drop_missed), NULL);
    gtk_widget_add_controller(widget, last);
}

static ZvGtk *new_host(uint32_t version, ZvDispatchInput dispatch, void *user) {
    if (version != ZV_ABI_VERSION || !gtk_init_check()) return NULL;
    /* GTK can report itself initialized after a failed display open. */
    if (!gdk_display_get_default()) return NULL;
    ZvGtk *host = g_new0(ZvGtk, 1);
    host->dispatch = dispatch;
    host->user = user;
    host->notices = g_array_new(FALSE, FALSE, sizeof(Notice));
    g_array_set_clear_func(host->notices, clear_notice);
    host->watch.host = host;
    host->windows = g_ptr_array_new();
    host->gaps = g_ptr_array_new_with_free_func(g_object_unref);
    host->untidy = g_ptr_array_new();
    host->surfaces = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    return host;
}

static GtkEventController *add_keys(ZvGtk *host, GtkWidget *widget);

ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput dispatch, void *user, const char *title, int width, int height) {
    ZvGtk *host = new_host(version, dispatch, user);
    if (!host) return NULL;
    host->window = g_object_ref(GTK_WINDOW(gtk_window_new()));
    host->loop = g_main_loop_new(NULL, FALSE);
    gtk_window_set_title(host->window, title);
    gtk_window_set_default_size(host->window, width, height);
    g_signal_connect(host->window, "close-request", G_CALLBACK(close_window), host);
    add_keys(host, GTK_WIDGET(host->window));
    finish_drops(GTK_WIDGET(host->window));
    return host;
}

ZvGtk *zv_gtk_new_embedded(uint32_t version, ZvDispatchInput dispatch, void *user) {
    return new_host(version, dispatch, user);
}

static void show_main(ZvGtk *host);

GtkWidget *zv_gtk_root(ZvGtk *host) {
    const Node *root = lookup(host, host->root);
    return root ? root->widget : NULL;
}

void zv_gtk_present(ZvGtk *host) {
    host->presented = true;
    show_main(host);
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

/* Whether the document asked for what comes next not to be done. */
static bool send(ZvGtk *host, Stamp target, ZvInput input) {
    input.target = target.ref;
    input.attachment = target.attachment;
    input.source = ZV_SOURCE_NATIVE;
    const int answer = host->dispatch(host->user, ZV_ABI_VERSION, &input);
    if (answer != ZV_CONTINUE && answer != ZV_PREVENT) stop(host);
    return answer == ZV_PREVENT;
}

/* Delivers what was waiting on entry. What a handler adds is left for the next turn. */
static void drain_notices(ZvGtk *host) {
    for (guint left = host->notices->len; left && host->notices->len && !host->stopped; --left) {
        const Notice event = g_array_index(host->notices, Notice, 0);
        g_array_index(host->notices, Notice, 0).text = NULL;
        g_array_remove_index(host->notices, 0);
        const bool toggle = event.kind == ZV_TOGGLE;
        send(host, event.target, (ZvInput){.kind = event.kind, .checked = toggle ? event.value : 0,
                                           .value = toggle ? 0 : event.value, .real = event.real,
                                           .bytes = (const uint8_t *)event.text, .len = event.text ? strlen(event.text) : 0});
        g_free(event.text);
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

/* A change not yet heard gives way to a later one. */
static void forget(ZvGtk *host, uint32_t kind, Stamp target) {
    for (guint i = host->notices->len; i-- > 0;) {
        const Notice *notice = &g_array_index(host->notices, Notice, i);
        if (notice->kind == kind && same(notice->target.ref, target.ref)) g_array_remove_index(host->notices, i);
    }
}

static bool waiting(const ZvGtk *host, uint32_t kind, Stamp target) {
    for (guint i = 0; i < host->notices->len; ++i) {
        const Notice *notice = &g_array_index(host->notices, Notice, i);
        if (notice->kind == kind && same(notice->target.ref, target.ref)) return true;
    }
    return false;
}

static void queue_notice(ZvGtk *host, Notice event) {
    if (event.kind == ZV_CHANGE) forget(host, ZV_CHANGE, event.target);
    g_array_append_val(host->notices, event);
    if (!host->notice_source) host->notice_source = g_idle_add_full(G_PRIORITY_HIGH, notice_turn, host, NULL);
}

/* For what GTK tells of while it is still at work on the widget. */
static void announce(const Node *node, uint32_t kind, uint32_t value, double real) {
    ZvGtk *host = node->host;
    if (host->writing) host->suppressed++;
    else if (!host->stopped && gtk_widget_get_root(node->widget))
        queue_notice(host, (Notice){.target = node->stamp, .kind = kind, .value = value, .real = real});
}

/* The document may have moved the element from under the pointer. That it has left is news all the same. */
static void pointer_entered(GtkEventControllerMotion *motion, double x, double y, Node *node) {
    (void)motion, (void)x, (void)y;
    node->pointer_in = true;
    if (node->hears_enter) queue_notice(node->host, (Notice){.target = node->stamp, .kind = ZV_POINTER_ENTER});
}

static void pointer_left(GtkEventControllerMotion *motion, Node *node) {
    (void)motion;
    if (!node->pointer_in) return;
    node->pointer_in = false;
    if (node->hears_leave) queue_notice(node->host, (Notice){.target = node->stamp, .kind = ZV_POINTER_LEAVE});
}

/* A disabled widget is told nothing more of the pointer. */
static void sensitivity_changed(GtkWidget *widget, GtkStateFlags before, Node *node) {
    (void)before;
    if (!gtk_widget_is_sensitive(widget)) pointer_left(NULL, node);
}

static gpointer copy_dragged(gpointer text) { return g_strdup(text); }

/*
 * What a dragged element carries, as a type of its own. GTK's text boxes take
 * any string let go over them, and would type out what is meant for `drop` alone.
 */
static GType dragged_type(void) {
    static GType type;
    if (!type) type = g_boxed_type_register_static("ZvDraggedText", copy_dragged, g_free);
    return type;
}

/* GTK has still to finish the drop, and to tell the source of it. */
static gboolean dropped(GtkDropTarget *target, const GValue *value, double x, double y, Node *node) {
    (void)target, (void)x, (void)y;
    const char *text = g_value_get_boxed(value);
    const size_t len = text ? strlen(text) : 0;
    if (!len || len > ZV_FIELD_MAX_BYTES || !g_utf8_validate_len(text, len, NULL)) return FALSE;
    queue_notice(node->host, (Notice){.target = node->stamp, .kind = ZV_DROP, .text = g_strdup(text)});
    return TRUE;
}

static GdkContentProvider *drag_prepared(GtkDragSource *source, double x, double y, Node *node) {
    (void)source;
    node->drag_x = x;
    node->drag_y = y;
    return gdk_content_provider_new_typed(dragged_type(), node->drag_text);
}

/* A picture of it as it is now, so that it can change or go while it is dragged. */
static void drag_began(GtkDragSource *source, GdkDrag *drag, Node *node) {
    (void)drag;
    GdkPaintable *live = gtk_widget_paintable_new(node->widget);
    GdkPaintable *icon = gdk_paintable_get_current_image(live);
    gtk_drag_source_set_icon(source, icon, (int)node->drag_x, (int)node->drag_y);
    g_object_unref(icon);
    g_object_unref(live);
}

static void remove_controller(Node *node, GtkEventController **controller) {
    if (!*controller) return;
    g_signal_handlers_disconnect_by_data(*controller, node);
    gtk_widget_remove_controller(node->widget, *controller);
    *controller = NULL;
}

static void drop_motion(Node *node) {
    if (node->motion) g_signal_handlers_disconnect_by_func(node->widget, sensitivity_changed, node);
    remove_controller(node, &node->motion);
    node->pointer_in = false;
}

static bool listen_for(Node *node, uint32_t kind, uint32_t on) {
    if (!node->widget || on > 1) return false;
    if (kind == ZV_DROP) {
        if (!on) remove_controller(node, &node->drop);
        else if (!node->drop) {
            node->drop = GTK_EVENT_CONTROLLER(gtk_drop_target_new(dragged_type(), GDK_ACTION_MOVE));
            g_signal_connect(node->drop, "drop", G_CALLBACK(dropped), node);
            gtk_widget_add_controller(node->widget, node->drop);
        }
        return true;
    }
    if (kind == ZV_POINTER_ENTER) node->hears_enter = on;
    else if (kind == ZV_POINTER_LEAVE) node->hears_leave = on;
    else return false;
    if (!node->hears_enter && !node->hears_leave) drop_motion(node);
    else if (!node->motion) {
        node->motion = gtk_event_controller_motion_new();
        g_signal_connect(node->motion, "enter", G_CALLBACK(pointer_entered), node);
        g_signal_connect(node->motion, "leave", G_CALLBACK(pointer_left), node);
        g_signal_connect(node->widget, "state-flags-changed", G_CALLBACK(sensitivity_changed), node);
        gtk_widget_add_controller(node->widget, node->motion);
    }
    return true;
}

static void apply_draggable(Node *node, const char *text) {
    g_free(node->drag_text);
    node->drag_text = text && *text ? g_strdup(text) : NULL;
    if (!node->drag_text) remove_controller(node, &node->drag);
    else if (!node->drag) {
        GtkDragSource *source = gtk_drag_source_new();
        gtk_drag_source_set_actions(source, GDK_ACTION_MOVE);
        g_signal_connect(source, "prepare", G_CALLBACK(drag_prepared), node);
        g_signal_connect(source, "drag-begin", G_CALLBACK(drag_began), node);
        node->drag = GTK_EVENT_CONTROLLER(source);
        gtk_widget_add_controller(node->widget, node->drag);
    }
}

static bool reports_focus(const Node *node) {
    switch (node->kind) {
        case ZV_FIELD: case ZV_BUTTON: case ZV_CHECKBOX: case ZV_TOGGLE_BUTTON: case ZV_SWITCH:
        case ZV_SELECT: case ZV_NUMBER: case ZV_SEARCH: case ZV_LINK: case ZV_LIST_ITEM: return true;
        default: return false;
    }
}

/* The document's node a widget is part of. Another document may be nested in a surface. */
static Node *node_of(const ZvGtk *host, GtkWidget *widget) {
    for (; widget; widget = gtk_widget_get_parent(widget)) {
        Node *node = g_object_get_data(G_OBJECT(widget), "zv-node");
        if (node && node->host == host) return node;
    }
    return NULL;
}

/*
 * The window's own word on where the keyboard is. A controller on each widget
 * is told nothing when its widget is disabled, and is then out of step for good.
 */
static void follow_focus(Watch *watch) {
    ZvGtk *host = watch->host;
    const Node *node = watch->root ? node_of(host, gtk_root_get_focus(watch->root)) : NULL;
    const Stamp now = node && reports_focus(node) ? node->stamp : (Stamp){0};
    if (same(now.ref, watch->focused.ref) && now.attachment == watch->focused.attachment) return;
    const Stamp before = watch->focused;
    watch->focused = now;
    if (before.ref.generation) {
        host->blurs++;
        queue_notice(host, (Notice){.target = before, .kind = ZV_BLUR});
    }
    if (now.ref.generation) {
        host->focuses++;
        queue_notice(host, (Notice){.target = now, .kind = ZV_FOCUS});
    }
}

static void focus_moved(GObject *root, GParamSpec *property, gpointer user) {
    (void)root, (void)property;
    follow_focus(user);
}

static void follow_root(Watch *watch, GtkRoot *root) {
    if (root == watch->root) return;
    if (watch->root) g_signal_handler_disconnect(watch->root, watch->handler);
    g_set_weak_pointer(&watch->root, root);
    if (root) watch->handler = g_signal_connect(root, "notify::focus-widget", G_CALLBACK(focus_moved), watch);
    follow_focus(watch);
}

static void root_changed(GObject *widget, GParamSpec *property, gpointer user) {
    (void)property;
    follow_root(&((ZvGtk *)user)->watch, gtk_widget_get_root(GTK_WIDGET(widget)));
}

static bool emit(Node *node, ZvInput input, const char *text) {
    ZvGtk *host = node->host;
    /*
     * Writing one widget can change another: setting one radio button clears
     * the rest of its group. None of it is the user's doing.
     */
    if (host->writing && input.kind != ZV_CLICK && input.kind != ZV_KEYDOWN) {
        host->suppressed++;
        return false;
    }
    if (host->stopped || !gtk_widget_get_root(node->widget)) return false;
    /* A handler may destroy the widget or alter its text. */
    const Stamp target = node->stamp;
    char *owned = g_strdup(text);
    input.bytes = (const uint8_t *)owned;
    input.len = owned ? strlen(owned) : 0;
    drain_notices(host);
    const bool prevented = !host->stopped && lookup(host, target.ref) && send(host, target, input);
    g_free(owned);
    return prevented;
}

static void clicked(GtkWidget *widget, Node *node) {
    (void)widget;
    node->host->clicks++;
    emit(node, (ZvInput){.kind = ZV_CLICK}, NULL);
}

/* GTK opens the address unless this says it has been seen to. */
static gboolean link_clicked(GtkLinkButton *widget, Node *node) {
    const char *uri = gtk_link_button_get_uri(widget);
    const bool leads = uri && *uri;
    node->host->clicks++;
    return emit(node, (ZvInput){.kind = ZV_CLICK}, NULL) || !leads;
}

static void activated(GtkWidget *widget, Node *node) {
    (void)widget;
    emit(node, (ZvInput){.kind = ZV_ACTIVATE}, NULL);
}

/*
 * GTK keeps the first Enter after typing for itself, to read the number with.
 * This hears the key whatever GTK does, and after the change it may bring.
 */
static void number_entered(GtkText *inner, Node *node) {
    (void)inner;
    announce(node, ZV_ACTIVATE, 0, 0);
}

static void changed(GtkEditable *editable, Node *node) {
    node->host->edits++;
    emit(node, (ZvInput){.kind = ZV_EDIT}, gtk_editable_get_text(editable));
}

/* All of it or none, so that no character is cut in two. */
static void inserting(GtkEditable *inner, const char *text, int len, int *position, Node *node) {
    (void)position;
    if (node->host->writing || node->max_bytes < 0) return;
    const size_t more = len < 0 ? strlen(text) : (size_t)len;
    if (strlen(gtk_editable_get_text(inner)) + more <= (size_t)node->max_bytes) return;
    g_signal_stop_emission_by_name(inner, "insert-text");
    gtk_widget_error_bell(node->widget);
    announce(node, ZV_REJECT, 0, 0);
}

static void composing(GtkText *inner, const char *preedit, Node *node) {
    (void)inner;
    node->composing = *preedit;
}

static bool active(GtkWidget *widget) {
    if (GTK_IS_SWITCH(widget)) return gtk_switch_get_active(GTK_SWITCH(widget));
    return GTK_IS_CHECK_BUTTON(widget) ? gtk_check_button_get_active(GTK_CHECK_BUTTON(widget))
                                       : gtk_toggle_button_get_active(GTK_TOGGLE_BUTTON(widget));
}

static void toggled(GtkWidget *widget, Node *node) {
    node->host->toggles++;
    emit(node, (ZvInput){.kind = ZV_TOGGLE, .checked = active(widget)}, NULL);
}

static void switched(GtkWidget *widget, GParamSpec *property, Node *node) {
    (void)property;
    node->host->toggles++;
    announce(node, ZV_TOGGLE, active(widget), 0);
}

static void picked(GtkDropDown *widget, GParamSpec *property, Node *node) {
    (void)property;
    const guint index = gtk_drop_down_get_selected(widget);
    if (node->host->writing || index == GTK_INVALID_LIST_POSITION) return;
    if (!waiting(node->host, ZV_CHANGE, node->stamp)) node->heard_index = node->selected_index;
    node->selected_index = index;
    announce(node, ZV_CHANGE, index, 0);
}

static void counted(GtkSpinButton *widget, Node *node) {
    if (!node->host->writing) {
        if (!waiting(node->host, ZV_CHANGE, node->stamp)) node->number.heard = node->number.amount;
        node->number.amount = gtk_spin_button_get_value(widget);
    }
    announce(node, ZV_CHANGE, 0, gtk_spin_button_get_value(widget));
}

/* GTK also finds a place for the divider when it has been given none. That is not news. */
static void divided(GtkPaned *widget, GParamSpec *property, Node *node) {
    (void)property;
    gboolean given;
    g_object_get(widget, "position-set", &given, NULL);
    const int position = gtk_paned_get_position(widget);
    if (!given || position < 0 || position == node->position) return;
    node->position = position;
    announce(node, ZV_CHANGE, (uint32_t)position, 0);
}

static void row_selected(GtkListBox *widget, GtkListBoxRow *row, Node *list) {
    (void)widget;
    const Node *item = row ? g_object_get_data(G_OBJECT(row), "zv-node") : NULL;
    const Node *before = lookup(list->host, list->chosen.ref);
    for (guint i = 0; i < list->children->len; ++i) {
        Node *child = g_ptr_array_index(list->children, i);
        child->selected = child == item;
    }
    list->chosen = item ? item->stamp : (Stamp){0};
    if (item) announce(item, ZV_CHANGE, 1, 0);
    else if (before) announce(before, ZV_CHANGE, 0, 0);
}

static void row_activated(GtkListBox *widget, GtkListBoxRow *row, Node *list) {
    (void)widget, (void)list;
    const Node *item = g_object_get_data(G_OBJECT(row), "zv-node");
    if (item) announce(item, ZV_ACTIVATE, 0, 0);
}

static int row_order(GtkListBoxRow *a, GtkListBoxRow *b, gpointer user) {
    (void)user;
    const Node *first = g_object_get_data(G_OBJECT(a), "zv-node"), *second = g_object_get_data(G_OBJECT(b), "zv-node");
    return !first || !second ? 0 : (first->order > second->order) - (first->order < second->order);
}

static void closed(Node *node) {
    if (!node->open) return;
    node->host->toggles++;
    if (!node->host->writing) node->open = false;
    announce(node, ZV_TOGGLE, 0, 0);
}

static void remember(Node *node, GtkWidget *before) {
    g_set_weak_pointer(&node->before, before);
}

static bool within(GtkWidget *widget, GtkWidget *outer) {
    return widget && (widget == outer || gtk_widget_is_ancestor(widget, outer));
}

/*
 * The keyboard goes back to where it was. GTK would try the anchor only, which
 * often cannot take it. It still names what had the keyboard a moment after
 * that was destroyed.
 */
static void give_back_focus(Node *node) {
    GtkWidget *widget = node->widget;
    GtkRoot *root = gtk_widget_get_root(widget);
    GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
    if (node->before && root && gtk_widget_get_root(node->before) == root &&
        (!focus || within(focus, widget) || gtk_widget_get_root(focus) != root))
        gtk_widget_grab_focus(node->before);
    remember(node, NULL);
}

static void popover_closed(GtkPopover *popover, Node *node) {
    (void)popover;
    give_back_focus(node);
    closed(node);
}

static bool is_root(const Node *node) {
    return same(node->host->root, node->stamp.ref);
}

/* The program ends with its main window, unless a handler has opened that again. */
static gboolean quit_turn(gpointer user) {
    ZvGtk *host = user;
    host->quit_source = 0;
    const Node *root = lookup(host, host->root);
    if (!root || root->kind != ZV_WINDOW || !root->open) stop(host);
    return G_SOURCE_REMOVE;
}

/* After the notices, so that the document has heard of it. */
static void quit_soon(ZvGtk *host) {
    if (!host->quit_source) host->quit_source = g_idle_add_full(G_PRIORITY_DEFAULT, quit_turn, host, NULL);
}

static gboolean window_closed(GtkWindow *window, Node *node) {
    closed(node);
    if (is_root(node) && node->host->loop) {
        quit_soon(node->host);
        return TRUE;
    }
    gtk_widget_set_visible(GTK_WIDGET(window), FALSE);
    return TRUE;
}

static uint32_t map_key(guint keyval) {
    switch (keyval) {
        case GDK_KEY_Return:
        case GDK_KEY_KP_Enter:
        case GDK_KEY_ISO_Enter: return ZV_KEY_ENTER;
        case GDK_KEY_Escape: return ZV_KEY_ESCAPE;
        case GDK_KEY_Tab:
        case GDK_KEY_KP_Tab:
        case GDK_KEY_ISO_Left_Tab: return ZV_KEY_TAB;
        case GDK_KEY_BackSpace: return ZV_KEY_BACKSPACE;
        case GDK_KEY_KP_Up:
        case GDK_KEY_Up: return ZV_KEY_UP;
        case GDK_KEY_KP_Down:
        case GDK_KEY_Down: return ZV_KEY_DOWN;
        case GDK_KEY_KP_Left:
        case GDK_KEY_Left: return ZV_KEY_LEFT;
        case GDK_KEY_KP_Right:
        case GDK_KEY_Right: return ZV_KEY_RIGHT;
        case GDK_KEY_KP_Delete:
        case GDK_KEY_Delete: return ZV_KEY_DELETE;
        case GDK_KEY_KP_Insert:
        case GDK_KEY_Insert: return ZV_KEY_INSERT;
        case GDK_KEY_KP_Home:
        case GDK_KEY_Home: return ZV_KEY_HOME;
        case GDK_KEY_KP_End:
        case GDK_KEY_End: return ZV_KEY_END;
        case GDK_KEY_KP_Page_Up:
        case GDK_KEY_Page_Up: return ZV_KEY_PAGE_UP;
        case GDK_KEY_KP_Page_Down:
        case GDK_KEY_Page_Down: return ZV_KEY_PAGE_DOWN;
        case GDK_KEY_Menu: return ZV_KEY_MENU;
        default: break;
    }
    if (keyval >= GDK_KEY_F1 && keyval <= GDK_KEY_F12) return ZV_KEY_F1 + (keyval - GDK_KEY_F1);
    const gunichar character = gdk_keyval_to_unicode(keyval);
    return character && !g_unichar_iscntrl(character) ? ZV_KEY_CHARACTER : ZV_KEY_OTHER;
}

static uint32_t map_modifiers(GdkModifierType state) {
    uint32_t mods = 0;
    if (state & GDK_SHIFT_MASK) mods |= ZV_MOD_SHIFT;
    if (state & GDK_CONTROL_MASK) mods |= ZV_MOD_CTRL;
    if (state & GDK_ALT_MASK) mods |= ZV_MOD_ALT;
    if (state & GDK_SUPER_MASK) mods |= ZV_MOD_SUPER;
    return mods;
}

/*
 * One controller to a window and to a popover, ahead of everything in it. An
 * open popover holds the keyboard, and its keys go no further up than itself. The document hears of
 * a key where the keyboard is and passes it up its own tree, and only then does
 * GTK act on it.
 */
static gboolean key_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode,
                            GdkModifierType state, ZvGtk *host) {
    (void)keycode;
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
    GtkRoot *root = gtk_widget_get_root(widget);
    GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
    /* The popover's own answers for what is in it. */
    GtkWidget *native = focus ? GTK_WIDGET(gtk_widget_get_native(focus)) : NULL;
    if (native != widget && GTK_IS_POPOVER(native) && g_object_get_data(G_OBJECT(native), "zv-node")) return FALSE;
    Node *node = node_of(host, focus);
    if (!node) node = node_of(host, widget);
    if (!node) node = lookup(host, host->root);
    if (!node || !node->widget || node->composing) return FALSE;
    host->keys++;
    const uint32_t key = map_key(keyval);
    return emit(node, (ZvInput){.kind = ZV_KEYDOWN, .key = key, .modifiers = map_modifiers(state),
                                .value = key == ZV_KEY_CHARACTER ? gdk_keyval_to_unicode(keyval) : 0}, NULL);
}

static GtkEventController *add_keys(ZvGtk *host, GtkWidget *widget) {
    GtkEventController *keys = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
    g_signal_connect(keys, "key-pressed", G_CALLBACK(key_pressed), host);
    gtk_widget_add_controller(widget, keys);
    return keys;
}

static void remove_keys(Node *node) {
    if (node->keys) gtk_widget_remove_controller(node->widget, node->keys);
    node->keys = NULL;
}

/* Widgets. */

static char *copy_payload(const ZvOp *op) {
    return op->bytes && op->len ? g_strndup((const char *)op->bytes, op->len) : g_strdup("");
}

/* The fewest decimals that show it as it is. */
static guint decimals(double value) {
    guint digits = 0;
    for (; digits < 6 && fabs(value - round(value)) > 1e-7; ++digits) value *= 10;
    return digits;
}

static void apply_number(Node *node) {
    GtkSpinButton *spin = GTK_SPIN_BUTTON(node->widget);
    const Number n = node->number;
    const int digits = (int)MAX(decimals(n.step), MAX(decimals(n.min), decimals(n.amount)));
    gtk_spin_button_set_digits(spin, (guint)digits);
    gtk_spin_button_set_increments(spin, n.step, n.step * 10);
    gtk_spin_button_set_range(spin, n.min, MAX(n.min, n.max));
    gtk_spin_button_set_value(spin, n.amount);
    /* Room for whatever it can hold. An end left open is no guide to that. */
    const double held[] = {n.amount, n.min > -G_MAXINT ? n.min : 0, n.max < G_MAXINT ? n.max : 0};
    int chars = 4;
    for (size_t i = 0; i < G_N_ELEMENTS(held); ++i) chars = MAX(chars, MIN(20, snprintf(NULL, 0, "%.*f", digits, held[i])));
    gtk_editable_set_width_chars(GTK_EDITABLE(spin), chars);
}

/* GTK measures a label in characters, so this is near, and never wider for plain text. */
static void apply_max_width(Node *node) {
    int chars = -1;
    if (node->max_width >= 0) {
        PangoFontMetrics *metrics = pango_context_get_metrics(gtk_widget_get_pango_context(node->widget), NULL, NULL);
        const int one = MAX(pango_font_metrics_get_approximate_char_width(metrics),
                            pango_font_metrics_get_approximate_digit_width(metrics));
        chars = (int)MAX(1, (gint64)node->max_width * PANGO_SCALE / MAX(1, one));
        pango_font_metrics_unref(metrics);
    }
    gtk_label_set_max_width_chars(GTK_LABEL(node->widget), chars);
}

/*
 * A scroll is as wide as what is in it, unless it says how narrow it can be
 * made. What then does not fit is out of sight. It is not for dragging into
 * view, so a finger on what is inside is left to that.
 */
static void apply_narrowest(Node *node) {
    GtkScrolledWindow *scroll = GTK_SCROLLED_WINDOW(node->widget);
    const bool given = node->min_width >= 0;
    gtk_scrolled_window_set_policy(scroll, given ? GTK_POLICY_EXTERNAL : GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
    gtk_scrolled_window_set_propagate_natural_width(scroll, given);
    gtk_scrolled_window_set_kinetic_scrolling(scroll, !given);
}

/* Its style, and so the size of its letters, is known by now. */
static void label_mapped(GtkWidget *label, Node *node) {
    (void)label;
    if (node->max_width >= 0) apply_max_width(node);
}

static void apply_icon(Node *node) {
    GtkIconTheme *theme = gtk_icon_theme_get_for_display(gtk_widget_get_display(node->widget));
    const bool words = node->icon_fallback && !(node->icon && gtk_icon_theme_has_icon(theme, node->icon));
    GtkCenterBox *box = GTK_CENTER_BOX(node->widget);
    GtkWidget *shown = gtk_center_box_get_center_widget(box);
    if (GTK_IS_LABEL(shown) != words)
        gtk_center_box_set_center_widget(box, shown = words ? gtk_label_new(NULL) : gtk_image_new());
    if (words) gtk_label_set_text(GTK_LABEL(shown), node->icon_fallback);
    else gtk_image_set_from_icon_name(GTK_IMAGE(shown), node->icon);
}

static void apply_choices(Node *node, const char *text) {
    char **choices = g_strsplit(text ? text : "", "\n", -1);
    GtkStringList *model = gtk_string_list_new((const char *const *)choices);
    gtk_drop_down_set_model(GTK_DROP_DOWN(node->widget), G_LIST_MODEL(model));
    g_object_unref(model);
    g_strfreev(choices);
    /* A pick still to be heard stands, by its place, unless there is no such place any more. */
    if (node->selected_index < g_list_model_get_n_items(gtk_drop_down_get_model(GTK_DROP_DOWN(node->widget)))
        || !waiting(node->host, ZV_CHANGE, node->stamp)) return;
    forget(node->host, ZV_CHANGE, node->stamp);
    node->selected_index = node->heard_index;
}

static void apply_choice(Node *node) {
    GtkDropDown *widget = GTK_DROP_DOWN(node->widget);
    GListModel *model = gtk_drop_down_get_model(widget);
    const guint count = model ? g_list_model_get_n_items(model) : 0;
    gtk_drop_down_set_selected(widget, node->selected_index < count ? node->selected_index : GTK_INVALID_LIST_POSITION);
}

static void join_group(GtkWidget *widget, GtkWidget *other) {
    if (GTK_IS_CHECK_BUTTON(widget))
        gtk_check_button_set_group(GTK_CHECK_BUTTON(widget), other ? GTK_CHECK_BUTTON(other) : NULL);
    else gtk_toggle_button_set_group(GTK_TOGGLE_BUTTON(widget), other ? GTK_TOGGLE_BUTTON(other) : NULL);
}

static void set_checked(GtkWidget *widget, bool checked) {
    if (GTK_IS_CHECK_BUTTON(widget)) gtk_check_button_set_active(GTK_CHECK_BUTTON(widget), checked);
    else if (GTK_IS_SWITCH(widget)) gtk_switch_set_active(GTK_SWITCH(widget), checked);
    else gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(widget), checked);
}

/* One that is on when it joins turns the others off, as the document has it too. */
static void apply_group(ZvGtk *host, Node *node, const char *name) {
    g_free(node->group);
    node->group = g_strdup(name);
    join_group(node->widget, NULL);
    if (!name) return;
    GtkWidget *member = NULL;
    for (size_t i = 0; i < host->len; ++i) {
        const Node *other = host->nodes[i];
        if (!other || other == node || other->kind != node->kind || g_strcmp0(other->group, name)) continue;
        member = other->widget;
        if (active(node->widget)) set_checked(member, false);
    }
    if (member) join_group(node->widget, member);
}

static bool valid_text(const ZvOp *op) {
    return op->bytes ? g_utf8_validate_len((const char *)op->bytes, op->len, NULL) : !op->len;
}

static bool create(ZvGtk *host, const ZvOp *op) {
    const size_t slot = op->target.slot;
    if (!op->attachment || !valid_text(op)) return false;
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
        /* An image, or words in its place. */
        case ZV_ICON:
            widget = g_object_new(GTK_TYPE_CENTER_BOX, "css-name", "icon", NULL);
            gtk_center_box_set_center_widget(GTK_CENTER_BOX(widget), gtk_image_new());
            break;
        case ZV_OVERLAY: widget = gtk_overlay_new(); break;
        case ZV_SPLIT:
            widget = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL);
            gtk_paned_set_shrink_start_child(GTK_PANED(widget), FALSE);
            gtk_paned_set_shrink_end_child(GTK_PANED(widget), FALSE);
            break;
        case ZV_POPOVER: widget = gtk_popover_new(); break;
        case ZV_HEADER: widget = gtk_header_bar_new(); break;
        case ZV_SWITCH:
            widget = gtk_switch_new();
            gtk_widget_set_valign(widget, GTK_ALIGN_CENTER);
            break;
        case ZV_SELECT: widget = gtk_drop_down_new_from_strings((const char *const[]){NULL}); break;
        case ZV_NUMBER: widget = gtk_spin_button_new(NULL, 1, 0); break;
        case ZV_SEARCH:
            widget = gtk_search_entry_new();
            gtk_search_entry_set_search_delay(GTK_SEARCH_ENTRY(widget), 0);
            break;
        case ZV_PROGRESS: widget = gtk_progress_bar_new(); break;
        case ZV_LINK: widget = g_object_new(GTK_TYPE_LINK_BUTTON, NULL); break;
        case ZV_GRID: widget = gtk_grid_new(); break;
        case ZV_LIST:
            widget = gtk_list_box_new();
            gtk_list_box_set_sort_func(GTK_LIST_BOX(widget), row_order, NULL, NULL);
            break;
        case ZV_LIST_ITEM: widget = gtk_list_box_row_new(); break;
        case ZV_WINDOW: widget = gtk_window_new(); break;
        default: return false;
    }
    host->len = MAX(host->len, slot + 1);
    Node *node = g_new0(Node, 1);
    *node = (Node){.host = host, .widget = widget, .kind = op->detail, .focusable = -1,
                   .stamp = {op->target, op->attachment}, .min_width = -1, .min_height = -1,
                   .max_bytes = -1, .max_width = -1, .width = -1, .height = -1, .position = -1, .columns = 1,
                   .number = {.min = -G_MAXINT, .max = G_MAXINT, .step = 1},
                   .focusable_default = widget && gtk_widget_get_focusable(widget)};
    host->nodes[slot] = node;
    if (!widget) {
        node->text = copy_payload(op);
        return true;
    }
    g_object_ref_sink(widget);
    g_object_set_data(G_OBJECT(widget), "zv-node", node);
    switch (op->detail) {
        case ZV_BUTTON: g_signal_connect(widget, "clicked", G_CALLBACK(clicked), node); break;
        case ZV_LINK:
            gtk_button_set_child(GTK_BUTTON(widget), NULL);
            g_signal_connect(widget, "activate-link", G_CALLBACK(link_clicked), node);
            break;
        case ZV_FIELD:
        case ZV_SEARCH:
            g_signal_connect(widget, "changed", G_CALLBACK(changed), node);
            g_signal_connect(gtk_editable_get_delegate(GTK_EDITABLE(widget)), "insert-text", G_CALLBACK(inserting), node);
            break;
        case ZV_NUMBER:
            apply_number(node);
            g_signal_connect(widget, "value-changed", G_CALLBACK(counted), node);
            break;
        case ZV_SWITCH: g_signal_connect(widget, "notify::active", G_CALLBACK(switched), node); break;
        case ZV_SELECT: g_signal_connect(widget, "notify::selected", G_CALLBACK(picked), node); break;
        case ZV_SPLIT: g_signal_connect(widget, "notify::position", G_CALLBACK(divided), node); break;
        case ZV_LABEL: g_signal_connect(widget, "map", G_CALLBACK(label_mapped), node); break;
        case ZV_LIST:
            node->children = g_ptr_array_new();
            g_signal_connect(widget, "row-selected", G_CALLBACK(row_selected), node);
            g_signal_connect(widget, "row-activated", G_CALLBACK(row_activated), node);
            break;
        case ZV_WINDOW:
            g_signal_connect(widget, "close-request", G_CALLBACK(window_closed), node);
            node->keys = add_keys(host, widget);
            finish_drops(widget);
            node->watch = g_new0(Watch, 1);
            node->watch->host = host;
            follow_root(node->watch, GTK_ROOT(widget));
            g_ptr_array_add(host->windows, node);
            break;
        case ZV_CHECKBOX:
        case ZV_TOGGLE_BUTTON: g_signal_connect(widget, "toggled", G_CALLBACK(toggled), node); break;
        case ZV_POPOVER:
            g_signal_connect(widget, "closed", G_CALLBACK(popover_closed), node);
            node->keys = add_keys(host, widget);
            break;
        /* The room it takes is its own affair, whatever the guest inside asks for. */
        case ZV_SURFACE:
            gtk_widget_set_hexpand(widget, FALSE);
            gtk_widget_set_vexpand(widget, FALSE);
            break;
        case ZV_HEADER:
            node->header = g_new0(Header, 1);
            node->children = g_ptr_array_new();
            for (int i = 0; i < REGIONS; ++i)
                node->header->box[i] = g_object_ref_sink(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6));
            gtk_header_bar_pack_start(GTK_HEADER_BAR(widget), node->header->box[REGION_START]);
            gtk_header_bar_pack_end(GTK_HEADER_BAR(widget), node->header->box[REGION_END]);
            break;
    }
    if (GTK_IS_EDITABLE(widget)) {
        GtkEditable *inner = gtk_editable_get_delegate(GTK_EDITABLE(widget));
        if (op->detail == ZV_NUMBER) g_signal_connect_after(inner, "activate", G_CALLBACK(number_entered), node);
        else g_signal_connect(widget, "activate", G_CALLBACK(activated), node);
        g_signal_connect(inner, "preedit-changed", G_CALLBACK(composing), node);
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
    /* A label takes the keyboard while its words can be selected. */
    else if (node->focusable == -1)
        gtk_widget_set_focusable(widget, node->kind == ZV_LABEL ? gtk_label_get_selectable(GTK_LABEL(widget))
                                                                : node->focusable_default);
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

static void lay_out_header(const Node *node) {
    const Header *header = node->header;
    GtkWidget *last[REGIONS] = {0};
    for (guint i = 0; i < node->children->len; ++i) {
        const Node *child = g_ptr_array_index(node->children, i);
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

/* Opens once the window it belongs to is ready for it, and follows the document after that. */
static void show_floating(Node *node) {
    if (node->kind == ZV_POPOVER) {
        if (!node->open) gtk_popover_popdown(GTK_POPOVER(node->widget));
        else if (node->ready && !gtk_widget_get_mapped(node->widget)) {
            GtkRoot *root = gtk_widget_get_root(node->widget);
            GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
            remember(node, within(focus, node->widget) ? NULL : focus);
            gtk_popover_popup(GTK_POPOVER(node->widget));
        }
    } else if (node->open && node->ready && is_root(node)) {
        GtkWindow *window = GTK_WINDOW(node->widget), *own = node->host->window;
        if (own && !gtk_window_get_title(window)) gtk_window_set_title(window, gtk_window_get_title(own));
        if (own && node->width < 0 && node->height < 0) {
            int width, height;
            gtk_window_get_default_size(own, &width, &height);
            gtk_window_set_default_size(window, width, height);
        }
        gtk_window_present(window);
    } else if (node->open && node->ready) {
        GtkRoot *owner = gtk_widget_get_root(node->anchor);
        gtk_window_set_transient_for(GTK_WINDOW(node->widget), GTK_IS_WINDOW(owner) ? GTK_WINDOW(owner) : NULL);
        gtk_window_present(GTK_WINDOW(node->widget));
    } else {
        gtk_widget_set_visible(node->widget, FALSE);
        if (node->ready && is_root(node) && node->host->loop) quit_soon(node->host);
    }
}

/* The root, where that is a window, or else the host's own. */
static void show_main(ZvGtk *host) {
    Node *root = lookup(host, host->root);
    if (!host->presented) return;
    if (root && root->kind == ZV_WINDOW) {
        if (host->window) gtk_widget_set_visible(GTK_WIDGET(host->window), FALSE);
        root->ready = true;
        show_floating(root);
    } else if (host->window) gtk_window_present(host->window);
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
    if (node->open) show_floating(node);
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
    if (node->kind == ZV_WINDOW) gtk_widget_set_visible(node->widget, FALSE);
}

/*
 * GTK decides how a window is framed when it makes its surface, and complains
 * if asked to change that later. One title bar for another is no change.
 */
static void set_titlebar(GtkWindow *window, GtkWidget *bar) {
    GtkWidget *widget = GTK_WIDGET(window);
    if (!bar == !gtk_window_get_titlebar(window)) {
        gtk_window_set_titlebar(window, bar);
        return;
    }
    const bool shown = gtk_widget_get_mapped(widget) && !gtk_widget_in_destruction(widget);
    if (gtk_widget_get_realized(widget)) gtk_widget_unrealize(widget);
    gtk_window_set_titlebar(window, bar);
    if (shown) gtk_widget_map(widget);
}

/* Takes a widget out of any container it can be in, the document's or an embedder's. */
static void unparent(GtkWidget *widget) {
    GtkWidget *parent = gtk_widget_get_parent(widget);
    if (!parent) return;
    GtkWidget *outer = gtk_widget_get_parent(parent);
    if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), widget);
    else if (GTK_IS_BUTTON(parent)) gtk_button_set_child(GTK_BUTTON(parent), NULL);
    else if (GTK_IS_LIST_BOX(parent)) gtk_list_box_remove(GTK_LIST_BOX(parent), widget);
    else if (GTK_IS_LIST_BOX_ROW(parent)) gtk_list_box_row_set_child(GTK_LIST_BOX_ROW(parent), NULL);
    else if (GTK_IS_GRID(parent)) gtk_grid_remove(GTK_GRID(parent), widget);
    else if (GTK_IS_WINDOW(parent)) {
        if (gtk_window_get_titlebar(GTK_WINDOW(parent)) == widget) set_titlebar(GTK_WINDOW(parent), NULL);
        else gtk_window_set_child(GTK_WINDOW(parent), NULL);
    } else if (GTK_IS_OVERLAY(parent)) {
        if (gtk_overlay_get_child(GTK_OVERLAY(parent)) == widget) gtk_overlay_set_child(GTK_OVERLAY(parent), NULL);
        else gtk_overlay_remove_overlay(GTK_OVERLAY(parent), widget);
    } else if (GTK_IS_PANED(parent)) {
        /* What had the keyboard may be gone from here already and still be named; a split looks for it inside itself. */
        GtkRoot *root = gtk_widget_get_root(parent);
        GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
        if (focus && gtk_widget_get_root(focus) != root) gtk_root_set_focus(root, NULL);
        if (gtk_paned_get_start_child(GTK_PANED(parent)) == widget) gtk_paned_set_start_child(GTK_PANED(parent), NULL);
        else gtk_paned_set_end_child(GTK_PANED(parent), NULL);
    } else if (GTK_IS_SCROLLED_WINDOW(parent)) gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(parent), NULL);
    else if (GTK_IS_VIEWPORT(parent) && GTK_IS_SCROLLED_WINDOW(outer))
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(outer), NULL);
    else if (GTK_IS_POPOVER(outer) && gtk_popover_get_child(GTK_POPOVER(outer)) == widget)
        gtk_popover_set_child(GTK_POPOVER(outer), NULL);
    else gtk_widget_unparent(widget);
}

/* How the lines of a label stand. A caption is in the middle, however wide its button, unless it says otherwise. */
static void apply_lines(const Node *node, bool caption) {
    if (!GTK_IS_LABEL(node->widget)) return;
    const uint32_t side = node->justify_given ? node->justify : caption ? ZV_ALIGN_CENTER : ZV_ALIGN_FILL;
    GtkLabel *label = GTK_LABEL(node->widget);
    gtk_label_set_xalign(label, side == ZV_ALIGN_END ? 1 : side == ZV_ALIGN_CENTER ? 0.5f : 0);
    gtk_label_set_justify(label, side == ZV_ALIGN_END      ? GTK_JUSTIFY_RIGHT
                                 : side == ZV_ALIGN_CENTER ? GTK_JUSTIFY_CENTER
                                                           : GTK_JUSTIFY_LEFT);
}

static void untidy(ZvGtk *host, Node *node) {
    if (!g_ptr_array_find(host->untidy, node, NULL)) g_ptr_array_add(host->untidy, node);
}

/* Once for a batch, however many of the children moved. */
static void tidy(Node *node) {
    if (floats(node)) {
        if (is_root(node)) show_main(node->host);
        else show_floating(node);
        return;
    }
    if (node->kind == ZV_LIST) {
        for (guint i = 0; i < node->children->len; ++i) ((Node *)g_ptr_array_index(node->children, i))->order = i;
        gtk_list_box_invalidate_sort(GTK_LIST_BOX(node->widget));
        return;
    }
    GtkLayoutManager *layout = gtk_widget_get_layout_manager(node->widget);
    guint at = 0;
    for (GtkWidget *child = gtk_widget_get_first_child(node->widget); child; child = gtk_widget_get_next_sibling(child)) {
        if (GTK_IS_NATIVE(child)) continue;
        GtkGridLayoutChild *cell = GTK_GRID_LAYOUT_CHILD(gtk_layout_manager_get_layout_child(layout, child));
        gtk_grid_layout_child_set_column(cell, (int)(at % node->columns));
        gtk_grid_layout_child_set_row(cell, (int)(at / node->columns));
        at++;
    }
}

/* Something stands in the title bar until the batch is over, so that the next header there finds the window as it was. */
static void leave_title(Node *node) {
    GtkWidget *parent = gtk_widget_get_parent(node->widget);
    if (GTK_IS_WINDOW(parent) && !gtk_widget_in_destruction(parent)) {
        GtkWidget *gap = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
        gtk_window_set_titlebar(GTK_WINDOW(parent), gap);
        g_object_set_data(G_OBJECT(parent), "zv-gap", gap);
        g_ptr_array_add(node->host->gaps, g_object_ref(parent));
    } else unparent(node->widget);
}

static bool title_free(GtkWindow *window) {
    GtkWidget *bar = gtk_window_get_titlebar(window);
    return !bar || bar == g_object_get_data(G_OBJECT(window), "zv-gap");
}

static void close_gaps(ZvGtk *host) {
    for (guint i = 0; i < host->gaps->len; ++i) {
        GtkWindow *window = g_ptr_array_index(host->gaps, i);
        if (title_free(window)) set_titlebar(window, NULL);
        g_object_set_data(G_OBJECT(window), "zv-gap", NULL);
    }
    g_ptr_array_set_size(host->gaps, 0);
}

static void detach(ZvGtk *host, Node *node) {
    Node *parent = lookup(host, node->parent);
    node->parent = (ZvRef){0};
    GtkWidget *widget = node->widget;
    if (!widget) return;
    if (floats(node)) {
        GtkWidget *anchor = node->anchor;
        if (!anchor) return;
        g_signal_handlers_disconnect_by_func(anchor, anchor_mapped, node);
        g_signal_handlers_disconnect_by_func(anchor, anchor_unmapped, node);
        anchor_unmapped(anchor, node);
        if (node->kind == ZV_POPOVER) {
            give_back_focus(node);
            gtk_widget_unparent(widget);
        } else gtk_window_set_transient_for(GTK_WINDOW(widget), NULL);
        g_clear_object(&node->anchor);
        return;
    }
    if (node->kind == ZV_HEADER && parent && parent->kind == ZV_WINDOW) leave_title(node);
    else unparent(widget);
    if (!parent) return;
    switch (parent->kind) {
        case ZV_HEADING: gtk_widget_remove_css_class(widget, "title-3"); break;
        case ZV_OVERLAY: measure_overlay(parent->widget); break;
        case ZV_HEADER:
            g_ptr_array_remove(parent->children, node);
            title_header(parent);
            break;
        case ZV_LIST: g_ptr_array_remove(parent->children, node); break;
        case ZV_GRID: untidy(host, parent); break;
        case ZV_LINK:
        case ZV_BUTTON:
        case ZV_TOGGLE_BUTTON:
            apply_lines(node, false);
            apply_label(parent);
            break;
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
        case ZV_GRID:
            if (gtk_widget_get_parent(child) != into) detach(host, node);
            gtk_widget_insert_after(child, into, sibling);
            untidy(host, parent);
            return true;
        case ZV_LIST: {
            GPtrArray *children = parent->children;
            if (node->kind != ZV_LIST_ITEM) return false;
            if (same(node->parent, parent->stamp.ref)) g_ptr_array_remove(children, node);
            else detach(host, node);
            guint at = 0;
            if (after && !g_ptr_array_find(children, after, &at)) return false;
            g_ptr_array_insert(children, after ? (gint)at + 1 : 0, node);
            untidy(host, parent);
            if (gtk_widget_get_parent(child) == into) return true;
            gtk_list_box_append(GTK_LIST_BOX(into), child);
            if (node->selected) gtk_list_box_select_row(GTK_LIST_BOX(into), GTK_LIST_BOX_ROW(child));
            return true;
        }
        case ZV_LIST_ITEM: {
            GtkWidget *current = gtk_list_box_row_get_child(GTK_LIST_BOX_ROW(into));
            if (sibling || (current && current != child)) return false;
            if (current == child) return true;
            detach(host, node);
            gtk_list_box_row_set_child(GTK_LIST_BOX_ROW(into), child);
            return true;
        }
        case ZV_WINDOW: {
            if (node->kind == ZV_HEADER) {
                if (gtk_window_get_titlebar(GTK_WINDOW(into)) == child) return true;
                if (!title_free(GTK_WINDOW(into))) return false;
                detach(host, node);
                set_titlebar(GTK_WINDOW(into), child);
                return true;
            }
            GtkWidget *current = gtk_window_get_child(GTK_WINDOW(into));
            if ((after && after->kind != ZV_HEADER) || (current && current != child)) return false;
            if (current == child) return true;
            detach(host, node);
            gtk_window_set_child(GTK_WINDOW(into), child);
            return true;
        }
        case ZV_LINK:
        case ZV_BUTTON:
        case ZV_TOGGLE_BUTTON: {
            GtkWidget *current = gtk_button_get_child(GTK_BUTTON(into));
            if (sibling || (current && current != child)) return false;
            if (current == child) return true;
            detach(host, node);
            gtk_button_set_child(GTK_BUTTON(into), child);
            apply_lines(node, true);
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
            GPtrArray *children = parent->children;
            if (same(node->parent, parent->stamp.ref)) g_ptr_array_remove(children, node);
            else detach(host, node);
            guint at = 0;
            if (after && !g_ptr_array_find(children, after, &at)) return false;
            g_ptr_array_insert(children, after ? (gint)at + 1 : 0, node);
            lay_out_header(parent);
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
    if (floats(node)) {
        if (after || floats(parent)) return false;
        if (node->anchor == parent->widget) return true;
        detach(host, node);
        node->anchor = g_object_ref(parent->widget);
        if (node->kind == ZV_POPOVER) gtk_widget_set_parent(node->widget, parent->widget);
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
    node->focusable_default = gtk_widget_get_focusable(widget);
    gtk_widget_set_hexpand(widget, TRUE);
    gtk_widget_set_vexpand(widget, TRUE);
    gtk_box_append(GTK_BOX(node->widget), widget);
    if (node->label) apply_label(node);
    if (node->focusable != -1) apply_focusable(node);
    return true;
}

static void unmount(ZvGtk *host, Node *node) {
    if (!same(host->root, node->stamp.ref)) return;
    if (node->kind == ZV_WINDOW) {
        host->root = (ZvRef){0};
        node->ready = false;
        gtk_widget_set_visible(node->widget, FALSE);
        return;
    }
    g_signal_handlers_disconnect_by_func(node->widget, root_changed, host);
    host->root = (ZvRef){0};
    remove_keys(node);
    follow_root(&host->watch, NULL);
}

static void release(ZvGtk *host, Node *node) {
    if (node->widget) {
        unmount(host, node);
        g_signal_handlers_disconnect_by_data(node->widget, node);
        if (GTK_IS_EDITABLE(node->widget))
            g_signal_handlers_disconnect_by_data(gtk_editable_get_delegate(GTK_EDITABLE(node->widget)), node);
        remove_keys(node);
        drop_motion(node);
        remove_controller(node, &node->drag);
        remove_controller(node, &node->drop);
        g_object_set_data(G_OBJECT(node->widget), "zv-node", NULL);
    }
    detach(host, node);
    remember(node, NULL);
    drop_guest(node);
    if (node->header) {
        for (int i = 0; i < REGIONS; ++i) g_object_unref(node->header->box[i]);
        g_free(node->header);
    }
    if (node->children) g_ptr_array_unref(node->children);
    if (node->watch) {
        follow_root(node->watch, NULL);
        g_free(node->watch);
        g_ptr_array_remove(host->windows, node);
        gtk_window_destroy(GTK_WINDOW(node->widget));
    }
    g_ptr_array_remove(host->untidy, node);
    host->nodes[node->stamp.ref.slot] = NULL;
    g_clear_object(&node->widget);
    g_strfreev(node->classes);
    g_free(node->text);
    g_free(node->label);
    g_free(node->group);
    g_free(node->icon);
    g_free(node->icon_fallback);
    g_free(node->drag_text);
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

static void apply_justify(ZvGtk *host, Node *node, bool given, uint32_t value) {
    node->justify = value;
    node->justify_given = given;
    Node *parent = lookup(host, node->parent);
    if (parent && parent->kind == ZV_HEADER) {
        lay_out_header(parent);
        title_header(parent);
    }
    gtk_widget_set_halign(node->widget, alignment(value));
    const uint32_t kind = parent ? parent->kind : 0;
    apply_lines(node, kind == ZV_BUTTON || kind == ZV_TOGGLE_BUTTON || kind == ZV_LINK);
}

/* The document never sends anything else, but it is not the only thing that could. */
static bool valid_attribute(const ZvOp *op) {
    const uint32_t value = op->value;
    if (op->present > 1) return false;
    if (!op->present) return op->detail >= ZV_ATTR_VALUE && op->detail <= ZV_ATTR_DRAGGABLE;
    switch (op->detail) {
        case ZV_ATTR_VALUE: case ZV_ATTR_DRAGGABLE: return valid_text(op) && op->len <= ZV_FIELD_MAX_BYTES;
        case ZV_ATTR_CLASS: case ZV_ATTR_TOOLTIP: case ZV_ATTR_A11Y_LABEL: case ZV_ATTR_PLACEHOLDER:
        case ZV_ATTR_SURFACE_KIND: case ZV_ATTR_NAME: case ZV_ATTR_GROUP: case ZV_ATTR_CHOICES:
        case ZV_ATTR_URI: case ZV_ATTR_ICON_FALLBACK: case ZV_ATTR_TITLE: return valid_text(op);
        case ZV_ATTR_CHECKED: case ZV_ATTR_DISABLED: case ZV_ATTR_HIDDEN: case ZV_ATTR_GROW:
        case ZV_ATTR_OPEN: case ZV_ATTR_FOCUSABLE: case ZV_ATTR_SELECTABLE: case ZV_ATTR_SELECTED:
        case ZV_ATTR_EQUAL: case ZV_ATTR_PASSTHROUGH: return value <= 1;
        case ZV_ATTR_ALIGN: case ZV_ATTR_JUSTIFY: return value <= ZV_ALIGN_END;
        case ZV_ATTR_WRAP: return value <= ZV_WRAP_WORD_CHAR;
        case ZV_ATTR_ELLIPSIZE: return value <= ZV_ELLIPSIZE_END;
        case ZV_ATTR_CURSOR: return value <= ZV_CURSOR_ROW_RESIZE;
        case ZV_ATTR_AMOUNT: case ZV_ATTR_MIN: case ZV_ATTR_MAX: case ZV_ATTR_FRACTION: return isfinite(op->real);
        case ZV_ATTR_STEP: return isfinite(op->real) && op->real > 0;
        case ZV_ATTR_COLUMNS: return value && value <= G_MAXINT;
        case ZV_ATTR_GAP: case ZV_ATTR_MIN_WIDTH: case ZV_ATTR_MIN_HEIGHT: case ZV_ATTR_SELECTED_INDEX:
        case ZV_ATTR_MAX_BYTES: case ZV_ATTR_MAX_WIDTH: case ZV_ATTR_MAX_HEIGHT: case ZV_ATTR_POSITION:
        case ZV_ATTR_ANCHOR_X: case ZV_ATTR_ANCHOR_Y: case ZV_ATTR_ANCHOR_W: case ZV_ATTR_ANCHOR_H:
        case ZV_ATTR_WIDTH: case ZV_ATTR_HEIGHT: return value <= G_MAXINT;
        default: return false;
    }
}

static const char *const cursors[] = {
    [ZV_CURSOR_DEFAULT] = NULL,         [ZV_CURSOR_NONE] = "none",
    [ZV_CURSOR_POINTER] = "pointer",    [ZV_CURSOR_TEXT] = "text",
    [ZV_CURSOR_CROSSHAIR] = "crosshair", [ZV_CURSOR_GRAB] = "grab",
    [ZV_CURSOR_GRABBING] = "grabbing",  [ZV_CURSOR_WAIT] = "wait",
    [ZV_CURSOR_NOT_ALLOWED] = "not-allowed", [ZV_CURSOR_COL_RESIZE] = "col-resize",
    [ZV_CURSOR_ROW_RESIZE] = "row-resize",
};

static bool apply_number_attribute(Node *node, const ZvOp *op) {
    if (node->kind != ZV_NUMBER) return false;
    Number *n = &node->number;
    switch (op->detail) {
        case ZV_ATTR_AMOUNT:
            n->amount = op->present ? op->real : 0;
            forget(node->host, ZV_CHANGE, node->stamp);
            break;
        case ZV_ATTR_MIN: n->min = op->present ? op->real : -G_MAXINT; break;
        case ZV_ATTR_MAX: n->max = op->present ? op->real : G_MAXINT; break;
        default: n->step = op->present ? op->real : 1; break;
    }
    apply_number(node);
    return true;
}

static bool apply_anchor(Node *node, const ZvOp *op, int number) {
    if (node->kind != ZV_POPOVER) return false;
    GdkRectangle *rect = &node->anchor_rect;
    int *const parts[] = {&rect->x, &rect->y, &rect->width, &rect->height};
    const uint32_t part = op->detail - ZV_ATTR_ANCHOR_X;
    *parts[part] = number;
    if (op->present) node->anchor_given |= 1u << part;
    else node->anchor_given &= ~(1u << part);
    const GdkRectangle at = {rect->x, rect->y, MAX(1, rect->width), MAX(1, rect->height)};
    gtk_popover_set_pointing_to(GTK_POPOVER(node->widget), node->anchor_given ? &at : NULL);
    /* One at a bare point is a menu for that point and starts right there. An arrow is for pointing at a thing. */
    gtk_popover_set_has_arrow(GTK_POPOVER(node->widget), !node->anchor_given || rect->width || rect->height);
    return true;
}

static bool apply_selected(ZvGtk *host, Node *node, bool selected) {
    if (node->kind != ZV_LIST_ITEM) return false;
    node->selected = selected;
    const Node *list = lookup(host, node->parent);
    if (!list) return true;
    GtkListBox *box = GTK_LIST_BOX(list->widget);
    GtkListBoxRow *row = GTK_LIST_BOX_ROW(node->widget);
    /* That this one is not chosen says nothing of another the user has just picked. */
    if (!selected && !gtk_list_box_row_is_selected(row)) {
        forget(host, ZV_CHANGE, node->stamp);
        return true;
    }
    for (guint i = 0; i < list->children->len; ++i)
        forget(host, ZV_CHANGE, ((const Node *)g_ptr_array_index(list->children, i))->stamp);
    if (selected) gtk_list_box_select_row(box, row);
    else if (gtk_list_box_row_is_selected(row)) gtk_list_box_unselect_row(box, row);
    return true;
}

/* `text` is null, and the operation's value zero, for an attribute taken away. */
static bool apply_attribute(ZvGtk *host, Node *node, const ZvOp *op, char *text) {
    GtkWidget *widget = node->widget;
    const uint32_t number = op->present ? op->value : 0;
    if (!widget || !valid_attribute(op)) return false;
    switch (op->detail) {
        case ZV_ATTR_VALUE:
            if (!is_text(node)) return false;
            value(GTK_EDITABLE(widget), text ? text : "");
            break;
        case ZV_ATTR_CHECKED:
            if (node->kind != ZV_CHECKBOX && node->kind != ZV_TOGGLE_BUTTON && node->kind != ZV_SWITCH) return false;
            forget(host, ZV_TOGGLE, node->stamp);
            set_checked(widget, number != 0);
            break;
        case ZV_ATTR_DISABLED: gtk_widget_set_sensitive(widget, !number); break;
        case ZV_ATTR_CLASS:
            apply_classes(node, text);
            if (node->max_width >= 0) apply_max_width(node);
            break;
        case ZV_ATTR_HIDDEN:
            if (floats(node)) return false;
            gtk_widget_set_visible(widget, !number);
            break;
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
            } else if (node->kind == ZV_GRID) {
                gtk_grid_set_row_spacing(GTK_GRID(widget), number);
                gtk_grid_set_column_spacing(GTK_GRID(widget), number);
            } else if (GTK_IS_BOX(widget)) {
                gtk_box_set_spacing(GTK_BOX(widget), (int)number);
            } else return false;
            break;
        case ZV_ATTR_ALIGN:
            /* A switch pulled tall is not one. */
            gtk_widget_set_valign(widget, !op->present && node->kind == ZV_SWITCH ? GTK_ALIGN_CENTER : alignment(number));
            break;
        case ZV_ATTR_JUSTIFY: apply_justify(host, node, op->present != 0, number); break;
        case ZV_ATTR_GROW:
            node->grow = number != 0;
            node->grow_given = op->present != 0;
            apply_grow(host, node);
            break;
        case ZV_ATTR_MIN_WIDTH:
        case ZV_ATTR_MIN_HEIGHT:
            *(op->detail == ZV_ATTR_MIN_WIDTH ? &node->min_width : &node->min_height) = op->present ? (int)number : -1;
            gtk_widget_set_size_request(widget, node->min_width, node->min_height);
            if (node->kind == ZV_SCROLL && op->detail == ZV_ATTR_MIN_WIDTH) apply_narrowest(node);
            break;
        case ZV_ATTR_PLACEHOLDER:
            if (node->kind == ZV_SEARCH) gtk_search_entry_set_placeholder_text(GTK_SEARCH_ENTRY(widget), text);
            else if (node->kind == ZV_FIELD) gtk_entry_set_placeholder_text(GTK_ENTRY(widget), text);
            else return false;
            break;
        case ZV_ATTR_OPEN:
            if (!floats(node)) return false;
            node->open_given = op->present != 0;
            node->open = op->present ? number != 0 : node->kind == ZV_WINDOW && is_root(node);
            /* The document has since said, so an earlier closing is no longer news. */
            forget(host, ZV_TOGGLE, node->stamp);
            /*
             * It opens at the size of what is in it, and the keyboard goes to the first thing there that takes
             * it. So the rest of the batch comes first. Some window systems take down a popup that grows.
             */
            if (node->open && (node->kind == ZV_POPOVER || is_root(node))) untidy(host, node);
            else show_floating(node);
            break;
        case ZV_ATTR_FOCUSABLE:
            node->focusable = op->present ? number != 0 : -1;
            apply_focusable(node);
            break;
        case ZV_ATTR_SELECTABLE:
            if (!GTK_IS_LABEL(widget)) return false;
            gtk_label_set_selectable(GTK_LABEL(widget), number != 0);
            if (node->focusable != -1) apply_focusable(node);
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
            g_free(node->icon);
            node->icon = g_strdup(text);
            apply_icon(node);
            break;
        case ZV_ATTR_ICON_FALLBACK:
            if (node->kind != ZV_ICON) return false;
            g_free(node->icon_fallback);
            node->icon_fallback = g_strdup(text);
            apply_icon(node);
            break;
        case ZV_ATTR_GROUP:
            if (node->kind != ZV_CHECKBOX && node->kind != ZV_TOGGLE_BUTTON) return false;
            apply_group(host, node, text);
            break;
        case ZV_ATTR_SELECTED: return apply_selected(host, node, number != 0);
        case ZV_ATTR_CHOICES:
        case ZV_ATTR_SELECTED_INDEX:
            if (node->kind != ZV_SELECT) return false;
            if (op->detail == ZV_ATTR_CHOICES) apply_choices(node, text);
            else {
                forget(host, ZV_CHANGE, node->stamp);
                node->selected_index = number;
            }
            apply_choice(node);
            break;
        case ZV_ATTR_AMOUNT:
        case ZV_ATTR_MIN:
        case ZV_ATTR_MAX:
        case ZV_ATTR_STEP: return apply_number_attribute(node, op);
        case ZV_ATTR_FRACTION:
            if (node->kind != ZV_PROGRESS) return false;
            gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(widget), op->present ? CLAMP(op->real, 0, 1) : 0);
            break;
        case ZV_ATTR_MAX_BYTES:
            if (!is_text(node)) return false;
            node->max_bytes = op->present ? (gint64)number : -1;
            break;
        case ZV_ATTR_MAX_WIDTH:
            if (node->kind != ZV_LABEL) return false;
            node->max_width = op->present ? (int)number : -1;
            apply_max_width(node);
            break;
        case ZV_ATTR_MAX_HEIGHT:
            if (node->kind != ZV_SCROLL) return false;
            gtk_scrolled_window_set_propagate_natural_height(GTK_SCROLLED_WINDOW(widget), op->present != 0);
            gtk_scrolled_window_set_max_content_height(GTK_SCROLLED_WINDOW(widget), op->present ? (int)number : -1);
            break;
        case ZV_ATTR_POSITION:
            if (node->kind != ZV_SPLIT) return false;
            forget(host, ZV_CHANGE, node->stamp);
            node->position = op->present ? (int)number : -1;
            gtk_paned_set_position(GTK_PANED(widget), node->position);
            break;
        case ZV_ATTR_COLUMNS:
            if (node->kind != ZV_GRID) return false;
            node->columns = op->present ? number : 1;
            untidy(host, node);
            break;
        case ZV_ATTR_EQUAL:
            if (node->kind == ZV_GRID) gtk_grid_set_column_homogeneous(GTK_GRID(widget), number != 0);
            else if (node->kind == ZV_COLUMN || node->kind == ZV_ROW) gtk_box_set_homogeneous(GTK_BOX(widget), number != 0);
            else return false;
            break;
        case ZV_ATTR_URI:
            if (node->kind != ZV_LINK) return false;
            gtk_link_button_set_uri(GTK_LINK_BUTTON(widget), text ? text : "");
            break;
        case ZV_ATTR_CURSOR:
            gtk_widget_set_cursor_from_name(widget, cursors[number]);
            break;
        case ZV_ATTR_PASSTHROUGH: gtk_widget_set_can_target(widget, !number); break;
        case ZV_ATTR_DRAGGABLE:
            if (floats(node)) return false;
            apply_draggable(node, text);
            break;
        case ZV_ATTR_ANCHOR_X:
        case ZV_ATTR_ANCHOR_Y:
        case ZV_ATTR_ANCHOR_W:
        case ZV_ATTR_ANCHOR_H: return apply_anchor(node, op, (int)number);
        case ZV_ATTR_TITLE:
            if (node->kind != ZV_WINDOW) return false;
            gtk_window_set_title(GTK_WINDOW(widget), text);
            break;
        case ZV_ATTR_WIDTH:
        case ZV_ATTR_HEIGHT:
            if (node->kind != ZV_WINDOW) return false;
            *(op->detail == ZV_ATTR_WIDTH ? &node->width : &node->height) = op->present ? (int)number : -1;
            gtk_window_set_default_size(GTK_WINDOW(widget), node->width, node->height);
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
            if (GTK_IS_EDITABLE(widget))
                gtk_text_grab_focus_without_selecting(GTK_TEXT(gtk_editable_get_delegate(GTK_EDITABLE(widget))));
            else if (node->kind == ZV_WINDOW) show_floating(node);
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

/*
 * What the user did to an element before it was taken out is not heard any
 * more once it is back, so the widget goes back to what the document has.
 */
static void undo_unheard(Node *node) {
    ZvGtk *host = node->host;
    const uint32_t kind = node->kind == ZV_SWITCH ? ZV_TOGGLE : ZV_CHANGE;
    if (!waiting(host, kind, node->stamp)) return;
    if (node->kind == ZV_SELECT) {
        node->selected_index = node->heard_index;
        apply_choice(node);
    } else if (node->kind == ZV_NUMBER) {
        node->number.amount = node->number.heard;
        apply_number(node);
    } else if (node->kind == ZV_SWITCH) {
        /* The first of them says what it was not before. */
        for (guint i = 0; i < host->notices->len; ++i) {
            const Notice *notice = &g_array_index(host->notices, Notice, i);
            if (notice->kind != ZV_TOGGLE || !same(notice->target.ref, node->stamp.ref)) continue;
            set_checked(node->widget, !notice->value);
            break;
        }
    } else return;
    forget(host, kind, node->stamp);
}

static bool mount(ZvGtk *host, Node *node) {
    if (lookup(host, host->root) || !node->widget || node->kind == ZV_POPOVER || gtk_widget_get_parent(node->widget)) return false;
    if (node->kind == ZV_WINDOW) {
        if (node->anchor) return false;
        host->root = node->stamp.ref;
        if (!node->open_given) node->open = true;
        untidy(host, node);
        return true;
    }
    if (host->window) {
        if (gtk_window_get_child(host->window)) return false;
        gtk_window_set_child(host->window, node->widget);
    }
    host->root = node->stamp.ref;
    /* The one before may have been a window itself. */
    if (host->window && !gtk_widget_get_visible(GTK_WIDGET(host->window))) show_main(host);
    apply_grow(host, node);
    g_signal_connect(node->widget, "notify::root", G_CALLBACK(root_changed), host);
    if (!host->window) {
        node->keys = add_keys(host, node->widget);
        finish_drops(node->widget);
    }
    follow_root(&host->watch, gtk_widget_get_root(node->widget));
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
            if ((node->kind != ZV_TEXT_NODE && node->kind != ZV_LABEL) || !valid_text(op)) return false;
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
            char *text = op->present ? copy_payload(op) : NULL;
            const bool done = apply_attribute(host, node, op, text);
            g_free(text);
            return done;
        }
        case ZV_LISTEN: return listen_for(node, op->detail, op->value);
        case ZV_PERFORM: return perform(node, op->detail);
        case ZV_REMOVE:
            unmount(host, node);
            detach(host, node);
            return true;
        case ZV_DESTROY: release(host, node); return true;
        case ZV_ATTACHMENT:
            if (!op->attachment) return false;
            undo_unheard(node);
            node->stamp.attachment = op->attachment;
            return true;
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
    close_gaps(host);
    for (guint i = 0; i < host->untidy->len; ++i) tidy(g_ptr_array_index(host->untidy, i));
    g_ptr_array_set_size(host->untidy, 0);
    host->writing = false;
    follow_focus(&host->watch);
    for (guint i = 0; i < host->windows->len; ++i) follow_focus(((const Node *)g_ptr_array_index(host->windows, i))->watch);
    return 0;
}

void zv_gtk_free(ZvGtk *host) {
    host->stopped = true;
    /* Letting go of the window can queue one last blur. */
    follow_root(&host->watch, NULL);
    g_clear_handle_id(&host->notice_source, g_source_remove);
    g_clear_handle_id(&host->quit_source, g_source_remove);
    host->presented = false;
    host->writing = true;
    if (host->window) gtk_widget_set_visible(GTK_WIDGET(host->window), FALSE);
    /*
     * What floats comes off first. A popover is not among its anchor's own children, so GTK does not let go
     * of it when the anchor ends. It must be gone by then.
     */
    for (size_t i = 0; i < host->len; ++i) {
        if (host->nodes[i] && floats(host->nodes[i])) detach(host, host->nodes[i]);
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
    close_gaps(host);
    if (host->window) {
        gtk_window_destroy(host->window);
        g_object_unref(host->window);
        g_main_loop_unref(host->loop);
    }
    /* Taking the windows apart can queue one more. */
    g_clear_handle_id(&host->notice_source, g_source_remove);
    g_array_unref(host->notices);
    g_ptr_array_unref(host->windows);
    g_ptr_array_unref(host->gaps);
    g_ptr_array_unref(host->untidy);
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
    (void)host;
    GtkRoot *root = gtk_widget_get_root(widget);
    GtkWidget *focused = root ? gtk_root_get_focus(root) : NULL;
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
