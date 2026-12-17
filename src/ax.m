#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <math.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "appkit.h"

static const int kCap = 64;

static AXUIElementRef kept[64];
static OdControl shown[64];
static int keptCount = 0;
static AXUIElementRef keptWindow = NULL;
static pid_t keptPid = 0;
static NSMutableArray<NSPanel *> *badges;
static NSPanel *markerPanel;
static NSTextField *markerField;

@interface ODReviewPanel : NSPanel
@end

@interface ODReview : NSObject
@property(nonatomic, strong) ODReviewPanel *panel;
@property(nonatomic, strong) NSButton *cancelButton;
@property(nonatomic, strong) NSButton *allowButton;
@property(nonatomic, strong) NSTextField *titleField;
@property(nonatomic, strong) NSTextField *detailField;
@property(nonatomic, assign) int32_t index;
@property(nonatomic, assign) BOOL open;
@property(nonatomic, assign) BOOL confirmOnly;
- (void)askIndex:(int32_t)index number:(int32_t)number name:(NSString *)name role:(NSString *)role;
- (void)askConfirmTitle:(NSString *)title detail:(NSString *)detail;
- (void)allow:(id)sender;
- (void)deny:(id)sender;
- (void)close;
@end

static ODReview *review;

@interface AxTicker : NSObject
- (void)expire;
@end

static AxTicker *ticker;

static double mono(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void dropKept(void) {
    for (int i = 0; i < keptCount; i++) {
        if (kept[i]) CFRelease(kept[i]);
        kept[i] = NULL;
    }
    keptCount = 0;
    if (keptWindow) CFRelease(keptWindow);
    keptWindow = NULL;
    keptPid = 0;
}

static void hideBadges(void) {
    for (NSPanel *panel in badges) [panel orderOut:nil];
    [badges removeAllObjects];
}

static void cancelExpiry(void) {
    [NSObject cancelPreviousPerformRequestsWithTarget:ticker selector:@selector(expire) object:nil];
}

static NSRect axRectToAppKit(double x, double y, double width, double height) {
    NSScreen *primary = NSScreen.screens.firstObject ?: NSScreen.mainScreen;
    NSRect frame = primary.frame;
    return NSMakeRect(frame.origin.x + x, frame.origin.y + frame.size.height - y - height, width, height);
}

static CGPoint axPointToQuartz(double x, double y) {
    CGRect bounds = CGDisplayBounds(CGMainDisplayID());
    return CGPointMake(x, CGRectGetMaxY(bounds) - y);
}

static CFTypeRef copyAttr(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue(element, name, &value) != kAXErrorSuccess) return NULL;
    return value;
}

static bool readString(CFTypeRef value, char *out, size_t cap) {
    out[0] = 0;
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return false;
    if (CFStringGetLength(value) > 96) return false;
    return CFStringGetCString(value, out, (CFIndex)cap, kCFStringEncodingUTF8);
}

static bool namedText(CFTypeRef value, char *out, size_t cap) {
    if (!readString(value, out, cap)) return false;
    for (char *cursor = out; *cursor; cursor++) {
        if (*cursor != ' ' && *cursor != '\t') return true;
    }
    out[0] = 0;
    return false;
}

static int readBool(CFTypeRef value) {
    if (!value || CFGetTypeID(value) != CFBooleanGetTypeID()) return -1;
    return CFBooleanGetValue(value) ? 1 : 0;
}

static bool readPoint(CFTypeRef value, CGPoint *out) {
    return value && CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)value, kAXValueCGPointType, out);
}

static bool readSize(CFTypeRef value, CGSize *out) {
    return value && CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)value, kAXValueCGSizeType, out);
}

static const char *canonicalRole(const char *role, const char *subrole) {
    if (!strcmp(subrole, "AXSwitch")) return "switch";
    if (!strcmp(subrole, "AXTabButton")) return "tab";
    if (!strcmp(role, "AXButton")) return "button";
    if (!strcmp(role, "AXLink")) return "link";
    if (!strcmp(role, "AXCheckBox")) return "checkbox";
    if (!strcmp(role, "AXRadioButton")) return "radio";
    if (!strcmp(role, "AXMenuItem")) return "menuitem";
    if (!strcmp(role, "AXTab")) return "tab";
    return NULL;
}

