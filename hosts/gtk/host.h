#ifndef ZKIT_GTK_HOST_H
#define ZKIT_GTK_HOST_H
#include "zvelte_sdk.h"

typedef struct ZvGtk ZvGtk;

ZvGtk *zv_gtk_new(uint32_t version, ZvDispatchInput, void *user);
void zv_gtk_present(ZvGtk *);
void zv_gtk_run(ZvGtk *);
void zv_gtk_free(ZvGtk *);
int zv_gtk_apply(void *, uint32_t, const ZvOp *, size_t);

#endif
