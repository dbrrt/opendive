#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>

#include <string.h>
#include <unistd.h>

#include "appkit.h"

static const CGFloat kBarWidth = 400;
static const CGFloat kBarCompact = 46;
static const CGFloat kBarStatus = 68;

static NSColor *srgb(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
}

@interface ODView : NSView
@property(nonatomic, assign) CGFloat markCenterY;
@end

@implementation ODView
- (BOOL)isOpaque {
    return NO;
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:16 yRadius:16];
    [NSGraphicsContext.currentContext saveGraphicsState];
    [path addClip];
    NSGradient *gradient = [[NSGradient alloc] initWithStartingColor:srgb(0x22 / 255.0, 0x36 / 255.0, 0x5f / 255.0, 0.97)
                                                          endingColor:srgb(0x10 / 255.0, 0x1c / 255.0, 0x3a / 255.0, 0.98)];
    [gradient drawFromPoint:NSMakePoint(0, NSMaxY(bounds)) toPoint:NSMakePoint(0, NSMinY(bounds)) options:0];
    [NSGraphicsContext.currentContext restoreGraphicsState];
    [srgb(1, 1, 1, 0.12) setStroke];
    path.lineWidth = 1;
    [path stroke];

    NSRect mark = NSMakeRect(16, self.markCenterY - 5, 10, 10);
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:mark];
    [srgb(0x26 / 255.0, 0x8b / 255.0, 1, 1) setFill];
    [dot fill];
}
- (void)mouseDown:(NSEvent *)event {
    [self.window performWindowDragWithEvent:event];
}
@end

@interface ODPanel : NSPanel
@end

@implementation ODPanel
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (BOOL)canBecomeMainWindow {
    return NO;
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    [self orderOut:nil];
}
@end

@interface ODController : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) ODPanel *panel;
@property(nonatomic, strong) ODView *view;
@property(nonatomic, strong) NSTextField *field;
@property(nonatomic, strong) NSButton *listenButton;
@property(nonatomic, strong) NSTextField *status;
@property(nonatomic, strong) NSPanel *labelPanel;
@property(nonatomic, strong) NSTextField *labelField;
@property(nonatomic, strong) NSRunningApplication *previous;
@property(nonatomic, assign) BOOL busy;
- (void)showBar;
- (void)toggle;
- (void)setStatusText:(NSString *)text;
- (void)showLabelText:(NSString *)text;
@end

static ODController *controller;

static OSStatus hotKeyHandler(EventHandlerCallRef next, EventRef event, void *user);

@implementation ODController

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [self buildPanel];
    [self buildLabel];
    [self buildMenu];
    [self registerHotkey];
    [self showBar];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    (void)flag;
    [self showBar];
    return NO;
}

- (void)buildPanel {
    NSRect vis = NSScreen.mainScreen.visibleFrame;
    NSRect frame = NSMakeRect(NSMidX(vis) - kBarWidth / 2, NSMaxY(vis) - kBarStatus - 10, kBarWidth, kBarStatus);
    self.panel = [[ODPanel alloc] initWithContentRect:frame
                                             styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    self.panel.level = NSFloatingWindowLevel;
    self.panel.opaque = NO;
    self.panel.backgroundColor = NSColor.clearColor;
    self.panel.hasShadow = YES;
    self.panel.hidesOnDeactivate = NO;
    self.panel.movableByWindowBackground = YES;
    self.panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                                    NSWindowCollectionBehaviorTransient;
    self.panel.title = @"OpenDive";

    self.view = [[ODView alloc] initWithFrame:self.panel.contentView.bounds];
    self.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.panel.contentView = self.view;

    self.field = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.field.bezeled = NO;
    self.field.bordered = NO;
    self.field.drawsBackground = NO;
    self.field.focusRingType = NSFocusRingTypeNone;
    self.field.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    self.field.textColor = NSColor.whiteColor;
    self.field.usesSingleLineMode = YES;
    self.field.maximumNumberOfLines = 1;
    self.field.cell.wraps = NO;
    self.field.cell.scrollable = YES;
    self.field.lineBreakMode = NSLineBreakByTruncatingTail;
    self.field.placeholderAttributedString = [[NSAttributedString alloc]
        initWithString:@"Type a command"
            attributes:@{
                NSForegroundColorAttributeName : srgb(0xc9 / 255.0, 0xdc / 255.0, 0xf8 / 255.0, 0.72),
                NSFontAttributeName : self.field.font,
            }];
    self.field.target = self;
    self.field.action = @selector(submit:);
    self.field.delegate = (id<NSTextFieldDelegate>)self;
    [self.view addSubview:self.field];

    self.listenButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleListen:)];
    self.listenButton.bordered = NO;
    self.listenButton.imageScaling = NSImageScaleProportionallyDown;
    [self.view addSubview:self.listenButton];
    [self showListening:NO];

    self.status = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.status.bezeled = NO;
    self.status.bordered = NO;
    self.status.drawsBackground = NO;
    self.status.editable = NO;
    self.status.selectable = NO;
    self.status.font = [NSFont systemFontOfSize:13];
    self.status.textColor = srgb(0xd3 / 255.0, 0xe3 / 255.0, 0xfa / 255.0, 0.85);
    self.status.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.view addSubview:self.status];
    [self setStatusText:@"Speak, or type a command.  \u2303 Space"];
}

