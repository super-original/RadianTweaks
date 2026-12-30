// A window's view reads its preferences through a function it keeps, and one of them is whether it has the bar of
// Saved Tabs. While the view asks, it gets that function's answer without the bar. Radian then moves the page up
// itself, as it does when its own preference changes, and that preference stays as it is.
#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

@interface NSObject (RTShell)
- (void)defaultsChanged;
@end

#define SWIFT __attribute__((swiftcall))
#define CONTEXT __attribute__((swift_context))

// Swift returns this much in registers, each with the same bytes as in memory.
typedef struct { uint64_t words[4]; } Preferences;
typedef SWIFT Preferences (*Read)(CONTEXT void *context);

// The views that are asking. It can be more than one: Radian can save a preference meanwhile, which makes them all ask again.
typedef struct Asking { void *context; Read read; struct Asking *before; } Asking;
static Asking *sAsking;

static SWIFT Preferences ReadWithoutBar(CONTEXT void *context) {
    Asking *asking = sAsking;
    while (asking->context != context) asking = asking->before;
    Preferences preferences = asking->read(context);
    ((uint8_t *)&preferences)[RTShellPreferences.savedTabsBar] = NO;
    return preferences;
}

static BOOL Available(void) {
    return RTShellPreferences.savedTabsBar >= 0 && class_getInstanceMethod(RTClass(RTRadianShell), @selector(defaultsChanged));
}

static void Install(RTPatch *patch) {
    ptrdiff_t place = ivar_getOffset(class_getInstanceVariable(RTClass(RTRadianShell), "readPreferences"));
    __block void (*changed)(id, SEL);
    changed = (void *)RTHook(RTRadianShell, @selector(defaultsChanged), imp_implementationWithBlock(^(NSView *shell) {
        struct { Read read; void *context; } *function = (void *)((char *)(__bridge void *)shell + place);
        if (!patch->on || function->read == ReadWithoutBar) return changed(shell, @selector(defaultsChanged));
        Asking asking = { function->context, function->read, sAsking };
        sAsking = &asking;
        function->read = ReadWithoutBar;
        changed(shell, @selector(defaultsChanged));
        function->read = asking.read;
        sAsking = asking.before;
    }));
    // A new window has already read them by itself. Without the animation, it opens without the bar.
    __block void (*moved)(id, SEL);
    moved = (void *)RTHook(RTRadianShell, @selector(viewDidMoveToWindow), imp_implementationWithBlock(^(NSView *shell) {
        moved(shell, @selector(viewDidMoveToWindow));
        if (!patch->on || !shell.window) return;
        BOOL still = RTBool(shell, "reducesMotion");
        RTSetBool(shell, "reducesMotion", YES);
        [shell defaultsChanged];
        RTSetBool(shell, "reducesMotion", still);
    }));
}

static void Apply(RTPatch *patch) {
    for (NSView *shell in RTViews(RTRadianShell)) [shell defaultsChanged];
}

/// When it's off, there can still be no bar: in Compact, with the sidebar, or without Saved Tabs.
static NSString *Verify(RTPatch *patch) {
    for (NSView *bar in RTViews(RTRadianSavedTabsBar)) if (patch->on && !bar.hiddenOrHasHiddenAncestor && NSHeight(bar.bounds) > 0) return @"the Saved Tabs bar is showing";
    return nil;
}

RT_PATCH(HideSavedTabsBar) {
    .key = @"hideSavedTabsBar",
    .order = 17,
    .title = @"Hide Saved Tabs Bar",
    .detail = @"For when the sidebar is hidden in Simple mode with the Command Bar on.",
    .section = @"Sidebar",
    .color = RTColorBlue,
    .glyph = @"<path clip-path='url(#slash)' opacity='0.6' fill='white' d='M15.5 10H28.5C30 10 31 11 31 12.5V33.5L22 27L13 33.5V12.5C13 11 14 10 15.5 10Z'/><path d='M9.5 9.5L34.5 34.5'/>",
    .classes = RTClasses(RTRadianShell, RTRadianSavedTabsBar),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
