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
 *
 * TEXT on a text node replaces its text. TEXT on a LABEL element replaces the
 * whole label: the document joins the element's text nodes, so a host draws one
 * label and never lays those nodes out.
 *
 * ATTR carries every attribute. `detail` is the key. `present` is zero to go
 * back to the host's default. Text attributes use `bytes`, all others `value`.
 * PERFORM asks for something done once, in its place in the batch.
 */
#define ZV_ABI_VERSION 1u

typedef struct {
    uint32_t slot;
    uint32_t generation;
} ZvRef;

/* Generation zero is the null reference. Slot zero is a valid live slot. */
enum {
    ZV_CREATE = 1, ZV_PLACE, ZV_MOUNT, ZV_TEXT, ZV_ATTR, ZV_PERFORM, ZV_REMOVE,
    ZV_DESTROY, ZV_ATTACHMENT
};
/* What CREATE makes. */
enum {
    ZV_TEXT_NODE = 1, ZV_COLUMN, ZV_ROW, ZV_BUTTON, ZV_FIELD, ZV_CHECKBOX,
    ZV_SCROLL, ZV_HEADING, ZV_LABEL, ZV_TOGGLE_BUTTON, ZV_SEPARATOR, ZV_SPINNER,
    ZV_ICON, ZV_OVERLAY, ZV_SPLIT, ZV_POPOVER, ZV_HEADER, ZV_SURFACE
};
enum {
    ZV_ATTR_VALUE = 1,    /* text */
    ZV_ATTR_CHECKED,      /* boolean */
    ZV_ATTR_DISABLED,     /* boolean */
    ZV_ATTR_CLASS,        /* text: style names separated by spaces */
    ZV_ATTR_HIDDEN,       /* boolean: keeps the widget, takes no room */
    ZV_ATTR_TOOLTIP,      /* text */
    ZV_ATTR_A11Y_LABEL,   /* text: accessible name, before any other source */
    ZV_ATTR_GAP,          /* number: room between children */
    ZV_ATTR_ALIGN,        /* ZV_ALIGN_*: vertical place in the room given */
    ZV_ATTR_JUSTIFY,      /* ZV_ALIGN_*: horizontal place in the room given */
    ZV_ATTR_GROW,         /* boolean: take spare room along the parent */
    ZV_ATTR_MIN_WIDTH,    /* number */
    ZV_ATTR_MIN_HEIGHT,   /* number */
    ZV_ATTR_PLACEHOLDER,  /* text */
    ZV_ATTR_OPEN,         /* boolean */
    ZV_ATTR_FOCUSABLE,    /* boolean */
    ZV_ATTR_SELECTABLE,   /* boolean */
    ZV_ATTR_WRAP,         /* ZV_WRAP_* */
    ZV_ATTR_ELLIPSIZE,    /* ZV_ELLIPSIZE_* */
    ZV_ATTR_SURFACE_KIND, /* text: which registered surface to show */
    ZV_ATTR_NAME          /* text: which icon to show */
};
enum { ZV_ALIGN_FILL = 0, ZV_ALIGN_START, ZV_ALIGN_CENTER, ZV_ALIGN_END };
enum { ZV_WRAP_NONE = 0, ZV_WRAP_WORD, ZV_WRAP_WORD_CHAR };
enum { ZV_ELLIPSIZE_NONE = 0, ZV_ELLIPSIZE_START, ZV_ELLIPSIZE_MIDDLE, ZV_ELLIPSIZE_END };
enum {
    ZV_DO_FOCUS = 1, ZV_DO_SELECT_ALL, ZV_DO_SCROLL_INTO_VIEW, ZV_DO_INVALIDATE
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
    uint32_t detail; /* Kind for CREATE, key for ATTR, command for PERFORM. */
    ZvRef target;
    ZvRef parent;
    ZvRef after; /* Previous sibling laid out beside it, or null for first. */
    uint64_t attachment;
    uint32_t value;   /* ATTR: boolean, number or choice. */
    uint32_t present; /* ATTR: zero to unset. */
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
