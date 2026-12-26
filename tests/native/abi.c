#include "zvelte_sdk.h"

#define OFFSET(T, F, N) _Static_assert(offsetof(T, F) == N, #T "." #F)
#define LAYOUT(T, S, A) _Static_assert(sizeof(T) == S && _Alignof(T) == A, #T)
#define ROUND(N, A) (((N) + (A) - 1) / (A) * (A))
#define MAX(A, B) ((A) > (B) ? (A) : (B))
#define ALIGN MAX(_Alignof(uint64_t), _Alignof(void *))
_Static_assert(ZV_ABI_VERSION == 1, "ABI version");
_Static_assert(ZV_CREATE == 1 && ZV_PLACE == 2 && ZV_MOUNT == 3 &&
               ZV_TEXT == 4 && ZV_ATTR == 5 && ZV_PERFORM == 6 &&
               ZV_REMOVE == 7 && ZV_DESTROY == 8 && ZV_ATTACHMENT == 9 &&
               ZV_LISTEN == 10,
               "operation tags");
_Static_assert(ZV_TEXT_NODE == 1 && ZV_COLUMN == 2 && ZV_ROW == 3 &&
               ZV_BUTTON == 4 && ZV_FIELD == 5 && ZV_CHECKBOX == 6 &&
               ZV_SCROLL == 7 && ZV_HEADING == 8 && ZV_LABEL == 9 &&
               ZV_TOGGLE_BUTTON == 10 && ZV_SEPARATOR == 11 &&
               ZV_SPINNER == 12 && ZV_ICON == 13 && ZV_OVERLAY == 14 &&
               ZV_SPLIT == 15 && ZV_POPOVER == 16 && ZV_HEADER == 17 &&
               ZV_SURFACE == 18 &&
               ZV_SWITCH == 19 &&
               ZV_SELECT == 20 &&
               ZV_NUMBER == 21 &&
               ZV_SEARCH == 22 &&
               ZV_PROGRESS == 23 &&
               ZV_LINK == 24 &&
               ZV_GRID == 25 &&
               ZV_LIST == 26 &&
               ZV_LIST_ITEM == 27 &&
               ZV_WINDOW == 28, "widget tags");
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
               ZV_ATTR_NAME == 21 &&
               ZV_ATTR_GROUP == 22 &&
               ZV_ATTR_SELECTED == 23 &&
               ZV_ATTR_SELECTED_INDEX == 24 &&
               ZV_ATTR_CHOICES == 25 &&
               ZV_ATTR_AMOUNT == 26 &&
               ZV_ATTR_MIN == 27 &&
               ZV_ATTR_MAX == 28 &&
               ZV_ATTR_STEP == 29 &&
               ZV_ATTR_FRACTION == 30 &&
               ZV_ATTR_MAX_BYTES == 31 &&
               ZV_ATTR_MAX_WIDTH == 32 &&
               ZV_ATTR_MAX_HEIGHT == 33 &&
               ZV_ATTR_POSITION == 34 &&
               ZV_ATTR_COLUMNS == 35 &&
               ZV_ATTR_EQUAL == 36 &&
               ZV_ATTR_URI == 37 &&
               ZV_ATTR_ICON_FALLBACK == 38 &&
               ZV_ATTR_CURSOR == 39 &&
               ZV_ATTR_PASSTHROUGH == 40 &&
               ZV_ATTR_ANCHOR_X == 41 &&
               ZV_ATTR_ANCHOR_Y == 42 &&
               ZV_ATTR_ANCHOR_W == 43 &&
               ZV_ATTR_ANCHOR_H == 44 &&
               ZV_ATTR_TITLE == 45 &&
               ZV_ATTR_WIDTH == 46 &&
               ZV_ATTR_HEIGHT == 47 &&
               ZV_ATTR_DRAGGABLE == 48 &&
               ZV_ATTR_TITLEBAR == 49, "attribute tags");
_Static_assert(ZV_CURSOR_DEFAULT == 0 &&
               ZV_CURSOR_NONE == 1 &&
               ZV_CURSOR_POINTER == 2 &&
               ZV_CURSOR_TEXT == 3 &&
               ZV_CURSOR_CROSSHAIR == 4 &&
               ZV_CURSOR_GRAB == 5 &&
               ZV_CURSOR_GRABBING == 6 &&
               ZV_CURSOR_WAIT == 7 &&
               ZV_CURSOR_NOT_ALLOWED == 8 &&
               ZV_CURSOR_COL_RESIZE == 9 &&
               ZV_CURSOR_ROW_RESIZE == 10, "cursor tags");
