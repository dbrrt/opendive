/* Linux shell for an X11 session. Wayland is not supported. X11, XTest, and AT-SPI are loaded at runtime. */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <locale.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <sys/select.h>
#include <time.h>
#include <unistd.h>

#include "appkit.h"
#include "prompt.h"

extern char **environ;

typedef struct _XDisplay Display;
typedef unsigned long Window;
typedef unsigned long Drawable;
typedef unsigned long Pixmap;
typedef unsigned long Colormap;
typedef unsigned long Atom;
typedef unsigned long Time;
typedef unsigned long KeySym;
typedef unsigned char KeyCode;
typedef struct _XGC *GC;
typedef struct _XOC *XFontSet;

typedef struct {
    short x, y;
    unsigned short width, height;
} XRectangle;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
} XAnyEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    Time time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    unsigned int keycode;
    int same_screen;
} XKeyEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    Time time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    unsigned int button;
    int same_screen;
} XButtonEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window window;
    Window root;
    Window subwindow;
    Time time;
    int x, y;
    int x_root, y_root;
    unsigned int state;
    char is_hint;
    int same_screen;
} XMotionEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window owner;
    Window requestor;
    Atom selection;
    Atom target;
    Atom property;
    Time time;
} XSelectionRequestEvent;

typedef struct {
    int type;
    unsigned long serial;
    int send_event;
    Display *display;
    Window requestor;
    Atom selection;
    Atom target;
    Atom property;
    Time time;
} XSelectionEvent;

typedef struct {
    unsigned long pixel;
    unsigned short red, green, blue;
    char flags;
    char pad;
} XColor;

typedef struct {
    Pixmap background_pixmap;
    unsigned long background_pixel;
    Pixmap border_pixmap;
    unsigned long border_pixel;
    int bit_gravity;
    int win_gravity;
    int backing_store;
    unsigned long backing_planes;
    unsigned long backing_pixel;
    int save_under;
    long event_mask;
    long do_not_propagate_mask;
    int override_redirect;
    Colormap colormap;
    unsigned long cursor;
} XSetWindowAttributes;

typedef struct _XImage {
    int width, height;
    int xoffset;
    int format;
    char *data;
    int byte_order;
    int bitmap_unit;
    int bitmap_bit_order;
    int bitmap_pad;
    int depth;
    int bytes_per_line;
    int bits_per_pixel;
    unsigned long red_mask;
    unsigned long green_mask;
    unsigned long blue_mask;
    char *obdata;
    struct {
        struct _XImage *(*create_image)(Display *, void *, unsigned int, int, int, char *, unsigned int, unsigned int, int, int);
        int (*destroy_image)(struct _XImage *);
        unsigned long (*get_pixel)(struct _XImage *, int, int);
        int (*put_pixel)(struct _XImage *, int, int, unsigned long);
        struct _XImage *(*sub_image)(struct _XImage *, int, int, unsigned int, unsigned int);
        int (*add_pixel)(struct _XImage *, long);
    } f;
} XImage;

typedef union {
    int type;
    XAnyEvent xany;
    XKeyEvent xkey;
    XButtonEvent xbutton;
    XMotionEvent xmotion;
    XSelectionRequestEvent xselectionrequest;
    XSelectionEvent xselection;
    long pad[24];
} XEvent;

enum {
    KeyPress = 2,
    ButtonPress = 4,
    ButtonRelease = 5,
    MotionNotify = 6,
    Expose = 12,
    SelectionClear = 29,
    SelectionRequest = 30,
    SelectionNotify = 31,
    ControlMask = 1 << 2,
    LockMask = 1 << 1,
    Mod2Mask = 1 << 4,
    CWOverrideRedirect = 1 << 9,
    ExposureMask = 1L << 15,
    KeyPressMask = 1L << 0,
    ButtonPressMask = 1L << 2,
    ButtonReleaseMask = 1L << 3,
    ButtonMotionMask = 1L << 13,
    RevertToParent = 2,
    GrabModeAsync = 1,
    ZPixmap = 2,
    PropModeReplace = 0,
};

static Display *dpy;
static int screen;
static Window root;
static Window bar;
static Window previous;
static GC gc;
static XFontSet fonts;
static Colormap cmap;
static int bar_x = 40, bar_y = 24;
static const int bar_w = 440, bar_h = 68;
static char field[5001];
static char status_text[360] = "Speak, or type a command. Ctrl+Space";
static int busy;
static int dragging;
static int drag_px, drag_py, drag_wx, drag_wy;
static unsigned long color_bg, color_text, color_dim, color_blue, color_white;

static Window badges[48];
static int badge_count;
static char badge_title[48][8];
static long badges_until;
static Window label_win;
static char label_text[5001];
static long label_until;
static Window marker_win;
static char marker_text[160];
static long marker_until;
static Window review_win;
static int review_confirm;
static int review_index;
static char review_title[180];
static char review_detail[260];

static void *kept[64];
static OdControl shown[64];
static int kept_count;

static unsigned char *png;
static size_t png_len;
static Atom atom_clipboard, atom_targets, atom_png;

static int wake_r, wake_w;
static pthread_mutex_t post_mu = PTHREAD_MUTEX_INITIALIZER;
struct Post {
    void (*fn)(void *);
    void *arg;
    struct Post *next;
};
static struct Post *post_head, *post_tail;

static void (*pXFlush)(Display *);
static int (*pXNextEvent)(Display *, XEvent *);
static int (*pXPending)(Display *);
static Display *(*pXOpenDisplay)(const char *);
static int (*pXDefaultScreen)(Display *);
static Window (*pXRootWindow)(Display *, int);
static Window (*pXCreateSimpleWindow)(Display *, Window, int, int, unsigned int, unsigned int, unsigned int, unsigned long, unsigned long);
static int (*pXChangeWindowAttributes)(Display *, Window, unsigned long, XSetWindowAttributes *);
static int (*pXSelectInput)(Display *, Window, long);
static int (*pXMapWindow)(Display *, Window);
static int (*pXUnmapWindow)(Display *, Window);
static int (*pXMoveWindow)(Display *, Window, int, int);
static int (*pXDestroyWindow)(Display *, Window);
static int (*pXStoreName)(Display *, Window, const char *);
static int (*pXRaiseWindow)(Display *, Window);
static int (*pXClearWindow)(Display *, Window);
static int (*pXFillRectangle)(Display *, Drawable, GC, int, int, unsigned int, unsigned int);
static int (*pXFillArc)(Display *, Drawable, GC, int, int, unsigned int, unsigned int, int, int);
static int (*pXDrawString)(Display *, Drawable, GC, int, int, const char *, int);
static void (*pXutf8DrawString)(Display *, Drawable, XFontSet, GC, int, int, const char *, int);
static int (*pXSetForeground)(Display *, GC, unsigned long);
static GC (*pXCreateGC)(Display *, Drawable, unsigned long, void *);
static int (*pXConnectionNumber)(Display *);
static int (*pXGrabKey)(Display *, int, unsigned int, Window, int, int, int);
static KeyCode (*pXKeysymToKeycode)(Display *, KeySym);
static KeySym (*pXStringToKeysym)(const char *);
static int (*pXLookupString)(XKeyEvent *, char *, int, KeySym *, void *);
static int (*pXSetInputFocus)(Display *, Window, int, Time);
static int (*pXGetInputFocus)(Display *, Window *, int *);
static int (*pXDisplayWidth)(Display *, int);
static int (*pXDisplayHeight)(Display *, int);
static Colormap (*pXDefaultColormap)(Display *, int);
static int (*pXAllocColor)(Display *, Colormap, XColor *);
static unsigned long (*pXBlackPixel)(Display *, int);
static unsigned long (*pXWhitePixel)(Display *, int);
static XFontSet (*pXCreateFontSet)(Display *, const char *, char ***, int *, char **);
static void (*pXFreeStringList)(char **);
static Atom (*pXInternAtom)(Display *, const char *, int);
static int (*pXChangeProperty)(Display *, Window, Atom, Atom, int, int, const unsigned char *, int);
static int (*pXSetSelectionOwner)(Display *, Atom, Window, Time);
static int (*pXSendEvent)(Display *, Window, int, long, XEvent *);
static XImage *(*pXGetImage)(Display *, Drawable, int, int, unsigned int, unsigned int, unsigned long, int);
static int (*pXFree)(void *);
static int (*pXDisplayKeycodes)(Display *, int *, int *);
static KeySym *(*pXGetKeyboardMapping)(Display *, KeyCode, int, int *);
static int (*pXChangeKeyboardMapping)(Display *, int, int, KeySym *, int);
static int (*pXSetErrorHandler)(int (*)(Display *, void *));

