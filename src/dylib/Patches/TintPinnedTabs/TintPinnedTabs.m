#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static void Watch(RTPatch *patch, const char *name, SEL selector) {
    __block void (*original)(id, SEL);
    original = (void *)RTHook(name, selector, imp_implementationWithBlock(^(NSView *view) {
        original(view, selector);
        if (!patch->on) return;
        NSView *list = view;
        while (list && ![list isKindOfClass:RTClass(RTRadianTabList)]) list = list.superview;
        if (!list) return;
        if ([view isKindOfClass:RTClass(RTRadianTabRow)]) [RTPinnedTint updateWithTab:view in:list];
        [RTPinnedTint update:list];
    }));
}

static void Install(RTPatch *patch) {
    Watch(patch, RTRadianTabList, @selector(layout));
    Watch(patch, RTRadianTabList, @selector(viewDidMoveToWindow));
    Watch(patch, RTRadianTabList, @selector(viewDidChangeEffectiveAppearance));
    Watch(patch, RTRadianTabRow, @selector(layout));
}

static void Apply(RTPatch *patch) {
    [RTPinnedTint setOn:patch->on];
    for (NSView *list in RTViews(RTRadianTabList)) [RTPinnedTint update:list];
}

static BOOL Available(void) { return class_getInstanceVariable(RTClass(RTRadianTabList), "tiles") && class_getInstanceVariable(RTClass(RTRadianTabRow), "isSelected"); }

RT_PATCH(TintPinnedTabs) {
    .key = @"tintPinnedTabs",
    .order = 66,
    .title = @"Tint Pinned Tabs",
    .section = @"Tabs & Gestures",
    .color = RTColorIndigo,
    .glyph = @"<rect x='8' y='8' width='28' height='28' rx='8'/><path fill='white' stroke='none' d='M22 14C25.5 18 27.5 20.5 27.5 23.5A5.5 5.5 0 0 1 16.5 23.5C16.5 20.5 18.5 18 22 14Z'/>",
    .classes = RTClasses(RTRadianTabList, RTRadianTabRow),
    .available = Available,
    .install = Install,
    .apply = Apply,
};
