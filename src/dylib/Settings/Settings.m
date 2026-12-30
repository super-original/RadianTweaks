// Radian works out what its settings window shows inside withObservationTracking, from Apple's
// Observation library, so that it can draw it again when something changes. RadianTweaks takes
// the place of that function for Radian's own calls, and adds its own pages to the result.
#import "Settings/Settings.h"
#import "RadianTweaks-Swift.h"
#import <Carbon/Carbon.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <pthread.h>

#define SWIFT __attribute__((swiftcall))
#define RESULT __attribute__((swift_indirect_result))
#define CONTEXT __attribute__((swift_context))

typedef SWIFT void (*Body)(RESULT void *result, CONTEXT void *context);

// withObservationTracking<T>(_ apply: () -> T, onChange: @autoclosure () -> @Sendable () -> Void) -> T
extern SWIFT void Track(RESULT void *result, Body apply, void *context, const void *onChange, const void *onChangeContext, const void *type)
    __asm__("_$s11Observation04withA8Tracking_8onChangexxyXE_yyYbcyXKtlF");

typedef struct {
    Body apply;
    void **context;
    void **arrays[2];  // Radian's variables for the sidebar's sections and the open pages
    void *controller;
    const void *type;  // of its result
} Render;

extern const char Empty __asm__("__swiftEmptyArrayStorage");

/// The variables Radian's closure uses are on the stack of the function that calls Track, and its
/// context lists them from the third word on. Before the call both arrays are empty, and the
/// controller is that of a settings window. Nothing else is read, because Radian's memory
/// allocator can stop the app when it's asked about a value that isn't an object.
static BOOL IsRender(void **context, Render *render) {
    enum { kFirst = 2, kEnd = 6 };
    char *here = __builtin_frame_address(0), *top = pthread_get_stackaddr_np(pthread_self());
    BOOL (^onStack)(const void *, size_t) = ^BOOL(const void *address, size_t size) {
        return (char *)address > here && (char *)address <= top - size && !((uintptr_t)address & 7);
    };
    if (!pthread_main_np() || !onStack(context, kEnd * sizeof(void *))) return NO;
    int count = 0;
    for (int i = kFirst; i < kEnd; i++) {
        void **variable = context[i];
        if (!onStack(variable, sizeof(void *)) || *variable != &Empty) continue;
        if (count == 2) return NO;
        render->arrays[count++] = variable;
    }
    if (count != 2) return NO;
    Class class = RTClass(RTRadianSettingsWindow);
    for (NSWindow *window in NSApp.windows) {
        if (![window isKindOfClass:class]) continue;
        void *controller = (__bridge void *)window.windowController;
        for (int i = kFirst; i < kEnd; i++) if (controller && context[i] == controller) return render->controller = controller, YES;
    }
    return NO;
}

static SWIFT void Apply(RESULT void *result, CONTEXT void *context) {
    Render *render = context;
    NSObject *controller = (__bridge NSObject *)render->controller;
    NSArray *open = [RTPage openPagesIn:controller];
    render->apply(result, render->context);
    void *sections = NULL, *pages = NULL;
    for (int i = 0; i < 2; i++) {
        Class class = object_getClass((__bridge id)*render->arrays[i]);
        if (class == RTPage.sectionsStorage) sections = render->arrays[i];
        if (class == RTPage.pagesStorage) pages = render->arrays[i];
    }
    if (sections && pages) [RTPage addToSections:sections pages:pages of:controller open:open resultType:render->type again:^{ render->apply(result, render->context); }];
}

static SWIFT void TrackHook(RESULT void *result, Body apply, void *context, const void *onChange, const void *onChangeContext, const void *type) {
    Render render = { apply, context, {}, NULL, type };
    if (IsRender(context, &render)) Track(result, Apply, &render, onChange, onChangeContext, type);
    else Track(result, apply, context, onChange, onChangeContext, type);
}

/// Points Radian's own calls to Track, and nobody else's, at the hook.
static BOOL Install(void) {
    unsigned long size = 0;
    void **slots = (void **)getsectiondata((const struct mach_header_64 *)_dyld_get_image_header(0), "__DATA_CONST", "__got", &size);
    for (unsigned long i = 0; slots && i < size / sizeof(void *); i++) {
        if (slots[i] != (void *)Track) continue;
        vm_address_t page = trunc_page((vm_address_t)&slots[i]);
        if (vm_protect(mach_task_self(), page, vm_page_size, NO, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) return NO;
        slots[i] = (void *)TrackHook;
        vm_protect(mach_task_self(), page, vm_page_size, NO, VM_PROT_READ);
        return YES;
    }
    return NO;
}

static IMP sKeyDown;

static void KeyDown(NSWindow *self, SEL _cmd, NSEvent *event) {
    NSInteger step = event.keyCode == kVK_UpArrow ? -1 : event.keyCode == kVK_DownArrow ? 1 : 0;
    NSView *sidebar = RTObject(self.contentView, "sidebar");
    if (step && sidebar && [RTPage moveSelectionBy:step in:sidebar]) return;
    ((void (*)(id, SEL, NSEvent *))sKeyDown)(self, _cmd, event);
}

static IMP sLayoutCredit;

/// Radian keeps the image and the arrow at the top, for credits with long texts. Ours is short, so they look off there.
static void LayoutCredit(NSView *self, SEL _cmd) {
    ((void (*)(id, SEL))sLayoutCredit)(self, _cmd);
    NSTextField *title = RTObject(self, "title");
    if (![title isKindOfClass:NSTextField.class] || ![RTPage.creditTitles containsObject:title.stringValue]) return;
    for (NSView *view in @[ RTObject(self, "icon") ?: NSNull.null, RTObject(self, "arrow") ?: NSNull.null ]) {
        if (![view isKindOfClass:NSView.class]) continue;
        [view setFrameOrigin:NSMakePoint(NSMinX(view.frame), round((NSHeight(self.bounds) - NSHeight(view.frame)) / 2))];
    }
}

static NSWindow *SettingsWindow(void) {
    for (NSWindow *window in NSApp.windows) if (window.visible && [window isKindOfClass:RTClass(RTRadianSettingsWindow)]) return window;
    return nil;
}

static void ChooseSettings(void) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        [top.submenu update];
        for (NSMenuItem *item in top.submenu.itemArray)
            if (item.enabled && [item.keyEquivalent isEqual:@","]) return [top.submenu performActionForItemAtIndex:[top.submenu indexOfItem:item]];
    }
}

/// radianpatch asks for this after installing, so people see where the tweaks are. If Radian isn't ready in a minute,
/// because it wants an access code first, it's for the next time.
static void ShowTweaksOnce(void) {
    static NSString *const kShow = @"showTweaks";
    if (![RTDefaults() boolForKey:kShow]) return;
    __block int left = 120;
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        NSWindow *window = SettingsWindow();
        if (window) {
            [RTPage showIn:window.windowController];
            [RTDefaults() removeObjectForKey:kShow];
        } else ChooseSettings();
        if (window || !--left) [timer invalidate];
    }];
}

void RTInstallSettings(void) {
    if (!RTPage.isSupported || !Install()) return RTLog(@"Radian's settings changed, so there is no Tweaks page");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note) { ShowTweaksOnce(); }];
    sKeyDown = RTHook(RTRadianSettingsWindow, @selector(keyDown:), (IMP)KeyDown);
    sLayoutCredit = RTHook(RTRadianSettingsCredit, @selector(layout), (IMP)LayoutCredit);
}
