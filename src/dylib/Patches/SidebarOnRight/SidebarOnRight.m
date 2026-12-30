#import "StdPatch/StdPatch.h"
#import <objc/runtime.h>

// Radian always has the sidebar on the left, and places everything in a window itself. It still does with this on: it
// sets and reads the places it would use, and only the views end up somewhere else. The sidebar and its edges are
// mirrored, and the page and what's on it move along to the other side.

static BOOL sOn;
static const CGFloat kSlide = 110;     // Radian moves the window buttons a little further than this to hide them
static const void *kPlace = &kPlace;  // where Radian thinks a view is

/// Not the small one that Radian draws in Settings.
static BOOL IsShell(NSView *view) { return [view isKindOfClass:RTClass(RTRadianShell)] && view.window.contentView == view; }

static NSRect PlaceOf(NSView *view) {
    NSValue *place = objc_getAssociatedObject(view, kPlace);
    return place ? place.rectValue : view.frame;
}

static void SetPlace(NSView *view, NSRect place) { objc_setAssociatedObject(view, kPlace, @(place), OBJC_ASSOCIATION_RETAIN_NONATOMIC); }

/// Where Radian thinks the page is. It can be in several parts, like next to developer tools.
static BOOL FindPage(NSView *shell, CGFloat *left, CGFloat *right) {
    *left = CGFLOAT_MAX, *right = -CGFLOAT_MAX;
    for (NSView *view in shell.subviews) {
        if (view.hidden || !([view isKindOfClass:RTClass(RTRadianPane)] || [view isKindOfClass:RTClass(RTRadianSplitPane)])) continue;
        NSRect place = PlaceOf(view);
        if (NSIsEmptyRect(place)) continue;
        *left = MIN(*left, NSMinX(place)), *right = MAX(*right, NSMaxX(place));
    }
    return *left < *right;
}

/// How far the page is from there.
static CGFloat Shift(NSView *shell) {
    CGFloat left, right;
    return FindPage(shell, &left, &right) ? NSWidth(shell.bounds) - left - right : 0;
}

static BOOL IsMirrored(NSView *shell, NSView *view) {
    return view == RTObject(shell, "sidebarContainer") || view == RTObject(shell, "resizeHandle") || view == RTObject(shell, "peekRegion") || view == RTObject(shell, "material");
}

/// What Radian places in the shell itself and has to move. The rest fills the window, or is right where it is.
static BOOL Moves(NSView *shell, NSView *view) {
    static const char *const names[] = { RTRadianPane, RTRadianSplitPane, RTRadianSplitJoint, RTRadianSplitDivider, RTRadianPaneBorder, RTRadianToolbarClip, RTRadianRecessOverlay, RTRadianRecessTopEdge };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) if ([view isKindOfClass:RTClass(names[i])]) return YES;
    return IsMirrored(shell, view);
}

static BOOL IsCompact(NSView *shell) { return RTBool(RTObject(shell, "sidebarState"), "_compact"); }

/// Outside of Compact the window's buttons and the one for the sidebar stay on the left, where the page is now. This is
/// where they end.
static CGFloat ButtonsEnd(NSView *shell) {
    NSView *button = RTObject(shell, "sidebarButton");
    if (IsCompact(shell) || Shift(shell) >= 0) return 0;
    if (button && !button.hidden && !NSIsEmptyRect(button.frame)) return NSMaxX(button.frame) + 8;
    return shell.window.styleMask & NSWindowStyleMaskFullScreen ? 0 : 86;
}

/// Where the first button at the start of the toolbar is in there. NO if there's none.
static BOOL FindFirst(NSView *leading, CGFloat *first) {
    *first = CGFLOAT_MAX;
    for (NSView *view in leading.subviews) if (!view.hidden && !NSIsEmptyRect(view.frame)) *first = MIN(*first, NSMinX(view.frame));
    return *first < CGFLOAT_MAX;
}