static bool isContainer(const char *role) {
    static const char *names[] = {
        "AXWindow",    "AXGroup",     "AXToolbar",  "AXWebArea",   "AXScrollArea", "AXSplitGroup", "AXTabGroup", "AXRadioGroup",
        "AXSheet",     "AXDrawer",    "AXPopover",  "AXList",      "AXTable",      "AXOutline",    "AXRow",      "AXCell",
        "AXGrid",      "AXMenu",      "AXBrowser",  "AXLayoutArea", "AXSplitter",
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        if (!strcmp(role, names[i])) return true;
    }
    return false;
}

static void enqueueChildren(AXUIElementRef element, AXUIElementRef *queue, int *count, int cap) {
    CFTypeRef children = copyAttr(element, kAXVisibleChildrenAttribute);
    if (!children) children = copyAttr(element, kAXChildrenAttribute);
    if (!children || CFGetTypeID(children) != CFArrayGetTypeID()) {
        if (children) CFRelease(children);
        return;
    }
    CFIndex n = CFArrayGetCount((CFArrayRef)children);
    for (CFIndex i = 0; i < n && *count < cap; i++) {
        AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex((CFArrayRef)children, i);
        if (!child) continue;
        CFRetain(child);
        queue[(*count)++] = child;
    }
    CFRelease(children);
}

static bool hitAccepts(AXUIElementRef system, AXUIElementRef element, pid_t pid, float x, float y) {
    AXUIElementRef top = NULL;
    if (AXUIElementCopyElementAtPosition(system, x, y, &top) != kAXErrorSuccess || !top) return false;
    pid_t topPid = 0;
    AXUIElementGetPid(top, &topPid);
    if (topPid != pid) {
        CFRelease(top);
        return false;
    }
    AXUIElementRef cursor = top;
    bool found = false;
    for (int depth = 0; depth < 4 && cursor; depth++) {
        if (CFEqual(cursor, element)) {
            found = true;
            break;
        }
        CFTypeRef parent = copyAttr(cursor, kAXParentAttribute);
        if (cursor != top) CFRelease(cursor);
        cursor = (AXUIElementRef)parent;
    }
    if (cursor && cursor != top) CFRelease(cursor);
    CFRelease(top);
    return found;
}

static bool inside(CGRect box, CGRect window) {
    return box.origin.x >= window.origin.x - 1 && box.origin.y >= window.origin.y - 1 &&
           box.origin.x + box.size.width <= window.origin.x + window.size.width + 1 &&
           box.origin.y + box.size.height <= window.origin.y + window.size.height + 1;
}