static int (*pXTestFakeKeyEvent)(Display *, unsigned int, int, unsigned long);
static int (*pXTestFakeButtonEvent)(Display *, unsigned int, int, unsigned long);
static int (*pXTestFakeMotionEvent)(Display *, int, int, int, unsigned long);

static int (*patspi_init)(void);
static void *(*patspi_get_desktop)(int);
static int (*patspi_child_count)(void *, void *);
static void *(*patspi_child)(void *, int, void *);
static char *(*patspi_name)(void *, void *);
static char *(*patspi_role_name)(void *, void *);
static void *(*patspi_state)(void *);
static int (*patspi_contains)(void *, int);
static void *(*patspi_component)(void *);
static void *(*patspi_component_legacy)(void *);
static void *(*patspi_extents)(void *, int, void *);
static void *(*patspi_action)(void *);
static int (*patspi_n_actions)(void *, void *);
static char *(*patspi_action_name)(void *, int, void *);
static int (*patspi_do_action)(void *, int, void *);
static void (*pg_free)(void *);
static void *(*pg_object_ref)(void *);
static void (*pg_object_unref)(void *);

static long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int ignore_error(Display *display, void *event) {
    (void)display;
    (void)event;
    return 0;
}

static void *load_sym(void *lib, const char *name) {
    return lib ? dlsym(lib, name) : NULL;
}

static int load_x(void) {
    void *lib = dlopen("libX11.so.6", RTLD_LAZY);
    if (!lib) return 0;
#define BIND(name, field) field = load_sym(lib, name)
    BIND("XFlush", pXFlush);
    BIND("XNextEvent", pXNextEvent);
    BIND("XPending", pXPending);
    BIND("XOpenDisplay", pXOpenDisplay);
    BIND("XDefaultScreen", pXDefaultScreen);
    BIND("XRootWindow", pXRootWindow);
    BIND("XCreateSimpleWindow", pXCreateSimpleWindow);
    BIND("XChangeWindowAttributes", pXChangeWindowAttributes);
    BIND("XSelectInput", pXSelectInput);
    BIND("XMapWindow", pXMapWindow);
    BIND("XUnmapWindow", pXUnmapWindow);
    BIND("XMoveWindow", pXMoveWindow);
    BIND("XDestroyWindow", pXDestroyWindow);
    BIND("XStoreName", pXStoreName);
    BIND("XRaiseWindow", pXRaiseWindow);
    BIND("XClearWindow", pXClearWindow);
    BIND("XFillRectangle", pXFillRectangle);
    BIND("XFillArc", pXFillArc);
    BIND("XDrawString", pXDrawString);
    BIND("Xutf8DrawString", pXutf8DrawString);
    BIND("XSetForeground", pXSetForeground);
    BIND("XCreateGC", pXCreateGC);
    BIND("XConnectionNumber", pXConnectionNumber);
    BIND("XGrabKey", pXGrabKey);
    BIND("XKeysymToKeycode", pXKeysymToKeycode);
    BIND("XStringToKeysym", pXStringToKeysym);
    BIND("XLookupString", pXLookupString);
    BIND("XSetInputFocus", pXSetInputFocus);
    BIND("XGetInputFocus", pXGetInputFocus);
    BIND("XDisplayWidth", pXDisplayWidth);
    BIND("XDisplayHeight", pXDisplayHeight);
    BIND("XDefaultColormap", pXDefaultColormap);
    BIND("XAllocColor", pXAllocColor);
    BIND("XBlackPixel", pXBlackPixel);
    BIND("XWhitePixel", pXWhitePixel);
    BIND("XCreateFontSet", pXCreateFontSet);
    BIND("XFreeStringList", pXFreeStringList);
    BIND("XInternAtom", pXInternAtom);
    BIND("XChangeProperty", pXChangeProperty);
    BIND("XSetSelectionOwner", pXSetSelectionOwner);
    BIND("XSendEvent", pXSendEvent);
    BIND("XGetImage", pXGetImage);
    BIND("XFree", pXFree);
    BIND("XDisplayKeycodes", pXDisplayKeycodes);
    BIND("XGetKeyboardMapping", pXGetKeyboardMapping);
    BIND("XChangeKeyboardMapping", pXChangeKeyboardMapping);
    BIND("XSetErrorHandler", pXSetErrorHandler);
#undef BIND
    void *xtst = dlopen("libXtst.so.6", RTLD_LAZY);
    pXTestFakeKeyEvent = load_sym(xtst, "XTestFakeKeyEvent");
    pXTestFakeButtonEvent = load_sym(xtst, "XTestFakeButtonEvent");
    pXTestFakeMotionEvent = load_sym(xtst, "XTestFakeMotionEvent");
    return pXOpenDisplay && pXNextEvent && pXCreateSimpleWindow && pXKeysymToKeycode;
}

static void load_atspi(void) {
    void *at = dlopen("libatspi.so.2", RTLD_LAZY);
    void *glib = dlopen("libglib-2.0.so.0", RTLD_LAZY);
    void *gobj = dlopen("libgobject-2.0.so.0", RTLD_LAZY);
    patspi_init = load_sym(at, "atspi_init");
    patspi_get_desktop = load_sym(at, "atspi_get_desktop");
    patspi_child_count = load_sym(at, "atspi_accessible_get_child_count");
    patspi_child = load_sym(at, "atspi_accessible_get_child_at_index");
    patspi_name = load_sym(at, "atspi_accessible_get_name");
    patspi_role_name = load_sym(at, "atspi_accessible_get_role_name");
    patspi_state = load_sym(at, "atspi_accessible_get_state_set");
    patspi_contains = load_sym(at, "atspi_state_set_contains");
    patspi_component = load_sym(at, "atspi_accessible_get_component_iface");
    patspi_component_legacy = load_sym(at, "atspi_accessible_get_component");
    patspi_extents = load_sym(at, "atspi_component_get_extents");
    patspi_action = load_sym(at, "atspi_accessible_get_action_iface");
    if (!patspi_action) patspi_action = load_sym(at, "atspi_accessible_get_action");
    patspi_n_actions = load_sym(at, "atspi_action_get_n_actions");
    patspi_action_name = load_sym(at, "atspi_action_get_action_name");
    patspi_do_action = load_sym(at, "atspi_action_do_action");
    pg_free = load_sym(glib, "g_free");
    if (!pg_free) pg_free = load_sym(at, "g_free");
    pg_object_ref = load_sym(gobj, "g_object_ref");
    pg_object_unref = load_sym(gobj, "g_object_unref");
}

static unsigned long alloc_color(unsigned short r, unsigned short g, unsigned short b, unsigned long fallback) {
    if (!pXAllocColor || !cmap) return fallback;
    XColor color = {0};
    color.red = r;
    color.green = g;
    color.blue = b;
    if (pXAllocColor(dpy, cmap, &color)) return color.pixel;
    return fallback;
}

