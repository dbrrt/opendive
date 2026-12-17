/* Windows shell: the bar, input, UI Automation, and the Claude CLI.
   COBJMACROS and INITGUID come from the build. */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <ole2.h>
#include <uiautomationclient.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <knownfolders.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include "appkit.h"
#include "prompt.h"

static HWND bar;
static HWND previous;
static HFONT font;
static HFONT small_font;
static wchar_t field[5001];
static char status[360] = "Speak, or type a command. Ctrl+Space";
static int busy;
static int listening;
static int dragging;
static POINT drag_at;
static RECT drag_win;

static HWND badges[48];
static int badge_count;
static ULONGLONG badges_until;
static HWND label_win;
static ULONGLONG label_until;
static HWND marker_win;
static ULONGLONG marker_until;

static IUIAutomation *uia;
static IUIAutomationElement *kept[64];
static OdControl shown[64];
static int kept_count;

static HWND review_win;
static HWND cancel_btn;
static HWND allow_btn;
static int review_confirm;
static int review_index;
static wchar_t review_title[180];
static wchar_t review_detail[260];

static HBITMAP shot_bits;

enum { ID_CANCEL = 1, ID_ALLOW = 2, WM_OD_CALL = WM_APP + 1 };

typedef struct {
    void (*fn)(void *);
    void *arg;
} Call;

static void post_main(void (*fn)(void *), void *arg) {
    Call *call = calloc(1, sizeof(Call));
    if (!call || !bar) {
        free(call);
        return;
    }
    call->fn = fn;
    call->arg = arg;
    PostMessageW(bar, WM_OD_CALL, 0, (LPARAM)call);
}

static void widen(const char *utf8, wchar_t *out, size_t cap) {
    if (!utf8) utf8 = "";
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, out, (int)cap);
    out[cap - 1] = 0;
}

static void narrow(const wchar_t *wide, char *out, size_t cap) {
    if (!wide) wide = L"";
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, (int)cap, NULL, NULL);
    out[cap - 1] = 0;
}

static void set_status(const char *text) {
    snprintf(status, sizeof status, "%s", text && text[0] ? text : "");
    if (bar) InvalidateRect(bar, NULL, TRUE);
}

static void remember(void) {
    HWND fg = GetForegroundWindow();
    if (fg && fg != bar && !IsChild(bar, fg)) previous = fg;
}

static void show_bar(void) {
    remember();
    ShowWindow(bar, SW_SHOW);
    SetForegroundWindow(bar);
    InvalidateRect(bar, NULL, TRUE);
}

static void hide_bar(void) {
    ShowWindow(bar, SW_HIDE);
}

static void paint_pop(HWND hwnd, const wchar_t *text, COLORREF bg) {
    PAINTSTRUCT ps;
    HDC dc = BeginPaint(hwnd, &ps);
    RECT rc;
    GetClientRect(hwnd, &rc);
    HBRUSH brush = CreateSolidBrush(bg);
    FillRect(dc, &rc, brush);
    DeleteObject(brush);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    SelectObject(dc, font);
    DrawTextW(dc, text ? text : L"", -1, &rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    EndPaint(hwnd, &ps);
}

static LRESULT CALLBACK pop_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_PAINT) {
        wchar_t *text = (wchar_t *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
        paint_pop(hwnd, text, RGB(23, 99, 230));
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static HWND popup(const wchar_t *text, int x, int y, int w, int h) {
    wchar_t *owned = _wcsdup(text ? text : L"");
    HWND hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, L"OpenDivePop", L"",
                                 WS_POPUP, x, y, w, h, NULL, NULL, GetModuleHandleW(NULL), NULL);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)owned);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    return hwnd;
}

static void drop_kept(void) {
    for (int i = 0; i < kept_count; i++) {
        if (kept[i]) kept[i]->lpVtbl->Release(kept[i]);
        kept[i] = NULL;
    }
    kept_count = 0;
}

static void hide_badges(void) {
    for (int i = 0; i < badge_count; i++) {
        if (badges[i]) DestroyWindow(badges[i]);
        badges[i] = NULL;
    }
    badge_count = 0;
    badges_until = 0;
}

static void close_review(void) {
    if (review_win) DestroyWindow(review_win);
    review_win = cancel_btn = allow_btn = NULL;
}

static int vk_of(const char *part) {
    if (!strcmp(part, "primary") || !strcmp(part, "ctrl")) return VK_CONTROL;
    if (!strcmp(part, "meta")) return VK_LWIN;
    if (!strcmp(part, "alt")) return VK_MENU;
    if (!strcmp(part, "shift")) return VK_SHIFT;
    if (!strcmp(part, "enter")) return VK_RETURN;
    if (!strcmp(part, "tab")) return VK_TAB;
    if (!strcmp(part, "space")) return VK_SPACE;
    if (!strcmp(part, "escape")) return VK_ESCAPE;
    if (!strcmp(part, "backspace")) return VK_BACK;
    if (!strcmp(part, "delete")) return VK_DELETE;
    if (!strcmp(part, "home")) return VK_HOME;
    if (!strcmp(part, "end")) return VK_END;
    if (!strcmp(part, "left")) return VK_LEFT;
    if (!strcmp(part, "right")) return VK_RIGHT;
    if (!strcmp(part, "up")) return VK_UP;
    if (!strcmp(part, "down")) return VK_DOWN;
    if (!strcmp(part, "pageup")) return VK_PRIOR;
    if (!strcmp(part, "pagedown")) return VK_NEXT;
    if (!strcmp(part, ",")) return VK_OEM_COMMA;
    if (!strcmp(part, ".")) return VK_OEM_PERIOD;
    if (!strcmp(part, "/")) return VK_OEM_2;
    if (!strcmp(part, "=")) return VK_OEM_PLUS;
    if (!strcmp(part, "-")) return VK_OEM_MINUS;
    if (!strcmp(part, "[")) return VK_OEM_4;
    if (!strcmp(part, "]")) return VK_OEM_6;
    if (part[0] && !part[1]) {
        unsigned char c = (unsigned char)part[0];
        if (c >= 'a' && c <= 'z') return 'A' + (c - 'a');
        if (c >= '0' && c <= '9') return c;
    }
    return 0;
}