// 0 and a count, or -2 when the app has no usable window.
static int readPid(pid_t pid, OdControl *out, int cap, int *count) {
    *count = 0;
    if (pid <= 0 || pid == getpid()) return -2;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return -2;
    AXUIElementSetMessagingTimeout(app, 0.04);
    CFTypeRef front = copyAttr(app, kAXFrontmostAttribute);
    CFTypeRef hidden = copyAttr(app, kAXHiddenAttribute);
    CFTypeRef windowRef = copyAttr(app, kAXFocusedWindowAttribute);
    bool usable = readBool(front) == 1 && readBool(hidden) == 0 && windowRef;
    if (front) CFRelease(front);
    if (hidden) CFRelease(hidden);
    if (!usable) {
        if (windowRef) CFRelease(windowRef);
        CFRelease(app);
        return -2;
    }
    AXUIElementRef window = (AXUIElementRef)windowRef;
    AXUIElementSetMessagingTimeout(window, 0.04);
    pid_t windowPid = 0;
    AXUIElementGetPid(window, &windowPid);
    CFTypeRef role = copyAttr(window, kAXRoleAttribute);
    CFTypeRef minimized = copyAttr(window, kAXMinimizedAttribute);
    CFTypeRef pos = copyAttr(window, kAXPositionAttribute);
    CFTypeRef size = copyAttr(window, kAXSizeAttribute);
    char windowRole[64] = {0};
    readString(role, windowRole, sizeof windowRole);
    CGPoint origin = {0, 0};
    CGSize extent = {0, 0};
    bool windowOk = windowPid == pid && !strcmp(windowRole, "AXWindow") && readBool(minimized) != 1 && readPoint(pos, &origin) && readSize(size, &extent) &&
                    extent.width > 20 && extent.height > 20;
    if (role) CFRelease(role);
    if (minimized) CFRelease(minimized);
    if (pos) CFRelease(pos);
    if (size) CFRelease(size);
    if (!windowOk) {
        CFRelease(window);
        CFRelease(app);
        return -2;
    }
    CGRect windowBox = {origin, extent};
    AXUIElementRef system = AXUIElementCreateSystemWide();
    dropKept();
    keptWindow = (AXUIElementRef)CFRetain(window);
    keptPid = pid;

    AXUIElementRef queue[256];
    int queued = 0;
    CFRetain(window);
    queue[queued++] = window;
    int head = 0;
    int visited = 0;
    double deadline = mono() + 0.35;
    while (head < queued && visited < 220 && mono() < deadline && *count < cap) {
        AXUIElementRef element = queue[head++];
        visited++;
        pid_t elementPid = 0;
        AXUIElementGetPid(element, &elementPid);
        CFTypeRef kind = copyAttr(element, kAXRoleAttribute);
        CFTypeRef sub = copyAttr(element, kAXSubroleAttribute);
        CFTypeRef hidden = copyAttr(element, kAXHiddenAttribute);
        CFTypeRef enabled = copyAttr(element, kAXEnabledAttribute);
        char kindName[64] = {0};
        char subName[64] = {0};
        readString(kind, kindName, sizeof kindName);
        readString(sub, subName, sizeof subName);
        bool skip = elementPid != pid || readBool(hidden) == 1 || readBool(enabled) == 0 || !strcmp(subName, "AXSecureTextField");
        if (!skip && isContainer(kindName)) enqueueChildren(element, queue, &queued, 256);
        const char *canon = skip ? NULL : canonicalRole(kindName, subName);
        if (canon && readBool(enabled) == 1) {
            CFTypeRef title = copyAttr(element, kAXTitleAttribute);
            CFTypeRef description = copyAttr(element, kAXDescriptionAttribute);
            CFTypeRef elementPos = copyAttr(element, kAXPositionAttribute);
            CFTypeRef elementSize = copyAttr(element, kAXSizeAttribute);
            char name[128] = {0};
            if (!namedText(title, name, sizeof name)) namedText(description, name, sizeof name);
            CGPoint elementOrigin = {0, 0};
            CGSize elementExtent = {0, 0};
            CGRect box = {{0, 0}, {0, 0}};
            bool named = name[0] && readPoint(elementPos, &elementOrigin) && readSize(elementSize, &elementExtent);
            if (named) {
                box = (CGRect){elementOrigin, elementExtent};
                named = elementExtent.width >= 3 && elementExtent.height >= 3 && inside(box, windowBox);
            }
            if (named && hitAccepts(system, element, pid, (float)(elementOrigin.x + elementExtent.width / 2), (float)(elementOrigin.y + elementExtent.height / 2))) {
                OdControl *slot = &out[*count];
                memset(slot, 0, sizeof *slot);
                slot->x = elementOrigin.x;
                slot->y = elementOrigin.y;
                slot->width = elementExtent.width;
                slot->height = elementExtent.height;
                slot->index = *count;
                strncpy(slot->name, name, sizeof slot->name - 1);
                strncpy(slot->role, canon, sizeof slot->role - 1);
                kept[*count] = (AXUIElementRef)CFRetain(element);
                shown[*count] = *slot;
                (*count)++;
            }
            if (title) CFRelease(title);
            if (description) CFRelease(description);
            if (elementPos) CFRelease(elementPos);
            if (elementSize) CFRelease(elementSize);
        }
        if (kind) CFRelease(kind);
        if (sub) CFRelease(sub);
        if (hidden) CFRelease(hidden);
        if (enabled) CFRelease(enabled);
        CFRelease(element);
    }
    while (head < queued) CFRelease(queue[head++]);
    keptCount = *count;
    CFRelease(system);
    CFRelease(window);
    CFRelease(app);
    return 0;
}

static NSColor *srgb(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
}

