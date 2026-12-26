#ifndef ZKIT_GTK_HOST_H
#define ZKIT_GTK_HOST_H
#include <stdbool.h>
#include "zvelte_sdk.h"

typedef struct ZvGtk ZvGtk;
typedef struct _GtkWidget GtkWidget;

/* A host with its own window and main loop. */
ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput, void *user, const char *title, int width, int height);
void zv_gtk_present(ZvGtk *);
void zv_gtk_run(ZvGtk *);

/*
 * A host inside a window that belongs to someone else. After the batch that
 * mounts the document, zv_gtk_root gives its root widget, which the caller puts
 * wherever it likes. zv_gtk_free takes it out again. Call that while the
 * containers around it are alive or after they have let go of it.
 *
 * A `titlebar` header in the document becomes the title bar of that window, if
 * the window has none. Put it there before the window is shown. GTK cannot give
 * a window its first title bar, or take away its only one, while it is on
 * screen, so such a window goes away for a moment and comes back.
 */
ZvGtk *zv_gtk_new_embedded(uint32_t version, ZvDispatchInput, void *user);
GtkWidget *zv_gtk_root(ZvGtk *);

/* Not from inside a dispatch. */
void zv_gtk_free(ZvGtk *);
int zv_gtk_apply(void *, uint32_t, const ZvOp *, size_t);

/* Adds style rules for the whole display, over the theme's. */
void zv_gtk_style(const char *css);

/*
 * What a `surface` element shows: one widget that draws itself and handles its
 * own gestures. `create` is told which element it is for, the same ref the
 * document's node gives, so that two surfaces of one kind can show different
 * things. It returns the widget, new and in no container, and may set *guest. `destroy` gets that back once the widget is out of the tree. GTK
 * may keep the widget a moment longer, so it must no longer need the guest.
 * Register every kind before the batch that uses it; an unknown kind is refused.
 */
typedef struct {
    GtkWidget *(*create)(void *context, ZvRef target, const char *kind, void **guest);
    void (*destroy)(void *context, void *guest);
    void *context;
} ZvGtkSurface;
void zv_gtk_register_surface(ZvGtk *, const char *kind, ZvGtkSurface);

#endif