static void key_event(int vk, int up) {
    INPUT in;
    memset(&in, 0, sizeof in);
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.dwFlags = up ? KEYEVENTF_KEYUP : 0;
    SendInput(1, &in, sizeof in);
}

static int post_chord(const char *chord) {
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
    int vks[5];
    for (int i = 0; i < count; i++) {
        vks[i] = vk_of(parts[i]);
        if (!vks[i]) return 0;
    }
    for (int i = 0; i < count; i++) key_event(vks[i], 0);
    for (int i = count - 1; i >= 0; i--) key_event(vks[i], 1);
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
        if (!decode_utf8(&cursor, &cp) || cp > 0x10ffff) return 0;
        wchar_t units[2];
        int n = 1;
        if (cp > 0xffff) {
            cp -= 0x10000;
            units[0] = (wchar_t)(0xd800 + (cp >> 10));
            units[1] = (wchar_t)(0xdc00 + (cp & 0x3ff));
            n = 2;
        } else units[0] = (wchar_t)cp;
        for (int i = 0; i < n; i++) {
            INPUT down, up;
            memset(&down, 0, sizeof down);
            memset(&up, 0, sizeof up);
            down.type = up.type = INPUT_KEYBOARD;
            down.ki.dwFlags = KEYEVENTF_UNICODE;
            up.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
            down.ki.wScan = up.ki.wScan = units[i];
            SendInput(1, &down, sizeof down);
            SendInput(1, &up, sizeof up);
        }
    }
    return 1;
}

static void click_at(int x, int y, int button, int count) {
    SetCursorPos(x, y);
    DWORD down = button == 1 ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN;
    DWORD up = button == 1 ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP;
    if (count < 1) count = 1;
    for (int i = 0; i < count; i++) {
        INPUT in[2];
        memset(in, 0, sizeof in);
        in[0].type = in[1].type = INPUT_MOUSE;
        in[0].mi.dwFlags = down;
        in[1].mi.dwFlags = up;
        SendInput(2, in, sizeof in[0]);
    }
}

static int post_click(int button, int count) {
    POINT pt;
    GetCursorPos(&pt);
    click_at(pt.x, pt.y, button, count);
    return 1;
}

static int post_scroll(int dy) {
    INPUT in;
    memset(&in, 0, sizeof in);
    in.type = INPUT_MOUSE;
    in.mi.dwFlags = MOUSEEVENTF_WHEEL;
    in.mi.mouseData = (DWORD)(-(dy * WHEEL_DELTA) / 120);
    return SendInput(1, &in, sizeof in) == 1;
}

static int shell_open(const wchar_t *what) {
    return (INT_PTR)ShellExecuteW(NULL, L"open", what, NULL, NULL, SW_SHOWNORMAL) > 32;
}

static int file_exists(const wchar_t *path) {
    return path && GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES;
}

static int join_path(wchar_t *out, size_t cap, const wchar_t *root, const wchar_t *rest) {
    if (!root || !root[0]) return 0;
    return swprintf(out, cap, L"%s\\%s", root, rest) > 0 && file_exists(out);
}

