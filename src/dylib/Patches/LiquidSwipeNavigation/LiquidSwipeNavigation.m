#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static RTPatch *sPatch;

// Leave haptics to Radian. It sends immediate feedback on threshold changes
// while fingers are still on the trackpad, independent of animation frames.
// Radian sets the indicator's frame after updating its presentation, even for the last
// sample of a cancelled swipe. Leave that entire sequence running behind our mask.
static void (*sFrame)(NSView *, SEL, NSRect);
static void Frame(NSView *view, SEL cmd, NSRect frame) {
    sFrame(view, cmd, frame);
    if (sPatch->on) [RTLiquidSwipe update:view];
}

static void (*sHidden)(NSView *, SEL, BOOL);
static void Hidden(NSView *view, SEL cmd, BOOL hidden) {
    sHidden(view, cmd, hidden);
    if (hidden && sPatch->on) [RTLiquidSwipe restore:view];
}

static void (*sMoved)(NSView *, SEL);
static void Moved(NSView *view, SEL cmd) {
    sMoved(view, cmd);
    if (!view.window && sPatch->on) [RTLiquidSwipe restore:view];
}

static BOOL Available(void) {
    return class_getInstanceVariable(RTClass(RTRadianNotices), "swipeState") != NULL;
}

static void Install(RTPatch *patch) {
    sPatch = patch;
    sFrame = (void *)RTHook(RTRadianHistorySwipe, @selector(setFrame:), (IMP)Frame);
    sHidden = (void *)RTHook(RTRadianHistorySwipe, @selector(setHidden:), (IMP)Hidden);
    sMoved = (void *)RTHook(RTRadianHistorySwipe, @selector(viewDidMoveToWindow), (IMP)Moved);
}

static void Apply(RTPatch *patch) {
    for (NSView *view in RTViews(RTRadianHistorySwipe)) {
        if (patch->on) [RTLiquidSwipe update:view];
        else [RTLiquidSwipe restore:view];
    }
}

static NSString *Verify(RTPatch *patch) {
    for (NSView *view in RTViews(RTRadianHistorySwipe)) {
        if (![view.superview isKindOfClass:RTClass(RTRadianNotices)]) return @"the history indicator moved";
        if (![RTLiquidSwipe verify:view enabled:patch->on]) return @"the history indicator didn’t return to its original state";
    }
    return nil;
}

RT_PATCH(LiquidSwipeNavigation) {
    .key = @"liquidSwipeNavigation",
    .order = 55,
    .title = @"Liquid Swipe Navigation",
    .detail = @"As you swipe back or forward, the page edge stretches into a Liquid Glass bubble around the arrow.",
    .section = @"Tabs & Gestures",
    .color = RTColorIndigo,
    .glyph = @"<path d='M9 7.5C9 14 14.5 14 19 12A11 11 0 1 1 19 32C14.5 30 9 30 9 36.5'/><path d='M25.5 17L20.5 22L25.5 27'/>",
    .classes = RTClasses(RTRadianHistorySwipe, RTRadianNotices, RTRadianPane, RTRadianPaneBorder, RTRadianFrame, RTRadianMaterial),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