static void ensureChrome(void) {
    if (!badges) badges = [NSMutableArray array];
    if (!ticker) ticker = [AxTicker new];
    if (!review) review = [ODReview new];
}

static NSPanel *badgePanel(NSString *title, NSRect frame) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                                 styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = NO;
    panel.ignoresMouseEvents = YES;
    panel.hidesOnDeactivate = NO;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorTransient;
    NSView *view = [[NSView alloc] initWithFrame:panel.contentView.bounds];
    view.wantsLayer = YES;
    view.layer.backgroundColor = srgb(0x17 / 255.0, 0x63 / 255.0, 0xe6 / 255.0, 0.96).CGColor;
    view.layer.cornerRadius = 8;
    panel.contentView = view;
    NSTextField *label = [[NSTextField alloc] initWithFrame:view.bounds];
    label.stringValue = title;
    label.alignment = NSTextAlignmentCenter;
    label.bezeled = NO;
    label.bordered = NO;
    label.drawsBackground = NO;
    label.editable = NO;
    label.selectable = NO;
    label.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
    label.textColor = NSColor.whiteColor;
    label.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [view addSubview:label];
    return panel;
}

@implementation AxTicker
- (void)expire {
    if (review.open) {
        [self performSelector:@selector(expire) withObject:nil afterDelay:20];
        return;
    }
    hideBadges();
    dropKept();
    opendive_numbers_expired();
}
@end

static bool boundsClose(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) <= 4 && fabs(a.origin.y - b.origin.y) <= 4 && fabs(a.size.width - b.size.width) <= 4 &&
           fabs(a.size.height - b.size.height) <= 4;
}

static bool clickCenter(CGRect box) {
    CGPoint point = axPointToQuartz(box.origin.x + box.size.width / 2, box.origin.y + box.size.height / 2);
    CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, point, kCGMouseButtonLeft);
    CGEventRef up = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, point, kCGMouseButtonLeft);
    if (!down || !up) {
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return false;
    }
    CGEventSetIntegerValueField(down, kCGMouseEventClickState, 1);
    CGEventSetIntegerValueField(up, kCGMouseEventClickState, 1);
    CGEventPost(kCGHIDEventTap, down);
    CGEventPost(kCGHIDEventTap, up);
    CFRelease(down);
    CFRelease(up);
    return true;
}

static bool activateKept(int32_t index) {
    if (index < 0 || index >= keptCount || !kept[index] || !keptWindow) return false;
    AXUIElementRef element = kept[index];
    const OdControl *original = &shown[index];
    AXUIElementRef app = AXUIElementCreateApplication(keptPid);
    CFTypeRef front = app ? copyAttr(app, kAXFocusedWindowAttribute) : NULL;
    bool sameWindow = front && CFEqual(front, keptWindow);
    if (front) CFRelease(front);
    if (app) CFRelease(app);
    if (!sameWindow) return false;

    CFTypeRef role = copyAttr(element, kAXRoleAttribute);
    CFTypeRef sub = copyAttr(element, kAXSubroleAttribute);
    CFTypeRef title = copyAttr(element, kAXTitleAttribute);
    CFTypeRef description = copyAttr(element, kAXDescriptionAttribute);
    CFTypeRef pos = copyAttr(element, kAXPositionAttribute);
    CFTypeRef size = copyAttr(element, kAXSizeAttribute);
    char roleName[64] = {0};
    char subName[64] = {0};
    char name[128] = {0};
    readString(role, roleName, sizeof roleName);
    readString(sub, subName, sizeof subName);
    if (!namedText(title, name, sizeof name)) namedText(description, name, sizeof name);
    CGPoint origin = {0, 0};
    CGSize extent = {0, 0};
    const char *canon = canonicalRole(roleName, subName);
    bool live = canon && !strcmp(canon, original->role) && !strcmp(name, original->name) && readPoint(pos, &origin) && readSize(size, &extent);
    CGRect box = {origin, extent};
    CGRect was = {{original->x, original->y}, {original->width, original->height}};
    if (live) live = boundsClose(box, was);
    bool pressed = false;
    if (live && (!strcmp(canon, "button") || !strcmp(canon, "switch"))) {
        CFArrayRef actions = NULL;
        if (AXUIElementCopyActionNames(element, &actions) == kAXErrorSuccess && actions) {
            CFIndex n = CFArrayGetCount(actions);
            for (CFIndex i = 0; i < n && i < 64; i++) {
                if (CFEqual(CFArrayGetValueAtIndex(actions, i), kAXPressAction)) {
                    pressed = AXUIElementPerformAction(element, kAXPressAction) == kAXErrorSuccess;
                    break;
                }
            }
            CFRelease(actions);
        }
    } else if (live) {
        pressed = clickCenter(box);
    }
    if (role) CFRelease(role);
    if (sub) CFRelease(sub);
    if (title) CFRelease(title);
    if (description) CFRelease(description);
    if (pos) CFRelease(pos);
    if (size) CFRelease(size);
    return pressed;
}

