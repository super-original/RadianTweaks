#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static void Watch(RTPatch *patch, const char *viewClass) {
    for (NSString *name in @[@"layout", @"viewDidMoveToWindow", @"viewDidChangeEffectiveAppearance", @"viewDidChangeBackingProperties"]) {
        SEL selector = NSSelectorFromString(name);
        __block void (*original)(id, SEL);
        original = (void *)RTHook(viewClass, selector, imp_implementationWithBlock(^(NSView *view) {
            original(view, selector);
            if (!patch->on) return;
            if ([view isKindOfClass:RTClass(RTRadianGlassInk)])
                [RTBrowserTheme updateInk:view];
            else if ([view isKindOfClass:RTClass(RTRadianTabList)] || [view isKindOfClass:RTClass(RTRadianFieldInput)])
                [RTBrowserTheme updateSurfaces:view];
            else [RTBrowserTheme update:view];
        }));
    }
}

static void Install(RTPatch *patch) {
    Watch(patch, RTRadianFrame);
    Watch(patch, RTRadianTabList);
    if (RTClass(RTRadianFieldInput)) Watch(patch, RTRadianFieldInput);
    if (RTClass(RTRadianGlassInk)) Watch(patch, RTRadianGlassInk);
    // Radian builds its menu inside rightMouseDown:, bypassing menuForEvent:.
    __block void (*rightClick)(id, SEL, NSEvent *);
    rightClick = (void *)RTHook(RTRadianTabListContent, @selector(rightMouseDown:), imp_implementationWithBlock(^(NSView *list, NSEvent *event) {
        if (!patch->on) return rightClick(list, @selector(rightMouseDown:), event);
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        __block BOOL added = NO;
        id observer = [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (added) return;
            added = YES;
            [RTBrowserTheme extend:note.object from:list];
        }];
        @try { rightClick(list, @selector(rightMouseDown:), event); }
        @finally { [center removeObserver:observer]; }
    }));
    __block void (*spacesLayout)(id, SEL);
    spacesLayout = (void *)RTHook(RTRadianSpaces, @selector(layout), imp_implementationWithBlock(^(NSView *spaces) {
        spacesLayout(spaces, @selector(layout));
        if (patch->on && spaces.window) [RTBrowserTheme refresh:spaces.window];
    }));
    // The first shell layout can install a new material mask after its child laid out.
    __block void (*layout)(id, SEL);
    layout = (void *)RTHook(RTRadianShell, @selector(layout), imp_implementationWithBlock(^(NSView *shell) {
        layout(shell, @selector(layout));
        if (!patch->on) return;
        for (NSView *view in shell.subviews)
            if ([view isKindOfClass:RTClass(RTRadianFrame)]) [RTBrowserTheme update:view];
    }));
    if (RTClass(RTRadianToolbarSurface)) Watch(patch, RTRadianToolbarSurface);
}

static void Apply(RTPatch *patch) { [RTBrowserTheme enable:patch->on]; }

static NSString *Verify(RTPatch *patch) {
    for (NSView *view in RTViews(RTRadianFrame)) {
        if (view.window && [view.superview isKindOfClass:RTClass(RTRadianShell)] && [RTBrowserTheme applied:view] != patch->on) return @"Unexpected browser theme";
    }
    return nil;
}

RT_PATCH(BrowserTheme) {
    .key = @"browserTheme", .title = @"Browser Theme", .section = @"Sidebar", .order = 30,
    .color = RTColorBlue,
    .glyph = @"<path d='M22 7a15 15 0 1 0 0 30c7 0-3-10 6-10h3c10 0 6-20-9-20Z'/><path opacity='0.6' stroke-width='4' d='M14 23h.1M17 16h.1M24 14h.1M30 19h.1'/>",
    .classes = RTClasses(RTRadianFrame, RTRadianShell, RTRadianSpaces, RTRadianSidebar, RTRadianTabListContent, RTRadianTabList), .install = Install, .apply = Apply, .verify = Verify,
};
