#include "zvelte_sdk.h"

#define OFFSET(T, F, N) _Static_assert(offsetof(T, F) == N, #T "." #F)
#define LAYOUT(T, S, A) _Static_assert(sizeof(T) == S && _Alignof(T) == A, #T)
#define ROUND(N, A) (((N) + (A) - 1) / (A) * (A))
#define MAX(A, B) ((A) > (B) ? (A) : (B))
#define ALIGN MAX(_Alignof(uint64_t), _Alignof(void *))
_Static_assert(ZV_ABI_VERSION == 1, "ABI version");
_Static_assert(ZV_CREATE == 1 && ZV_PLACE == 2 && ZV_MOUNT == 3 &&
               ZV_TEXT == 4 && ZV_ATTR == 5 && ZV_PERFORM == 6 &&
               ZV_REMOVE == 7 && ZV_DESTROY == 8 && ZV_ATTACHMENT == 9,
               "operation tags");
_Static_assert(ZV_TEXT_NODE == 1 && ZV_COLUMN == 2 && ZV_ROW == 3 &&
               ZV_BUTTON == 4 && ZV_FIELD == 5 && ZV_CHECKBOX == 6 &&
               ZV_SCROLL == 7 && ZV_HEADING == 8 && ZV_LABEL == 9 &&
               ZV_TOGGLE_BUTTON == 10 && ZV_SEPARATOR == 11 &&
               ZV_SPINNER == 12 && ZV_ICON == 13 && ZV_OVERLAY == 14 &&
               ZV_SPLIT == 15 && ZV_POPOVER == 16 && ZV_HEADER == 17 &&
               ZV_SURFACE == 18, "widget tags");
_Static_assert(ZV_ATTR_VALUE == 1 && ZV_ATTR_CHECKED == 2 &&
               ZV_ATTR_DISABLED == 3 && ZV_ATTR_CLASS == 4 &&
               ZV_ATTR_HIDDEN == 5 && ZV_ATTR_TOOLTIP == 6 &&
               ZV_ATTR_A11Y_LABEL == 7 && ZV_ATTR_GAP == 8 &&
               ZV_ATTR_ALIGN == 9 && ZV_ATTR_JUSTIFY == 10 &&
               ZV_ATTR_GROW == 11 && ZV_ATTR_MIN_WIDTH == 12 &&
               ZV_ATTR_MIN_HEIGHT == 13 && ZV_ATTR_PLACEHOLDER == 14 &&
               ZV_ATTR_OPEN == 15 && ZV_ATTR_FOCUSABLE == 16 &&
               ZV_ATTR_SELECTABLE == 17 && ZV_ATTR_WRAP == 18 &&
               ZV_ATTR_ELLIPSIZE == 19 && ZV_ATTR_SURFACE_KIND == 20 &&
               ZV_ATTR_NAME == 21, "attribute tags");
_Static_assert(ZV_ALIGN_FILL == 0 && ZV_ALIGN_START == 1 &&
               ZV_ALIGN_CENTER == 2 && ZV_ALIGN_END == 3, "alignment tags");
_Static_assert(ZV_WRAP_NONE == 0 && ZV_WRAP_WORD == 1 &&
               ZV_WRAP_WORD_CHAR == 2, "wrap tags");
_Static_assert(ZV_ELLIPSIZE_NONE == 0 && ZV_ELLIPSIZE_START == 1 &&
               ZV_ELLIPSIZE_MIDDLE == 2 && ZV_ELLIPSIZE_END == 3, "ellipsis tags");
_Static_assert(ZV_DO_FOCUS == 1 && ZV_DO_SELECT_ALL == 2 &&
               ZV_DO_SCROLL_INTO_VIEW == 3 && ZV_DO_INVALIDATE == 4, "command tags");
_Static_assert(ZV_CLICK == 1 && ZV_EDIT == 2 && ZV_TOGGLE == 3 &&
               ZV_KEYDOWN == 4 && ZV_FOCUS == 5 && ZV_BLUR == 6, "input tags");
_Static_assert(ZV_KEY_NONE == 0 && ZV_KEY_ENTER == 1 && ZV_KEY_ESCAPE == 2 &&
               ZV_KEY_TAB == 3 && ZV_KEY_BACKSPACE == 4 && ZV_KEY_UP == 5 &&
               ZV_KEY_DOWN == 6 && ZV_KEY_LEFT == 7 && ZV_KEY_RIGHT == 8 &&
               ZV_KEY_OTHER == 9, "key tags");
_Static_assert(ZV_MOD_SHIFT == 1 && ZV_MOD_CTRL == 2 &&
               ZV_MOD_ALT == 4 && ZV_MOD_SUPER == 8, "modifier flags");
_Static_assert(ZV_SOURCE_TEST == 0 && ZV_SOURCE_NATIVE == 1, "source tags");
LAYOUT(ZvRef, 8, 4);
OFFSET(ZvRef, slot, 0);
OFFSET(ZvRef, generation, 4);
LAYOUT(ZvOp, ROUND(48 + sizeof(void *) + sizeof(size_t), ALIGN), ALIGN);
OFFSET(ZvOp, code, 0);
OFFSET(ZvOp, detail, 4);
OFFSET(ZvOp, target, 8);
OFFSET(ZvOp, parent, 16);
OFFSET(ZvOp, after, 24);
OFFSET(ZvOp, attachment, 32);
OFFSET(ZvOp, value, 40);
OFFSET(ZvOp, present, 44);
OFFSET(ZvOp, bytes, 48);
OFFSET(ZvOp, len, 48 + sizeof(void *));
LAYOUT(ZvInput, ROUND(24 + sizeof(void *) + sizeof(size_t) + 12, ALIGN), ALIGN);
OFFSET(ZvInput, kind, 0);
OFFSET(ZvInput, checked, 4);
OFFSET(ZvInput, target, 8);
OFFSET(ZvInput, attachment, 16);
OFFSET(ZvInput, bytes, 24);
OFFSET(ZvInput, len, 24 + sizeof(void *));
OFFSET(ZvInput, key, 24 + sizeof(void *) + sizeof(size_t));
OFFSET(ZvInput, modifiers, 24 + sizeof(void *) + sizeof(size_t) + 4);
OFFSET(ZvInput, source, 24 + sizeof(void *) + sizeof(size_t) + 8);