- (void)buildLabel {
    self.labelPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 160, 44)
                                                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
    self.labelPanel.level = NSFloatingWindowLevel;
    self.labelPanel.opaque = NO;
    self.labelPanel.backgroundColor = NSColor.clearColor;
    self.labelPanel.hasShadow = YES;
    self.labelPanel.ignoresMouseEvents = YES;
    self.labelPanel.hidesOnDeactivate = NO;
    self.labelPanel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;

    NSView *holder = [[NSView alloc] initWithFrame:self.labelPanel.contentView.bounds];
    holder.wantsLayer = YES;
    holder.layer.backgroundColor = srgb(0x17 / 255.0, 0x63 / 255.0, 0xe6 / 255.0, 0.96).CGColor;
    holder.layer.cornerRadius = 14;
    self.labelPanel.contentView = holder;

    self.labelField = [[NSTextField alloc] initWithFrame:NSInsetRect(holder.bounds, 16, 10)];
    self.labelField.bezeled = NO;
    self.labelField.bordered = NO;
    self.labelField.drawsBackground = NO;
    self.labelField.editable = NO;
    self.labelField.selectable = NO;
    self.labelField.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    self.labelField.textColor = NSColor.whiteColor;
    self.labelField.alignment = NSTextAlignmentCenter;
    self.labelField.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [holder addSubview:self.labelField];
}

- (void)buildMenu {
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"OpenDive"];
    NSMenuItem *show = [[NSMenuItem alloc] initWithTitle:@"Show OpenDive" action:@selector(showBar) keyEquivalent:@""];
    show.target = self;
    [menu addItem:show];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Quit OpenDive" action:@selector(terminate:) keyEquivalent:@"q"];
    [menu addItem:quit];
    appItem.submenu = menu;
    NSApp.mainMenu = bar;
}

- (void)registerHotkey {
    EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(hotKeyHandler, 1, &spec, NULL, NULL);
    EventHotKeyID identity = {'odiv', 1};
    EventHotKeyRef hotkey = NULL;
    RegisterEventHotKey(kVK_Space, controlKey, identity, GetApplicationEventTarget(), 0, &hotkey);
}

- (void)rememberPrevious {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front && front.processIdentifier != getpid()) self.previous = front;
}

- (void)showBar {
    [self rememberPrevious];
    [NSApp activateIgnoringOtherApps:YES];
    [self.panel makeKeyAndOrderFront:nil];
    [self.field.window makeFirstResponder:self.field];
}

- (void)toggle {
    if (self.panel.isVisible && self.panel.isKeyWindow) {
        [self.panel orderOut:nil];
        return;
    }
    [self showBar];
}

- (void)setStatusText:(NSString *)text {
    BOOL show = text.length > 0;
    self.status.hidden = !show;
    self.status.stringValue = text ?: @"";
    CGFloat height = show ? kBarStatus : kBarCompact;
    NSRect frame = self.panel.frame;
    CGFloat top = NSMaxY(frame);
    frame.size.height = height;
    frame.origin.y = top - height;
    [self.panel setFrame:frame display:YES];
    [self layoutBar];
}