@implementation ODReviewPanel
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (BOOL)canBecomeMainWindow {
    return NO;
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    [review deny:nil];
}
@end

@implementation ODReview
- (void)ensurePanel {
    if (self.panel) return;
    NSRect vis = NSScreen.mainScreen.visibleFrame;
    NSRect frame = NSMakeRect(NSMidX(vis) - 190, NSMaxY(vis) - 150, 380, 112);
    self.panel = [[ODReviewPanel alloc] initWithContentRect:frame
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    self.panel.level = NSPopUpMenuWindowLevel;
    self.panel.opaque = NO;
    self.panel.backgroundColor = NSColor.clearColor;
    self.panel.hasShadow = YES;
    self.panel.hidesOnDeactivate = NO;
    self.panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSView *view = [[NSView alloc] initWithFrame:self.panel.contentView.bounds];
    view.wantsLayer = YES;
    view.layer.backgroundColor = srgb(0x10 / 255.0, 0x1c / 255.0, 0x3a / 255.0, 0.98).CGColor;
    view.layer.cornerRadius = 16;
    view.layer.borderWidth = 1;
    view.layer.borderColor = srgb(1, 1, 1, 0.12).CGColor;
    self.panel.contentView = view;
    self.titleField = [NSTextField labelWithString:@""];
    self.titleField.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    self.titleField.textColor = NSColor.whiteColor;
    self.titleField.frame = NSMakeRect(16, 72, 348, 22);
    self.detailField = [NSTextField labelWithString:@""];
    self.detailField.font = [NSFont systemFontOfSize:13];
    self.detailField.textColor = srgb(0xd3 / 255.0, 0xe3 / 255.0, 0xfa / 255.0, 0.85);
    self.detailField.frame = NSMakeRect(16, 48, 348, 20);
    self.cancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(deny:)];
    self.cancelButton.frame = NSMakeRect(16, 14, 110, 30);
    self.cancelButton.bezelStyle = NSBezelStyleRounded;
    self.allowButton = [NSButton buttonWithTitle:@"Allow" target:self action:@selector(allow:)];
    self.allowButton.frame = NSMakeRect(254, 14, 110, 30);
    self.allowButton.bezelStyle = NSBezelStyleRounded;
    [view addSubview:self.titleField];
    [view addSubview:self.detailField];
    [view addSubview:self.cancelButton];
    [view addSubview:self.allowButton];
}

- (void)askIndex:(int32_t)index number:(int32_t)number name:(NSString *)name role:(NSString *)role {
    [self ensurePanel];
    self.index = index;
    self.open = YES;
    self.titleField.stringValue = [NSString stringWithFormat:@"Click %d", number];
    self.detailField.stringValue = [NSString stringWithFormat:@"%@, %@", name, role];
    [NSApp activateIgnoringOtherApps:YES];
    [self.panel makeKeyAndOrderFront:nil];
    [self.panel makeFirstResponder:self.cancelButton];
}

- (void)askConfirmTitle:(NSString *)title detail:(NSString *)detail {
    [self ensurePanel];
    self.confirmOnly = YES;
    self.open = YES;
    self.titleField.stringValue = title.length ? title : @"Do this?";
    self.detailField.stringValue = detail ?: @"";
    [NSApp activateIgnoringOtherApps:YES];
    [self.panel makeKeyAndOrderFront:nil];
    [self.panel makeFirstResponder:self.cancelButton];
}