/// How much the start of the toolbar has to move for them. What it's in is as wide as the window with bezels, and only
/// as wide as the page without.
static CGFloat Room(NSView *shell, NSView *toolbar, NSView *leading) {
    CGFloat first;
    return FindFirst(leading, &first) ? MAX(0, ButtonsEnd(shell) - [toolbar convertPoint:PlaceOf(leading).origin toView:shell].x - first) : 0;
}

static NSView *ShellAround(NSView *view) {
    while (view && ![view isKindOfClass:RTClass(RTRadianShell)]) view = view.superview;
    return IsShell(view) ? view : nil;
}

/// The address is in the middle of the page's toolbar, and mustn't end up under those buttons.
static void PlaceAddress(NSView *toolbar, NSView *leading) {
    NSView *address = RTObject(toolbar, "omnibox"), *trailing = RTObject(toolbar, "trailingGroup");
    CALayer *text = RTObject(address, "domain");
    if (![address isKindOfClass:RTClass(RTRadianAddress)] || ![text isKindOfClass:CALayer.class]) return;
    NSRect place = PlaceOf(address), frame = place;
    if (NSMinX(leading.frame) != NSMinX(PlaceOf(leading)) && NSWidth(text.bounds)) {
        NSRect shown = [toolbar convertRect:[text convertRect:text.bounds toLayer:address.layer] fromView:address];
        shown.origin.x -= NSMinX(address.frame) - NSMinX(place);
        CGFloat start = 0, end = NSWidth(toolbar.bounds);
        for (NSView *view in leading.subviews) if (!view.hidden) start = MAX(start, NSMinX(leading.frame) + NSMaxX(view.frame) + 8);
        for (NSView *view in trailing.subviews) if (!view.hidden && NSWidth(view.frame)) end = MIN(end, NSMinX([toolbar convertRect:view.bounds fromView:view]) - 8);
        frame.origin.x += MAX(0, MIN(start - NSMinX(shown), end - NSMaxX(shown)));
    }
    if (!objc_getAssociatedObject(address, kPlace)) SetPlace(address, place);
    if (!NSEqualRects(address.frame, frame)) address.frame = frame;
}