_Static_assert(ZV_FIELD_MAX_BYTES == 65534, "field limit");
_Static_assert(ZV_CONTINUE == 0 && ZV_STOP == 1 && ZV_PREVENT == 2, "dispatch answers");
_Static_assert(ZV_ALIGN_FILL == 0 && ZV_ALIGN_START == 1 &&
               ZV_ALIGN_CENTER == 2 && ZV_ALIGN_END == 3, "alignment tags");
_Static_assert(ZV_WRAP_NONE == 0 && ZV_WRAP_WORD == 1 &&
               ZV_WRAP_WORD_CHAR == 2, "wrap tags");
_Static_assert(ZV_ELLIPSIZE_NONE == 0 && ZV_ELLIPSIZE_START == 1 &&
               ZV_ELLIPSIZE_MIDDLE == 2 && ZV_ELLIPSIZE_END == 3, "ellipsis tags");
_Static_assert(ZV_DO_FOCUS == 1 && ZV_DO_SELECT_ALL == 2 &&
               ZV_DO_SCROLL_INTO_VIEW == 3 && ZV_DO_INVALIDATE == 4, "command tags");
_Static_assert(ZV_CLICK == 1 && ZV_EDIT == 2 && ZV_TOGGLE == 3 &&
               ZV_KEYDOWN == 4 && ZV_FOCUS == 5 && ZV_BLUR == 6 &&
               ZV_CHANGE == 7 && ZV_ACTIVATE == 8 && ZV_REJECT == 9 &&
               ZV_POINTER_ENTER == 10 && ZV_POINTER_LEAVE == 11 && ZV_DROP == 12, "input tags");
_Static_assert(ZV_KEY_NONE == 0 && ZV_KEY_ENTER == 1 && ZV_KEY_ESCAPE == 2 &&
               ZV_KEY_TAB == 3 && ZV_KEY_BACKSPACE == 4 && ZV_KEY_UP == 5 &&
               ZV_KEY_DOWN == 6 && ZV_KEY_LEFT == 7 && ZV_KEY_RIGHT == 8 &&
               ZV_KEY_OTHER == 9 &&
               ZV_KEY_CHARACTER == 10 &&
               ZV_KEY_DELETE == 11 &&
               ZV_KEY_INSERT == 12 &&
               ZV_KEY_HOME == 13 &&
               ZV_KEY_END == 14 &&
               ZV_KEY_PAGE_UP == 15 &&
               ZV_KEY_PAGE_DOWN == 16 &&
               ZV_KEY_MENU == 17 &&
               ZV_KEY_F1 == 18 &&
               ZV_KEY_F2 == 19 &&
               ZV_KEY_F3 == 20 &&
               ZV_KEY_F4 == 21 &&
               ZV_KEY_F5 == 22 &&
               ZV_KEY_F6 == 23 &&
               ZV_KEY_F7 == 24 &&
               ZV_KEY_F8 == 25 &&
               ZV_KEY_F9 == 26 &&
               ZV_KEY_F10 == 27 &&
               ZV_KEY_F11 == 28 &&
               ZV_KEY_F12 == 29, "key tags");
_Static_assert(ZV_MOD_SHIFT == 1 && ZV_MOD_CTRL == 2 &&
               ZV_MOD_ALT == 4 && ZV_MOD_SUPER == 8, "modifier flags");
_Static_assert(ZV_SOURCE_TEST == 0 && ZV_SOURCE_NATIVE == 1, "source tags");
LAYOUT(ZvRef, 8, 4);
OFFSET(ZvRef, slot, 0);
OFFSET(ZvRef, generation, 4);
LAYOUT(ZvOp, ROUND(48 + sizeof(void *) + sizeof(size_t) + 8, ALIGN), ALIGN);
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
OFFSET(ZvOp, real, 48 + sizeof(void *) + sizeof(size_t));
LAYOUT(ZvInput, ROUND(24 + sizeof(void *) + sizeof(size_t) + 16 + 8, ALIGN), ALIGN);
OFFSET(ZvInput, kind, 0);
OFFSET(ZvInput, checked, 4);
OFFSET(ZvInput, target, 8);
OFFSET(ZvInput, attachment, 16);
OFFSET(ZvInput, bytes, 24);
OFFSET(ZvInput, len, 24 + sizeof(void *));
OFFSET(ZvInput, key, 24 + sizeof(void *) + sizeof(size_t));
OFFSET(ZvInput, modifiers, 24 + sizeof(void *) + sizeof(size_t) + 4);
OFFSET(ZvInput, source, 24 + sizeof(void *) + sizeof(size_t) + 8);
OFFSET(ZvInput, value, 24 + sizeof(void *) + sizeof(size_t) + 12);
OFFSET(ZvInput, real, 24 + sizeof(void *) + sizeof(size_t) + 16);