- (void)finish:(BOOL)allowed {
    if (!self.open) return;
    self.open = NO;
    [self.panel orderOut:nil];
    if (self.confirmOnly) {
        self.confirmOnly = NO;
        opendive_confirm_result(allowed);
        return;
    }
    cancelExpiry();
    bool pressed = false;
    if (allowed) pressed = activateKept(self.index);
    hideBadges();
    dropKept();
    opendive_set_busy(false);
    opendive_set_status(pressed ? "Done" : (allowed ? "That control moved. Try \u201cshow numbers\u201d." : "Not sent."));
    opendive_focus_bar();
}

- (void)allow:(id)sender {
    (void)sender;
    [self finish:YES];
}
- (void)deny:(id)sender {
    (void)sender;
    [self finish:NO];
}
- (void)close {
    self.open = NO;
    [self.panel orderOut:nil];
}
@end

static bool trusted(bool prompt) {
    if (!prompt) return AXIsProcessTrusted();
    NSDictionary *options = @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

void opendive_collect(int kind) {
    ensureChrome();
    cancelExpiry();
    int32_t pid = opendive_previous_pid();
    if (pid <= 0) {
        opendive_controls_ready(kind, -2, NULL, 0);
        return;
    }
    if (!trusted(true)) {
        opendive_controls_ready(kind, -1, NULL, 0);
        return;
    }
    opendive_activate_previous();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        OdControl buffer[64];
        int count = 0;
        int code = readPid((pid_t)pid, buffer, kCap, &count);
        opendive_controls_ready(kind, code, code == 0 ? buffer : NULL, count);
    });
}

void opendive_hide_badges(void) {
    hideBadges();
}

void opendive_place_badges(const int32_t *indexes, const int32_t *numbers, int32_t count) {
    ensureChrome();
    hideBadges();
    for (int32_t i = 0; i < count; i++) {
        int32_t index = indexes[i];
        if (index < 0 || index >= keptCount) continue;
        OdControl control = shown[index];
        NSRect rect = axRectToAppKit(control.x, control.y, control.width, control.height);
        NSPoint corner = NSMakePoint(NSMinX(rect), NSMaxY(rect));
        NSRect frame = NSMakeRect(corner.x - 12, corner.y - 10, 28, 22);
        NSPanel *panel = badgePanel([NSString stringWithFormat:@"%d", numbers[i]], frame);
        [badges addObject:panel];
        [panel orderFrontRegardless];
    }
    cancelExpiry();
    [ticker performSelector:@selector(expire) withObject:nil afterDelay:20];
}

void opendive_confirm(const char *title, const char *detail) {
    ensureChrome();
    NSString *heading = title ? [NSString stringWithUTF8String:title] : @"";
    NSString *line = detail ? [NSString stringWithUTF8String:detail] : @"";
    [review askConfirmTitle:heading ?: @"" detail:line ?: @""];
}

void opendive_review(int32_t index, int32_t number, const char *name, const char *role) {
    ensureChrome();
    hideBadges();
    NSString *title = name ? [NSString stringWithUTF8String:name] : @"";
    NSString *kind = role ? [NSString stringWithUTF8String:role] : @"";
    [review askIndex:index number:number name:title ?: @"" role:kind ?: @""];
}