- (void)layoutBar {
    NSRect bounds = self.view.bounds;
    CGFloat statusH = self.status.hidden ? 0 : 20;
    CGFloat fieldY = statusH + (bounds.size.height - statusH - 22) / 2.0;
    self.listenButton.frame = NSMakeRect(bounds.size.width - 40, fieldY - 2, 26, 26);
    self.field.frame = NSMakeRect(36, fieldY, bounds.size.width - 84, 22);
    self.status.frame = NSMakeRect(36, 6, bounds.size.width - 52, 16);
    self.view.markCenterY = fieldY + 11;
    self.view.needsDisplay = YES;
}

- (void)showListening:(BOOL)on {
    NSString *symbol = on ? @"stop.fill" : @"mic.fill";
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:on ? @"Stop" : @"Listen"];
    image.template = YES;
    self.listenButton.image = image;
    self.listenButton.contentTintColor = on ? srgb(0x66 / 255.0, 0xd7 / 255.0, 1, 1) : NSColor.whiteColor;
}

- (void)toggleListen:(id)sender {
    (void)sender;
    if (self.busy) return;
    opendive_toggle_listen();
}

- (void)submit:(id)sender {
    (void)sender;
    if (self.busy) return;
    const char *utf8 = self.field.stringValue.UTF8String;
    if (!utf8 || utf8[0] == 0) return;
    if (strlen(utf8) > 5000) {
        [self setStatusText:@"That command is too long."];
        return;
    }
    self.busy = YES;
    self.field.enabled = NO;
    opendive_on_submit(utf8);
}

- (void)showLabelText:(NSString *)text {
    self.labelField.stringValue = text;
    NSDictionary *attrs = @{NSFontAttributeName : self.labelField.font};
    CGFloat textWidth = MIN(480, MAX(48, ceil([text sizeWithAttributes:attrs].width)));
    CGFloat width = textWidth + 36;
    NSRect vis = (self.panel.screen ?: NSScreen.mainScreen).visibleFrame;
    NSRect frame = NSMakeRect(NSMidX(vis) - width / 2, NSMidY(vis) - 22, width, 44);
    [self.labelPanel setFrame:frame display:YES];
    self.labelField.frame = NSInsetRect(self.labelPanel.contentView.bounds, 16, 8);
    [self.labelPanel orderFrontRegardless];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideLabel) object:nil];
    [self performSelector:@selector(hideLabel) withObject:nil afterDelay:7];
}

- (void)hideLabel {
    [self.labelPanel orderOut:nil];
}

@end

static OSStatus hotKeyHandler(EventHandlerCallRef next, EventRef event, void *user) {
    (void)next;
    (void)event;
    (void)user;
    [controller toggle];
    return noErr;
}

static void finish(int action, int32_t arg0, int32_t arg1, bool ok, const char *status) {
    NSString *text = status ? [NSString stringWithUTF8String:status] : @"";
    if (!text) text = @"";
    [controller setStatusText:text];
    controller.busy = NO;
    controller.field.enabled = YES;
    if (!ok) {
        [controller.panel makeKeyAndOrderFront:nil];
        [controller.field.window makeFirstResponder:controller.field];
    }
    opendive_note_done(action, arg0, arg1, ok);
}

static bool axTrusted(void) {
    NSDictionary *options = @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

static bool postKey(CGKeyCode code, bool down, CGEventFlags mask) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
    if (!event) return false;
    CGEventSetFlags(event, mask);
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return true;
}