static void draw_text(Drawable win, int x, int y, const char *text, int bytes) {
    if (!text || bytes <= 0) return;
    if (fonts && pXutf8DrawString) pXutf8DrawString(dpy, win, fonts, gc, x, y, text, bytes);
    else if (pXDrawString) pXDrawString(dpy, win, gc, x, y, text, bytes);
}

static void paint_window(Window win, int w, int h, const char *text, int blue) {
    pXSetForeground(dpy, gc, blue ? color_blue : color_bg);
    pXFillRectangle(dpy, win, gc, 0, 0, (unsigned)w, (unsigned)h);
    pXSetForeground(dpy, gc, color_white);
    draw_text(win, 12, h / 2 + 5, text, text ? (int)strlen(text) : 0);
}

static void redraw_bar(void) {
    pXSetForeground(dpy, gc, color_bg);
    pXFillRectangle(dpy, bar, gc, 0, 0, (unsigned)bar_w, (unsigned)bar_h);
    pXSetForeground(dpy, gc, color_blue);
    pXFillArc(dpy, bar, gc, 16, 16, 10, 10, 0, 360 * 64);
    pXSetForeground(dpy, gc, field[0] ? color_white : color_dim);
    const char *words = field[0] ? field : "Type a command";
    draw_text(bar, 36, 28, words, (int)strlen(words));
    if (status_text[0]) {
        pXSetForeground(dpy, gc, color_dim);
        draw_text(bar, 36, 52, status_text, (int)strlen(status_text));
    }
    pXFlush(dpy);
}

static void set_status(const char *text) {
    snprintf(status_text, sizeof status_text, "%s", text ? text : "");
    if (dpy && bar) redraw_bar();
}

static void post_main(void (*fn)(void *), void *arg) {
    struct Post *item = calloc(1, sizeof *item);
    if (!item) return;
    item->fn = fn;
    item->arg = arg;
    pthread_mutex_lock(&post_mu);
    if (post_tail) post_tail->next = item;
    else post_head = item;
    post_tail = item;
    pthread_mutex_unlock(&post_mu);
    char bit = 1;
    if (wake_w) (void)write(wake_w, &bit, 1);
}

static void drain_posts(void) {
    char bit[32];
    while (read(wake_r, bit, sizeof bit) > 0) {
    }
    for (;;) {
        pthread_mutex_lock(&post_mu);
        struct Post *item = post_head;
        if (item) {
            post_head = item->next;
            if (!post_head) post_tail = NULL;
        }
        pthread_mutex_unlock(&post_mu);
        if (!item) break;
        item->fn(item->arg);
        free(item);
    }
}

static Window make_window(int x, int y, int w, int h) {
    Window win = pXCreateSimpleWindow(dpy, root, x, y, (unsigned)w, (unsigned)h, 0, color_bg, color_bg);
    XSetWindowAttributes attr;
    memset(&attr, 0, sizeof attr);
    attr.override_redirect = 1;
    pXChangeWindowAttributes(dpy, win, CWOverrideRedirect, &attr);
    pXSelectInput(dpy, win, ExposureMask | KeyPressMask | ButtonPressMask | ButtonReleaseMask | ButtonMotionMask);
    pXMapWindow(dpy, win);
    return win;
}

static void remember(void) {
    Window focus = 0;
    int revert = 0;
    pXGetInputFocus(dpy, &focus, &revert);
    if (focus && focus != bar && focus != review_win && focus != label_win && focus != marker_win) previous = focus;
}

static void show_bar(void) {
    remember();
    pXMapWindow(dpy, bar);
    pXRaiseWindow(dpy, bar);
    pXSetInputFocus(dpy, bar, RevertToParent, 0);
    redraw_bar();
}

static void hide_bar(void) { pXUnmapWindow(dpy, bar); }

static void drop_kept(void) {
    for (int i = 0; i < kept_count; i++) {
        if (kept[i] && pg_object_unref) pg_object_unref(kept[i]);
        kept[i] = NULL;
    }
    kept_count = 0;
}

static void hide_badges(void) {
    for (int i = 0; i < badge_count; i++) {
        if (badges[i]) pXDestroyWindow(dpy, badges[i]);
        badges[i] = 0;
    }
    badge_count = 0;
    badges_until = 0;
}

static void close_review(void) {
    if (review_win) pXDestroyWindow(dpy, review_win);
    review_win = 0;
}

static int spawn_name(const char *name, char *const *extra) {
    pid_t pid = 0;
    char *argv[6];
    int n = 0;
    argv[n++] = (char *)name;
    if (extra) {
        for (int i = 0; extra[i] && n < 5; i++) argv[n++] = extra[i];
    }
    argv[n] = NULL;
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
#ifdef POSIX_SPAWN_SETSID
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID);
#endif
    int rc = posix_spawnp(&pid, name, NULL, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    return rc == 0;
}

static int spawn_one(const char *name) { return spawn_name(name, NULL); }

static int spawn_xdg(const char *path) {
    char *args[] = {(char *)path, NULL};
    return spawn_name("xdg-open", args);
}

static int user_dir(const char *key, char *out, size_t cap) {
    const char *home = getenv("HOME");
    if (!home) return 0;
    char file[512];
    snprintf(file, sizeof file, "%s/.config/user-dirs.dirs", home);
    FILE *fp = fopen(file, "r");
    if (fp) {
        char line[512];
        while (fgets(line, sizeof line, fp)) {
            if (strncmp(line, key, strlen(key)) != 0) continue;
            char *quote = strchr(line, '"');
            if (!quote) continue;
            char *end = strchr(quote + 1, '"');
            if (!end) continue;
            *end = 0;
            const char *body = quote + 1;
            if (strncmp(body, "$HOME", 5) == 0) snprintf(out, cap, "%s%s", home, body + 5);
            else snprintf(out, cap, "%s", body);
            fclose(fp);
            return 1;
        }
        fclose(fp);
    }
    return 0;
}

static int open_folder(int id) {
    const char *key = "XDG_DESKTOP_DIR";
    const char *fallback = "Desktop";
    if (id == 1) {
        key = "XDG_DOWNLOAD_DIR";
        fallback = "Downloads";
    } else if (id == 2) {
        key = "XDG_DOCUMENTS_DIR";
        fallback = "Documents";
    } else if (id == 3) {
        key = "XDG_PICTURES_DIR";
        fallback = "Pictures";
    } else if (id == 4) {
        key = "XDG_VIDEOS_DIR";
        fallback = "Videos";
    } else if (id != 0) return 0;
    char path[512];
    if (!user_dir(key, path, sizeof path)) {
        const char *home = getenv("HOME");
        if (!home) return 0;
        snprintf(path, sizeof path, "%s/%s", home, fallback);
    }
    return spawn_xdg(path);
}

static int open_any(const char **names) {
    for (int i = 0; names[i]; i++) {
        if (spawn_one(names[i])) return 1;
    }
    return 0;
}

static int open_program(int id) {
    if (id == 0) {
        const char *names[] = {"gnome-calendar", "korganizer", NULL};
        return open_any(names);
    }
    if (id == 1) {
        const char *names[] = {"thunderbird", "evolution", "geary", NULL};
        return open_any(names);
    }
    if (id == 2) {
        const char *names[] = {"gnome-calculator", "kcalc", "galculator", NULL};
        return open_any(names);
    }
    if (id == 3 || id == 12) {
        const char *names[] = {"gnome-text-editor", "gedit", "kate", "xed", "mousepad", NULL};
        return open_any(names);
    }
    if (id == 4) {
        const char *home = getenv("HOME");
        return home && spawn_xdg(home);
    }
    if (id == 5) {
        const char *names[] = {"x-www-browser", "firefox", "chromium", "chromium-browser", "google-chrome", "google-chrome-stable", NULL};
        return open_any(names);
    }
    if (id == 6) {
        const char *names[] = {"gnome-control-center", "systemsettings", "xfce4-settings-manager", NULL};
        return open_any(names);
    }
    if (id == 7) {
        const char *names[] = {"gnome-music", "rhythmbox", NULL};
        return open_any(names);
    }
    if (id == 8) {
        const char *names[] = {"cheese", "snapshot", "kamoso", NULL};
        return open_any(names);
    }
    if (id == 9) return spawn_one("spotify");
    if (id == 10) {
        const char *names[] = {"google-chrome", "google-chrome-stable", "chromium", "chromium-browser", NULL};
        return open_any(names);
    }
    if (id == 11) return spawn_one("slack");
    return 0;
}

