#include "zvelte_sdk.h"

#define OFFSET(T, F, N) _Static_assert(offsetof(T, F) == N, #T "." #F)
#define LAYOUT(T, S, A) _Static_assert(sizeof(T) == S && _Alignof(T) == A, #T)
#define ROUND(N, A) (((N) + (A) - 1) / (A) * (A))
#define MAX(A, B) ((A) > (B) ? (A) : (B))
#define ALIGN MAX(_Alignof(uint64_t), _Alignof(void *))
_Static_assert(ZV_ABI_VERSION == 1, "ABI version");
_Static_assert(ZV_CREATE == 1 && ZV_PLACE == 2 && ZV_MOUNT == 3 &&
               ZV_TEXT == 4 && ZV_VALUE == 5 && ZV_DISABLED == 6 &&
               ZV_CHECKED == 7 && ZV_REMOVE == 8 && ZV_DESTROY == 9 &&
               ZV_ATTACHMENT == 10, "operation tags");
_Static_assert(ZV_COLUMN == 1 && ZV_ROW == 2 && ZV_BUTTON == 3 &&
               ZV_FIELD == 4 && ZV_CHECKBOX == 5 && ZV_SCROLL == 6 &&
               ZV_HEADING == 7 && ZV_LABEL == 8, "widget tags");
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
LAYOUT(ZvOp, ROUND(40 + sizeof(void *) + sizeof(size_t), ALIGN), ALIGN);
OFFSET(ZvOp, code, 0);
OFFSET(ZvOp, detail, 4);
OFFSET(ZvOp, target, 8);
OFFSET(ZvOp, parent, 16);
OFFSET(ZvOp, after, 24);
OFFSET(ZvOp, attachment, 32);
OFFSET(ZvOp, bytes, 40);
OFFSET(ZvOp, len, 40 + sizeof(void *));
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