static bool lookupPart(const char *part, CGKeyCode *code, CGEventFlags *bit) {
    *bit = 0;
    if (!strcmp(part, "primary") || !strcmp(part, "meta")) {
        *code = 55;
        *bit = kCGEventFlagMaskCommand;
        return true;
    }
    if (!strcmp(part, "ctrl")) {
        *code = 59;
        *bit = kCGEventFlagMaskControl;
        return true;
    }
    if (!strcmp(part, "shift")) {
        *code = 56;
        *bit = kCGEventFlagMaskShift;
        return true;
    }
    if (!strcmp(part, "alt")) {
        *code = 58;
        *bit = kCGEventFlagMaskAlternate;
        return true;
    }
    struct Named {
        const char *name;
        CGKeyCode code;
    };
    static const struct Named named[] = {
        {"enter", 36}, {"tab", 48},     {"space", 49},     {"escape", 53}, {"backspace", 51},
        {"delete", 117}, {"left", 123}, {"right", 124},    {"down", 125},  {"up", 126},
        {"home", 115}, {"end", 119},    {"pageup", 116},   {"pagedown", 121},
    };
    for (size_t i = 0; i < sizeof(named) / sizeof(named[0]); i++) {
        if (!strcmp(part, named[i].name)) {
            *code = named[i].code;
            return true;
        }
    }
    if (part[0] && !part[1]) {
        static const int letters[26] = {0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6};
        static const int digits[10] = {29, 18, 19, 20, 21, 23, 22, 26, 28, 25};
        unsigned char c = (unsigned char)part[0];
        if (c >= 'a' && c <= 'z') {
            *code = (CGKeyCode)letters[c - 'a'];
            return true;
        }
        if (c >= '0' && c <= '9') {
            *code = (CGKeyCode)digits[c - '0'];
            return true;
        }
        switch (c) {
        case '-':
            *code = 27;
            return true;
        case '=':
            *code = 24;
            return true;
        case ',':
            *code = 43;
            return true;
        case '.':
            *code = 47;
            return true;
        case '/':
            *code = 44;
            return true;
        case '[':
            *code = 33;
            return true;
        case ']':
            *code = 30;
            return true;
        default:
            break;
        }
    }
    return false;
}

static bool postChord(const char *chord) {
    char buf[96];
    if (!chord || strlen(chord) >= sizeof(buf)) return false;
    memcpy(buf, chord, strlen(chord) + 1);
    const char *parts[5];
    CGKeyCode codes[5];
    CGEventFlags bits[5];
    int count = 0;
    char *cursor = buf;
    while (count < 5) {
        parts[count++] = cursor;
        char *plus = strchr(cursor, '+');
        if (!plus) break;
        *plus = 0;
        cursor = plus + 1;
        if (count == 5) return false;
    }
    if (count == 0) return false;
    for (int i = 0; i < count; i++) {
        if (!lookupPart(parts[i], &codes[i], &bits[i])) return false;
        if (i + 1 < count && bits[i] == 0) return false;
    }
    CGEventFlags mask = 0;
    for (int i = 0; i < count; i++) {
        mask |= bits[i];
        if (!postKey(codes[i], true, mask)) return false;
    }
    usleep(12000);
    for (int i = count - 1; i >= 0; i--) {
        mask &= ~bits[i];
        if (!postKey(codes[i], false, mask)) return false;
    }
    return true;
}

static CGPoint pointerLocation(void) {
    CGEventRef event = CGEventCreate(NULL);
    CGPoint point = CGPointMake(0, 0);
    if (event) {
        point = CGEventGetLocation(event);
        CFRelease(event);
    }
    return point;
}

static bool postClick(int button, int count) {
    CGPoint point = pointerLocation();
    bool right = button == 1;
    CGMouseButton which = right ? kCGMouseButtonRight : kCGMouseButtonLeft;
    if (count < 1) count = 1;
    for (int i = 1; i <= count; i++) {
        CGEventType kinds[2] = {
            right ? kCGEventRightMouseDown : kCGEventLeftMouseDown,
            right ? kCGEventRightMouseUp : kCGEventLeftMouseUp,
        };
        for (int k = 0; k < 2; k++) {
            CGEventRef event = CGEventCreateMouseEvent(NULL, kinds[k], point, which);
            if (!event) return false;
            CGEventSetIntegerValueField(event, kCGMouseEventClickState, i);
            CGEventPost(kCGHIDEventTap, event);
            CFRelease(event);
        }
    }
    return true;
}

static bool postScroll(int32_t dy) {
    CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, (int32_t)(-dy));
    if (!event) return false;
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return true;
}