static void tap_key(KeyCode code, int down) {
    if (pXTestFakeKeyEvent && code) pXTestFakeKeyEvent(dpy, code, down, 0);
}

static KeyCode code_of(const char *name) {
    KeySym sym = pXStringToKeysym(name);
    if (!sym) return 0;
    return pXKeysymToKeycode(dpy, sym);
}

static int post_chord(const char *chord) {
    if (!pXTestFakeKeyEvent) return 0;
    char buf[96];
    snprintf(buf, sizeof buf, "%s", chord ? chord : "");
    char *parts[5];
    int count = 0;
    char *cursor = buf;
    while (count < 5 && cursor && cursor[0]) {
        parts[count++] = cursor;
        char *plus = strchr(cursor, '+');
        if (!plus) break;
        *plus = 0;
        cursor = plus + 1;
    }
    KeyCode codes[5];
    for (int i = 0; i < count; i++) {
        const char *name = parts[i];
        if (!strcmp(name, "primary") || !strcmp(name, "ctrl")) name = "Control_L";
        else if (!strcmp(name, "alt")) name = "Alt_L";
        else if (!strcmp(name, "shift")) name = "Shift_L";
        else if (!strcmp(name, "meta")) name = "Super_L";
        else if (!strcmp(name, "enter")) name = "Return";
        else if (!strcmp(name, "pageup")) name = "Page_Up";
        else if (!strcmp(name, "pagedown")) name = "Page_Down";
        else if (!strcmp(name, ",")) name = "comma";
        else if (!strcmp(name, ".")) name = "period";
        else if (!strcmp(name, "/")) name = "slash";
        else if (!strcmp(name, "=")) name = "equal";
        else if (!strcmp(name, "-")) name = "minus";
        else if (!strcmp(name, "[")) name = "bracketleft";
        else if (!strcmp(name, "]")) name = "bracketright";
        codes[i] = code_of(name);
        if (!codes[i] && parts[i][0] && !parts[i][1]) {
            char one[2] = {parts[i][0], 0};
            codes[i] = code_of(one);
        }
        if (!codes[i]) return 0;
    }
    for (int i = 0; i < count; i++) tap_key(codes[i], 1);
    for (int i = count - 1; i >= 0; i--) tap_key(codes[i], 0);
    pXFlush(dpy);
    return 1;
}

static int type_codepoint(unsigned cp) {
    if (!pXTestFakeKeyEvent || !pXChangeKeyboardMapping) return 0;
    KeySym sym = 0x01000000u + cp;
    KeyCode code = pXKeysymToKeycode(dpy, sym);
    int min_k = 8, max_k = 255, per = 1;
    KeySym *old = NULL;
    int changed = 0;
    if (!code && pXDisplayKeycodes && pXGetKeyboardMapping) {
        pXDisplayKeycodes(dpy, &min_k, &max_k);
        code = (KeyCode)max_k;
        old = pXGetKeyboardMapping(dpy, code, 1, &per);
        pXChangeKeyboardMapping(dpy, code, 1, &sym, 1);
        pXFlush(dpy);
        changed = 1;
    }
    if (!code) return 0;
    tap_key(code, 1);
    tap_key(code, 0);
    if (changed && old) {
        pXChangeKeyboardMapping(dpy, code, per, old, 1);
        pXFree(old);
    }
    return 1;
}

static int decode_utf8(const unsigned char **cursor, unsigned *cp) {
    const unsigned char *p = *cursor;
    if (*p < 0x80) {
        *cp = *p;
        *cursor = p + 1;
        return 1;
    }
    int need = 0;
    unsigned value = 0;
    if ((*p & 0xe0) == 0xc0) {
        need = 2;
        value = *p & 0x1f;
    } else if ((*p & 0xf0) == 0xe0) {
        need = 3;
        value = *p & 0x0f;
    } else if ((*p & 0xf8) == 0xf0) {
        need = 4;
        value = *p & 0x07;
    } else return 0;
    for (int i = 1; i < need; i++) {
        if ((p[i] & 0xc0) != 0x80) return 0;
        value = (value << 6) | (p[i] & 0x3f);
    }
    *cp = value;
    *cursor = p + need;
    return 1;
}

static int post_text(const char *text) {
    const unsigned char *cursor = (const unsigned char *)(text ? text : "");
    while (*cursor) {
        unsigned cp = 0;
        if (!decode_utf8(&cursor, &cp)) return 0;
        if (!type_codepoint(cp)) return 0;
    }
    pXFlush(dpy);
    return 1;
}

static void click_button(int button, int count) {
    if (!pXTestFakeButtonEvent) return;
    if (count < 1) count = 1;
    for (int i = 0; i < count; i++) {
        pXTestFakeButtonEvent(dpy, (unsigned)button, 1, 0);
        pXTestFakeButtonEvent(dpy, (unsigned)button, 0, 0);
    }
    pXFlush(dpy);
}

static int post_click(int button, int count) {
    click_button(button == 1 ? 3 : 1, count);
    return pXTestFakeButtonEvent != NULL;
}

static int post_scroll(int dy) {
    if (!pXTestFakeButtonEvent) return 0;
    int button = dy > 0 ? 5 : 4;
    int times = abs(dy) / 80;
    if (times < 1) times = 1;
    if (times > 30) times = 30;
    click_button(button, times);
    return 1;
}

static int has_state(void *obj, int state) {
    if (!obj || !patspi_state || !patspi_contains) return 0;
    void *set = patspi_state(obj);
    int yes = set && patspi_contains(set, state);
    if (set && pg_object_unref) pg_object_unref(set);
    return yes;
}

static const char *canonical_role(const char *role) {
    if (!role) return NULL;
    if (strstr(role, "check")) return "checkbox";
    if (strstr(role, "radio")) return "radio";
    if (strstr(role, "menu item") || strstr(role, "menu-item")) return "menuitem";
    if (strstr(role, "page tab") || strcmp(role, "tab") == 0) return "tab";
    if (strstr(role, "toggle")) return "switch";
    if (strstr(role, "link")) return "link";
    if (strstr(role, "button")) return "button";
    return NULL;
}

static void *component_of(void *obj) {
    if (patspi_component) return patspi_component(obj);
    if (patspi_component_legacy) return patspi_component_legacy(obj);
    return NULL;
}

static void walk(void *el, int depth) {
    if (!el || depth > 14 || kept_count >= 64 || !patspi_name) return;
    char *name = patspi_name(el, NULL);
    char *role = patspi_role_name ? patspi_role_name(el, NULL) : NULL;
    const char *canon = canonical_role(role);
    void *comp = component_of(el);
    int *rect = comp && patspi_extents ? patspi_extents(comp, 0, NULL) : NULL;
    if (canon && name && name[0] && rect && rect[2] >= 3 && rect[3] >= 3 && kept_count < 64) {
        if (pg_object_ref) pg_object_ref(el);
        kept[kept_count] = el;
        OdControl *slot = &shown[kept_count];
        memset(slot, 0, sizeof *slot);
        slot->x = rect[0];
        slot->y = rect[1];
        slot->width = rect[2];
        slot->height = rect[3];
        slot->index = kept_count;
        snprintf(slot->name, sizeof slot->name, "%s", name);
        snprintf(slot->role, sizeof slot->role, "%s", canon);
        kept_count++;
    }
    if (rect && pg_free) pg_free(rect);
    if (name && pg_free) pg_free(name);
    if (role && pg_free) pg_free(role);
    if (!patspi_child_count || !patspi_child) return;
    int n = patspi_child_count(el, NULL);
    for (int i = 0; i < n && kept_count < 64; i++) {
        void *child = patspi_child(el, i, NULL);
        if (!child) continue;
        walk(child, depth + 1);
        if (pg_object_unref) pg_object_unref(child);
    }
}

