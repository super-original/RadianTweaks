#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <mach-o/getsect.h>

NSData *RTIconData(void) {
    Dl_info here;
    if (!dladdr((void *)RTIconData, &here)) return NSData.data;
    unsigned long size = 0;
    const uint8_t *bytes = getsectiondata(here.dli_fbase, "__TEXT", "__doo_icons", &size);
    return bytes ? [NSData dataWithBytes:bytes length:size] : NSData.data;
}

static NSString *Verify(RTPatch *patch) {
    return RTViews(RTRadianTabList).count ? nil : @"The sidebar tab list was not found.";
}


static void Watch(RTPatch *patch, const char *name, SEL selector) {
    Class rowClass = RTClass(RTRadianTabRow);
    Class listClass = RTClass(RTRadianTabList);
    __block void (*original)(id, SEL);
    original = (void *)RTHook(name, selector, imp_implementationWithBlock(^(NSView *view) {
        original(view, selector);
        if (!patch->on) return;
        NSView *list = view;
        while (list && ![list isKindOfClass:listClass]) list = list.superview;
        if (list) [RTIconPicker invalidateList:list];
        else if ([view isKindOfClass:rowClass]) [RTIconPicker detachedRowChanged:view];
    }));
}

static void Install(RTPatch *patch) {
    __block void (*moveEditor)(id, SEL);
    moveEditor = (void *)RTHook("SavedFolderEditorView", @selector(viewDidMoveToWindow),
        imp_implementationWithBlock(^(NSView *view) {
            moveEditor(view, @selector(viewDidMoveToWindow));
            if (patch->on) [RTIconPicker editorMoved:view];
        }));
    Watch(patch, RTRadianTabList, @selector(layout));
    Watch(patch, RTRadianTabList, @selector(viewDidMoveToWindow));
    Watch(patch, RTRadianTabList, @selector(viewDidChangeEffectiveAppearance));
    Watch(patch, RTRadianTabRow, @selector(layout));
    Watch(patch, RTRadianTabRow, @selector(viewDidMoveToSuperview));
    Watch(patch, RTRadianTabRow, @selector(viewDidUnhide));
    // The preview window can redraw without another layout pass.
    __block void (*drawRow)(id, SEL);
    drawRow = (void *)RTHook(RTRadianTabRow, @selector(viewWillDraw),
        imp_implementationWithBlock(^(NSView *row) {
            drawRow(row, @selector(viewWillDraw));
            if (patch->on) [RTIconPicker detachedRowChanged:row];
        }));
    Watch(patch, RTRadianFolderRow, @selector(layout));
    RTIconPicker.refreshLists = ^{
        for (NSView *list in RTViews(RTRadianTabList)) [RTIconPicker invalidateList:list];
    };
}

static void Apply(RTPatch *patch) {
    [RTIconPicker setActive:patch->on];
    if (patch->on) RTIconPicker.refreshLists();
}
RT_PATCH(IconPicker) {
 .key = @"dooPicker", .order = 65, .title = @"Icon Picker", .section = @"Tabs & Gestures",
 .detail = @"Right-click a tab and choose Change Icon, or Option-click a tab or folder.",
 .color = RTColorIndigo, .glyph = @"<path d='M22 8.5L28 18.5H16Z'/><rect x='9' y='24.5' width='10.5' height='10.5' rx='2.5'/><circle cx='30' cy='29.75' r='5.25'/>",
 .classes = RTClasses(RTRadianTabList, RTRadianTabRow, RTRadianFolderRow),
 .install = Install, .apply = Apply, .verify = Verify,
};
