/* Relay native host: thin SDL3 + Cairo transport. No task knowledge, no main.
 *
 * Coordinates: the app always draws in a fixed 1100x720 logical space.
 * The Cairo backing surface is sized to the window's real pixel scale
 * (HiDPI / resized window), and SDL logical presentation letterboxes it.
 * Under SDL_VIDEODRIVER=dummy (or any 1x display, unresized) the surface,
 * and therefore every PNG, is exactly 1100x720.
 *
 * Build: cc -c host.c $(pkg-config --cflags sdl3 cairo)
 * Link:  $(pkg-config --libs sdl3 cairo)
 */
#include <SDL3/SDL.h>
#include <cairo.h>
#include <math.h>

#define RELAY_W 1100
#define RELAY_H 720

static SDL_Window *win;
static SDL_Renderer *ren;
static SDL_Texture *tex;
static cairo_surface_t *surf;
static cairo_t *cr;
static double scale = 1.0;

static void drop_surface(void) {
    if (cr) { cairo_destroy(cr); cr = NULL; }
    if (surf) { cairo_surface_destroy(surf); surf = NULL; }
    if (tex) { SDL_DestroyTexture(tex); tex = NULL; }
}

int relay_open(int width, int height, int hidden) {
    if (win) return 1;
    if (width <= 0) width = RELAY_W;
    if (height <= 0) height = RELAY_H;
    if (!SDL_Init(SDL_INIT_VIDEO)) return 0;
    SDL_WindowFlags flags = SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (hidden) flags |= SDL_WINDOW_HIDDEN;
    win = SDL_CreateWindow("Relay \xC2\xB7 Z-Kit", width, height, flags);
    if (!win) { SDL_Quit(); return 0; }
    ren = SDL_CreateRenderer(win, NULL);
    if (!ren) ren = SDL_CreateRenderer(win, SDL_SOFTWARE_RENDERER);
    if (!ren || !SDL_SetRenderLogicalPresentation(ren, RELAY_W, RELAY_H,
                                                 SDL_LOGICAL_PRESENTATION_LETTERBOX)) {
        if (ren) SDL_DestroyRenderer(ren);
        SDL_DestroyWindow(win);
        ren = NULL; win = NULL;
        SDL_Quit();
        return 0;
    }
    return 1;
}

void relay_close(void) {
    drop_surface();
    if (ren) { SDL_DestroyRenderer(ren); ren = NULL; }
    if (win) { SDL_DestroyWindow(win); win = NULL; SDL_Quit(); }
}

/* Pixels per logical unit that keeps the letterboxed image 1:1 with output. */
static double target_scale(void) {
    int pw = RELAY_W, ph = RELAY_H;
    if (!win || !SDL_GetWindowSizeInPixels(win, &pw, &ph) || pw <= 0 || ph <= 0)
        return 1.0;
    double s = fmin((double)pw / RELAY_W, (double)ph / RELAY_H);
    s = floor(s * 64.0 + 0.5) / 64.0; /* avoid churn from tiny jitter */
    return s < 0.25 ? 0.25 : s;
}

cairo_t *relay_begin(int *fresh) {
    *fresh = 0;
    if (!win) return NULL;
    if (cr) return cr; /* begin twice without present: same context */
    double s = target_scale();
    if (!surf || s != scale) {
        drop_surface();
        *fresh = 1;
        scale = s;
        int w = (int)ceil(RELAY_W * s), h = (int)ceil(RELAY_H * s);
        surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
        if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) { drop_surface(); return NULL; }
        if (ren) {
            /* Cairo ARGB32 = native-endian 0xAARRGGBB = SDL packed ARGB8888. */
            tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_ARGB8888,
                                    SDL_TEXTUREACCESS_STREAMING, w, h);
            if (!tex || !SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_NONE)) {
                drop_surface();
                return NULL;
            }
        }
    }
    cr = cairo_create(surf);
    cairo_scale(cr, scale, scale);
    return cr;
}

int relay_present(const char *png_path_or_null) {
    if (!surf || !cr) return 0;
    int ok = cairo_status(cr) == CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr); cr = NULL;
    cairo_surface_flush(surf);
    if (png_path_or_null &&
        cairo_surface_write_to_png(surf, png_path_or_null) != CAIRO_STATUS_SUCCESS)
        ok = 0;
    if (ren && tex) {
        if (!SDL_UpdateTexture(tex, NULL, cairo_image_surface_get_data(surf),
                               cairo_image_surface_get_stride(surf))) ok = 0;
        SDL_FRect dst = { 0, 0, RELAY_W, RELAY_H };
        SDL_SetRenderDrawColor(ren, 0, 0, 0, 255);
        if (!SDL_RenderClear(ren)) ok = 0;
        if (!SDL_RenderTexture(ren, tex, NULL, &dst)) ok = 0;
        if (!SDL_RenderPresent(ren)) ok = 0;
    }
    return ok;
}