static int same_box(double x, double y, double w, double h, int *rect) {
    return abs((int)x - rect[0]) < 12 && abs((int)y - rect[1]) < 12 && abs((int)w - rect[2]) < 12 && abs((int)h - rect[3]) < 12;
}

static int activate_kept(int index) {
    if (index < 0 || index >= kept_count || !kept[index]) return 0;
    void *el = kept[index];
    char *name = patspi_name ? patspi_name(el, NULL) : NULL;
    void *comp = component_of(el);
    int *rect = comp && patspi_extents ? patspi_extents(comp, 0, NULL) : NULL;
    int live = name && rect && strcmp(name, shown[index].name) == 0 && same_box(shown[index].x, shown[index].y, shown[index].width, shown[index].height, rect);
    int pressed = 0;
    if (live && patspi_action && patspi_do_action && patspi_n_actions && patspi_action_name) {
        void *action = patspi_action(el);
        int n = action ? patspi_n_actions(action, NULL) : 0;
        for (int i = 0; i < n && !pressed; i++) {
            char *label = patspi_action_name(action, i, NULL);
            if (label && (strcmp(label, "click") == 0 || strcmp(label, "press") == 0)) pressed = patspi_do_action(action, i, NULL);
            if (label && pg_free) pg_free(label);
        }
        if (action && pg_object_unref) pg_object_unref(action);
    }
    if (live && !pressed && rect && pXTestFakeMotionEvent && pXTestFakeButtonEvent) {
        pXTestFakeMotionEvent(dpy, screen, rect[0] + rect[2] / 2, rect[1] + rect[3] / 2, 0);
        click_button(1, 1);
        pressed = 1;
    }
    if (name && pg_free) pg_free(name);
    if (rect && pg_free) pg_free(rect);
    return pressed;
}

static void finish_review(int allowed) {
    int confirm = review_confirm;
    int index = review_index;
    close_review();
    hide_badges();
    if (confirm) {
        opendive_confirm_result(allowed);
        return;
    }
    int pressed = allowed && activate_kept(index);
    drop_kept();
    opendive_set_busy(false);
    set_status(pressed ? "Done" : (allowed ? "That control moved. Try \xe2\x80\x9cshow numbers\xe2\x80\x9d." : "Not sent."));
    show_bar();
}

static void ask(const char *title, const char *detail, int confirm, int index) {
    close_review();
    review_confirm = confirm;
    review_index = index;
    snprintf(review_title, sizeof review_title, "%s", title ? title : "Do this?");
    snprintf(review_detail, sizeof review_detail, "%s", detail ? detail : "");
    int width = pXDisplayWidth(dpy, screen);
    review_win = make_window((width - 380) / 2, 80, 380, 112);
    pXRaiseWindow(dpy, review_win);
    pXSetInputFocus(dpy, review_win, RevertToParent, 0);
}

static void paint_review(void) {
    pXSetForeground(dpy, gc, color_bg);
    pXFillRectangle(dpy, review_win, gc, 0, 0, 380, 112);
    pXSetForeground(dpy, gc, color_white);
    draw_text(review_win, 16, 28, review_title, (int)strlen(review_title));
    pXSetForeground(dpy, gc, color_dim);
    draw_text(review_win, 16, 52, review_detail, (int)strlen(review_detail));
    pXSetForeground(dpy, gc, color_white);
    pXFillRectangle(dpy, review_win, gc, 16, 70, 110, 30);
    pXFillRectangle(dpy, review_win, gc, 254, 70, 110, 30);
    pXSetForeground(dpy, gc, color_bg);
    draw_text(review_win, 44, 90, "Cancel", 6);
    draw_text(review_win, 286, 90, "Allow", 5);
    pXFlush(dpy);
}

static void *active_window(void) {
    if (!patspi_get_desktop || !patspi_child_count || !patspi_child) return NULL;
    void *desktop = patspi_get_desktop(0);
    if (!desktop) return NULL;
    int apps = patspi_child_count(desktop, NULL);
    void *found = NULL;
    for (int i = 0; i < apps && !found; i++) {
        void *app = patspi_child(desktop, i, NULL);
        if (!app) continue;
        if (has_state(app, 1)) {
            int windows = patspi_child_count(app, NULL);
            for (int j = 0; j < windows && !found; j++) {
                void *win = patspi_child(app, j, NULL);
                if (!win) continue;
                if (has_state(win, 1)) found = pg_object_ref ? pg_object_ref(win) : win;
                if (pg_object_unref) pg_object_unref(win);
            }
        }
        if (pg_object_unref) pg_object_unref(app);
    }
    if (pg_object_unref) pg_object_unref(desktop);
    return found;
}

static uint32_t crc_table[256];
static int crc_ready;

static uint32_t crc32(const unsigned char *data, size_t n) {
    if (!crc_ready) {
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) c = (c & 1) ? 0xedb88320u ^ (c >> 1) : c >> 1;
            crc_table[i] = c;
        }
        crc_ready = 1;
    }
    uint32_t c = 0xffffffffu;
    for (size_t i = 0; i < n; i++) c = crc_table[(c ^ data[i]) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffu;
}

static uint32_t adler32(const unsigned char *data, size_t n) {
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < n; i++) {
        a = (a + data[i]) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

static void put_be32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)(v >> 24);
    p[1] = (unsigned char)(v >> 16);
    p[2] = (unsigned char)(v >> 8);
    p[3] = (unsigned char)v;
}

static size_t png_chunk(unsigned char *out, const char *type, const unsigned char *data, size_t n) {
    put_be32(out, (uint32_t)n);
    memcpy(out + 4, type, 4);
    if (n) memcpy(out + 8, data, n);
    unsigned char *crc_bytes = out + 4;
    put_be32(out + 8 + n, crc32(crc_bytes, 4 + n));
    return 12 + n;
}

static int channel(unsigned long pix, unsigned long mask) {
    if (!mask) return 0;
    int shift = 0;
    unsigned long m = mask;
    while (m && !(m & 1)) {
        m >>= 1;
        shift++;
    }
    int bits = 0;
    unsigned long n = m;
    while (n) {
        bits++;
        n >>= 1;
    }
    int value = (int)((pix & mask) >> shift);
    if (bits > 8) value >>= bits - 8;
    else if (bits && bits < 8) value <<= 8 - bits;
    return value & 255;
}