/// The bars of the other pages in Split View.
static void ForBars(NSView *shell, void (^use)(NSView *bar)) {
    static const void *kBar = &kBar;
    for (NSView *split in shell.subviews) {
        if (![split isKindOfClass:RTClass(RTRadianSplitPane)]) continue;
        NSView *bar = objc_getAssociatedObject(split, kBar);
        if (!bar) {
            NSMutableArray<NSView *> *views = [split.subviews mutableCopy];
            while (views.count && !bar) {
                NSView *view = views.firstObject;
                [views removeObjectAtIndex:0];
                if ([view isKindOfClass:RTClass(RTRadianSplitBar)]) bar = view;
                else if (![view isKindOfClass:RTClass(RTRadianPage)]) [views addObjectsFromArray:view.subviews];
            }
            if (bar) objc_setAssociatedObject(split, kBar, bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (bar) use(bar);
    }
}

static const void *kAppearance = &kAppearance;  // the one Radian gave the sidebar's button
static const void *kFilter = &kFilter;          // and how it draws the window's dots

static NSView *TitleBar(NSView *shell) {
    NSView *bar = [shell.window standardWindowButton:NSWindowCloseButton].superview;
    return bar.window == shell.window && !(shell.window.styleMask & NSWindowStyleMaskFullScreen) ? bar : nil;
}

/// In Split View every page has its own buttons, and Radian covers the window's with dots that only make a dark
/// sidebar lighter, or a light one darker. The dots of a page do the same on its bar. nil is how Radian draws them.
static void ColorDots(NSView *shell, NSAppearance *appearance) {
    BOOL dark = [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqual:NSAppearanceNameDarkAqua];
    for (CALayer *dots in TitleBar(shell).layer.sublayers) for (CALayer *dot in dots.delegate ? nil : dots.sublayers) {
        NSString *now = dot.compositingFilter, *filter = appearance ? (dark ? @"plusL" : @"plusD") : objc_getAssociatedObject(dot, kFilter);
        if (![now isKindOfClass:NSString.class] || !([now isEqual:@"plusL"] || [now isEqual:@"plusD"]) || !filter || [filter isEqual:now]) continue;
        if (!objc_getAssociatedObject(dot, kFilter)) objc_setAssociatedObject(dot, kFilter, now, OBJC_ASSOCIATION_COPY_NONATOMIC);
        CGFloat white = [filter isEqual:@"plusL"];
        [CATransaction begin];
        CATransaction.disableActions = YES;
        dot.compositingFilter = filter;
        if (dot.backgroundColor) dot.backgroundColor = [NSColor colorWithWhite:white alpha:CGColorGetAlpha(dot.backgroundColor)].CGColor;
        if (dot.borderWidth) dot.borderColor = [NSColor colorWithWhite:white alpha:CGColorGetAlpha(dot.borderColor)].CGColor;
        [CATransaction commit];
    }
}

/// The window's buttons are on a page's toolbar now, which can be light in dark mode. In Split View that isn't always
/// the page in use.
static void ColorButtons(NSView *shell, NSView *toolbar) {
    NSView *button = RTObject(shell, "sidebarButton"), *other = RTObject(toolbar, "navigationGroup");
    __block NSAppearance *under = other && !IsCompact(shell) && Shift(shell) < 0 ? other.effectiveAppearance : nil;
    if (under) ForBars(shell, ^(NSView *bar) {
        NSPoint start = [bar.superview convertPoint:PlaceOf(bar).origin toView:shell];
        if (!bar.hiddenOrHasHiddenAncestor && !NSIsEmptyRect(PlaceOf(bar)) && start.y < 36 && start.x < ButtonsEnd(shell)) under = bar.effectiveAppearance;
    });
    ColorDots(shell, under);
    NSAppearance *appearance = under ?: objc_getAssociatedObject(button, kAppearance);
    if (button.appearance != appearance && ![button.appearance.name isEqual:appearance.name]) button.appearance = appearance;
}

static void PlaceLeading(NSView *shell) {
    for (NSView *clip in shell.subviews) {
        if (![clip isKindOfClass:RTClass(RTRadianToolbarClip)] || clip.hidden) continue;
        for (NSView *toolbar in clip.subviews) {
            NSView *leading = [toolbar isKindOfClass:RTClass(RTRadianToolbar)] ? RTObject(toolbar, "leading") : nil;
            if (!leading) continue;
            NSRect frame = PlaceOf(leading);
            if (!objc_getAssociatedObject(leading, kPlace)) SetPlace(leading, frame);
            frame.origin.x += Room(shell, toolbar, leading);
            if (!NSEqualRects(leading.frame, frame)) leading.frame = frame;
            PlaceAddress(toolbar, leading);
            ColorButtons(shell, toolbar);
        }
    }
}

/// The same for the bar of another page in Split View.
static void PlaceBar(NSView *shell, NSView *bar) {
    NSRect place = PlaceOf(bar), frame = place;
    if (NSIsEmptyRect(place)) return;
    NSPoint start = [bar.superview convertPoint:place.origin toView:shell];
    CGFloat room = start.y < 36 ? MIN(MAX(0, ButtonsEnd(shell) - start.x), NSWidth(place)) : 0;
    frame.origin.x += room, frame.size.width -= room;
    if (!NSEqualRects(bar.frame, frame)) bar.frame = frame;
}

static const char *const kPages[] = { RTRadianPage, RTRadianStartPage, RTRadianHistoryPage, RTRadianErrorPage };

static BOOL IsPage(NSView *view) {
    for (size_t i = 0; i < sizeof kPages / sizeof *kPages; i++) if ([view isKindOfClass:RTClass(kPages[i])]) return YES;
    return NO;
}

/// It also fades the page out towards the sidebar.
static void MirrorFade(NSView *page, BOOL on) {
    CALayer *mask = RTObject(page, "peekMask");
    CGFloat side = on ? -1 : 1;
    if (![mask isKindOfClass:CALayer.class] || mask.affineTransform.a == side) return;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    mask.affineTransform = CGAffineTransformMakeScale(side, 1);
    [CATransaction commit];
}

/// While the sidebar is only over the page, Radian cuts off the side of the page that's behind it.
static void PlacePage(NSView *page) {
    NSRect frame = PlaceOf(page);
    if (NSMinX(frame) < 0) frame.origin.x = 0;
    if (!NSEqualRects(page.frame, frame)) page.frame = frame;
    MirrorFade(page, YES);
}

static void Put(NSView *shell, NSView *view) {
    NSRect frame = PlaceOf(view);
    if (!objc_getAssociatedObject(view, kPlace)) SetPlace(view, frame);
    if (NSIsEmptyRect(frame) && !IsMirrored(shell, view)) ;
    else if (IsMirrored(shell, view)) frame.origin.x = NSWidth(shell.bounds) - NSMaxX(frame);
    else frame.origin.x += Shift(shell);
    if (!NSEqualRects(view.frame, frame)) view.frame = frame;
}

#pragma mark Window buttons

static const void *kMoved = &kMoved;  // how far this moved them

static CGFloat MoveButtons(NSView *shell, NSView *bar, CGFloat by) {
    CGFloat before = [objc_getAssociatedObject(bar, kMoved) doubleValue];
    if (by == before) return by;
    objc_setAssociatedObject(bar, kMoved, @(by), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSView *button = [shell.window standardWindowButton:kind];
        [button setFrameOrigin:NSMakePoint(NSMinX(button.frame) + by - before, NSMinY(button.frame))];
    }
    return by;
}

/// In Compact they're in the sidebar. Radian moves the bar they're in to the left when it hides that, so here they
/// leave the window on the right.
static CGFloat PutButtons(NSView *shell) {
    NSView *bar = TitleBar(shell);
    if (!bar) return 0;
    if (!IsCompact(shell)) return MoveButtons(shell, bar, 0);
    NSRect sidebar = PlaceOf(RTObject(shell, "sidebarContainer"));
    CGFloat slid = MAX(0, -NSMinX(bar.frame));
    return MoveButtons(shell, bar, round(NSWidth(shell.bounds) - NSMaxX(sidebar) + slid + slid * MAX(1, NSWidth(sidebar) / kSlide)));
}

/// The material has the shape of the page cut out of it, and nothing that can't be mirrored. Without bezels it's only
/// behind the sidebar, so its place is mirrored too.
static void MirrorInside(CALayer *layer, BOOL on) {
    CGFloat middle = (0.5 - layer.anchorPoint.x) * NSWidth(layer.bounds);
    CATransform3D mirrored = on ? CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(middle, 0, 0), -1, 1, 1), -middle, 0, 0) : CATransform3DIdentity;
    if (CATransform3DEqualToTransform(layer.sublayerTransform, mirrored)) return;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    layer.sublayerTransform = mirrored;
    [CATransaction commit];
}