static int open_known(const wchar_t *env_name, const wchar_t *rest) {
    wchar_t root[MAX_PATH];
    wchar_t full[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(env_name, root, MAX_PATH);
    if (!n || n >= MAX_PATH) return 0;
    if (!join_path(full, MAX_PATH, root, rest)) return 0;
    return shell_open(full);
}

static int open_program(int id) {
    switch (id) {
    case 0:
        return shell_open(L"outlookcal:");
    case 1:
        return shell_open(L"outlookmail:") || shell_open(L"mailto:");
    case 2:
        return shell_open(L"calc.exe");
    case 3:
        return shell_open(L"ms-stickynotes:") || shell_open(L"notepad.exe");
    case 4:
        return shell_open(L"explorer.exe");
    case 5: {
        wchar_t buf[MAX_PATH];
        DWORD n = MAX_PATH;
        if (AssocQueryStringW(0, ASSOCSTR_EXECUTABLE, L"http", L"open", buf, &n) == S_OK) return shell_open(buf);
        return shell_open(L"https://");
    }
    case 6:
        return shell_open(L"ms-settings:");
    case 7:
        return shell_open(L"mswindowsmusic:") || shell_open(L"wmplayer.exe");
    case 8:
        return shell_open(L"microsoft.windows.camera:");
    case 9:
        return open_known(L"APPDATA", L"Spotify\\Spotify.exe") || shell_open(L"spotify:");
    case 10:
        return open_known(L"ProgramFiles", L"Google\\Chrome\\Application\\chrome.exe") ||
               open_known(L"ProgramFiles(x86)", L"Google\\Chrome\\Application\\chrome.exe") ||
               open_known(L"LOCALAPPDATA", L"Google\\Chrome\\Application\\chrome.exe");
    case 11:
        return open_known(L"LOCALAPPDATA", L"slack\\slack.exe") || open_known(L"ProgramFiles", L"Slack\\slack.exe");
    case 12:
        return shell_open(L"notepad.exe");
    default:
        return 0;
    }
}

static int open_folder(int id) {
    const KNOWNFOLDERID *which = NULL;
    if (id == 0) which = &FOLDERID_Desktop;
    else if (id == 1) which = &FOLDERID_Downloads;
    else if (id == 2) which = &FOLDERID_Documents;
    else if (id == 3) which = &FOLDERID_Pictures;
    else if (id == 4) which = &FOLDERID_Videos;
    else return 0;
    PWSTR path = NULL;
    if (FAILED(SHGetKnownFolderPath(which, 0, NULL, &path)) || !path) return 0;
    int ok = shell_open(path);
    CoTaskMemFree(path);
    return ok;
}

static const char *role_name(long type) {
    if (type == UIA_ButtonControlTypeId || type == UIA_SplitButtonControlTypeId) return "button";
    if (type == UIA_HyperlinkControlTypeId) return "link";
    if (type == UIA_TabItemControlTypeId) return "tab";
    if (type == UIA_RadioButtonControlTypeId) return "radio";
    if (type == UIA_CheckBoxControlTypeId) return "checkbox";
    if (type == UIA_MenuItemControlTypeId) return "menuitem";
    return NULL;
}

static int bounds_close(RECT a, RECT b) {
    return abs(a.left - b.left) < 12 && abs(a.top - b.top) < 12 && abs((a.right - a.left) - (b.right - b.left)) < 12 &&
           abs((a.bottom - a.top) - (b.bottom - b.top)) < 12;
}

static void ensure_uia(void) {
    if (uia) return;
    CoCreateInstance(&CLSID_CUIAutomation, NULL, CLSCTX_INPROC_SERVER, &IID_IUIAutomation, (void **)&uia);
}

static void walk(IUIAutomationTreeWalker *walker, IUIAutomationElement *el, int depth) {
    if (!el || depth > 14 || kept_count >= 64) return;
    CONTROLTYPEID type = 0;
    el->lpVtbl->get_CurrentControlType(el, &type);
    const char *role = role_name((long)type);
    BSTR name = NULL;
    el->lpVtbl->get_CurrentName(el, &name);
    RECT rc;
    memset(&rc, 0, sizeof rc);
    el->lpVtbl->get_CurrentBoundingRectangle(el, &rc);
    int w = rc.right - rc.left;
    int h = rc.bottom - rc.top;
    if (role && name && name[0] && w >= 3 && h >= 3 && kept_count < 64) {
        el->lpVtbl->AddRef(el);
        kept[kept_count] = el;
        OdControl *slot = &shown[kept_count];
        memset(slot, 0, sizeof *slot);
        slot->x = rc.left;
        slot->y = rc.top;
        slot->width = w;
        slot->height = h;
        slot->index = kept_count;
        narrow(name, slot->name, sizeof slot->name);
        snprintf(slot->role, sizeof slot->role, "%s", role);
        kept_count++;
    }
    if (name) SysFreeString(name);
    IUIAutomationElement *child = NULL;
    if (FAILED(walker->lpVtbl->GetFirstChildElement(walker, el, &child))) return;
    while (child && kept_count < 64) {
        walk(walker, child, depth + 1);
        IUIAutomationElement *next = NULL;
        walker->lpVtbl->GetNextSiblingElement(walker, child, &next);
        child->lpVtbl->Release(child);
        child = next;
    }
}

static int activate_kept(int index) {
    if (index < 0 || index >= kept_count || !kept[index]) return 0;
    IUIAutomationElement *el = kept[index];
    RECT now;
    memset(&now, 0, sizeof now);
    if (FAILED(el->lpVtbl->get_CurrentBoundingRectangle(el, &now))) return 0;
    RECT was;
    was.left = (LONG)shown[index].x;
    was.top = (LONG)shown[index].y;
    was.right = was.left + (LONG)shown[index].width;
    was.bottom = was.top + (LONG)shown[index].height;
    BSTR name = NULL;
    el->lpVtbl->get_CurrentName(el, &name);
    char now_name[128];
    narrow(name, now_name, sizeof now_name);
    if (name) SysFreeString(name);
    if (!bounds_close(was, now) || strcmp(now_name, shown[index].name) != 0) return 0;
    IUnknown *unk = NULL;
    if (SUCCEEDED(el->lpVtbl->GetCurrentPattern(el, UIA_InvokePatternId, &unk)) && unk) {
        IUIAutomationInvokePattern *pat = NULL;
        unk->lpVtbl->QueryInterface(unk, &IID_IUIAutomationInvokePattern, (void **)&pat);
        unk->lpVtbl->Release(unk);
        if (pat) {
            HRESULT hr = pat->lpVtbl->Invoke(pat);
            pat->lpVtbl->Release(pat);
            if (SUCCEEDED(hr)) return 1;
        }
    }
    click_at(now.left + (now.right - now.left) / 2, now.top + (now.bottom - now.top) / 2, 0, 1);
    return 1;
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

static LRESULT CALLBACK review_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_COMMAND) {
        int id = LOWORD(wp);
        if (id == ID_CANCEL || id == ID_ALLOW) finish_review(id == ID_ALLOW);
        return 0;
    }
    if (msg == WM_KEYDOWN && wp == VK_ESCAPE) {
        finish_review(0);
        return 0;
    }
    if (msg == WM_KEYDOWN && wp == VK_RETURN) {
        finish_review(GetFocus() == allow_btn);
        return 0;
    }
    if (msg == WM_PAINT) {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        RECT rc;
        GetClientRect(hwnd, &rc);
        HBRUSH brush = CreateSolidBrush(RGB(16, 28, 58));
        FillRect(dc, &rc, brush);
        DeleteObject(brush);
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, RGB(255, 255, 255));
        SelectObject(dc, font);
        RECT title = {16, 12, rc.right - 16, 36};
        DrawTextW(dc, review_title, -1, &title, DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS);
        SetTextColor(dc, RGB(211, 227, 250));
        SelectObject(dc, small_font);
        RECT detail = {16, 38, rc.right - 16, 64};
        DrawTextW(dc, review_detail, -1, &detail, DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS);
        EndPaint(hwnd, &ps);
        return 0;
    }
    if (msg == WM_CLOSE) {
        finish_review(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static void ask(const wchar_t *title, const wchar_t *detail, int confirm, int index) {
    close_review();
    review_confirm = confirm;
    review_index = index;
    wcsncpy(review_title, title ? title : L"", 179);
    review_title[179] = 0;
    wcsncpy(review_detail, detail ? detail : L"", 259);
    review_detail[259] = 0;
    RECT work;
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    int w = 380, h = 112;
    int x = work.left + ((work.right - work.left) - w) / 2;
    int y = work.top + 48;
    review_win = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, L"OpenDiveReview", L"OpenDive", WS_POPUP, x, y, w, h, NULL,
                                  NULL, GetModuleHandleW(NULL), NULL);
    cancel_btn = CreateWindowExW(0, L"BUTTON", L"Cancel", WS_CHILD | WS_VISIBLE | WS_TABSTOP, 16, 70, 110, 30, review_win,
                                  (HMENU)(INT_PTR)ID_CANCEL, GetModuleHandleW(NULL), NULL);
    allow_btn = CreateWindowExW(0, L"BUTTON", L"Allow", WS_CHILD | WS_VISIBLE | WS_TABSTOP, 254, 70, 110, 30, review_win,
                                 (HMENU)(INT_PTR)ID_ALLOW, GetModuleHandleW(NULL), NULL);
    SendMessageW(cancel_btn, WM_SETFONT, (WPARAM)font, TRUE);
    SendMessageW(allow_btn, WM_SETFONT, (WPARAM)font, TRUE);
    ShowWindow(review_win, SW_SHOW);
    SetForegroundWindow(review_win);
    SetFocus(cancel_btn);
}

static void copy_screenshot(void) {
    int w = GetSystemMetrics(SM_CXSCREEN);
    int h = GetSystemMetrics(SM_CYSCREEN);
    if (w < 1 || h < 1) {
        set_status("Let OpenDive see the screen, then try again.");
        opendive_set_busy(false);
        return;
    }
    HDC screen = GetDC(NULL);
    HDC mem = CreateCompatibleDC(screen);
    HBITMAP bmp = CreateCompatibleBitmap(screen, w, h);
    HGDIOBJ old = SelectObject(mem, bmp);
    BitBlt(mem, 0, 0, w, h, screen, 0, 0, SRCCOPY);
    SelectObject(mem, old);
    BITMAPINFOHEADER info;
    memset(&info, 0, sizeof info);
    info.biSize = sizeof info;
    info.biWidth = w;
    info.biHeight = h;
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    size_t bytes = (size_t)w * (size_t)h * 4;
    HGLOBAL glob = GlobalAlloc(GMEM_MOVEABLE, sizeof info + bytes);
    int copied = 0;
    if (glob) {
        char *dst = GlobalLock(glob);
        memcpy(dst, &info, sizeof info);
        GetDIBits(mem, bmp, 0, (UINT)h, dst + sizeof info, (BITMAPINFO *)&info, DIB_RGB_COLORS);
        GlobalUnlock(glob);
        if (OpenClipboard(bar)) {
            EmptyClipboard();
            copied = SetClipboardData(CF_DIB, glob) != NULL;
            CloseClipboard();
            if (!copied) GlobalFree(glob);
        } else GlobalFree(glob);
    }
    DeleteObject(bmp);
    DeleteDC(mem);
    ReleaseDC(NULL, screen);
    set_status(copied ? "Screenshot copied" : "Let OpenDive see the screen, then try again.");
    opendive_set_busy(false);
}

typedef struct {
    int action;
    int arg0;
    int arg1;
    char *text;
    char *ok;
} Job;

static void run_job(Job *job) {
    int ok = 0;
    const char *failure = "That did not work.";
    if (job->action == OD_LABEL) {
        wchar_t wide[5001];
        widen(job->text, wide, 5001);
        if (label_win) DestroyWindow(label_win);
        RECT work;
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
        int pixels = (int)wcslen(wide);
        int width = pixels * 12 + 36;
        if (width < 80) width = 80;
        if (width > 520) width = 520;
        int x = work.left + ((work.right - work.left) - width) / 2;
        int y = work.top + ((work.bottom - work.top) - 44) / 2;
        label_win = popup(wide, x, y, width, 44);
        label_until = GetTickCount64() + 7000;
        ok = 1;
    } else if (job->action == OD_OPEN_FOLDER) {
        ok = open_folder(job->arg0);
        if (!ok) failure = "Could not open that folder.";
    } else if (job->action == OD_OPEN_APP) {
        ok = open_program(job->arg0);
        if (!ok) failure = "Could not find that app.";
    } else if (job->action == OD_SCROLL || job->action == OD_CLICK || job->action == OD_PRESS || job->action == OD_TYPE) {
        if (!previous || !IsWindow(previous)) {
            failure = "Focus a window, then try again.";
        } else {
            SetForegroundWindow(previous);
            Sleep(80);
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

static void append_arg(wchar_t *out, size_t cap, const wchar_t *arg) {
    size_t n = wcslen(out);
    if (n && n + 1 < cap) out[n++] = L' ';
    if (n + 1 < cap) out[n++] = L'"';
    for (const wchar_t *p = arg ? arg : L""; *p && n + 3 < cap; p++) {
        if (*p == L'"') {
            out[n++] = L'"';
            out[n++] = L'"';
        } else out[n++] = *p;
    }
    if (n + 1 < cap) out[n++] = L'"';
    out[n] = 0;
}

static int executable(const wchar_t *path) {
    return file_exists(path);
}

static int find_agent(wchar_t *out, size_t cap) {
    wchar_t env[1024];
    DWORD n = GetEnvironmentVariableW(L"OPENDIVE_AGENT", env, 1024);
    if (n && n < 1024 && executable(env)) {
        wcsncpy(out, env, cap - 1);
        out[cap - 1] = 0;
        return 1;
    }
    wchar_t home[MAX_PATH];
    if (GetEnvironmentVariableW(L"USERPROFILE", home, MAX_PATH)) {
        wchar_t path[MAX_PATH];
        if (join_path(path, MAX_PATH, home, L".local\\bin\\claude.exe")) {
            wcsncpy(out, path, cap - 1);
            out[cap - 1] = 0;
            return 1;
        }
    }
    if (SearchPathW(NULL, L"claude.exe", NULL, (DWORD)cap, out, NULL)) return 1;
    if (SearchPathW(NULL, L"claude.cmd", NULL, (DWORD)cap, out, NULL)) return 1;
    return 0;
}

static void agent_done(void *arg) {
    char *packed = arg;
    int code = packed[0];
    opendive_agent_result(code, packed + 1);
    free(packed);
}

static DWORD WINAPI agent_thread(LPVOID arg) {
    wchar_t *program = ((wchar_t **)arg)[0];
    char *request = ((char **)arg)[1];
    free(arg);
    int code = 2;
    char *json = calloc(1, 262144);
    HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
    SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
    if (!json || !CreatePipe(&in_r, &in_w, &sa, 0) || !CreatePipe(&out_r, &out_w, &sa, 0)) {
        code = 2;
    } else {
        SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
        SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
        wchar_t schema_w[2048];
        wchar_t instruction_w[2048];
        widen(od_agent_schema, schema_w, 2048);
        widen(od_agent_instruction, instruction_w, 2048);
        wchar_t inner[12000];
        inner[0] = 0;
        append_arg(inner, 12000, program);
        append_arg(inner, 12000, L"-p");
        append_arg(inner, 12000, L"--output-format");
        append_arg(inner, 12000, L"json");
        append_arg(inner, 12000, L"--json-schema");
        append_arg(inner, 12000, schema_w);
        append_arg(inner, 12000, L"--tools");
        append_arg(inner, 12000, L"");
        append_arg(inner, 12000, L"--max-turns");
        append_arg(inner, 12000, L"1");
        append_arg(inner, 12000, instruction_w);
        wchar_t line[14000];
        wchar_t comspec[MAX_PATH];
        if (!GetEnvironmentVariableW(L"ComSpec", comspec, MAX_PATH)) wcscpy(comspec, L"cmd.exe");
        const wchar_t *ext = wcsrchr(program, L'.');
        int script = ext && (_wcsicmp(ext, L".cmd") == 0 || _wcsicmp(ext, L".bat") == 0);
        const wchar_t *app = program;
        if (script) {
            swprintf(line, 14000, L"\"%ls\" /d /s /c \" %ls \"", comspec, inner);
            app = comspec;
        } else {
            wcsncpy(line, inner, 13999);
            line[13999] = 0;
        }
        STARTUPINFOW si;
        memset(&si, 0, sizeof si);
        si.cb = sizeof si;
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = in_r;
        si.hStdOutput = out_w;
        si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
        PROCESS_INFORMATION pi;
        memset(&pi, 0, sizeof pi);
        if (!CreateProcessW(app, line, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
            code = 2;
        } else {
            CloseHandle(in_r);
            in_r = NULL;
            CloseHandle(out_w);
            out_w = NULL;
            const char *prefix = "Request:\n";
            DWORD wrote = 0;
            WriteFile(in_w, prefix, (DWORD)strlen(prefix), &wrote, NULL);
            if (strlen(request) > 4000) request[4000] = 0;
            WriteFile(in_w, request, (DWORD)strlen(request), &wrote, NULL);
            CloseHandle(in_w);
            in_w = NULL;
            ULONGLONG start = GetTickCount64();
            size_t used = 0;
            for (;;) {
                if (GetTickCount64() - start > 90000) {
                    TerminateProcess(pi.hProcess, 1);
                    break;
                }
                DWORD avail = 0;
                if (!PeekNamedPipe(out_r, NULL, 0, NULL, &avail, NULL)) break;
                if (avail) {
                    DWORD got = 0;
                    if (used < 262143) {
                        ReadFile(out_r, json + used, (DWORD)(262143 - used), &got, NULL);
                        used += got;
                    }
                } else {
                    DWORD wait = WaitForSingleObject(pi.hProcess, 200);
                    if (wait == WAIT_OBJECT_0) {
                        while (PeekNamedPipe(out_r, NULL, 0, NULL, &avail, NULL) && avail && used < 262143) {
                            DWORD got = 0;
                            ReadFile(out_r, json + used, (DWORD)(262143 - used), &got, NULL);
                            used += got;
                        }
                        break;
                    }
                }
            }
            json[used] = 0;
            DWORD status_code = 1;
            GetExitCodeProcess(pi.hProcess, &status_code);
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            code = status_code == 0 && used ? 0 : 2;
        }
    }
    if (in_r) CloseHandle(in_r);
    if (in_w) CloseHandle(in_w);
    if (out_r) CloseHandle(out_r);
    if (out_w) CloseHandle(out_w);
    free(program);
    free(request);
    char *packed = malloc(262146);
    if (!packed) {
        free(json);
        return 0;
    }
    packed[0] = (char)code;
    if (code == 0 && json) memcpy(packed + 1, json, strlen(json) + 1);
    else packed[1] = 0;
    free(json);
    post_main(agent_done, packed);
    return 0;
}

static void paint_bar(HWND hwnd) {
    PAINTSTRUCT ps;
    HDC dc = BeginPaint(hwnd, &ps);
    RECT rc;
    GetClientRect(hwnd, &rc);
    HBRUSH bg = CreateSolidBrush(RGB(16, 28, 58));
    FillRect(dc, &rc, bg);
    DeleteObject(bg);
    HBRUSH dot = CreateSolidBrush(RGB(38, 139, 255));
    SelectObject(dc, dot);
    Ellipse(dc, 16, 18, 26, 28);
    DeleteObject(dot);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    SelectObject(dc, font);
    RECT words = {36, 8, rc.right - 40, 30};
    DrawTextW(dc, field[0] ? field : L"Type a command", -1, &words, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    if (!field[0]) {
        SetTextColor(dc, RGB(201, 220, 248));
        DrawTextW(dc, L"Type a command", -1, &words, DT_LEFT | DT_VCENTER | DT_SINGLELINE);
    }
    SetTextColor(dc, listening ? RGB(102, 215, 255) : RGB(255, 255, 255));
    RECT mic = {rc.right - 34, 10, rc.right - 8, 34};
    DrawTextW(dc, listening ? L"stop" : L"mic", -1, &mic, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    if (status[0]) {
        wchar_t wide[360];
        widen(status, wide, 360);
        SetTextColor(dc, RGB(211, 227, 250));
        SelectObject(dc, small_font);
        RECT line = {36, 40, rc.right - 12, 62};
        DrawTextW(dc, wide, -1, &line, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    }
    EndPaint(hwnd, &ps);
}

static void submit_field(void) {
    if (busy) return;
    if (!field[0]) return;
    char utf8[20000];
    narrow(field, utf8, sizeof utf8);
    if (strlen(utf8) > 5000) {
        set_status("That command is too long.");
        return;
    }
    busy = 1;
    opendive_on_submit(utf8);
}

static void backspace(void) {
    size_t n = wcslen(field);
    if (!n) return;
    n--;
    if (n > 0 && field[n] >= 0xdc00 && field[n] <= 0xdfff && field[n - 1] >= 0xd800 && field[n - 1] <= 0xdbff) n--;
    field[n] = 0;
}

static LRESULT CALLBACK bar_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_PAINT:
        paint_bar(hwnd);
        return 0;
    case WM_HOTKEY:
        if (IsWindowVisible(hwnd) && GetForegroundWindow() == hwnd) hide_bar();
        else show_bar();
        return 0;
    case WM_KEYDOWN:
        if (wp == VK_ESCAPE) {
            hide_bar();
            return 0;
        }
        if (wp == VK_RETURN) {
            submit_field();
            return 0;
        }
        if (wp == VK_BACK) {
            backspace();
            InvalidateRect(hwnd, NULL, TRUE);
            return 0;
        }
        if (wp == 'V' && (GetKeyState(VK_CONTROL) & 0x8000)) {
            if (OpenClipboard(hwnd)) {
                HANDLE data = GetClipboardData(CF_UNICODETEXT);
                if (data) {
                    wchar_t *text = GlobalLock(data);
                    if (text) {
                        size_t have = wcslen(field);
                        size_t room = 5000 - have;
                        wcsncat(field, text, room);
                        GlobalUnlock(data);
                    }
                }
                CloseClipboard();
                InvalidateRect(hwnd, NULL, TRUE);
            }
            return 0;
        }
        break;
    case WM_CHAR:
        if (wp >= 32 && wcslen(field) < 5000) {
            size_t n = wcslen(field);
            field[n] = (wchar_t)wp;
            field[n + 1] = 0;
            InvalidateRect(hwnd, NULL, TRUE);
        }
        return 0;
    case WM_LBUTTONDOWN: {
        int x = (short)LOWORD(lp);
        RECT rc;
        GetClientRect(hwnd, &rc);
        if (x >= rc.right - 40) {
            opendive_toggle_listen();
            return 0;
        }
        dragging = 1;
        GetCursorPos(&drag_at);
        GetWindowRect(hwnd, &drag_win);
        SetCapture(hwnd);
        return 0;
    }
    case WM_MOUSEMOVE:
        if (dragging) {
            POINT now;
            GetCursorPos(&now);
            SetWindowPos(hwnd, NULL, drag_win.left + now.x - drag_at.x, drag_win.top + now.y - drag_at.y, 0, 0, SWP_NOSIZE | SWP_NOZORDER);
        }
        return 0;
    case WM_LBUTTONUP:
        dragging = 0;
        ReleaseCapture();
        return 0;
    case WM_RBUTTONUP: {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"Quit OpenDive");
        POINT pt;
        GetCursorPos(&pt);
        int id = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd, NULL);
        DestroyMenu(menu);
        if (id == 1) DestroyWindow(hwnd);
        return 0;
    }
    case WM_TIMER: {
        ULONGLONG now = GetTickCount64();
        if (label_win && label_until && now >= label_until) {
            DestroyWindow(label_win);
            label_win = NULL;
            label_until = 0;
        }
        if (marker_win && marker_until && now >= marker_until) {
            DestroyWindow(marker_win);
            marker_win = NULL;
            marker_until = 0;
        }
        if (badge_count && badges_until && now >= badges_until) {
            hide_badges();
            opendive_numbers_expired();
        }
        return 0;
    }
    case WM_OD_CALL: {
        Call *call = (Call *)lp;
        if (call && call->fn) call->fn(call->arg);
        free(call);
        return 0;
    }
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static void dpi_aware(void) {
    HMODULE user = GetModuleHandleW(L"user32.dll");
    BOOL(WINAPI * set_ctx)(HANDLE) = (void *)GetProcAddress(user, "SetProcessDpiAwarenessContext");
    if (set_ctx) set_ctx((HANDLE)(intptr_t)-4);
    else SetProcessDPIAware();
}

void opendive_run(void) {
    dpi_aware();
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    HINSTANCE inst = GetModuleHandleW(NULL);
    WNDCLASSW klass = {0};
    klass.lpfnWndProc = bar_proc;
    klass.hInstance = inst;
    klass.hCursor = LoadCursor(NULL, IDC_ARROW);
    klass.lpszClassName = L"OpenDiveBar";
    RegisterClassW(&klass);
    WNDCLASSW pop = {0};
    pop.lpfnWndProc = pop_proc;
    pop.hInstance = inst;
    pop.lpszClassName = L"OpenDivePop";
    RegisterClassW(&pop);
    WNDCLASSW review = {0};
    review.lpfnWndProc = review_proc;
    review.hInstance = inst;
    review.hCursor = LoadCursor(NULL, IDC_ARROW);
    review.lpszClassName = L"OpenDiveReview";
    RegisterClassW(&review);
    font = CreateFontW(-16, 0, 0, 0, FW_MEDIUM, FALSE, FALSE, FALSE, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    small_font = CreateFontW(-13, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    RECT work;
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    int width = 440, height = 68;
    remember();
    bar = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, L"OpenDiveBar", L"OpenDive", WS_POPUP,
                           work.left + ((work.right - work.left) - width) / 2, work.top + 24, width, height, NULL, NULL, inst, NULL);
    RegisterHotKey(bar, 1, MOD_CONTROL, VK_SPACE);
    SetTimer(bar, 1, 200, NULL);
    show_bar();
    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0)) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

void opendive_set_status(const char *utf8) { set_status(utf8); }

void opendive_set_busy(bool busy_flag) { busy = busy_flag; }

int32_t opendive_previous_pid(void) { return previous && IsWindow(previous) ? 1 : 0; }

void opendive_activate_previous(void) {
    if (previous && IsWindow(previous)) SetForegroundWindow(previous);
}

void opendive_focus_bar(void) { show_bar(); }

void opendive_clear_field(void) {
    field[0] = 0;
    if (bar) InvalidateRect(bar, NULL, TRUE);
}

void opendive_set_field(const char *utf8) {
    widen(utf8, field, 5001);
    if (bar) InvalidateRect(bar, NULL, TRUE);
}

void opendive_set_listening(bool on) {
    listening = on;
    if (bar) InvalidateRect(bar, NULL, TRUE);
}

void opendive_toggle_listen(void) {
    set_status("Speech recognition isn't available in this build. Type the phrase.");
    opendive_set_busy(false);
}

void opendive_perform(int action, int32_t arg0, int32_t arg1, const char *text, const char *ok_status) {
    Job *job = calloc(1, sizeof(Job));
    if (!job) {
        opendive_note_done(action, arg0, arg1, false);
        set_status("That did not work.");
        opendive_set_busy(false);
        return;
    }
    job->action = action;
    job->arg0 = arg0;
    job->arg1 = arg1;
    job->text = text && text[0] ? _strdup(text) : NULL;
    job->ok = _strdup(ok_status && ok_status[0] ? ok_status : "Done");
    field[0] = 0;
    run_job(job);
}

void opendive_collect(int kind) {
    drop_kept();
    hide_badges();
    if (!previous || !IsWindow(previous)) {
        opendive_controls_ready(kind, -2, NULL, 0);
        return;
    }
    ensure_uia();
    if (!uia) {
        opendive_controls_ready(kind, -1, NULL, 0);
        return;
    }
    SetForegroundWindow(previous);
    Sleep(120);
    IUIAutomationElement *root = NULL;
    IUIAutomationTreeWalker *walker = NULL;
    if (FAILED(uia->lpVtbl->ElementFromHandle(uia, (UIA_HWND)previous, &root)) || !root ||
        FAILED(uia->lpVtbl->get_ControlViewWalker(uia, &walker)) || !walker) {
        if (root) root->lpVtbl->Release(root);
        opendive_controls_ready(kind, -1, NULL, 0);
        return;
    }
    walk(walker, root, 0);
    walker->lpVtbl->Release(walker);
    root->lpVtbl->Release(root);
    opendive_controls_ready(kind, 0, shown, kept_count);
}

void opendive_hide_badges(void) { hide_badges(); }

void opendive_place_badges(const int32_t *indexes, const int32_t *numbers, int32_t count) {
    hide_badges();
    if (count > 48) count = 48;
    for (int32_t i = 0; i < count; i++) {
        int32_t index = indexes[i];
        if (index < 0 || index >= kept_count) continue;
        wchar_t title[16];
        swprintf(title, 16, L"%d", numbers[i]);
        int x = (int)shown[index].x - 12;
        int y = (int)shown[index].y - 10;
        badges[badge_count++] = popup(title, x, y, 28, 22);
    }
    badges_until = GetTickCount64() + 20000;
}

void opendive_review(int32_t index, int32_t number, const char *name, const char *role) {
    wchar_t title[180];
    wchar_t detail[260];
    wchar_t wname[140];
    wchar_t wrole[40];
    widen(name, wname, 140);
    widen(role, wrole, 40);
    swprintf(title, 180, L"Click %d", number);
    swprintf(detail, 260, L"%s, %s", wname, wrole);
    ask(title, detail, 0, index);
}

void opendive_confirm(const char *title, const char *detail) {
    wchar_t wtitle[180];
    wchar_t wdetail[260];
    widen(title && title[0] ? title : "Do this?", wtitle, 180);
    widen(detail, wdetail, 260);
    ask(wtitle, wdetail, 1, 0);
}

void opendive_show_marker(double x, double y, double width, double height, const char *text) {
    if (marker_win) DestroyWindow(marker_win);
    wchar_t wide[140];
    widen(text, wide, 140);
    int pixels = (int)wcslen(wide);
    int marker_w = pixels * 10 + 24;
    if (marker_w < 48) marker_w = 48;
    if (marker_w > 420) marker_w = 420;
    int left = (int)(x + width / 2) - marker_w / 2;
    int top = (int)y - 38;
    marker_win = popup(wide, left, top, marker_w, 32);
    marker_until = GetTickCount64() + 7000;
}

void opendive_copy_screenshot(void) { copy_screenshot(); }

void opendive_dump_controls(void) {
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    ensure_uia();
    HWND fg = GetForegroundWindow();
    if (!uia || !fg) {
        fprintf(stderr, "accessibility off\n");
        return;
    }
    previous = fg;
    IUIAutomationElement *root = NULL;
    IUIAutomationTreeWalker *walker = NULL;
    if (FAILED(uia->lpVtbl->ElementFromHandle(uia, (UIA_HWND)fg, &root)) ||
        FAILED(uia->lpVtbl->get_ControlViewWalker(uia, &walker))) {
        fprintf(stderr, "accessibility off\n");
        return;
    }
    walk(walker, root, 0);
    printf("code 0 count %d\n", kept_count);
    for (int i = 0; i < kept_count; i++) {
        printf("%d\t%s\t%s\t%.0f,%.0f %.0fx%.0f\n", shown[i].index, shown[i].role, shown[i].name, shown[i].x, shown[i].y,
               shown[i].width, shown[i].height);
    }
    drop_kept();
    if (walker) walker->lpVtbl->Release(walker);
    if (root) root->lpVtbl->Release(root);
}

void opendive_ask_claude(const char *user_text) {
    wchar_t program[1024];
    if (!find_agent(program, 1024)) {
        opendive_agent_result(1, "");
        return;
    }
    wchar_t **box = calloc(2, sizeof(void *));
    if (!box) {
        opendive_agent_result(2, "");
        return;
    }
    ((wchar_t **)box)[0] = _wcsdup(program);
    ((char **)box)[1] = _strdup(user_text ? user_text : "");
    HANDLE thread = CreateThread(NULL, 0, agent_thread, box, 0, NULL);
    if (thread) CloseHandle(thread);
    else opendive_agent_result(2, "");
}