static void copy_screenshot(void) {
    int w = pXDisplayWidth(dpy, screen);
    int h = pXDisplayHeight(dpy, screen);
    XImage *image = pXGetImage(dpy, root, 0, 0, (unsigned)w, (unsigned)h, ~0UL, ZPixmap);
    if (!image) {
        set_status("Let OpenDive see the screen, then try again.");
        opendive_set_busy(false);
        return;
    }
    size_t raw_n = (size_t)h * ((size_t)w * 3 + 1);
    unsigned char *raw = malloc(raw_n);
    size_t stored_cap = raw_n + (raw_n / 65535 + 1) * 5 + 16;
    unsigned char *stored = malloc(stored_cap);
    size_t png_cap = stored_cap + 128;
    unsigned char *out = malloc(png_cap);
    if (!raw || !stored || !out) {
        free(raw);
        free(stored);
        free(out);
        if (image->f.destroy_image) image->f.destroy_image(image);
        set_status("Let OpenDive see the screen, then try again.");
        opendive_set_busy(false);
        return;
    }
    size_t raw_at = 0;
    for (int y = 0; y < h; y++) {
        raw[raw_at++] = 0;
        for (int x = 0; x < w; x++) {
            unsigned long pix;
            if (image->bits_per_pixel == 32 && image->data) {
                unsigned char *p = (unsigned char *)image->data + y * image->bytes_per_line + x * 4;
                pix = image->byte_order == 0
                          ? (unsigned long)p[0] | ((unsigned long)p[1] << 8) | ((unsigned long)p[2] << 16) | ((unsigned long)p[3] << 24)
                          : (unsigned long)p[3] | ((unsigned long)p[2] << 8) | ((unsigned long)p[1] << 16) | ((unsigned long)p[0] << 24);
            } else pix = image->f.get_pixel(image, x, y);
            raw[raw_at++] = (unsigned char)channel(pix, image->red_mask);
            raw[raw_at++] = (unsigned char)channel(pix, image->green_mask);
            raw[raw_at++] = (unsigned char)channel(pix, image->blue_mask);
        }
    }
    if (image->f.destroy_image) image->f.destroy_image(image);
    size_t stored_at = 0;
    stored[stored_at++] = 0x78;
    stored[stored_at++] = 0x01;
    size_t off = 0;
    while (off < raw_n) {
        size_t chunk = raw_n - off;
        if (chunk > 65535) chunk = 65535;
        int last = off + chunk == raw_n;
        stored[stored_at++] = last ? 1 : 0;
        stored[stored_at++] = (unsigned char)(chunk & 255);
        stored[stored_at++] = (unsigned char)((chunk >> 8) & 255);
        unsigned nlen = (unsigned)(chunk ^ 0xffff);
        stored[stored_at++] = (unsigned char)(nlen & 255);
        stored[stored_at++] = (unsigned char)((nlen >> 8) & 255);
        memcpy(stored + stored_at, raw + off, chunk);
        stored_at += chunk;
        off += chunk;
    }
    uint32_t adler = adler32(raw, raw_n);
    put_be32(stored + stored_at, adler);
    stored_at += 4;
    free(raw);
    size_t at = 0;
    memcpy(out + at, "\x89PNG\r\n\x1a\n", 8);
    at += 8;
    unsigned char ihdr[13];
    put_be32(ihdr, (uint32_t)w);
    put_be32(ihdr + 4, (uint32_t)h);
    ihdr[8] = 8;
    ihdr[9] = 2;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    at += png_chunk(out + at, "IHDR", ihdr, 13);
    at += png_chunk(out + at, "IDAT", stored, stored_at);
    at += png_chunk(out + at, "IEND", NULL, 0);
    free(stored);
    free(png);
    png = out;
    png_len = at;
    pXSetSelectionOwner(dpy, atom_clipboard, bar, 0);
    pXFlush(dpy);
    set_status("Screenshot copied");
    opendive_set_busy(false);
}

static void selection_request(XSelectionRequestEvent *req) {
    XEvent notify;
    memset(&notify, 0, sizeof notify);
    notify.type = SelectionNotify;
    notify.xselection.requestor = req->requestor;
    notify.xselection.selection = req->selection;
    notify.xselection.target = req->target;
    notify.xselection.time = req->time;
    Atom property = req->property ? req->property : req->target;
    int ok = 0;
    if (req->target == atom_targets && png) {
        Atom list[2] = {atom_targets, atom_png};
        pXChangeProperty(dpy, req->requestor, property, (Atom)4, 32, PropModeReplace, (unsigned char *)list, 2);
        ok = 1;
    } else if (req->target == atom_png && png) {
        pXChangeProperty(dpy, req->requestor, property, atom_png, 8, PropModeReplace, png, (int)png_len);
        ok = 1;
    }
    notify.xselection.property = ok ? property : 0;
    pXSendEvent(dpy, req->requestor, 0, 0, &notify);
    pXFlush(dpy);
}

static void submit_field(void) {
    if (busy || !field[0]) return;
    if (strlen(field) > 5000) {
        set_status("That command is too long.");
        return;
    }
    busy = 1;
    opendive_on_submit(field);
}

static void backspace(void) {
    size_t n = strlen(field);
    if (!n) return;
    n--;
    while (n > 0 && ((unsigned char)field[n] & 0xc0) == 0x80) n--;
    field[n] = 0;
}

static void on_key(XKeyEvent *key) {
    if ((key->state & ControlMask) && key->keycode == pXKeysymToKeycode(dpy, pXStringToKeysym("space"))) {
        Window focus = 0;
        int revert = 0;
        pXGetInputFocus(dpy, &focus, &revert);
        if (focus == bar) hide_bar();
        else show_bar();
        return;
    }
    if (key->window == review_win) {
        KeySym sym = 0;
        pXLookupString(key, NULL, 0, &sym, NULL);
        if (sym == pXStringToKeysym("Escape") || sym == pXStringToKeysym("Return")) finish_review(0);
        return;
    }
    if (key->window != bar) return;
    char buf[32];
    KeySym sym = 0;
    int n = pXLookupString(key, buf, (int)sizeof buf, &sym, NULL);
    if (sym == pXStringToKeysym("Escape")) {
        hide_bar();
        return;
    }
    if (sym == pXStringToKeysym("Return") || sym == pXStringToKeysym("KP_Enter")) {
        submit_field();
        return;
    }
    if (sym == pXStringToKeysym("BackSpace")) {
        backspace();
        redraw_bar();
        return;
    }
    if ((key->state & ControlMask) || n <= 0) return;
    size_t have = strlen(field);
    if (have + (size_t)n >= sizeof field) return;
    memcpy(field + have, buf, (size_t)n);
    field[have + (size_t)n] = 0;
    redraw_bar();
}

static void on_button(XButtonEvent *button) {
    if (button->window == review_win && button->type == ButtonPress) {
        if (button->y >= 70 && button->x >= 254) finish_review(1);
        else if (button->y >= 70 && button->x < 140) finish_review(0);
        return;
    }
    if (button->window != bar) return;
    if (button->type == ButtonRelease) {
        dragging = 0;
        return;
    }
    if (button->x >= bar_w - 40) {
        opendive_toggle_listen();
        return;
    }
    dragging = 1;
    drag_px = button->x_root;
    drag_py = button->y_root;
    drag_wx = bar_x;
    drag_wy = bar_y;
}

static void expire(void) {
    long now = now_ms();
    if (label_win && label_until && now >= label_until) {
        pXDestroyWindow(dpy, label_win);
        label_win = 0;
        label_until = 0;
    }
    if (marker_win && marker_until && now >= marker_until) {
        pXDestroyWindow(dpy, marker_win);
        marker_win = 0;
        marker_until = 0;
    }
    if (badge_count && badges_until && now >= badges_until) {
        hide_badges();
        opendive_numbers_expired();
    }
}

static void run_loop(void) {
    int xfd = pXConnectionNumber(dpy);
    for (;;) {
        while (pXPending(dpy)) {
            XEvent ev;
            memset(&ev, 0, sizeof ev);
            pXNextEvent(dpy, &ev);
            if (ev.type == Expose) {
                if (ev.xany.window == bar) redraw_bar();
                else if (ev.xany.window == review_win) paint_review();
                else if (ev.xany.window == label_win) paint_window(label_win, 320, 44, label_text, 1);
                else if (ev.xany.window == marker_win) paint_window(marker_win, 220, 32, marker_text, 1);
                else {
                    for (int i = 0; i < badge_count; i++) {
                        if (badges[i] == ev.xany.window) paint_window(badges[i], 28, 22, badge_title[i], 1);
                    }
                }
            } else if (ev.type == KeyPress) on_key(&ev.xkey);
            else if (ev.type == ButtonPress || ev.type == ButtonRelease) on_button(&ev.xbutton);
            else if (ev.type == MotionNotify && dragging) {
                bar_x = drag_wx + ev.xmotion.x_root - drag_px;
                bar_y = drag_wy + ev.xmotion.y_root - drag_py;
                pXMoveWindow(dpy, bar, bar_x, bar_y);
            } else if (ev.type == SelectionRequest) selection_request(&ev.xselectionrequest);
            else if (ev.type == SelectionClear) {
                free(png);
                png = NULL;
                png_len = 0;
            }
        }
        drain_posts();
        expire();
        long wait = 1000;
        long now = now_ms();
        if (label_until > now && label_until - now < wait) wait = label_until - now;
        if (marker_until > now && marker_until - now < wait) wait = marker_until - now;
        if (badges_until > now && badges_until - now < wait) wait = badges_until - now;
        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(xfd, &fds);
        FD_SET(wake_r, &fds);
        struct timeval tv = {.tv_sec = wait / 1000, .tv_usec = (wait % 1000) * 1000};
        int maxfd = xfd > wake_r ? xfd : wake_r;
        select(maxfd + 1, &fds, NULL, NULL, &tv);
    }
}

