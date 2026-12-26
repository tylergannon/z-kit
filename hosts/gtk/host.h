#ifndef ZKIT_GTK_HOST_H
#define ZKIT_GTK_HOST_H
#include <stdbool.h>
#include "zvelte_sdk.h"

typedef struct ZvGtk ZvGtk;
typedef struct _GtkWidget GtkWidget;

/*
 * A host with a main window and loop. The root element goes in that window, or
 * is it: a root `window` is the main window, and the title and size here are
 * for one that gives none. It is open unless it says otherwise. Once it is
 * closed, by the user or the document, and the document has heard of it and
 * not opened it again, zv_gtk_run returns. Commit the document before
 * presenting: GTK has to know of a title bar before the window is on screen.
 */
ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput, void *user, const char *title, int width, int height);
void zv_gtk_present(ZvGtk *);
void zv_gtk_run(ZvGtk *);

/*
 * A host inside a window that belongs to someone else. After the batch that
 * mounts the document, zv_gtk_root gives its root widget, which the caller puts
 * wherever it likes. zv_gtk_free takes it out again. Call that while the
 * containers around it are alive or after they have let go of it.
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