static bool decodeUtf8(const unsigned char **cursor, uint32_t *codepoint) {
    const unsigned char *p = *cursor;
    if (*p < 0x80) {
        *codepoint = *p;
        *cursor = p + 1;
        return true;
    }
    int need = 0;
    uint32_t value = 0;
    if ((*p & 0xe0) == 0xc0) {
        need = 2;
        value = *p & 0x1f;
    } else if ((*p & 0xf0) == 0xe0) {
        need = 3;
        value = *p & 0x0f;
    } else if ((*p & 0xf8) == 0xf0) {
        need = 4;
        value = *p & 0x07;
    } else return false;
    for (int i = 1; i < need; i++) {
        if ((p[i] & 0xc0) != 0x80) return false;
        value = (value << 6) | (p[i] & 0x3f);
    }
    *codepoint = value;
    *cursor = p + need;
    return true;
}

static bool postText(const char *text) {
    const unsigned char *cursor = (const unsigned char *)(text ?: "");
    while (*cursor) {
        uint32_t codepoint = 0;
        if (!decodeUtf8(&cursor, &codepoint) || codepoint > 0x10ffff) return false;
        UniChar units[2];
        UniCharCount count = 1;
        if (codepoint > 0xffff) {
            codepoint -= 0x10000;
            units[0] = (UniChar)(0xd800 + (codepoint >> 10));
            units[1] = (UniChar)(0xdc00 + (codepoint & 0x3ff));
            count = 2;
        } else {
            units[0] = (UniChar)codepoint;
        }
        for (int down = 1; down >= 0; down--) {
            CGEventRef event = CGEventCreateKeyboardEvent(NULL, 0, down);
            if (!event) return false;
            CGEventSetFlags(event, 0);
            CGEventKeyboardSetUnicodeString(event, count, units);
            CGEventPost(kCGHIDEventTap, event);
            CFRelease(event);
        }
    }
    return true;
}

static NSString *bundleIdentifier(int32_t id) {
    switch (id) {
    case 0:
        return @"com.apple.iCal";
    case 1:
        return @"com.apple.mail";
    case 2:
        return @"com.apple.calculator";
    case 3:
        return @"com.apple.Notes";
    case 4:
        return @"com.apple.finder";
    case 5:
        return @"com.apple.Safari";
    case 6:
        return @"com.apple.systempreferences";
    case 7:
        return @"com.apple.Music";
    case 8:
        return @"com.apple.PhotoBooth";
    case 9:
        return @"com.spotify.client";
    case 10:
        return @"com.google.Chrome";
    case 11:
        return @"com.tinyspeck.slackmacgap";
    case 12:
        return @"com.apple.TextEdit";
    default:
        return nil;
    }
}

static NSSearchPathDirectory folderDirectory(int32_t id) {
    switch (id) {
    case 0:
        return NSDesktopDirectory;
    case 1:
        return NSDownloadsDirectory;
    case 2:
        return NSDocumentDirectory;
    case 3:
        return NSPicturesDirectory;
    case 4:
        return NSMoviesDirectory;
    default:
        return (NSSearchPathDirectory)0;
    }
}

typedef struct {
    int action;
    int32_t arg0;
    int32_t arg1;
    char *text;
    char *status;
} Job;