typedef struct {
    int action, arg0, arg1;
    char *text;
    char *ok;
} Job;

static void run_job(Job *job) {
    int ok = 0;
    const char *failure = "That did not work.";
    if (job->action == OD_LABEL) {
        snprintf(label_text, sizeof label_text, "%s", job->text ? job->text : "");
        if (label_win) pXDestroyWindow(dpy, label_win);
        int width = (int)strlen(label_text) * 10 + 36;
        if (width < 80) width = 80;
        if (width > 520) width = 520;
        int screen_w = pXDisplayWidth(dpy, screen);
        int screen_h = pXDisplayHeight(dpy, screen);
        label_win = make_window((screen_w - width) / 2, (screen_h - 44) / 2, width, 44);
        paint_window(label_win, width, 44, label_text, 1);
        label_until = now_ms() + 7000;
        ok = 1;
    } else if (job->action == OD_OPEN_FOLDER) {
        ok = open_folder(job->arg0);
        if (!ok) failure = "Could not open that folder.";
    } else if (job->action == OD_OPEN_APP) {
        ok = open_program(job->arg0);
        if (!ok) failure = "Could not find that app.";
    } else if (job->action == OD_SCROLL || job->action == OD_CLICK || job->action == OD_PRESS || job->action == OD_TYPE) {
        if (!previous) failure = "Focus a window, then try again.";
        else if (!pXTestFakeKeyEvent) failure = "This session can't receive clicks. An X11 session is required.";
        else {
            pXSetInputFocus(dpy, previous, RevertToParent, 0);
            pXRaiseWindow(dpy, previous);
            pXFlush(dpy);
            usleep(80 * 1000);
            if (job->action == OD_SCROLL) ok = post_scroll(job->arg0);
            else if (job->action == OD_CLICK) ok = post_click(job->arg0, job->arg1 > 0 ? job->arg1 : 1);
            else if (job->action == OD_PRESS) ok = post_chord(job->text);
            else ok = post_text(job->text);
        }
    } else failure = "Not in this build yet.";
    set_status(ok ? (job->ok && job->ok[0] ? job->ok : "Done") : failure);
    opendive_set_busy(false);
    if (!ok) show_bar();
    opendive_note_done(job->action, job->arg0, job->arg1, ok);
    free(job->text);
    free(job->ok);
    free(job);
}

static int executable(const char *path) { return path && path[0] && access(path, X_OK) == 0; }

static int find_agent(char *out, size_t cap) {
    const char *override = getenv("OPENDIVE_AGENT");
    if (executable(override)) {
        snprintf(out, cap, "%s", override);
        return 1;
    }
    const char *home = getenv("HOME");
    if (home) {
        snprintf(out, cap, "%s/.local/bin/claude", home);
        if (executable(out)) return 1;
    }
    const char *path = getenv("PATH");
    if (!path) return 0;
    char copy[4096];
    snprintf(copy, sizeof copy, "%s", path);
    for (char *dir = strtok(copy, ":"); dir; dir = strtok(NULL, ":")) {
        snprintf(out, cap, "%s/claude", dir);
        if (executable(out)) return 1;
    }
    return 0;
}

static void agent_done(void *arg) {
    char *packed = arg;
    opendive_agent_result(packed[0], packed + 1);
    free(packed);
}

static void *agent_thread(void *arg) {
    char *program = ((char **)arg)[0];
    char *request = ((char **)arg)[1];
    free(arg);
    int inpipe[2] = {-1, -1};
    int outpipe[2] = {-1, -1};
    char *json = calloc(1, 262145);
    int code = 2;
    if (json && pipe(inpipe) == 0 && pipe(outpipe) == 0) {
        posix_spawn_file_actions_t actions;
        posix_spawn_file_actions_init(&actions);
        posix_spawn_file_actions_adddup2(&actions, inpipe[0], STDIN_FILENO);
        posix_spawn_file_actions_adddup2(&actions, outpipe[1], STDOUT_FILENO);
        posix_spawn_file_actions_addclose(&actions, inpipe[1]);
        posix_spawn_file_actions_addclose(&actions, outpipe[0]);
        char *argv[] = {program, "-p", "--output-format", "json", "--json-schema", (char *)od_agent_schema, "--tools", "", "--max-turns", "1",
                        (char *)od_agent_instruction, NULL};
        pid_t pid = 0;
        int spawned = posix_spawn(&pid, program, &actions, NULL, argv, environ);
        posix_spawn_file_actions_destroy(&actions);
        close(inpipe[0]);
        close(outpipe[1]);
        if (spawned == 0) {
            if (strlen(request) > 4000) request[4000] = 0;
            const char *prefix = "Request:\n";
            (void)write(inpipe[1], prefix, strlen(prefix));
            (void)write(inpipe[1], request, strlen(request));
            close(inpipe[1]);
            inpipe[1] = -1;
            size_t used = 0;
            long start = now_ms();
            while (used < 262144) {
                struct pollfd p = {.fd = outpipe[0], .events = POLLIN};
                if (poll(&p, 1, 200) > 0) {
                    ssize_t n = read(outpipe[0], json + used, 262144 - used);
                    if (n <= 0) break;
                    used += (size_t)n;
                }
                int status = 0;
                pid_t done = waitpid(pid, &status, WNOHANG);
                if (done == pid && !(p.revents & POLLIN)) {
                    code = WIFEXITED(status) && WEXITSTATUS(status) == 0 && used ? 0 : 2;
                    break;
                }
                if (now_ms() - start > 90000) {
                    kill(pid, SIGTERM);
                    break;
                }
            }
            json[used] = 0;
            int status = 0;
            waitpid(pid, &status, 0);
            if (code != 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0 && used) code = 0;
        }
    }
    if (inpipe[1] >= 0) close(inpipe[1]);
    if (outpipe[0] >= 0) close(outpipe[0]);
    free(program);
    free(request);
    char *packed = malloc(262146);
    if (packed) {
        packed[0] = (char)code;
        if (code == 0 && json) memcpy(packed + 1, json, strlen(json) + 1);
        else packed[1] = 0;
        post_main(agent_done, packed);
    }
    free(json);
    return NULL;
}