static int map_key(SDL_Keycode k) {
    switch (k) {
    case SDLK_ESCAPE: case SDLK_Q: return -1;
    case SDLK_DOWN: return 'j';
    case SDLK_UP: return 'k';
    case SDLK_LEFT: return 'h';
    case SDLK_RIGHT: return 'l';
    case SDLK_SPACE: return 't';
    case SDLK_DELETE: case SDLK_BACKSPACE: return 'x';
    case SDLK_EQUALS: case SDLK_PLUS: case SDLK_KP_PLUS: return '+';
    case SDLK_MINUS: case SDLK_KP_MINUS: return '-';
    case SDLK_RETURN: case SDLK_KP_ENTER: return '\n';
    case SDLK_TAB: return '\t';
    }
    if (k >= SDLK_KP_1 && k <= SDLK_KP_9) return '1' + (int)(k - SDLK_KP_1);
    if (k == SDLK_KP_0) return '0';
    if ((k >= 'a' && k <= 'z') || (k >= '0' && k <= '9')) return (int)k;
    if (k > 32 && k < 127) return (int)k; /* other printable ASCII as-is */
    return 0;
}

static void logical_point(float fx, float fy, int *x, int *y) {
    if (x) *x = (int)floorf(fx);
    if (y) *y = (int)floorf(fy);
}

int relay_next(int wait, int *x, int *y) {
    SDL_Event e;
    for (;;) {
        if (wait ? !SDL_WaitEvent(&e) : !SDL_PollEvent(&e)) return wait ? -1 : 0;
        switch (e.type) {
        case SDL_EVENT_QUIT: case SDL_EVENT_WINDOW_CLOSE_REQUESTED: return -1;
        case SDL_EVENT_KEY_DOWN: {
            int a = map_key(e.key.key);
            if (a) return a;
            break;
        }
        case SDL_EVENT_MOUSE_BUTTON_DOWN:
            if (e.button.button != SDL_BUTTON_LEFT) break;
            if (!SDL_ConvertEventToRenderCoordinates(ren, &e)) return -1;
            logical_point(e.button.x, e.button.y, x, y);
            return -2;
        case SDL_EVENT_MOUSE_MOTION:
            if (!SDL_ConvertEventToRenderCoordinates(ren, &e)) return -1;
            logical_point(e.motion.x, e.motion.y, x, y);
            return -3;
        case SDL_EVENT_WINDOW_EXPOSED: case SDL_EVENT_WINDOW_RESIZED:
        case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        case SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
            return -4;
        default: break;
        }
    }
}

int relay_inject(int action, int x, int y) {
    SDL_Event e;
    SDL_zero(e);
    Uint32 wid = win ? SDL_GetWindowID(win) : 0;
    Uint64 now = SDL_GetTicksNS();
    if (action == -2) {
        e.type = SDL_EVENT_MOUSE_BUTTON_DOWN;
        e.button.timestamp = now; e.button.windowID = wid;
        e.button.button = SDL_BUTTON_LEFT; e.button.down = true; e.button.clicks = 1;
        e.button.x = (float)x; e.button.y = (float)y;
    } else if (action == -3) {
        e.type = SDL_EVENT_MOUSE_MOTION;
        e.motion.timestamp = now; e.motion.windowID = wid;
        e.motion.x = (float)x; e.motion.y = (float)y;
    } else if (action == -1) {
        e.type = SDL_EVENT_QUIT; e.quit.timestamp = now;
    } else if (action == -4) {
        e.type = SDL_EVENT_WINDOW_EXPOSED;
        e.window.timestamp = now; e.window.windowID = wid;
    } else if (action > 0 && action < 128) {
        e.type = SDL_EVENT_KEY_DOWN;
        e.key.timestamp = now; e.key.windowID = wid;
        e.key.key = (SDL_Keycode)action; /* ASCII == SDL keycode (127 = Delete) */
        e.key.down = true;
    } else {
        return 0;
    }
    return SDL_PushEvent(&e) ? 1 : 0;
}