static void runJob(Job *job) {
    bool ok = false;
    const char *status = job->status;
    const char *failure = "That did not work.";
    switch (job->action) {
    case OD_LABEL: {
        NSString *text = job->text ? [NSString stringWithUTF8String:job->text] : @"";
        [controller showLabelText:text ?: @""];
        ok = true;
        break;
    }
    case OD_OPEN_FOLDER: {
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(folderDirectory(job->arg0), NSUserDomainMask, YES);
        NSURL *url = paths.firstObject ? [NSURL fileURLWithPath:paths.firstObject] : nil;
        ok = url && [NSWorkspace.sharedWorkspace openURL:url];
        if (!ok) failure = "Could not open that folder.";
        break;
    }
    case OD_OPEN_APP: {
        NSString *bundle = bundleIdentifier(job->arg0);
        NSURL *url = bundle ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle] : nil;
        if (!url) {
            finish(job->action, job->arg0, job->arg1, false, "Could not find that app.");
            free(job->text);
            free(job->status);
            free(job);
            return;
        }
        NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
        config.activates = YES;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:url
                                            configuration:config
                                        completionHandler:^(NSRunningApplication *app, NSError *error) {
                                            dispatch_async(dispatch_get_main_queue(), ^{
                                                bool opened = app != nil && error == nil;
                                                finish(job->action, job->arg0, job->arg1, opened, opened ? job->status : "Could not open that app.");
                                                free(job->text);
                                                free(job->status);
                                                free(job);
                                            });
                                        }];
        return;
    }
    case OD_SCROLL:
    case OD_CLICK:
    case OD_PRESS:
    case OD_TYPE: {
        if (!controller.previous) {
            failure = "Focus a window, then try again.";
            break;
        }
        if (!axTrusted()) {
            failure = "Let OpenDive click and type. Turn it on in System Settings, then try again.";
            break;
        }
        [controller.previous activateWithOptions:NSApplicationActivateIgnoringOtherApps];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            bool posted = false;
            if (job->action == OD_SCROLL) posted = postScroll(job->arg0);
            else if (job->action == OD_CLICK) posted = postClick(job->arg0, job->arg1 > 0 ? job->arg1 : 1);
            else if (job->action == OD_PRESS) posted = postChord(job->text);
            else posted = postText(job->text);
            finish(job->action, job->arg0, job->arg1, posted, posted ? job->status : "That did not work.");
            free(job->text);
            free(job->status);
            free(job);
        });
        return;
    }
    default:
        failure = "Not in this build yet.";
        break;
    }
    finish(job->action, job->arg0, job->arg1, ok, ok ? status : failure);
    free(job->text);
    free(job->status);
    free(job);
}

static bool needsTarget(int action) {
    return action == OD_SCROLL || action == OD_CLICK || action == OD_PRESS || action == OD_TYPE;
}

void opendive_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        controller = [ODController new];
        NSApp.delegate = controller;
        [NSApp run];
    }
}

void opendive_set_status(const char *utf8) {
    NSString *text = utf8 ? [NSString stringWithUTF8String:utf8] : @"";
    [controller setStatusText:text ?: @""];
}

void opendive_set_busy(bool busy) {
    controller.busy = busy;
    controller.field.enabled = !busy;
}

int32_t opendive_previous_pid(void) {
    if (!controller || !controller.previous || controller.previous.terminated) return 0;
    return (int32_t)controller.previous.processIdentifier;
}

void opendive_activate_previous(void) {
    if (!controller || !controller.previous || controller.previous.terminated) return;
    [controller.previous activateWithOptions:NSApplicationActivateIgnoringOtherApps];
}

void opendive_focus_bar(void) {
    if (!controller) return;
    [NSApp activateIgnoringOtherApps:YES];
    [controller.panel makeKeyAndOrderFront:nil];
    [controller.field.window makeFirstResponder:controller.field];
}

void opendive_clear_field(void) {
    if (!controller) return;
    controller.field.stringValue = @"";
}

void opendive_set_field(const char *utf8) {
    if (!controller) return;
    controller.field.stringValue = utf8 ? ([NSString stringWithUTF8String:utf8] ?: @"") : @"";
}

void opendive_set_listening(bool on) {
    if (!controller) return;
    [controller showListening:on];
}

void opendive_perform(int action, int32_t arg0, int32_t arg1, const char *text, const char *ok_status) {
    Job *job = calloc(1, sizeof(Job));
    if (!job) {
        finish(action, arg0, arg1, false, "That did not work.");
        return;
    }
    job->action = action;
    job->arg0 = arg0;
    job->arg1 = arg1;
    job->text = text && text[0] ? strdup(text) : NULL;
    job->status = strdup(ok_status && ok_status[0] ? ok_status : "Done");
    controller.field.stringValue = @"";
    if (needsTarget(action)) {
        [controller.panel orderFrontRegardless];
        [controller.field.window makeFirstResponder:nil];
    }
    runJob(job);
}