void opendive_run(void) {
    const char *display = getenv("DISPLAY");
    if (!display || !display[0]) {
        fprintf(stderr, "OpenDive needs an X11 session. Wayland alone is not supported in this build.\n");
        return;
    }
    setlocale(LC_CTYPE, "");
    if (!load_x()) {
        fprintf(stderr, "OpenDive could not load X11.\n");
        return;
    }
    load_atspi();
    if (pXSetErrorHandler) pXSetErrorHandler(ignore_error);
    dpy = pXOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "OpenDive could not open the X11 display.\n");
        return;
    }
    screen = pXDefaultScreen(dpy);
    root = pXRootWindow(dpy, screen);
    cmap = pXDefaultColormap ? pXDefaultColormap(dpy, screen) : 0;
    color_bg = alloc_color(0x1010, 0x1c1c, 0x3a3a, pXBlackPixel(dpy, screen));
    color_text = alloc_color(0xffff, 0xffff, 0xffff, pXWhitePixel(dpy, screen));
    color_white = color_text;
    color_dim = alloc_color(0xd3d3, 0xe3e3, 0xfafa, color_text);
    color_blue = alloc_color(0x2626, 0x8b8b, 0xffff, color_text);
    int width = pXDisplayWidth(dpy, screen);
    bar_x = (width - bar_w) / 2;
    bar = make_window(bar_x, bar_y, bar_w, bar_h);
    pXStoreName(dpy, bar, "OpenDive");
    gc = pXCreateGC(dpy, bar, 0, NULL);
    char **missing = NULL;
    int missing_count = 0;
    char *def = NULL;
    if (pXCreateFontSet) fonts = pXCreateFontSet(dpy, "-*-sans-*-medium-r-*-*-14-*-*-*-*-*-*-*,fixed", &missing, &missing_count, &def);
    if (missing && pXFreeStringList) pXFreeStringList(missing);
    atom_clipboard = pXInternAtom(dpy, "CLIPBOARD", 0);
    atom_targets = pXInternAtom(dpy, "TARGETS", 0);
    atom_png = pXInternAtom(dpy, "image/png", 0);
    int pipefd[2];
    if (pipe(pipefd) == 0) {
        wake_r = pipefd[0];
        wake_w = pipefd[1];
        fcntl(wake_r, F_SETFL, O_NONBLOCK);
    }
    KeyCode space = pXKeysymToKeycode(dpy, pXStringToKeysym("space"));
    unsigned mods[] = {ControlMask, ControlMask | LockMask, ControlMask | Mod2Mask, ControlMask | LockMask | Mod2Mask};
    for (size_t i = 0; i < 4; i++) pXGrabKey(dpy, space, mods[i], root, 0, GrabModeAsync, GrabModeAsync);
    pXSelectInput(dpy, root, KeyPressMask);
    redraw_bar();
    run_loop();
}

void opendive_set_status(const char *utf8) { set_status(utf8); }
void opendive_set_busy(bool busy_flag) { busy = busy_flag; }
int32_t opendive_previous_pid(void) { return previous ? 1 : 0; }
void opendive_activate_previous(void) {
    if (previous) {
        pXSetInputFocus(dpy, previous, RevertToParent, 0);
        pXRaiseWindow(dpy, previous);
        pXFlush(dpy);
    }
}
void opendive_focus_bar(void) { show_bar(); }
void opendive_clear_field(void) {
    field[0] = 0;
    if (bar) redraw_bar();
}
void opendive_set_field(const char *utf8) {
    snprintf(field, sizeof field, "%s", utf8 ? utf8 : "");
    if (bar) redraw_bar();
}
void opendive_set_listening(bool on) { (void)on; }
void opendive_toggle_listen(void) {
    set_status("Speech recognition isn't available in this build. Type the phrase.");
    opendive_set_busy(false);
}
void opendive_perform(int action, int32_t arg0, int32_t arg1, const char *text, const char *ok_status) {
    Job *job = calloc(1, sizeof(Job));
    if (!job) {
        set_status("That did not work.");
        opendive_set_busy(false);
        opendive_note_done(action, arg0, arg1, false);
        return;
    }
    job->action = action;
    job->arg0 = arg0;
    job->arg1 = arg1;
    job->text = text && text[0] ? strdup(text) : NULL;
    job->ok = strdup(ok_status && ok_status[0] ? ok_status : "Done");
    field[0] = 0;
    run_job(job);
}
void opendive_collect(int kind) {
    drop_kept();
    hide_badges();
    if (!previous) {
        opendive_controls_ready(kind, -2, NULL, 0);
        return;
    }
    if (!patspi_init) {
        opendive_controls_ready(kind, -1, NULL, 0);
        return;
    }
    int started = patspi_init();
    if (started == 2) {
        opendive_controls_ready(kind, -1, NULL, 0);
        return;
    }
    pXSetInputFocus(dpy, previous, RevertToParent, 0);
    pXRaiseWindow(dpy, previous);
    pXFlush(dpy);
    usleep(120 * 1000);
    void *win = active_window();
    if (!win) {
        opendive_controls_ready(kind, -2, NULL, 0);
        return;
    }
    walk(win, 0);
    if (pg_object_unref) pg_object_unref(win);
    opendive_controls_ready(kind, 0, shown, kept_count);
}
void opendive_hide_badges(void) { hide_badges(); }
void opendive_place_badges(const int32_t *indexes, const int32_t *numbers, int32_t count) {
    hide_badges();
    if (count > 48) count = 48;
    for (int32_t i = 0; i < count; i++) {
        int index = indexes[i];
        if (index < 0 || index >= kept_count) continue;
        snprintf(badge_title[badge_count], sizeof badge_title[badge_count], "%d", numbers[i]);
        badges[badge_count] = make_window((int)shown[index].x - 12, (int)shown[index].y - 10, 28, 22);
        paint_window(badges[badge_count], 28, 22, badge_title[badge_count], 1);
        badge_count++;
    }
    badges_until = now_ms() + 20000;
}
void opendive_review(int32_t index, int32_t number, const char *name, const char *role) {
    char title[180];
    char detail[260];
    snprintf(title, sizeof title, "Click %d", number);
    snprintf(detail, sizeof detail, "%s, %s", name ? name : "", role ? role : "");
    ask(title, detail, 0, index);
    paint_review();
}
void opendive_confirm(const char *title, const char *detail) {
    ask(title, detail, 1, 0);
    paint_review();
}
void opendive_show_marker(double x, double y, double width, double height, const char *text) {
    if (marker_win) pXDestroyWindow(dpy, marker_win);
    snprintf(marker_text, sizeof marker_text, "%s", text ? text : "");
    int marker_w = (int)strlen(marker_text) * 9 + 24;
    if (marker_w < 48) marker_w = 48;
    if (marker_w > 420) marker_w = 420;
    marker_win = make_window((int)(x + width / 2) - marker_w / 2, (int)y - 38, marker_w, 32);
    paint_window(marker_win, marker_w, 32, marker_text, 1);
    marker_until = now_ms() + 7000;
}
void opendive_copy_screenshot(void) { copy_screenshot(); }
void opendive_dump_controls(void) {
    if (!getenv("DISPLAY") || !load_x()) {
        fprintf(stderr, "accessibility off\n");
        return;
    }
    load_atspi();
    dpy = pXOpenDisplay(NULL);
    if (!dpy || !patspi_init || patspi_init() == 2) {
        fprintf(stderr, "accessibility off\n");
        return;
    }
    screen = pXDefaultScreen(dpy);
    root = pXRootWindow(dpy, screen);
    void *win = active_window();
    if (!win) {
        printf("code -2 count 0\n");
        return;
    }
    walk(win, 0);
    printf("code 0 count %d\n", kept_count);
    for (int i = 0; i < kept_count; i++) {
        printf("%d\t%s\t%s\t%.0f,%.0f %.0fx%.0f\n", shown[i].index, shown[i].role, shown[i].name, shown[i].x, shown[i].y, shown[i].width,
               shown[i].height);
    }
    drop_kept();
    if (pg_object_unref) pg_object_unref(win);
}
void opendive_ask_claude(const char *user_text) {
    char program[1024];
    if (!find_agent(program, sizeof program)) {
        opendive_agent_result(1, "");
        return;
    }
    char **box = calloc(2, sizeof(void *));
    if (!box) {
        opendive_agent_result(2, "");
        return;
    }
    box[0] = strdup(program);
    box[1] = strdup(user_text ? user_text : "");
    pthread_t thread;
    if (pthread_create(&thread, NULL, agent_thread, box) == 0) pthread_detach(thread);
    else opendive_agent_result(2, "");
}