static const void *kRound = &kRound;  // the corners Radian made round

/// In fullscreen the page is only round next to the sidebar or another page, and not at the edge of the screen.
static void RoundPage(NSView *page, BOOL on) {
    static const CACornerMask left = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner, right = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
    CACornerMask round = [objc_getAssociatedObject(page.layer, kRound) unsignedIntegerValue];
    if (on && round == left) round = (NSMinX(page.frame) > 1 ? left : 0) | (NSMaxX(page.frame) < NSWidth(page.superview.bounds) - 1 ? right : 0);
    if (page.layer.maskedCorners != round) page.layer.maskedCorners = round;
    for (NSView *line in page.superview.subviews) if ([line isKindOfClass:RTClass(RTRadianPaneBorder)]) MirrorInside(line.layer, on && round == right);
}

/// Radian changes which corners are round after it has placed everything, without placing anything again.
@interface RTRoundCorners : NSObject
@end
@implementation RTRoundCorners
static BOOL sRounding;
- (void)observeValueForKeyPath:(NSString *)path ofObject:(CALayer *)layer change:(NSDictionary *)change context:(void *)context {
    if (sRounding) return;
    objc_setAssociatedObject(layer, kRound, @(layer.maskedCorners), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSView *page = (NSView *)layer.delegate;
    if (sOn && [page isKindOfClass:NSView.class] && IsShell(page.superview)) sRounding = YES, RoundPage(page, YES), sRounding = NO;
}
@end

static void RoundPages(NSView *shell, BOOL on) {
    static RTRoundCorners *corners;
    if (!corners) corners = [RTRoundCorners new];
    for (NSView *page in shell.subviews) {
        if (![page isKindOfClass:RTClass(RTRadianPane)] || !page.layer) continue;
        if (!objc_getAssociatedObject(page.layer, kRound)) {
            if (!on) continue;
            objc_setAssociatedObject(page.layer, kRound, @(page.layer.maskedCorners), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [page.layer addObserver:corners forKeyPath:@"maskedCorners" options:0 context:NULL];
        }
        sRounding = YES, RoundPage(page, on), sRounding = NO;
    }
}

static void PutAll(NSView *shell) {
    static BOOL busy;
    if (busy) return;
    busy = YES;
    RTSetBool(RTObject(shell, "resizeHandle"), "growsLeading", YES);
    for (NSView *view in shell.subviews) if (Moves(shell, view)) Put(shell, view);
    PlaceLeading(shell);
    ForBars(shell, ^(NSView *bar) { PlaceBar(shell, bar); });
    PutButtons(shell);
    MirrorInside([(NSView *)RTObject(shell, "material") layer], YES);
    RoundPages(shell, YES);
    busy = NO;
}

static void PutBack(NSView *shell) {
    RTSetBool(RTObject(shell, "resizeHandle"), "growsLeading", NO);
    void (^back)(NSView *) = ^(NSView *view) {
        if (!objc_getAssociatedObject(view, kPlace)) return;
        view.frame = PlaceOf(view);
        objc_setAssociatedObject(view, kPlace, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    };
    for (NSView *view in shell.subviews) {
        back(view);
        if ([view isKindOfClass:RTClass(RTRadianToolbarClip)]) for (NSView *toolbar in view.subviews) if ([toolbar isKindOfClass:RTClass(RTRadianToolbar)]) back(RTObject(toolbar, "leading")), back(RTObject(toolbar, "omnibox"));
    }
    ColorButtons(shell, nil);
    ForBars(shell, back);
    for (size_t i = 0; i < sizeof kPages / sizeof *kPages; i++) for (NSView *page in RTViews(kPages[i])) if (ShellAround(page) == shell) back(page), MirrorFade(page, NO);
    NSView *bar = TitleBar(shell);
    if (bar) MoveButtons(shell, bar, 0);
    MirrorInside([(NSView *)RTObject(shell, "material") layer], NO);
    RoundPages(shell, NO);
}

#pragma mark Hooks

static NSRect FrameForRadian(NSView *view, NSRect real) {
    NSValue *place = sOn ? objc_getAssociatedObject(view, kPlace) : nil;
    return place ? place.rectValue : real;
}

/// The shell, if Radian is placing something this moves.
static NSView *Placing(NSView *view) {
    if (!sOn) return nil;
    NSView *parent = view.superview;
    if (IsShell(parent)) return Moves(parent, view) ? parent : nil;
    if ([view isKindOfClass:RTClass(RTRadianSplitBar)] || IsPage(view)) return ShellAround(parent);
    if ([view isKindOfClass:RTClass(RTRadianAddress)]) return objc_getAssociatedObject(view, kPlace) ? ShellAround(parent) : nil;
    return [parent isKindOfClass:RTClass(RTRadianToolbar)] && view == RTObject(parent, "leading") ? ShellAround(parent) : nil;
}

static void HookFrame(const char *name) {
    __block void (*set)(id, SEL, NSRect);
    __block NSRect (*get)(id, SEL);
    set = (void *)RTHook(name, @selector(setFrame:), imp_implementationWithBlock(^(NSView *view, NSRect frame) {
        NSView *shell = RT_CALLED_BY_RADIAN ? Placing(view) : nil;
        if (!shell) return set(view, @selector(setFrame:), frame);
        SetPlace(view, frame);
        if (IsPage(view)) PlacePage(view);
        else PutAll(shell);
    }));
    get = (void *)RTHook(name, @selector(frame), imp_implementationWithBlock(^NSRect(NSView *view) {
        NSRect frame = get(view, @selector(frame));
        return RT_CALLED_BY_RADIAN ? FrameForRadian(view, frame) : frame;
    }));
}

/// Radian works out where the window's buttons go in the window, and then where that is in their bar.
static void HookButtons(void) {
    Class class = NSClassFromString(@"NSTitlebarView");
    SEL selector = @selector(convertPoint:fromView:);
    Method method = class ? class_getInstanceMethod(class, selector) : NULL;
    if (!method) return;
    __block NSPoint (*from)(id, SEL, NSPoint, NSView *) = (void *)method_getImplementation(method);
    IMP ours = imp_implementationWithBlock(^NSPoint(NSView *bar, NSPoint point, NSView *view) {
        NSView *shell = RT_CALLED_BY_RADIAN && sOn ? bar.window.contentView : nil;
        point = from(bar, selector, point, view);
        if (shell && IsShell(shell) && TitleBar(shell) == bar) point.x += PutButtons(shell);
        return point;
    });
    if (!class_addMethod(class, selector, ours, method_getTypeEncoding(method))) from = (void *)method_setImplementation(method, ours);
}

#pragma mark Coordinates

/// How far what's at a place in the window is from where Radian thinks it is. `real` is if it's a place on screen.
static CGFloat Offset(NSView *shell, CGFloat x, BOOL real) {
    NSView *column = RTObject(shell, "sidebarContainer");
    NSRect place = PlaceOf(column);
    CGFloat offset = NSWidth(shell.bounds) - NSMaxX(place) - NSMinX(place), at = real ? x - offset : x;
    if (!column.hidden && at >= NSMinX(place) && at < NSMaxX(place)) return offset;
    CGFloat left, right;
    offset = Shift(shell), at = real ? x - offset : x;
    if (FindPage(shell, &left, &right) && at >= left && at < right) return offset;
    return real ? 2 * x - NSWidth(shell.bounds) : NSWidth(shell.bounds) - 2 * x;
}

/// Radian looks up what's under the pointer in its own places, and shows things next to them.
static void HookCoordinates(void) {
    __block NSPoint (*from)(id, SEL, NSPoint, NSView *);
    from = (void *)RTHook(RTRadianShell, @selector(convertPoint:fromView:), imp_implementationWithBlock(^NSPoint(NSView *shell, NSPoint point, NSView *view) {
        BOOL ours = RT_CALLED_BY_RADIAN && sOn && IsShell(shell);
        point = from(shell, @selector(convertPoint:fromView:), point, view);
        if (ours) point.x -= Offset(shell, point.x, YES);
        return point;
    }));
    __block NSRect (*rectFrom)(id, SEL, NSRect, NSView *);
    rectFrom = (void *)RTHook(RTRadianShell, @selector(convertRect:fromView:), imp_implementationWithBlock(^NSRect(NSView *shell, NSRect rect, NSView *view) {
        BOOL ours = RT_CALLED_BY_RADIAN && sOn && IsShell(shell);
        rect = rectFrom(shell, @selector(convertRect:fromView:), rect, view);
        if (ours && NSWidth(rect) < NSWidth(shell.bounds)) rect.origin.x -= Offset(shell, NSMidX(rect), YES);
        return rect;
    }));
    __block NSRect (*rectTo)(id, SEL, NSRect, NSView *);
    rectTo = (void *)RTHook(RTRadianShell, @selector(convertRect:toView:), imp_implementationWithBlock(^NSRect(NSView *shell, NSRect rect, NSView *view) {
        if (RT_CALLED_BY_RADIAN && sOn && IsShell(shell) && NSWidth(rect) < NSWidth(shell.bounds)) rect.origin.x += Offset(shell, NSMidX(rect), NO);
        return rectTo(shell, @selector(convertRect:toView:), rect, view);
    }));
    // Asks where the pointer is from the edge of the window that the sidebar comes out of.
    __block NSPoint (*fromEdge)(id, SEL, NSPoint, NSView *);
    fromEdge = (void *)RTHook(RTRadianSidebarPeek, @selector(convertPoint:fromView:), imp_implementationWithBlock(^NSPoint(NSView *region, NSPoint point, NSView *view) {
        BOOL ours = RT_CALLED_BY_RADIAN && sOn && IsShell(region.superview);
        point = fromEdge(region, @selector(convertPoint:fromView:), point, view);
        if (ours) point.x = NSWidth(region.bounds) - point.x;
        return point;
    }));
}

/// Radian has a plain view around the sidebar, so only that one becomes this.
@interface RTSidebarContainer : NSView
@end
@implementation RTSidebarContainer
- (void)setFrame:(NSRect)frame {
    NSView *shell = RT_CALLED_BY_RADIAN ? Placing(self) : nil;
    if (!shell) return [super setFrame:frame];
    SetPlace(self, frame);
    PutAll(shell);
}
- (NSRect)frame {
    NSRect frame = super.frame;
    return RT_CALLED_BY_RADIAN ? FrameForRadian(self, frame) : frame;
}
@end

static void Adopt(NSView *shell) {
    NSView *container = RTObject(shell, "sidebarContainer");
    if (object_getClass(container) == NSView.class) object_setClass(container, RTSidebarContainer.class);
    PutAll(shell);
}

static void Install(RTPatch *patch) {
    static const char *const names[] = { RTRadianFrame, RTRadianPane, RTRadianPaneBorder, RTRadianToolbarClip, RTRadianRecessOverlay, RTRadianRecessTopEdge, RTRadianSidebarPeek, RTRadianSidebarResize, RTRadianToolbarGroup,
        RTRadianSplitPane, RTRadianSplitJoint, RTRadianSplitDivider, RTRadianSplitBar, RTRadianAddress, RTRadianPage, RTRadianStartPage, RTRadianHistoryPage, RTRadianErrorPage };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) HookFrame(names[i]);
    __block void (*layout)(id, SEL);
    layout = (void *)RTHook(RTRadianShell, @selector(layout), imp_implementationWithBlock(^(NSView *shell) {
        BOOL ours = sOn && IsShell(shell);
        if (ours) Adopt(shell);
        layout(shell, @selector(layout));
        if (ours) PutAll(shell);
    }));
    static const char *const bars[] = { RTRadianToolbar, RTRadianSplitBar };
    for (size_t i = 0; i < sizeof bars / sizeof *bars; i++) {
        __block void (*recolor)(id, SEL);
        recolor = (void *)RTHook(bars[i], @selector(viewDidChangeEffectiveAppearance), imp_implementationWithBlock(^(NSView *bar) {
            recolor(bar, @selector(viewDidChangeEffectiveAppearance));
            NSView *shell = sOn ? ShellAround(bar) : nil;
            if (shell) PlaceLeading(shell);
        }));
    }
    __block void (*setAppearance)(id, SEL, NSAppearance *);
    setAppearance = (void *)RTHook(RTRadianGlassGroup, @selector(setAppearance:), imp_implementationWithBlock(^(NSView *group, NSAppearance *appearance) {
        NSView *shell = RT_CALLED_BY_RADIAN && sOn && IsShell(group.superview) ? group.superview : nil;
        if (!shell || group != RTObject(shell, "sidebarButton")) return setAppearance(group, @selector(setAppearance:), appearance);
        objc_setAssociatedObject(group, kAppearance, appearance, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PlaceLeading(shell);
    }));
    HookButtons();
    HookCoordinates();
    static const char *const toolbar[] = { RTRadianToolbar, RTRadianAddress };
    for (size_t i = 0; i < sizeof toolbar / sizeof *toolbar; i++) {
        __block void (*layoutPart)(id, SEL);
        layoutPart = (void *)RTHook(toolbar[i], @selector(layout), imp_implementationWithBlock(^(NSView *view) {
            layoutPart(view, @selector(layout));
            NSView *shell = sOn ? ShellAround(view) : nil;
            if (shell) PlaceLeading(shell);
        }));
    }
}

static void Apply(RTPatch *patch) {
    sOn = patch->on;
    for (NSView *shell in RTViews(RTRadianShell)) if (IsShell(shell)) sOn ? Adopt(shell) : PutBack(shell);
}

static BOOL Available(void) {
    static const char *const parts[] = { "sidebarContainer", "sidebarButton", "sidebarState", "resizeHandle", "peekRegion", "material" };
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) if (!class_getInstanceVariable(RTClass(RTRadianShell), parts[i])) return NO;
    return class_getInstanceVariable(RTClass(RTRadianSidebarState), "_compact") && class_getInstanceVariable(RTClass(RTRadianSidebarResize), "growsLeading");
}

static NSString *Verify(RTPatch *patch) {
    for (NSView *shell in RTViews(RTRadianShell)) {
        NSView *sidebar = RTObject(shell, "sidebarContainer"), *handle = RTObject(shell, "resizeHandle");
        if (!IsShell(shell) || !shell.window.visible || sidebar.hidden || NSIsEmptyRect(sidebar.frame)) continue;
        CGFloat width = NSWidth(shell.bounds);
        BOOL right = fabs(NSMaxX(sidebar.frame) - width) < 1;
        if (right != patch->on || (NSMinX(sidebar.frame) < 1) == patch->on) return [NSString stringWithFormat:@"the sidebar is on the %@", right ? @"right" : @"left"];
        if (RTBool(handle, "growsLeading") != patch->on) return @"its edge resizes the wrong way";
        for (NSView *page in shell.subviews)
            if ([page isKindOfClass:RTClass(RTRadianPane)] && !page.hidden && NSWidth(NSIntersectionRect(page.frame, sidebar.frame)) > 1) return @"the page is under the sidebar";
        NSView *material = RTObject(shell, "material");
        if (!material.hidden && !NSContainsRect(NSInsetRect(material.frame, -1, -1), sidebar.frame)) return @"there’s nothing behind the sidebar";
        for (NSView *clip in shell.subviews) {
            if (!patch->on || ![clip isKindOfClass:RTClass(RTRadianToolbarClip)] || clip.hidden) continue;
            for (NSView *toolbar in clip.subviews) {
                NSView *leading = [toolbar isKindOfClass:RTClass(RTRadianToolbar)] ? RTObject(toolbar, "leading") : nil;
                CGFloat first;
                if (!leading || !FindFirst(leading, &first)) continue;
                CGFloat start = [leading convertPoint:NSMakePoint(first, 0) toView:shell].x, end = ButtonsEnd(shell);
                BOOL moved = NSMinX(leading.frame) != NSMinX(PlaceOf(leading));
                if (start < end - 1 || (moved && start > end + 1)) return @"the toolbar’s buttons aren’t next to the window’s";
            }
        }
        NSView *close = [shell.window standardWindowButton:NSWindowCloseButton];
        if (TitleBar(shell) && !close.hidden && IsCompact(shell) && NSMinX(close.superview.frame) >= 0) {
            CGFloat x = NSMinX([close convertRect:close.bounds toView:nil]);
            if ((x > width / 2) != patch->on) return @"the window’s buttons aren’t in the sidebar";
        }
    }
    return nil;
}

RT_PATCH(SidebarOnRight) {
    .key = @"sidebarOnRight",
    .order = 5,
    .title = @"Sidebar on the Right",
    .section = @"Sidebar",
    .color = RTColorBlue,
    .glyph = @"<rect x='7' y='10' width='30' height='24' rx='5'/><path opacity='0.55' d='M27 10V34'/>",
    .classes = RTClasses(RTRadianShell, RTRadianPane, RTRadianPaneBorder, RTRadianToolbarClip, RTRadianToolbar, RTRadianSidebarPeek, RTRadianSidebarResize, RTRadianSidebarState, RTRadianFrame),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
