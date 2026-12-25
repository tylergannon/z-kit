#ifndef ZVELTE_SDK_H
#define ZVELTE_SDK_H

#include <stddef.h>
#include <stdint.h>

/*
 * One UI thread and one document per host. Operations and input byte spans are
 * borrowed for the call. UTF-8 spans are length-delimited and contain no NUL.
 * CREATE and ATTACHMENT set the native event stamp. PLACE on a mounted subtree
 * preserves its stamp. REMOVE leaves the widget owned by the host. DESTROY
 * retires it. The postorder DESTROY stream releases descendants before parents.
 */
#define ZV_ABI_VERSION 1u

typedef struct {
    uint32_t slot;
    uint32_t generation;
} ZvRef;

/* Generation zero is the null reference. Slot zero is a valid live slot. */
enum {
    ZV_CREATE = 1, ZV_PLACE, ZV_MOUNT, ZV_TEXT, ZV_VALUE, ZV_DISABLED,
    ZV_CHECKED, ZV_REMOVE, ZV_DESTROY, ZV_ATTACHMENT
};
enum {
    ZV_COLUMN = 1, ZV_ROW, ZV_BUTTON, ZV_FIELD, ZV_CHECKBOX, ZV_SCROLL,
    ZV_HEADING, ZV_LABEL
};
enum {
    ZV_CLICK = 1, ZV_EDIT, ZV_TOGGLE, ZV_KEYDOWN, ZV_FOCUS, ZV_BLUR
};
enum {
    ZV_KEY_NONE = 0, ZV_KEY_ENTER, ZV_KEY_ESCAPE, ZV_KEY_TAB, ZV_KEY_BACKSPACE,
    ZV_KEY_UP, ZV_KEY_DOWN, ZV_KEY_LEFT, ZV_KEY_RIGHT, ZV_KEY_OTHER
};
enum {
    ZV_MOD_SHIFT = 1u << 0,
    ZV_MOD_CTRL  = 1u << 1,
    ZV_MOD_ALT   = 1u << 2,
    ZV_MOD_SUPER = 1u << 3
};
enum { ZV_SOURCE_TEST = 0, ZV_SOURCE_NATIVE };

typedef struct {
    uint32_t code;
    uint32_t detail; /* Widget kind for CREATE, boolean for DISABLED/CHECKED. */
    ZvRef target;
    ZvRef parent;
    ZvRef after; /* Previous visible sibling, or null for first. */
    uint64_t attachment;
    const uint8_t *bytes;
    size_t len;
} ZvOp;

typedef struct {
    uint32_t kind;
    uint32_t checked;
    ZvRef target;
    uint64_t attachment;
    const uint8_t *bytes;
    size_t len;
    uint32_t key;
    uint32_t modifiers;
    uint32_t source;
} ZvInput;

/* Return zero on success. A rejected batch is terminal and is never replayed. */
typedef int (*ZvApplyOps)(void *, uint32_t version, const ZvOp *, size_t);
/* A nonzero dispatch result ends native input delivery. */
typedef int (*ZvDispatchInput)(void *, uint32_t version, const ZvInput *);

#endif
