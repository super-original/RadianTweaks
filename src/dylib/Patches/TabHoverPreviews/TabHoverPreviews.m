#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static void Install(RTPatch *patch) {
    __block void (*update)(NSView *, SEL, NSSize);
    update = (void *)RTHook(RTRadianTabRow, @selector(setFrameSize:), imp_implementationWithBlock(^(NSView *row, NSSize size) {
        update(row, @selector(setFrameSize:), size);
        if (patch->on) [RTTabPreviews track:row enabled:row.window != nil];
    }));
    __block void (*moved)(NSView *, SEL);
    moved = (void *)RTHook(RTRadianTabRow, @selector(viewDidMoveToWindow), imp_implementationWithBlock(^(NSView *row) {
        moved(row, @selector(viewDidMoveToWindow));
        [RTTabPreviews track:row enabled:patch->on && row.window];
    }));
}

static void Apply(RTPatch *patch) {
    [RTTabPreviews dismiss];
    for (NSView *row in RTViews(RTRadianTabRow)) [RTTabPreviews track:row enabled:patch->on];
}

static NSString *Verify(RTPatch *patch) {
    for (NSView *row in RTViews(RTRadianTabRow)) {
        if (!NSIsEmptyRect(row.bounds) && [RTTabPreviews tracking:row] != patch->on) return @"the tab’s tracking area didn’t follow the switch";
    }
    return nil;
}

static BOOL Available(void) { return class_getInstanceVariable(RTClass(RTRadianTabRow), "tab") != NULL; }

RT_PATCH(TabHoverPreviews) {
    .key = @"tabHoverPreviews",
    .order = 60,
    .title = @"Tab Hover Previews",
    .detail = @"Sleeping tabs stay asleep, and details that aren’t available are left out.",
    .section = @"Tabs & Gestures",
    .color = RTColorIndigo,
    .glyph = @"<rect x='8' y='9' width='28' height='26' rx='6'/><path d='M8 25H36M14 30H22'/>",
    .classes = RTClasses(RTRadianTabRow),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};

static void Changed(RTPatch *patch) { [RTTabPreviews dismiss]; }

#define DETAIL(name, preference, position, label) \
    RT_PATCH(name) { .key = @preference, .partOf = @"tabHoverPreviews", .order = position, .section = @"Tabs & Gestures", \
                     .title = @label, .onByDefault = YES, .apply = Changed }

DETAIL(PreviewThumbnail, "previewThumbnail", 61, "Page Thumbnail");
DETAIL(PreviewTitle, "previewTitle", 62, "Tab Title");
DETAIL(PreviewURL, "previewURL", 63, "Web Address");
DETAIL(PreviewMemory, "previewMemory", 64, "Estimated Memory");
