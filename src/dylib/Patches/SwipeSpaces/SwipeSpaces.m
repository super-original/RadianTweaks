#import "StdPatch/StdPatch.h"
#import "Patches/SwipeSpaces/SpaceDots.h"
#import "Patches/SwipeSpaces/SpaceIcon.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

// Radian has the same view of the spaces in both of its layouts, and it always listens for swipes. But it drops
// them unless the sidebar's state says that the layout is Compact. So that's what it says while a swipe is handled,
// up to where Radian starts to place the spaces: it can make the next one there, which would keep Compact's look.

static RTPatch *sPatch;
static id sState;               // says Compact, but isn't
static __weak NSView *sReader;  // Radian is adding the listener of this view
static const void *kListener = &kListener;

typedef NSEvent *(^Listener)(NSEvent *);

static void PutBack(void) {
    if (sState) RTSetBool(sState, "_compact", NO);
    sState = nil;
}

static BOOL IsCompact(NSView *spaces) { return RTBool(RTObject(spaces, "state"), "_compact"); }

/// Has to be before Radian draws the icon of another space.
static void UpdateIcon(NSView *spaces) {
    static const void *kShown = &kShown;
    if (!sPatch->on || !spaces.window || IsCompact(spaces)) return objc_setAssociatedObject(spaces, kShown, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSNumber *shown = [RTSpaces shownIn:spaces.window state:RTObject(spaces, "state")], *before = objc_getAssociatedObject(spaces, kShown);
    objc_setAssociatedObject(spaces, kShown, shown, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (before && shown && ![before isEqual:shown]) RTAnimateSpaceIcon(spaces.window);
}

static NSEvent *Listen(NSView *reader, Listener listener, NSEvent *event) {
    id state = sPatch->on && !sState && reader.window && event.window == reader.window ? RTObject(reader.superview, "state") : nil;
    if (![state isKindOfClass:RTClass(RTRadianSidebarState)] || RTBool(state, "_compact")) return listener(event);
    sState = state;
    RTSetBool(state, "_compact", YES);
    NSEvent *left = listener(event);
    PutBack();
    UpdateIcon(reader.superview);
    return left;
}

static id (*sAddMonitor)(id, SEL, NSEventMask, Listener);
static id AddMonitor(id self, SEL _cmd, NSEventMask mask, Listener listener) {
    __weak NSView *reader = sReader;
    if (!reader || mask != NSEventMaskScrollWheel) return sAddMonitor(self, _cmd, mask, listener);
    Listener ours = ^NSEvent *(NSEvent *event) {
        NSView *view = reader;
        return view ? Listen(view, listener, event) : listener(event);
    };
    objc_setAssociatedObject(reader, kListener, ours, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return sAddMonitor(self, _cmd, mask, ours);
}

static void (*sMoved)(NSView *, SEL);
static void Moved(NSView *self, SEL _cmd) {
    sReader = self;
    sMoved(self, _cmd);
    sReader = nil;
}

/// A swipe that nobody made. macOS can't make one up for a single window.
@interface RTMadeUpSwipe : NSEvent
@property (nonatomic) NSWindow *over;
@property (nonatomic) NSPoint place;
@property (nonatomic) NSEventPhase step;
@property (nonatomic) CGFloat moved;
@end
@implementation RTMadeUpSwipe
- (NSEventType)type { return NSEventTypeScrollWheel; }
- (NSWindow *)window { return self.over; }
- (NSPoint)locationInWindow { return self.place; }
- (NSEventPhase)phase { return self.step; }
- (NSEventPhase)momentumPhase { return NSEventPhaseNone; }
- (CGFloat)scrollingDeltaX { return self.moved; }
- (CGFloat)scrollingDeltaY { return 0; }
- (BOOL)hasPreciseScrollingDeltas { return YES; }
@end

/// Without a phase it's a click of a mouse wheel, which Radian takes as one space further.
static void Swipe(NSView *reader, NSEventPhase step, CGFloat moved) {
    Listener listener = objc_getAssociatedObject(reader, kListener);
    RTMadeUpSwipe *event = [RTMadeUpSwipe new];
    event.over = reader.window;
    event.place = [reader convertPoint:NSMakePoint(NSMidX(reader.bounds), NSMidY(reader.bounds)) toView:nil];
    event.step = step;
    event.moved = moved;
    if (listener) listener(event);
}

#pragma mark Dots

static const void *kDots = &kDots;
static const CGFloat kFooter = 36, kMargin = 8;

static NSView *ReaderIn(NSView *spaces) {
    for (NSView *view in spaces.subviews) if ([view isKindOfClass:RTClass(RTRadianSpaceSwipe)]) return view;
    return nil;
}

static void Pick(NSView *spaces, NSUInteger index) {
    NSView *reader = ReaderIn(spaces);
    RTSpaces *all = spaces.window ? [[RTSpaces alloc] initWithWindow:spaces.window] : nil;
    if (!all) return;
    for (NSInteger left = (NSInteger)index - all.active; left; left += left < 0 ? 1 : -1) Swipe(reader, NSEventPhaseNone, left < 0 ? 1 : -1);
}

static NSArray<NSView *> *ListsIn(NSView *spaces) {
    NSMutableArray *lists = [NSMutableArray array];
    for (NSView *pages in spaces.subviews) for (NSView *list in pages.subviews) if ([list isKindOfClass:RTClass(RTRadianTabList)]) [lists addObject:list];
    return lists;
}

/// Tabs fade out behind the dots, like in Compact. Radian does that by itself when it's asked to, but only draws it
/// again when the tabs scroll, so it's told they did.
static void Fade(NSView *list, BOOL fades) {
    if (RTBool(list, "fadesBottom") == fades) return;
    RTSetBool(list, "fadesBottom", fades);
    NSView *clip = [RTObject(list, "scrollView") contentView];
    if (clip) [NSNotificationCenter.defaultCenter postNotificationName:NSViewBoundsDidChangeNotification object:clip];
}

static BOOL ShouldFade(NSView *spaces) { return sPatch->on && objc_getAssociatedObject(spaces, kDots) && !IsCompact(spaces); }

static void ShowDots(NSView *spaces) {
    RTSpaceDots *dots = objc_getAssociatedObject(spaces, kDots);
    RTSpaces *all = sPatch->on && spaces.window && !IsCompact(spaces) ? [[RTSpaces alloc] initWithWindow:spaces.window] : nil;
    BOOL shows = all.names.count > 1;
    if (shows && !dots) {
        // Beside the spaces, not in them: Media Controls makes those shorter, and the dots stay below it.
        NSView *column = spaces.superview;
        dots = [[RTSpaceDots alloc] initWithFrame:NSMakeRect((NSWidth(column.bounds) - 120) / 2, NSHeight(column.bounds) - kFooter - kMargin, 120, kFooter)];
        dots.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin;
        __weak NSView *weak = spaces;
        dots.pick = ^(NSUInteger index) { Pick(weak, index); };
        objc_setAssociatedObject(spaces, kDots, dots, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [column addSubview:dots positioned:NSWindowAbove relativeTo:spaces];
        column.needsLayout = YES;
    } else if (!shows && dots) {
        // Compact's own fade in at the same time.
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.15;
            dots.animator.alphaValue = 0;
        } completionHandler:^{
            dots.superview.needsLayout = YES;
            [dots removeFromSuperview];
        }];
        objc_setAssociatedObject(spaces, kDots, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (shows) [dots showNames:all.names active:all.active];
    if (IsCompact(spaces) || (!shows && !dots)) return;
    for (NSView *list in ListsIn(spaces)) Fade(list, shows);
}

/// Radian places the spaces on every frame while they move, and whenever they change.
static void Placed(NSView *spaces) {
    static const void *kWaiting = &kWaiting;
    if (objc_getAssociatedObject(spaces, kWaiting)) return;
    UpdateIcon(spaces);
    objc_setAssociatedObject(spaces, kWaiting, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak NSView *weak = spaces;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSView *view = weak;
        if (!view) return;
        objc_setAssociatedObject(view, kWaiting, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ShowDots(view);
    });
}

#pragma mark Hooks

static BOOL sLayingOut;
static void (*sLayout)(NSView *, SEL);
static void Layout(NSView *self, SEL _cmd) {
    UpdateIcon(self);
    BOOL before = sLayingOut;
    sLayingOut = YES;
    sLayout(self, _cmd);
    sLayingOut = before;
    if (ShouldFade(self)) for (NSView *list in ListsIn(self)) Fade(list, YES);
}

static NSRect (*sBounds)(NSView *, SEL);
static NSRect Bounds(NSView *self, SEL _cmd) {
    if (RT_CALLED_BY_RADIAN) {
        PutBack();
        Placed(self);
        // Radian turns the fade off just before this. Layout always comes before drawing, so nobody sees it.
        if (!sLayingOut && ShouldFade(self)) for (NSView *list in ListsIn(self)) if (!RTBool(list, "fadesBottom")) self.needsLayout = YES;
    }
    return sBounds(self, _cmd);
}

/// Radian only knows about its own views in the sidebar. Some of those can be on top, like the address bar's suggestions.
static NSView *(*sHitTest)(NSView *, SEL, NSPoint);
static NSView *HitTest(NSView *column, SEL _cmd, NSPoint point) {
    NSView *hit = sHitTest(column, _cmd, point), *spaces = RTObject(column, "list");
    RTSpaceDots *dots = spaces ? objc_getAssociatedObject(spaces, kDots) : nil;
    NSView *dot = [dots hitTest:[column convertPoint:point fromView:column.superview]];
    return dot && (!hit || hit == column || [hit isDescendantOf:spaces] || [hit isDescendantOf:RTObject(column, "footer")]) ? dot : hit;
}

/// The dots come and go together with Compact's buttons, before Media Controls looks what's at the bottom.
static void (*sLayoutColumn)(NSView *, SEL);
static void LayoutColumn(NSView *column, SEL _cmd) {
    NSView *spaces = RTObject(column, "list");
    if (spaces && IsCompact(spaces) == (objc_getAssociatedObject(spaces, kDots) != nil)) ShowDots(spaces);
    sLayoutColumn(column, _cmd);
}

static BOOL Available(void) {
    return class_getInstanceVariable(RTClass(RTRadianSidebarState), "_compact") && class_getInstanceVariable(RTClass(RTRadianSpaces), "state")
        && class_getInstanceVariable(RTClass(RTRadianSpaces), "position") && class_getInstanceVariable(RTClass(RTRadianTabList), "fadesBottom");
}

static void Install(RTPatch *patch) {
    sPatch = patch;
    Method add = class_getClassMethod(NSEvent.class, @selector(addLocalMonitorForEventsMatchingMask:handler:));
    sAddMonitor = (void *)method_setImplementation(add, (IMP)AddMonitor);
    sBounds = (void *)RTHook(RTRadianSpaces, @selector(bounds), (IMP)Bounds);
    sLayoutColumn = (void *)RTHook(RTRadianSidebar, @selector(layout), (IMP)LayoutColumn);
    sHitTest = (void *)RTHook(RTRadianSidebar, @selector(hitTest:), (IMP)HitTest);
    sLayout = (void *)RTHook(RTRadianSpaces, @selector(layout), (IMP)Layout);
    sMoved = (void *)RTHook(RTRadianSpaceSwipe, @selector(viewDidMoveToWindow), (IMP)Moved);
    // Radian replaces the listener when the view moves, so windows that are already open get ours like this.
    if (sMoved) for (NSView *reader in RTViews(RTRadianSpaceSwipe)) Moved(reader, @selector(viewDidMoveToWindow));
}

static void Apply(RTPatch *patch) { for (NSView *spaces in RTViews(RTRadianSpaces)) ShowDots(spaces); }

#pragma mark Test

/// How far along the spaces the sidebar is: 0.5 is halfway from the first to the second.
static double Position(NSView *spaces) {
    Ivar position = class_getInstanceVariable(object_getClass(spaces), "position");
    return *(double *)((char *)(__bridge void *)spaces + ivar_getOffset(position));
}

/// Takes away what's on top of the sidebar, like the command bar, which Radian doesn't swipe through.
static NSArray<NSView *> *Uncover(NSView *reader) {
    NSMutableArray *covers = [NSMutableArray array];
    NSView *content = reader.window.contentView, *top;
    NSPoint middle = [content.superview convertPoint:NSMakePoint(NSMidX(reader.bounds), NSMidY(reader.bounds)) fromView:reader];
    while ((top = [content hitTest:middle]) && top != content && ![top isDescendantOf:reader.superview]) {
        top.hidden = YES;
        [covers addObject:top];
    }
    return covers;
}

static NSString *Verify(RTPatch *patch) {
    for (NSView *spaces in sPatch ? RTViews(RTRadianSpaces) : @[]) if (objc_getAssociatedObject(spaces, kDots) && (!patch->on || IsCompact(spaces))) return @"the dots are still there";
    for (NSView *reader in RTViews(RTRadianSpaceSwipe)) {
        NSView *spaces = reader.superview;
        id state = RTObject(spaces, "state");
        if (!sPatch || !state || RTBool(state, "_compact") || reader.hiddenOrHasHiddenAncestor || NSIsEmptyRect(reader.visibleRect)) continue;
        NSArray<NSView *> *covers = Uncover(reader);
        double before = Position(spaces);
        Swipe(reader, NSEventPhaseBegan, 0);
        Swipe(reader, NSEventPhaseChanged, -40);
        BOOL moved = Position(spaces) != before;
        Swipe(reader, NSEventPhaseCancelled, 0);
        for (NSView *cover in covers) cover.hidden = NO;
        if (moved != patch->on) return moved ? @"swiping still moves the spaces" : @"swiping doesn’t move the spaces";
        // One window is enough. Radian keeps a window that closes while its spaces still move in memory.
        return RTBool(state, "_compact") ? @"the sidebar was left in Compact" : nil;
    }
    return nil;
}

RT_PATCH(SwipeSpaces) {
    .key = @"swipeSpaces",
    .order = 50,
    .title = @"Swipe Between Spaces",
    .detail = @"Compact mode already has this.",
    .section = @"Tabs & Gestures",
    .color = RTColorIndigo,
    .glyph = @"<rect x='14' y='9' width='16' height='17' rx='3.5'/><path opacity='0.55' d='M8 12V23M36 12V23'/>"
              "<path d='M12 33H32M15.5 29.5L12 33L15.5 36.5M28.5 29.5L32 33L28.5 36.5'/>",
    .classes = RTClasses(RTRadianSidebar, RTRadianSpaces, RTRadianSpaceSwipe, RTRadianSidebarState, RTRadianTabList),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
