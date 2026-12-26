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
 * back to the host's default. Text attributes use `bytes`, those marked `real`
 * use `real`, all others `value`.
 * PERFORM asks for something done once, in its place in the batch.
 * LISTEN says whether anyone listens at an element for an event that a host has
 * to make itself ready for: POINTER_ENTER, POINTER_LEAVE and DROP. `detail` is
 * the event, `value` a boolean. The document tells of no other events.
 */
#define ZV_ABI_VERSION 1u

typedef struct {
    uint32_t slot;
    uint32_t generation;
} ZvRef;

/* Generation zero is the null reference. Slot zero is a valid live slot. */
enum {
    ZV_CREATE = 1, ZV_PLACE, ZV_MOUNT, ZV_TEXT, ZV_ATTR, ZV_PERFORM, ZV_REMOVE,
    ZV_DESTROY, ZV_ATTACHMENT, ZV_LISTEN
};
/* What CREATE makes. */
enum {
    ZV_TEXT_NODE = 1, ZV_COLUMN, ZV_ROW, ZV_BUTTON, ZV_FIELD, ZV_CHECKBOX,
    ZV_SCROLL, ZV_HEADING, ZV_LABEL, ZV_TOGGLE_BUTTON, ZV_SEPARATOR, ZV_SPINNER,
    ZV_ICON, ZV_OVERLAY, ZV_SPLIT, ZV_POPOVER, ZV_HEADER, ZV_SURFACE, ZV_SWITCH,
    ZV_SELECT, ZV_NUMBER, ZV_SEARCH, ZV_PROGRESS, ZV_LINK, ZV_GRID, ZV_LIST,
    ZV_LIST_ITEM, ZV_WINDOW
};
/* Every host's fields hold this much. A longer `value` is refused, not cut. So is a longer `draggable`. */
enum { ZV_FIELD_MAX_BYTES = 65534 };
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
    ZV_ATTR_NAME,         /* text: which icon to show */
    ZV_ATTR_GROUP,        /* text: toggles or checkboxes of one name, of which one is on */
    ZV_ATTR_SELECTED,     /* boolean: the one chosen in its list */
    ZV_ATTR_SELECTED_INDEX, /* number: which of the choices, from zero */
    ZV_ATTR_CHOICES,      /* text: one to a line */
    ZV_ATTR_AMOUNT,       /* real: what a number field holds */
    ZV_ATTR_MIN,          /* real */
    ZV_ATTR_MAX,          /* real */
    ZV_ATTR_STEP,         /* real, above zero */
    ZV_ATTR_FRACTION,     /* real: how much is done, from 0 to 1 */
    ZV_ATTR_MAX_BYTES,    /* number: the user cannot enter more UTF-8 than this */
    ZV_ATTR_MAX_WIDTH,    /* number: where a label's lines are broken, about */
    ZV_ATTR_MAX_HEIGHT,   /* number: a scroll grows with its content up to this */
    ZV_ATTR_POSITION,     /* number: where a split is divided. The user moves it too. */
    ZV_ATTR_COLUMNS,      /* number, above zero: a grid's children fill its rows in turn */
    ZV_ATTR_EQUAL,        /* boolean: children all get the same room */
    ZV_ATTR_URI,          /* text */
    ZV_ATTR_ICON_FALLBACK, /* text: shown where the host has no such icon */
    ZV_ATTR_CURSOR,       /* ZV_CURSOR_* */
    ZV_ATTR_PASSTHROUGH,  /* boolean: the pointer reaches what is behind it */
    ZV_ATTR_ANCHOR_X,     /* number: the rectangle in its parent a popover points at */
    ZV_ATTR_ANCHOR_Y,     /* number */
    ZV_ATTR_ANCHOR_W,     /* number */
    ZV_ATTR_ANCHOR_H,     /* number */
    ZV_ATTR_TITLE,        /* text */
    ZV_ATTR_WIDTH,        /* number: what a window opens at */
    ZV_ATTR_HEIGHT,       /* number */
    ZV_ATTR_DRAGGABLE,    /* text: what the user carries off by dragging the element. Empty is as unset. */
    ZV_ATTR_TITLEBAR      /* boolean: a header in a column or row is the title bar of its window */
};
enum {
    ZV_CURSOR_DEFAULT = 0, ZV_CURSOR_NONE, ZV_CURSOR_POINTER, ZV_CURSOR_TEXT,
    ZV_CURSOR_CROSSHAIR, ZV_CURSOR_GRAB, ZV_CURSOR_GRABBING, ZV_CURSOR_WAIT,
    ZV_CURSOR_NOT_ALLOWED, ZV_CURSOR_COL_RESIZE, ZV_CURSOR_ROW_RESIZE
};
enum { ZV_ALIGN_FILL = 0, ZV_ALIGN_START, ZV_ALIGN_CENTER, ZV_ALIGN_END };
enum { ZV_WRAP_NONE = 0, ZV_WRAP_WORD, ZV_WRAP_WORD_CHAR };
enum { ZV_ELLIPSIZE_NONE = 0, ZV_ELLIPSIZE_START, ZV_ELLIPSIZE_MIDDLE, ZV_ELLIPSIZE_END };
enum {
    ZV_DO_FOCUS = 1, ZV_DO_SELECT_ALL, ZV_DO_SCROLL_INTO_VIEW, ZV_DO_INVALIDATE
};
enum {
    ZV_CLICK = 1, ZV_EDIT, ZV_TOGGLE, ZV_KEYDOWN, ZV_FOCUS, ZV_BLUR,
    ZV_CHANGE,   /* A choice, amount or position. Of a list item, whether it is chosen. */
    ZV_ACTIVATE, /* Enter in a field, or a list item opened. */
    ZV_REJECT,   /* Text the user entered was refused whole by `max_bytes`. */
    ZV_POINTER_ENTER, /* The pointer is over the element or something in it, and was not. */
    ZV_POINTER_LEAVE,
    ZV_DROP      /* `bytes` was let go here, never empty. It may come from another program. */
};
enum {
    ZV_KEY_NONE = 0, ZV_KEY_ENTER, ZV_KEY_ESCAPE, ZV_KEY_TAB, ZV_KEY_BACKSPACE,
    ZV_KEY_UP, ZV_KEY_DOWN, ZV_KEY_LEFT, ZV_KEY_RIGHT, ZV_KEY_OTHER,
    ZV_KEY_CHARACTER, /* `value` holds the character, as the keyboard layout gives it. */
    ZV_KEY_DELETE, ZV_KEY_INSERT, ZV_KEY_HOME, ZV_KEY_END, ZV_KEY_PAGE_UP,
    ZV_KEY_PAGE_DOWN, ZV_KEY_MENU, ZV_KEY_F1, ZV_KEY_F2, ZV_KEY_F3, ZV_KEY_F4,
    ZV_KEY_F5, ZV_KEY_F6, ZV_KEY_F7, ZV_KEY_F8, ZV_KEY_F9, ZV_KEY_F10,
    ZV_KEY_F11, ZV_KEY_F12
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
    uint32_t detail; /* Kind for CREATE, key for ATTR, command for PERFORM, event for LISTEN. */
    ZvRef target;
    ZvRef parent;
    ZvRef after; /* Previous sibling laid out beside it, or null for first. */
    uint64_t attachment;
    uint32_t value;   /* ATTR: boolean, number or choice. LISTEN: boolean. */
    uint32_t present; /* ATTR: zero to unset. */
    const uint8_t *bytes;
    size_t len;
    double real;      /* ATTR: finite. */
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
    uint32_t value; /* KEYDOWN: the character. CHANGE: index, position or chosen. */
    double real;    /* CHANGE of a number field: its amount. */
} ZvInput;

/* Return zero on success. A rejected batch is terminal and is never replayed. */
typedef int (*ZvApplyOps)(void *, uint32_t version, const ZvOp *, size_t);
/*
 * What dispatch returns. Any other number is ZV_STOP, which ends native input
 * delivery. ZV_PREVENT asks the host not to do what it would have done next:
 * act on the key, or open the link.
 */
enum { ZV_CONTINUE = 0, ZV_STOP = 1, ZV_PREVENT = 2 };
typedef int (*ZvDispatchInput)(void *, uint32_t version, const ZvInput *);

#endif