void opendive_show_marker(double x, double y, double width, double height, const char *text) {
    ensureChrome();
    if (!markerPanel) {
        markerPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 120, 36)
                                                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        markerPanel.level = NSStatusWindowLevel;
        markerPanel.opaque = NO;
        markerPanel.backgroundColor = NSColor.clearColor;
        markerPanel.ignoresMouseEvents = YES;
        markerPanel.hidesOnDeactivate = NO;
        markerPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        NSView *view = [[NSView alloc] initWithFrame:markerPanel.contentView.bounds];
        view.wantsLayer = YES;
        view.layer.backgroundColor = srgb(0x17 / 255.0, 0x63 / 255.0, 0xe6 / 255.0, 0.96).CGColor;
        view.layer.cornerRadius = 12;
        markerPanel.contentView = view;
        markerField = [NSTextField labelWithString:@""];
        markerField.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        markerField.textColor = NSColor.whiteColor;
        markerField.alignment = NSTextAlignmentCenter;
        [view addSubview:markerField];
    }
    NSString *title = text ? [NSString stringWithUTF8String:text] : @"";
    markerField.stringValue = title ?: @"";
    CGFloat textWidth = MIN(420, MAX(48, ceil([title sizeWithAttributes:@{NSFontAttributeName : markerField.font}].width)));
    NSRect rect = axRectToAppKit(x, y, width, height);
    CGFloat markerWidth = textWidth + 24;
    NSRect frame = NSMakeRect(NSMidX(rect) - markerWidth / 2, NSMaxY(rect) + 6, markerWidth, 32);
    [markerPanel setFrame:frame display:YES];
    markerField.frame = NSInsetRect(markerPanel.contentView.bounds, 8, 6);
    [markerPanel orderFrontRegardless];
    [NSObject cancelPreviousPerformRequestsWithTarget:markerPanel selector:@selector(orderOut:) object:nil];
    [markerPanel performSelector:@selector(orderOut:) withObject:nil afterDelay:7];
}

static void finishShot(bool copied) {
    opendive_set_status(copied ? "Screenshot copied" : "Let OpenDive see the screen. Turn it on in System Settings, then try again.");
    opendive_set_busy(false);
}

void opendive_copy_screenshot(void) {
    if (!CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                               onScreenWindowsOnly:YES
                                                 completionHandler:^(SCShareableContent *content, NSError *error) {
                                                     dispatch_async(dispatch_get_main_queue(), ^{
                                                         if (!content || error) {
                                                             finishShot(false);
                                                             return;
                                                         }
                                                         CGDirectDisplayID mainID = CGMainDisplayID();
                                                         SCDisplay *display = nil;
                                                         for (SCDisplay *candidate in content.displays) {
                                                             if (candidate.displayID == mainID) display = candidate;
                                                         }
                                                         if (!display) display = content.displays.firstObject;
                                                         if (!display) {
                                                             finishShot(false);
                                                             return;
                                                         }
                                                         SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
                                                         SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
                                                         NSInteger scale = (NSInteger)NSScreen.mainScreen.backingScaleFactor;
                                                         if (scale < 1) scale = 1;
                                                         config.width = (size_t)MAX(display.width, 1) * (size_t)scale;
                                                         config.height = (size_t)MAX(display.height, 1) * (size_t)scale;
                                                         config.showsCursor = NO;
                                                         [SCScreenshotManager captureImageWithFilter:filter
                                                                                       configuration:config
                                                                                   completionHandler:^(CGImageRef image, NSError *captureError) {
                                                                                       CGImageRef held = image ? CGImageRetain(image) : NULL;
                                                                                       dispatch_async(dispatch_get_main_queue(), ^{
                                                                                           bool copied = false;
                                                                                           if (held && !captureError) {
                                                                                               NSImage *wrapped = [[NSImage alloc] initWithCGImage:held size:NSZeroSize];
                                                                                               NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
                                                                                               [pasteboard clearContents];
                                                                                               copied = [pasteboard writeObjects:@[wrapped]];
                                                                                           }
                                                                                           if (held) CGImageRelease(held);
                                                                                           finishShot(copied);
                                                                                       });
                                                                                   }];
                                                     });
                                                 }];
}

void opendive_dump_controls(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (!trusted(false)) {
            fprintf(stderr, "accessibility off\n");
            return;
        }
        AXUIElementRef system = AXUIElementCreateSystemWide();
        CFTypeRef app = copyAttr(system, kAXFocusedApplicationAttribute);
        pid_t pid = 0;
        if (app) AXUIElementGetPid((AXUIElementRef)app, &pid);
        if (app) CFRelease(app);
        CFRelease(system);
        OdControl buffer[64];
        int count = 0;
        int code = readPid(pid, buffer, kCap, &count);
        printf("code %d count %d\n", code, count);
        for (int i = 0; i < count; i++) {
            printf("%d\t%s\t%s\t%.0f,%.0f %.0fx%.0f\n", buffer[i].index, buffer[i].role, buffer[i].name, buffer[i].x, buffer[i].y, buffer[i].width, buffer[i].height);
        }
        dropKept();
    }
}
