#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static void Watch(const char *name, SEL selector, void (^after)(id object)) {
    __block void (*original)(id, SEL);
    original = (void *)RTHook(name, selector, imp_implementationWithBlock(^(id object) {
        original(object, selector);
        after(object);
    }));
}

static void Install(RTPatch *patch) {
    Watch(RTRadianTabRow, @selector(layout), ^(NSView *row) { if (patch->on) [RTClosedDim update:row]; });
    Watch(RTRadianTabList, @selector(layout), ^(NSView *list) { if (patch->on) [RTClosedDim updateList:list]; });
    // A saved tab gets a new row when it opens or closes. Its page can take five more seconds to close.
    Watch(RTRadianTabRow, @selector(viewDidMoveToWindow), ^(NSView *row) {
        if (!patch->on) return;
        [RTClosedDim update:row];
        [RTClosedDim tabsChanged];
    });
    // A pinned tab keeps its row, and tabs in closed folders have none.
    Watch(RTRadianBridgeSession, @selector(createBrowser), ^(id page) { if (patch->on) [RTClosedDim tabsChanged]; });
    Watch(RTRadianSession, @selector(sessionDidClose), ^(id page) { if (patch->on) [RTClosedDim tabsChanged]; });
}

static void Apply(RTPatch *patch) {
    [RTClosedDim setOn:patch->on];
    for (NSView *row in RTViews(RTRadianTabRow)) [RTClosedDim update:row];
    // Folders, and what changes later, are found through the lists. Open ones may not be laid out again for a while.
    if (patch->on) for (NSView *list in RTViews(RTRadianTabList)) [RTClosedDim updateList:list];
}

static NSString *Verify(RTPatch *patch) { return [RTClosedDim problem:patch->on]; }

static BOOL Available(void) {
    Class row = RTClass(RTRadianTabRow);
    return [RTClass(RTRadianBridgeSession) instancesRespondToSelector:@selector(createBrowser)] && [RTClass(RTRadianSession) instancesRespondToSelector:@selector(sessionDidClose)]
        && class_getInstanceVariable(RTClass(RTRadianTabList), "tiles") && class_getInstanceVariable(row, "tab") && class_getInstanceVariable(row, "saved") && class_getInstanceVariable(row, "content");
}

RT_PATCH(DimClosedTabs) {
    .key = @"dimClosedTabs",
    .order = 67,
    .title = @"Dim Closed Tabs",
    .detail = @"Pinned and saved tabs fade while they’re closed, and so do folders with every tab in them closed.",
    .section = @"Tabs & Gestures",
    .color = RTColorIndigo,
    .glyph = @"<rect x='8' y='8' width='28' height='28' rx='8' opacity='0.55'/><path d='M26.5 15A7.5 7.5 0 1 0 29 25.5 6 6 0 0 1 26.5 15Z'/>",
    .classes = RTClasses(RTRadianTabList, RTRadianTabRow, RTRadianSession, RTRadianBridgeSession),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};