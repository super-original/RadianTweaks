#import "StdPatch/StdPatch.h"
#import <objc/runtime.h>

// Radian always has the sidebar on the left, and places everything in a window itself. It still does with this on: it
// sets and reads the places it would use, and only the views end up somewhere else. The sidebar and its edges are
// mirrored, and the page and what's on it move along to the other side.
//
// The window's traffic lights never move to the right. In Simple mode they stay on the left toolbar as usual. In
// Compact mode (where there is no left toolbar) they tuck cleanly out of the way and emerge from a top-left corner
// bezel ear when you hover the top-left corner.

static BOOL sOn;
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

#pragma mark Sidebar slide transform

// Radian keeps sidebarContainer.frame fixed at (0, 0, sidebarWidth, H) and animates show/hide/peek by setting
// sidebarContainer.layer.sublayerTransform = CATransform3DMakeTranslation(tx, ty, 0) with tx in [-sidebarWidth, 0].
// Mirroring m41 = -m41 slides the sidebar contents cleanly off/onto the right edge in 1:1 lockstep with the page edge.
@class RTSidebarContainer;
static const void *kLayerSublayerTransform = &kLayerSublayerTransform;
static Class sSidebarContainerClass;
static void (*sOrigSetSublayerTransform)(id, SEL, CATransform3D);
static void (*sOrigBackingSetSublayerTransform)(id, SEL, CATransform3D);
static CATransform3D (*sOrigSublayerTransform)(id, SEL);

static inline BOOL IsMirroredLayer(CALayer *layer) {
    id delegate = layer.delegate;
    return delegate && object_getClass(delegate) == sSidebarContainerClass;
}

static void TrackSidebarLayer(NSView *shell, BOOL on) {
    NSView *container = RTObject(shell, "sidebarContainer");
    CALayer *layer = container.layer;
    if (!layer) return;
    if (on) {
        if (objc_getAssociatedObject(layer, kLayerSublayerTransform)) return;
        CATransform3D real = sOrigSublayerTransform ? sOrigSublayerTransform(layer, @selector(sublayerTransform)) : layer.sublayerTransform;
        objc_setAssociatedObject(layer, kLayerSublayerTransform, [NSValue valueWithCATransform3D:real], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (real.m41 != 0) {
            CATransform3D flipped = real;
            flipped.m41 = -flipped.m41;
            [CATransaction begin];
            CATransaction.disableActions = YES;
            layer.sublayerTransform = flipped;
            [CATransaction commit];
        }
    } else {
        NSValue *saved = objc_getAssociatedObject(layer, kLayerSublayerTransform);
        if (saved) {
            [CATransaction begin];
            CATransaction.disableActions = YES;
            layer.sublayerTransform = saved.CATransform3DValue;
            [CATransaction commit];
            objc_setAssociatedObject(layer, kLayerSublayerTransform, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void HookSidebarLayer(void) {
    sSidebarContainerClass = NSClassFromString(@"RTSidebarContainer");
    Class cls = CALayer.class;
    Method setM = class_getInstanceMethod(cls, @selector(setSublayerTransform:));
    Method getM = class_getInstanceMethod(cls, @selector(sublayerTransform));
    if (!setM || !getM) return;
    sOrigSetSublayerTransform = (void *)method_getImplementation(setM);
    sOrigSublayerTransform = (void *)method_getImplementation(getM);
    method_setImplementation(setM, imp_implementationWithBlock(^(CALayer *layer, CATransform3D t) {
        if (sOn && IsMirroredLayer(layer) && RT_CALLED_BY_RADIAN) {
            objc_setAssociatedObject(layer, kLayerSublayerTransform, [NSValue valueWithCATransform3D:t], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            t.m41 = -t.m41;
        }
        sOrigSetSublayerTransform(layer, @selector(setSublayerTransform:), t);
    }));
    // AppKit's NSViewBackingLayer overrides -setSublayerTransform:, so hook it too so RT_CALLED_BY_RADIAN sees Radian's call.
    Class backing = NSClassFromString(@"NSViewBackingLayer");
    Method backingSetM = backing ? class_getInstanceMethod(backing, @selector(setSublayerTransform:)) : NULL;
    if (backingSetM && backingSetM != setM) {
        sOrigBackingSetSublayerTransform = (void *)method_getImplementation(backingSetM);
        method_setImplementation(backingSetM, imp_implementationWithBlock(^(CALayer *layer, CATransform3D t) {
            if (sOn && IsMirroredLayer(layer) && RT_CALLED_BY_RADIAN) {
                objc_setAssociatedObject(layer, kLayerSublayerTransform, [NSValue valueWithCATransform3D:t], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                t.m41 = -t.m41;
            }
            sOrigBackingSetSublayerTransform(layer, @selector(setSublayerTransform:), t);
        }));
    }
    method_setImplementation(getM, imp_implementationWithBlock(^CATransform3D(CALayer *layer) {
        if (sOn && IsMirroredLayer(layer) && RT_CALLED_BY_RADIAN) {
            NSValue *saved = objc_getAssociatedObject(layer, kLayerSublayerTransform);
            if (saved) return saved.CATransform3DValue;
        }
        return sOrigSublayerTransform(layer, @selector(sublayerTransform));
    }));
}

#pragma mark Top-left hover ear for traffic lights (Compact mode)

static const void *kTrafficEar = &kTrafficEar;
static NSPoint (*sOrigTitlebarConvert)(id, SEL, NSPoint, NSView *);
static BOOL sSettingTrafficLights;

/// Computes the bezel inset (8pt with window bezels on, 0pt with bezels off).
static NSSize BezelInset(NSView *shell) {
    for (NSView *view in shell.subviews) {
        if (view.hidden || ![view isKindOfClass:RTClass(RTRadianPane)]) continue;
        NSRect f = view.frame;
        if (NSIsEmptyRect(f)) continue;
        return NSMakeSize(MAX(0, MIN(24, NSMinX(f))), MAX(0, MIN(24, NSMinY(f))));
    }
    return NSZeroSize;
}

/// Native top-left button rects in `shell` (flipped) coordinates, matching Radian's exact (26, 26) + 23pt spacing.
static NSRect TrafficLightHomeInShell(NSView *shell, NSWindowButton kind) {
    NSView *btn = [shell.window standardWindowButton:kind];
    CGFloat w = btn ? NSWidth(btn.frame) : 14;
    CGFloat h = btn ? NSHeight(btn.frame) : 14;
    if (w < 8) w = 14;
    if (h < 8) h = 14;
    // Radian centers close at (26, 26) concentric with the window corner, with 23pt center-to-center spacing.
    CGFloat cx = 26.0 + (CGFloat)(kind - NSWindowCloseButton) * 23.0;
    CGFloat cy = 26.0;
    return NSMakeRect(round(cx - w * 0.5), round(cy - h * 0.5), w, h);
}

static void AddQuarterArc(CGMutablePathRef path, CGPoint p0, CGPoint corner, CGPoint p3) {
    static const CGFloat k = 0.55228475;
    CGPoint c1 = CGPointMake(p0.x + k * (corner.x - p0.x), p0.y + k * (corner.y - p0.y));
    CGPoint c2 = CGPointMake(p3.x + k * (corner.x - p3.x), p3.y + k * (corner.y - p3.y));
    CGPathAddCurveToPoint(path, NULL, c1.x, c1.y, c2.x, c2.y, p3.x, p3.y);
}

/// Builds a pane/border mask path with identical topology for closed (`open == NO`) and open (`open == YES`),
/// enabling GPU-interpolated 120Hz `CASpringAnimation` on `CAShapeLayer.path` with zero per-frame CPU work.
static CGPathRef CreatePaneCutoutPath(CGSize size, CGFloat outset, CGFloat pR, CGFloat earW, CGFloat earH, CGFloat earR, CGFloat fillet, BOOL open, BOOL flipped) {
    CGFloat x0 = -outset, y0 = -outset, x1 = size.width + outset, y1 = size.height + outset;
    CGFloat R = pR + outset;
    CGFloat w = open ? earW : 0.0;
    CGFloat h = open ? earH : pR;
    CGFloat r = open ? earR : 0.0;
    CGFloat fB = open ? fillet : 0.0;
    CGFloat fT = open ? fillet : pR;

    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, w + fT, y0);
    CGPathAddLineToPoint(p, NULL, x1 - R, y0);
    AddQuarterArc(p, CGPointMake(x1 - R, y0), CGPointMake(x1, y0), CGPointMake(x1, y0 + R));
    CGPathAddLineToPoint(p, NULL, x1, y1 - R);
    AddQuarterArc(p, CGPointMake(x1, y1 - R), CGPointMake(x1, y1), CGPointMake(x1 - R, y1));
    CGPathAddLineToPoint(p, NULL, x0 + R, y1);
    AddQuarterArc(p, CGPointMake(x0 + R, y1), CGPointMake(x0, y1), CGPointMake(x0, y1 - R));
    CGPathAddLineToPoint(p, NULL, x0, h + fB);
    // 5-element top-left ear notch (collapses cleanly to the exact `pR` rounded corner when `open == NO`).
    AddQuarterArc(p, CGPointMake(x0, h + fB), CGPointMake(x0, h), CGPointMake(x0 + fB, h));
    CGPathAddLineToPoint(p, NULL, w - r, h);
    AddQuarterArc(p, CGPointMake(w - r, h), CGPointMake(w, h), CGPointMake(w, h - r));
    CGPathAddLineToPoint(p, NULL, w, y0 + (open ? fillet : pR));
    AddQuarterArc(p, CGPointMake(w, y0 + (open ? fillet : pR)), CGPointMake(w, y0), CGPointMake(w + fT, y0));
    CGPathCloseSubpath(p);

    if (flipped) return p;
    CGAffineTransform flip = CGAffineTransformMake(1, 0, 0, -1, 0, size.height);
    CGPathRef out = CGPathCreateCopyByTransformingPath(p, &flip);
    CGPathRelease(p);
    return out;
}

/// Builds the matching 5-element ear hairline stroke path in non-flipped `earHost` coordinates.
static CGPathRef CreateEarBorderPath(CGSize hostSize, CGFloat bx, CGFloat by, CGFloat pR, CGFloat earW, CGFloat earH, CGFloat earR, CGFloat fillet, BOOL hasBezel, BOOL open) {
    CGFloat eBx = hasBezel ? (bx - 0.25) : 0.0;
    CGFloat eBy = hasBezel ? (by - 0.25) : 0.0;
    CGFloat w = open ? (earW - 0.25) : eBx;
    CGFloat h = open ? (earH - 0.25) : (eBy + pR);
    CGFloat r = open ? earR : 0.0;
    CGFloat fB = open ? fillet : 0.0;
    CGFloat fT = open ? fillet : pR;

    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, eBx, h + fB);
    AddQuarterArc(p, CGPointMake(eBx, h + fB), CGPointMake(eBx, h), CGPointMake(eBx + fB, h));
    CGPathAddLineToPoint(p, NULL, w - r, h);
    AddQuarterArc(p, CGPointMake(w - r, h), CGPointMake(w, h), CGPointMake(w, h - r));
    CGPathAddLineToPoint(p, NULL, w, eBy + (open ? fillet : pR));
    AddQuarterArc(p, CGPointMake(w, eBy + (open ? fillet : pR)), CGPointMake(w, eBy), CGPointMake(w + fT, eBy));

    CGAffineTransform flip = CGAffineTransformMake(1, 0, 0, -1, 0, hostSize.height);
    CGPathRef out = CGPathCreateCopyByTransformingPath(p, &flip);
    CGPathRelease(p);
    return out;
}

static CATransform3D ScaleAboutTopLeft(CGFloat scale, CGFloat height) {
    CATransform3D t = CATransform3DMakeTranslation(0, height, 0);
    t = CATransform3DScale(t, scale, scale, 1.0);
    return CATransform3DTranslate(t, 0, -height, 0);
}

static CASpringAnimation *EarSpring(NSString *keyPath, id fromValue, id toValue) {
    CASpringAnimation *anim = [CASpringAnimation animationWithKeyPath:keyPath];
    anim.mass = 1.0;
    anim.stiffness = 460.0;
    anim.damping = 34.0;
    anim.initialVelocity = 0.0;
    anim.fromValue = fromValue;
    anim.toValue = toValue;
    anim.duration = anim.settlingDuration;
    return anim;
}

@interface RTTrafficEarView : NSView
@property (nonatomic, weak) NSView *shell;
@property (nonatomic, strong) NSView *earHost;
@property (nonatomic, strong) CAShapeLayer *opaqueFillLayer;
@property (nonatomic, strong) CAShapeLayer *borderLayer;
@property (nonatomic, strong) CAShapeLayer *paneMaskLayer;
@property (nonatomic, strong) CAShapeLayer *borderMaskLayer;
@property (nonatomic, weak) NSView *maskedPane;
@property (nonatomic, weak) NSView *maskedPaneBorder;
@property (nonatomic, weak) CALayer *savedMaterialLayer;
@property (nonatomic, strong) CALayer *savedMaterialMask;
@property (nonatomic, strong) NSMutableArray<CAShapeLayer *> *savedTintLayers;
@property (nonatomic, strong) NSMutableArray *savedTintPaths;
@property (nonatomic, strong) NSTrackingArea *tracking;
@property (nonatomic, strong) NSTimer *dwellTimer;
@property (nonatomic, strong) id keyObserver;
@property (nonatomic, strong) id mouseMoveMonitor;
@property (nonatomic) BOOL pointerInside;
@property (nonatomic) BOOL earActive;
@property (nonatomic) BOOL isOpen;
@property (nonatomic) BOOL cutoutActive;
@property (nonatomic) NSUInteger animGen;
@property (nonatomic) NSSize cachedBezel;
@property (nonatomic) NSSize cachedSize;
@property (nonatomic) BOOL cachedDark;
@property (nonatomic) BOOL geometryValid;
- (void)syncWithShell;
- (void)teardown;
@end

@implementation RTTrafficEarView

// Non-flipped so self.layer, earHost, NSVisualEffectView, and shape layers all share the exact same coordinate space.
- (BOOL)isFlipped { return NO; }

// Never eat clicks: when closed, clicks reach the web page; when open, NSTitlebarView sits above us and handles traffic lights.
- (NSView *)hitTest:(NSPoint)point { return nil; }

- (instancetype)initWithShell:(NSView *)shell {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 120, 70)])) return nil;
    _shell = shell;
    self.wantsLayer = YES;
    self.layer.masksToBounds = NO;

    _earHost = [[NSView alloc] initWithFrame:self.bounds];
    _earHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _earHost.wantsLayer = YES;
    _earHost.layer.masksToBounds = NO;
    _earHost.layer.opacity = 0.0f;
    _earHost.hidden = YES;
    [self addSubview:_earHost];

    // Solid opaque backing for bezelless mode (zero transparency over web pages).
    _opaqueFillLayer = [CAShapeLayer layer];
    [_earHost.layer addSublayer:_opaqueFillLayer];

    _borderLayer = [CAShapeLayer layer];
    _borderLayer.fillColor = nil;
    _borderLayer.lineWidth = 0.5;
    _borderLayer.lineCap = kCALineCapRound;
    [_earHost.layer addSublayer:_borderLayer];

    __weak typeof(self) weak = self;
    _keyObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification object:shell.window queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if (!weak.pointerInside) [weak setWantOpen:NO immediate:NO];
    }];
    _mouseMoveMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:(NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged) handler:^NSEvent *(NSEvent *event) {
        [weak handleMouseEvent:event];
        return event;
    }];

    [self updateTrackingAreas];
    [self syncWithShell];
    return self;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateTrackingAreas];
    _geometryValid = NO;
    if (_earActive) [self refreshStaticGeometry];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    _geometryValid = NO;
    if (_earActive) [self refreshStaticGeometry];
}

- (void)dealloc {
    [self teardown];
}

- (void)teardown {
    _animGen++;
    [_dwellTimer invalidate];
    _dwellTimer = nil;
    if (_keyObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_keyObserver];
        _keyObserver = nil;
    }
    if (_mouseMoveMonitor) {
        [NSEvent removeMonitor:_mouseMoveMonitor];
        _mouseMoveMonitor = nil;
    }
    if (_tracking) {
        [self removeTrackingArea:_tracking];
        _tracking = nil;
    }
    [self clearBezelCutout];
    NSView *shell = _shell;
    if (shell) {
        NSView *bar = TitleBar(shell);
        if (bar) [self placeTrafficLightsAtHomeInBar:bar];
        for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
            NSView *btn = [shell.window standardWindowButton:kind];
            if (!btn) continue;
            [btn.layer removeAnimationForKey:@"rtEarTransform"];
            [btn.layer removeAnimationForKey:@"rtEarOpacity"];
            btn.layer.transform = CATransform3DIdentity;
            btn.layer.opacity = 1.0f;
            btn.alphaValue = 1.0;
        }
    }
    [self removeFromSuperview];
}

- (NSSize)earSize {
    NSView *shell = _shell;
    NSRect zoom = shell ? TrafficLightHomeInShell(shell, NSWindowZoomButton) : NSMakeRect(65, 19, 14, 14);
    NSRect close = shell ? TrafficLightHomeInShell(shell, NSWindowCloseButton) : NSMakeRect(19, 19, 14, 14);
    // Balanced margins around Radian's concentric (26, 26) + 23pt traffic light layout.
    return NSMakeSize(ceil(NSMaxX(zoom) + 17.0), ceil(NSMaxY(close) + 17.0));
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
        options:(NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect)
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (BOOL)pointInTriggerZone:(NSPoint)p {
    NSSize ear = [self earSize];
    if (_isOpen) {
        return p.x >= -2 && p.y >= -2 && p.x <= ear.width + 12 && p.y <= ear.height + 12;
    }
    return p.x >= 0 && p.y >= 0 && p.x <= ear.width - 4 && p.y <= 32;
}

- (void)handleMouseEvent:(NSEvent *)event {
    NSView *shell = _shell;
    if (!_earActive || !shell.window) return;
    if (event.windowNumber != shell.window.windowNumber) return;
    NSPoint p = [shell convertPoint:event.locationInWindow fromView:nil];
    [self updateHoverAtShellPoint:p];
}

- (void)mouseEntered:(NSEvent *)event {
    [self handleMouseEvent:event];
}

- (void)mouseMoved:(NSEvent *)event {
    [self handleMouseEvent:event];
}

- (void)mouseExited:(NSEvent *)event {
    [self setWantOpen:NO immediate:NO];
}

- (void)updateHoverAtShellPoint:(NSPoint)p {
    BOOL inside = [self pointInTriggerZone:p];
    if (inside == _pointerInside) return;
    _pointerInside = inside;
    [_dwellTimer invalidate];
    _dwellTimer = nil;
    if (inside) {
        BOOL veryCorner = p.x <= 26 && p.y <= 22;
        if (veryCorner || _isOpen) {
            [self setWantOpen:YES immediate:NO];
        } else {
            __weak typeof(self) weak = self;
            _dwellTimer = [NSTimer scheduledTimerWithTimeInterval:0.04 repeats:NO block:^(NSTimer *timer) {
                if (weak.pointerInside) [weak setWantOpen:YES immediate:NO];
            }];
            [NSRunLoop.mainRunLoop addTimer:_dwellTimer forMode:NSRunLoopCommonModes];
        }
    } else {
        __weak typeof(self) weak = self;
        _dwellTimer = [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:NO block:^(NSTimer *timer) {
            if (!weak.pointerInside) [weak setWantOpen:NO immediate:NO];
        }];
        [NSRunLoop.mainRunLoop addTimer:_dwellTimer forMode:NSRunLoopCommonModes];
    }
}

- (NSPoint)homeOriginInBar:(NSView *)bar forButton:(NSWindowButton)kind {
    NSView *shell = _shell;
    NSRect homeInShell = TrafficLightHomeInShell(shell, kind);
    NSPoint shellPt = bar.isFlipped
        ? NSMakePoint(NSMinX(homeInShell), NSMinY(homeInShell))
        : NSMakePoint(NSMinX(homeInShell), NSMaxY(homeInShell));
    NSPoint barPt = sOrigTitlebarConvert
        ? sOrigTitlebarConvert(bar, @selector(convertPoint:fromView:), shellPt, shell)
        : [bar convertPoint:shellPt fromView:shell];
    return NSMakePoint(round(barPt.x), round(barPt.y));
}

- (void)placeTrafficLightsAtHomeInBar:(NSView *)bar {
    NSView *shell = _shell;
    if (!shell || !bar) return;
    sSettingTrafficLights = YES;
    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSView *btn = [shell.window standardWindowButton:kind];
        if (!btn) continue;
        [btn setFrameOrigin:[self homeOriginInBar:bar forButton:kind]];
    }
    sSettingTrafficLights = NO;
}

- (void)parkTrafficLightsOffscreen {
    NSView *shell = _shell;
    if (!shell) return;
    sSettingTrafficLights = YES;
    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSView *btn = [shell.window standardWindowButton:kind];
        if (!btn) continue;
        btn.wantsLayer = YES;
        btn.layer.opacity = 0.0f;
        [btn setFrameOrigin:NSMakePoint(-10000, NSMinY(btn.frame))];
    }
    sSettingTrafficLights = NO;
}

- (void)clearBezelCutout {
    [CATransaction begin];
    CATransaction.disableActions = YES;
    if (_maskedPane && _maskedPane.layer.mask == _paneMaskLayer) {
        _maskedPane.layer.mask = nil;
    }
    if (_maskedPaneBorder && _maskedPaneBorder.layer.mask == _borderMaskLayer) {
        _maskedPaneBorder.layer.mask = nil;
    }
    if (_savedMaterialLayer && _savedMaterialMask) {
        _savedMaterialLayer.mask = _savedMaterialMask;
    }
    for (NSUInteger i = 0; i < _savedTintLayers.count && i < _savedTintPaths.count; i++) {
        id p = _savedTintPaths[i];
        _savedTintLayers[i].path = (p == NSNull.null) ? NULL : (__bridge CGPathRef)p;
    }
    [CATransaction commit];
    _maskedPane = nil;
    _maskedPaneBorder = nil;
    _savedMaterialLayer = nil;
    _savedMaterialMask = nil;
    _savedTintLayers = nil;
    _savedTintPaths = nil;
    _paneMaskLayer = nil;
    _borderMaskLayer = nil;
    _cutoutActive = NO;
}

- (void)updateOpenCutoutBounds {
    if (!_cutoutActive || !_isOpen) return;
    NSSize bezel = _cachedBezel;
    if (bezel.width <= 0.5 && bezel.height <= 0.5) return;
    NSSize ear = [self earSize];
    CGFloat bx = bezel.width, by = bezel.height, r = 14.0, f = 10.0, pR = 8.0;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    if (_maskedPane && _paneMaskLayer && !NSEqualRects(_paneMaskLayer.frame, _maskedPane.bounds)) {
        _paneMaskLayer.frame = _maskedPane.bounds;
        CGPathRef p = CreatePaneCutoutPath(_maskedPane.bounds.size, 0.0, pR, ear.width - bx, ear.height - by, r, f, YES, _maskedPane.isFlipped);
        _paneMaskLayer.path = p;
        CGPathRelease(p);
    }
    if (_maskedPaneBorder && _borderMaskLayer && !NSEqualRects(_borderMaskLayer.frame, _maskedPaneBorder.bounds)) {
        _borderMaskLayer.frame = _maskedPaneBorder.bounds;
        CGPathRef p = CreatePaneCutoutPath(_maskedPaneBorder.bounds.size, 1.0, pR, ear.width - bx, ear.height - by, r, f, YES, _maskedPaneBorder.isFlipped);
        _borderMaskLayer.path = p;
        CGPathRelease(p);
    }
    [CATransaction commit];
}

/// Builds the static ear path ONCE when bezel/size/appearance changes — never during hover animations.
- (void)refreshStaticGeometry {
    NSView *shell = _shell;
    if (!_earActive || !shell) return;

    NSSize bezel = BezelInset(shell);
    NSSize ear = [self earSize];
    CGFloat fillet = 10.0;
    NSSize wantSize = NSMakeSize(ear.width + fillet + 4, ear.height + fillet + 4);
    BOOL dark = [[shell.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqual:NSAppearanceNameDarkAqua];

    NSRect wantFrame = NSMakeRect(0, 0, wantSize.width, wantSize.height);
    if (!NSEqualRects(self.frame, wantFrame)) self.frame = wantFrame;
    if (self.superview == shell && shell.subviews.lastObject != self) {
        [shell addSubview:self positioned:NSWindowAbove relativeTo:nil];
    }

    if (_geometryValid && NSEqualSizes(bezel, _cachedBezel) && NSEqualSizes(wantSize, _cachedSize) && dark == _cachedDark) {
        return;
    }
    _cachedBezel = bezel;
    _cachedSize = wantSize;
    _cachedDark = dark;
    _geometryValid = YES;

    BOOL hasBezel = bezel.width > 0.5 || bezel.height > 0.5;
    CGFloat bx = bezel.width;
    CGFloat by = bezel.height;
    CGFloat curW = ear.width;
    CGFloat curH = ear.height;
    CGFloat r = 14.0;
    CGFloat f = fillet;

    [CATransaction begin];
    CATransaction.disableActions = YES;

    _earHost.frame = self.bounds;

    if (hasBezel) {
        // Bezels ON: ShellMaterialView itself shows through the GPU-animated ShellPaneView cutout — 0.0 seam.
        _opaqueFillLayer.hidden = YES;
        _earHost.layer.shadowOpacity = 0.0f;
    } else {
        // Bezels OFF: 100% opaque surface matching Radian's chrome so web content never bleeds through.
        if (_cutoutActive) [self clearBezelCutout];
        CGMutablePathRef shape = CGPathCreateMutable();
        CGPathMoveToPoint(shape, NULL, 0, 0);
        CGPathAddLineToPoint(shape, NULL, curW + f, 0);
        CGPathAddArc(shape, NULL, curW + f, f, f, -M_PI_2, M_PI, true);
        CGPathAddLineToPoint(shape, NULL, curW, curH - r);
        CGPathAddArc(shape, NULL, curW - r, curH - r, r, 0, M_PI_2, false);
        CGPathAddLineToPoint(shape, NULL, f, curH);
        CGPathAddArc(shape, NULL, f, curH + f, f, -M_PI_2, M_PI, true);
        CGPathAddLineToPoint(shape, NULL, 0, curH + f);
        CGPathCloseSubpath(shape);
        CGAffineTransform flip = CGAffineTransformMake(1, 0, 0, -1, 0, wantSize.height);
        CGPathRef flippedShape = CGPathCreateCopyByTransformingPath(shape, &flip);
        CGPathRelease(shape);

        _opaqueFillLayer.hidden = NO;
        _opaqueFillLayer.frame = _earHost.bounds;
        _opaqueFillLayer.path = flippedShape;
        _opaqueFillLayer.fillColor = dark
            ? [NSColor colorWithSRGBRed:0.115 green:0.115 blue:0.122 alpha:1.0].CGColor
            : [NSColor colorWithSRGBRed:0.945 green:0.945 blue:0.953 alpha:1.0].CGColor;

        _earHost.layer.shadowColor = NSColor.blackColor.CGColor;
        _earHost.layer.shadowOpacity = dark ? 0.36f : 0.18f;
        _earHost.layer.shadowRadius = 10.0;
        _earHost.layer.shadowOffset = NSMakeSize(0, -2);
        _earHost.layer.shadowPath = flippedShape;
        CGPathRelease(flippedShape);
    }

    CGPathRef borderPath = CreateEarBorderPath(wantSize, bx, by, 8.0, curW, curH, r, f, hasBezel, YES);
    _borderLayer.frame = _earHost.bounds;
    _borderLayer.path = borderPath;
    CGPathRelease(borderPath);

    CGFloat edgeAlpha = hasBezel ? (dark ? 0.11 : 0.10) : (dark ? 0.14 : 0.12);
    _borderLayer.strokeColor = [NSColor colorWithWhite:(dark ? 1.0 : 0.0) alpha:edgeAlpha].CGColor;

    [CATransaction commit];
}

- (void)setWantOpen:(BOOL)open immediate:(BOOL)immediate {
    NSView *shell = _shell;
    NSView *bar = shell ? TitleBar(shell) : nil;
    if (!_earActive || !shell || !bar) return;
    if (_isOpen == open && !immediate) return;
    _isOpen = open;
    NSUInteger gen = ++_animGen;
    BOOL reduced = immediate || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;

    [self refreshStaticGeometry];

    NSSize bezel = _cachedBezel;
    BOOL hasBezel = bezel.width > 0.5 || bezel.height > 0.5;
    NSSize ear = [self earSize];
    CGFloat bx = bezel.width, by = bezel.height, r = 14.0, f = 10.0, pR = 8.0;

    CATransform3D closedEarXform = ScaleAboutTopLeft(0.62, NSHeight(_earHost.bounds));
    CATransform3D closedBtnXform = CATransform3DMakeTranslation(-10.0, 6.0, 0.0);

    if (open) {
        _earHost.hidden = NO;
        for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
            NSView *btn = [shell.window standardWindowButton:kind];
            if (btn) {
                btn.wantsLayer = YES;
                if (btn.alphaValue < 0.99) btn.alphaValue = 1.0;
            }
        }
        [self placeTrafficLightsAtHomeInBar:bar];
    }

    // Locate the top-left ShellPaneView and ContentPaneBorder for seamless bezel-on GPU cutout.
    NSView *pane = nil, *paneBorder = nil;
    if (hasBezel) {
        for (NSView *v in shell.subviews) {
            if (v.hidden || NSIsEmptyRect(v.frame)) continue;
            if (!pane && [v isKindOfClass:RTClass(RTRadianPane)]) pane = v;
            else if (!paneBorder && [v isKindOfClass:RTClass(RTRadianPaneBorder)]) paneBorder = v;
        }
    }

    if (hasBezel && pane) {
        // Reveal ShellMaterialView behind the carved top-left ear without touching it per frame.
        if (open && !_cutoutActive) {
            // Lift ShellMaterialView's pane cutout mask (on NativeMaterial.MaterialView) and tint cutout paths
            // so the exact native vibrancy + tints fill the carved top-left ear seamlessly.
            NSView *mat = RTObject(shell, "material");
            _savedTintLayers = [NSMutableArray array];
            _savedTintPaths = [NSMutableArray array];
            [CATransaction begin];
            CATransaction.disableActions = YES;
            for (NSView *s1 in mat.subviews) {
                for (NSView *s2 in s1.subviews) {
                    if (s2.layer.mask && !_savedMaterialMask) {
                        _savedMaterialLayer = s2.layer;
                        _savedMaterialMask = s2.layer.mask;
                        s2.layer.mask = nil;
                    }
                }
                if (s1.layer.mask && !_savedMaterialMask) {
                    _savedMaterialLayer = s1.layer;
                    _savedMaterialMask = s1.layer.mask;
                    s1.layer.mask = nil;
                }
                for (CALayer *sl in s1.layer.sublayers) {
                    if ([sl isKindOfClass:CAShapeLayer.class]) {
                        CAShapeLayer *shape = (CAShapeLayer *)sl;
                        [_savedTintLayers addObject:shape];
                        [_savedTintPaths addObject:shape.path ? (__bridge id)shape.path : NSNull.null];
                        CGPathRef full = CGPathCreateWithRect(shape.bounds, NULL);
                        shape.path = full;
                        CGPathRelease(full);
                    }
                }
            }
            [CATransaction commit];
            _paneMaskLayer = [CAShapeLayer layer];
            _paneMaskLayer.frame = pane.bounds;
            _paneMaskLayer.fillColor = NSColor.blackColor.CGColor;
            pane.wantsLayer = YES;
            pane.layer.mask = _paneMaskLayer;
            _maskedPane = pane;
            if (paneBorder) {
                _borderMaskLayer = [CAShapeLayer layer];
                _borderMaskLayer.frame = paneBorder.bounds;
                _borderMaskLayer.fillColor = NSColor.blackColor.CGColor;
                paneBorder.wantsLayer = YES;
                paneBorder.layer.mask = _borderMaskLayer;
                _maskedPaneBorder = paneBorder;
            }
            _cutoutActive = YES;
        }

        CGPathRef closedPaneP = CreatePaneCutoutPath(pane.bounds.size, 0.0, pR, ear.width - bx, ear.height - by, r, f, NO, pane.isFlipped);
        CGPathRef openPaneP = CreatePaneCutoutPath(pane.bounds.size, 0.0, pR, ear.width - bx, ear.height - by, r, f, YES, pane.isFlipped);
        CGPathRef closedBorderMaskP = paneBorder ? CreatePaneCutoutPath(paneBorder.bounds.size, 1.0, pR, ear.width - bx, ear.height - by, r, f, NO, paneBorder.isFlipped) : NULL;
        CGPathRef openBorderMaskP = paneBorder ? CreatePaneCutoutPath(paneBorder.bounds.size, 1.0, pR, ear.width - bx, ear.height - by, r, f, YES, paneBorder.isFlipped) : NULL;
        CGPathRef closedEdgeP = CreateEarBorderPath(_earHost.bounds.size, bx, by, pR, ear.width, ear.height, r, f, YES, NO);
        CGPathRef openEdgeP = CreateEarBorderPath(_earHost.bounds.size, bx, by, pR, ear.width, ear.height, r, f, YES, YES);

        if (reduced) {
            [CATransaction begin];
            CATransaction.disableActions = YES;
            [_earHost.layer removeAllAnimations];
            _earHost.layer.transform = CATransform3DIdentity;
            _earHost.layer.opacity = open ? 1.0f : 0.0f;
            _earHost.hidden = !open;
            _borderLayer.path = open ? openEdgeP : closedEdgeP;
            if (open) {
                _paneMaskLayer.path = openPaneP;
                _borderMaskLayer.path = openBorderMaskP;
            } else {
                [self clearBezelCutout];
            }
            for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
                NSView *btn = [shell.window standardWindowButton:kind];
                if (!btn) continue;
                [btn.layer removeAnimationForKey:@"rtEarTransform"];
                [btn.layer removeAnimationForKey:@"rtEarOpacity"];
                btn.layer.transform = CATransform3DIdentity;
                btn.layer.opacity = open ? 1.0f : 0.0f;
            }
            [CATransaction commit];
            if (!open) [self parkTrafficLightsOffscreen];
        } else {
            CAShapeLayer *panePres = (CAShapeLayer *)(_paneMaskLayer.presentationLayer ?: _paneMaskLayer);
            CGPathRef curPaneP = (open && !_paneMaskLayer.path) ? closedPaneP : (panePres.path ?: closedPaneP);
            CAShapeLayer *bmPres = (CAShapeLayer *)(_borderMaskLayer.presentationLayer ?: _borderMaskLayer);
            CGPathRef curBorderMaskP = (open && !_borderMaskLayer.path) ? closedBorderMaskP : (bmPres.path ?: closedBorderMaskP);
            CAShapeLayer *edgePres = (CAShapeLayer *)(_borderLayer.presentationLayer ?: _borderLayer);
            CGPathRef curEdgeP = (open && _earHost.layer.opacity < 0.01f) ? closedEdgeP : (edgePres.path ?: closedEdgeP);
            float curEarOp = (_earHost.layer.presentationLayer ?: _earHost.layer).opacity;

            [CATransaction begin];
            CATransaction.disableActions = YES;

            __weak typeof(self) weak = self;
            [CATransaction setCompletionBlock:^{
                RTTrafficEarView *strong = weak;
                if (!strong || strong.animGen != gen || strong.isOpen) return;
                strong.earHost.hidden = YES;
                [strong clearBezelCutout];
                [strong parkTrafficLightsOffscreen];
            }];

            _earHost.layer.transform = CATransform3DIdentity;
            _earHost.layer.opacity = open ? 1.0f : 0.0f;
            CABasicAnimation *earFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
            earFade.fromValue = @(curEarOp);
            earFade.toValue = @(open ? 1.0f : 0.0f);
            earFade.duration = open ? 0.12 : 0.16;
            earFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [_earHost.layer addAnimation:earFade forKey:@"rtEarOpacity"];

            if (_paneMaskLayer) {
                _paneMaskLayer.path = open ? openPaneP : closedPaneP;
                [_paneMaskLayer addAnimation:EarSpring(@"path", (__bridge id)curPaneP, (__bridge id)(open ? openPaneP : closedPaneP)) forKey:@"rtEarPath"];
            }
            if (_borderMaskLayer && closedBorderMaskP && openBorderMaskP) {
                _borderMaskLayer.path = open ? openBorderMaskP : closedBorderMaskP;
                [_borderMaskLayer addAnimation:EarSpring(@"path", (__bridge id)curBorderMaskP, (__bridge id)(open ? openBorderMaskP : closedBorderMaskP)) forKey:@"rtEarPath"];
            }
            _borderLayer.path = open ? openEdgeP : closedEdgeP;
            [_borderLayer addAnimation:EarSpring(@"path", (__bridge id)curEdgeP, (__bridge id)(open ? openEdgeP : closedEdgeP)) forKey:@"rtEarPath"];

            for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
                NSView *btn = [shell.window standardWindowButton:kind];
                if (!btn) continue;
                btn.wantsLayer = YES;
                CALayer *bp = btn.layer.presentationLayer ?: btn.layer;
                CATransform3D curBtnXform = open && bp.opacity < 0.01f ? closedBtnXform : bp.transform;
                float curBtnOpacity = open && bp.opacity < 0.01f ? 0.0f : bp.opacity;
                CATransform3D targetBtnXform = open ? CATransform3DIdentity : closedBtnXform;
                float targetBtnOpacity = open ? 1.0f : 0.0f;

                btn.layer.transform = targetBtnXform;
                btn.layer.opacity = targetBtnOpacity;
                [btn.layer addAnimation:EarSpring(@"transform", [NSValue valueWithCATransform3D:curBtnXform], [NSValue valueWithCATransform3D:targetBtnXform]) forKey:@"rtEarTransform"];
                CABasicAnimation *btnFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
                btnFade.fromValue = @(curBtnOpacity);
                btnFade.toValue = @(targetBtnOpacity);
                btnFade.duration = open ? 0.14 : 0.12;
                btnFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
                [btn.layer addAnimation:btnFade forKey:@"rtEarOpacity"];
            }

            [CATransaction commit];
        }

        CGPathRelease(closedPaneP);
        CGPathRelease(openPaneP);
        if (closedBorderMaskP) CGPathRelease(closedBorderMaskP);
        if (openBorderMaskP) CGPathRelease(openBorderMaskP);
        CGPathRelease(closedEdgeP);
        CGPathRelease(openEdgeP);
        return;
    }

    if (reduced) {
        [CATransaction begin];
        CATransaction.disableActions = YES;
        [_earHost.layer removeAllAnimations];
        _earHost.layer.transform = open ? CATransform3DIdentity : closedEarXform;
        _earHost.layer.opacity = open ? 1.0f : 0.0f;
        _earHost.hidden = !open;
        for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
            NSView *btn = [shell.window standardWindowButton:kind];
            if (!btn) continue;
            [btn.layer removeAnimationForKey:@"rtEarTransform"];
            [btn.layer removeAnimationForKey:@"rtEarOpacity"];
            btn.layer.transform = CATransform3DIdentity;
            btn.layer.opacity = open ? 1.0f : 0.0f;
        }
        [CATransaction commit];
        if (!open) [self parkTrafficLightsOffscreen];
        return;
    }

    // Pure GPU Core Animation spring — runs at native 120Hz ProMotion refresh in WindowServer with zero CPU churn.
    CALayer *earPres = _earHost.layer.presentationLayer ?: _earHost.layer;
    CATransform3D curEarXform = earPres.transform;
    float curEarOpacity = earPres.opacity;
    if (open && curEarOpacity < 0.01f) {
        curEarXform = closedEarXform;
        curEarOpacity = 0.0f;
    }

    CATransform3D targetEarXform = open ? CATransform3DIdentity : closedEarXform;
    float targetEarOpacity = open ? 1.0f : 0.0f;

    [CATransaction begin];
    CATransaction.disableActions = YES;
    __weak typeof(self) weak = self;
    [CATransaction setCompletionBlock:^{
        RTTrafficEarView *strong = weak;
        if (!strong || strong.animGen != gen || strong.isOpen) return;
        strong.earHost.hidden = YES;
        [strong parkTrafficLightsOffscreen];
    }];

    _earHost.layer.transform = targetEarXform;
    _earHost.layer.opacity = targetEarOpacity;
    [_earHost.layer addAnimation:EarSpring(@"transform", [NSValue valueWithCATransform3D:curEarXform], [NSValue valueWithCATransform3D:targetEarXform]) forKey:@"rtEarTransform"];
    CABasicAnimation *earFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    earFade.fromValue = @(curEarOpacity);
    earFade.toValue = @(targetEarOpacity);
    earFade.duration = open ? 0.14 : 0.16;
    earFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_earHost.layer addAnimation:earFade forKey:@"rtEarOpacity"];

    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSView *btn = [shell.window standardWindowButton:kind];
        if (!btn) continue;
        btn.wantsLayer = YES;
        CALayer *bp = btn.layer.presentationLayer ?: btn.layer;
        CATransform3D curBtnXform = open && bp.opacity < 0.01f ? closedBtnXform : bp.transform;
        float curBtnOpacity = open && bp.opacity < 0.01f ? 0.0f : bp.opacity;
        CATransform3D targetBtnXform = open ? CATransform3DIdentity : closedBtnXform;
        float targetBtnOpacity = open ? 1.0f : 0.0f;

        btn.layer.transform = targetBtnXform;
        btn.layer.opacity = targetBtnOpacity;
        [btn.layer addAnimation:EarSpring(@"transform", [NSValue valueWithCATransform3D:curBtnXform], [NSValue valueWithCATransform3D:targetBtnXform]) forKey:@"rtEarTransform"];
        CABasicAnimation *btnFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        btnFade.fromValue = @(curBtnOpacity);
        btnFade.toValue = @(targetBtnOpacity);
        btnFade.duration = open ? 0.14 : 0.12;
        btnFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [btn.layer addAnimation:btnFade forKey:@"rtEarOpacity"];
    }

    [CATransaction commit];
}

- (void)syncWithShell {
    NSView *shell = _shell;
    BOOL active = sOn && shell && IsCompact(shell) && TitleBar(shell) != nil;
    if (active == _earActive) {
        if (active) {
            [self refreshStaticGeometry];
            if (_isOpen) {
                [self updateOpenCutoutBounds];
                NSView *bar = TitleBar(shell);
                if (bar) [self placeTrafficLightsAtHomeInBar:bar];
            } else {
                [self parkTrafficLightsOffscreen];
            }
        }
        return;
    }
    _earActive = active;
    _geometryValid = NO;
    if (!active) {
        _animGen++;
        [_dwellTimer invalidate];
        _dwellTimer = nil;
        _pointerInside = NO;
        _isOpen = NO;
        _earHost.hidden = YES;
        self.hidden = YES;
        [self clearBezelCutout];
        NSView *bar = TitleBar(shell);
        if (bar) [self placeTrafficLightsAtHomeInBar:bar];
        for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
            NSView *btn = [shell.window standardWindowButton:kind];
            if (!btn) continue;
            [btn.layer removeAnimationForKey:@"rtEarTransform"];
            [btn.layer removeAnimationForKey:@"rtEarOpacity"];
            btn.layer.transform = CATransform3DIdentity;
            btn.layer.opacity = 1.0f;
            btn.alphaValue = 1.0;
        }
        return;
    }
    self.hidden = NO;
    if (self.superview != shell) [shell addSubview:self positioned:NSWindowAbove relativeTo:nil];
    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSView *btn = [shell.window standardWindowButton:kind];
        if (btn) btn.wantsLayer = YES;
    }
    _isOpen = NO;
    _earHost.hidden = YES;
    _earHost.layer.opacity = 0.0f;
    [self refreshStaticGeometry];
    [self parkTrafficLightsOffscreen];
}

@end

static RTTrafficEarView *TrafficEarFor(NSView *shell, BOOL create) {
    RTTrafficEarView *ear = objc_getAssociatedObject(shell, kTrafficEar);
    if (!ear && create && shell) {
        ear = [[RTTrafficEarView alloc] initWithShell:shell];
        objc_setAssociatedObject(shell, kTrafficEar, ear, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return ear;
}

static void SyncTrafficEar(NSView *shell) {
    BOOL want = sOn && IsCompact(shell) && TitleBar(shell) != nil;
    RTTrafficEarView *ear = TrafficEarFor(shell, want);
    if (ear) [ear syncWithShell];
}

static void RemoveTrafficEar(NSView *shell) {
    RTTrafficEarView *ear = objc_getAssociatedObject(shell, kTrafficEar);
    if (!ear) return;
    [ear teardown];
    objc_setAssociatedObject(shell, kTrafficEar, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
    TrackSidebarLayer(shell, YES);
    for (NSView *view in shell.subviews) if (Moves(shell, view)) Put(shell, view);
    PlaceLeading(shell);
    ForBars(shell, ^(NSView *bar) { PlaceBar(shell, bar); });
    SyncTrafficEar(shell);
    MirrorInside([(NSView *)RTObject(shell, "material") layer], YES);
    RoundPages(shell, YES);
    busy = NO;
}

static void PutBack(NSView *shell) {
    RTSetBool(RTObject(shell, "resizeHandle"), "growsLeading", NO);
    TrackSidebarLayer(shell, NO);
    RemoveTrafficEar(shell);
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
    MirrorInside([(NSView *)RTObject(shell, "material") layer], NO);
    RoundPages(shell, NO);
    [shell setNeedsLayout:YES];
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

/// In Compact mode, Radian repositions the traffic lights whenever the sidebar opens, closes, or resizes.
/// Keep them under our top-left corner ear's control so they never move to the right or pop out over the page.
static void HookButtons(void) {
    Class class = NSClassFromString(@"NSTitlebarView");
    SEL selector = @selector(convertPoint:fromView:);
    Method method = class ? class_getInstanceMethod(class, selector) : NULL;
    if (!method) return;
    sOrigTitlebarConvert = (void *)method_getImplementation(method);
    IMP ours = imp_implementationWithBlock(^NSPoint(NSView *bar, NSPoint point, NSView *view) {
        NSView *shell = RT_CALLED_BY_RADIAN && sOn ? bar.window.contentView : nil;
        NSPoint converted = sOrigTitlebarConvert(bar, selector, point, view);
        if (shell && IsShell(shell) && IsCompact(shell) && TitleBar(shell) == bar) {
            RTTrafficEarView *ear = TrafficEarFor(shell, YES);
            if (ear.earActive) {
                if (!ear.isOpen) {
                    converted.x = -10000;
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (ear.earActive && ear.isOpen) {
                            NSView *tb = TitleBar(shell);
                            if (tb) [ear placeTrafficLightsAtHomeInBar:tb];
                        }
                    });
                }
            }
        }
        return converted;
    });
    if (!class_addMethod(class, selector, ours, method_getTypeEncoding(method))) sOrigTitlebarConvert = (void *)method_setImplementation(method, ours);

    // AppKit's NSThemeFrame resets standard window buttons to default macOS (9, 9) insets on hover/layout.
    // Intercept _NSThemeWidget frame updates so our concentric (26, 26) + 23pt placement (or offscreen park) sticks.
    Class widgetClass = NSClassFromString(@"NSThemeWidget") ?: NSClassFromString(@"_NSThemeWidget");
    if (widgetClass) {
        NSPoint (^adjustWidgetOrigin)(NSView *, NSPoint) = ^NSPoint(NSView *btn, NSPoint origin) {
            if (sSettingTrafficLights || !sOn) return origin;
            NSWindow *win = btn.window;
            NSView *shell = win.contentView;
            if (!shell || !IsShell(shell) || !IsCompact(shell)) return origin;
            RTTrafficEarView *ear = TrafficEarFor(shell, NO);
            if (!ear || !ear.earActive) return origin;
            for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
                if ([win standardWindowButton:kind] == btn) {
                    if (!ear.isOpen) return NSMakePoint(-10000, origin.y);
                    NSView *bar = btn.superview;
                    return bar ? [ear homeOriginInBar:bar forButton:kind] : origin;
                }
            }
            return origin;
        };

        SEL originSel = @selector(setFrameOrigin:);
        Method originM = class_getInstanceMethod(widgetClass, originSel);
        if (originM) {
            __block void (*origSetOrigin)(id, SEL, NSPoint) = (void *)method_getImplementation(originM);
            IMP originOurs = imp_implementationWithBlock(^(NSView *btn, NSPoint pt) {
                origSetOrigin(btn, originSel, adjustWidgetOrigin(btn, pt));
            });
            if (!class_addMethod(widgetClass, originSel, originOurs, method_getTypeEncoding(originM))) {
                origSetOrigin = (void *)method_setImplementation(originM, originOurs);
            }
        }

        // NSThemeFrame -_updateButtonPositions calls -[_NSThemeWidget setFrameOrigin:ignoreRentry:], bypassing setFrameOrigin:.
        SEL reentrySel = NSSelectorFromString(@"setFrameOrigin:ignoreRentry:");
        Method reentryM = class_getInstanceMethod(widgetClass, reentrySel);
        if (reentryM) {
            __block void (*origReentry)(id, SEL, NSPoint, BOOL) = (void *)method_getImplementation(reentryM);
            IMP reentryOurs = imp_implementationWithBlock(^(NSView *btn, NSPoint pt, BOOL ignore) {
                origReentry(btn, reentrySel, adjustWidgetOrigin(btn, pt), ignore);
            });
            if (!class_addMethod(widgetClass, reentrySel, reentryOurs, method_getTypeEncoding(reentryM))) {
                origReentry = (void *)method_setImplementation(reentryM, reentryOurs);
            }
        }

        SEL frameSel = @selector(setFrame:);
        Method frameM = class_getInstanceMethod(widgetClass, frameSel);
        if (frameM) {
            __block void (*origSetFrame)(id, SEL, NSRect) = (void *)method_getImplementation(frameM);
            IMP frameOurs = imp_implementationWithBlock(^(NSView *btn, NSRect r) {
                r.origin = adjustWidgetOrigin(btn, r.origin);
                origSetFrame(btn, frameSel, r);
            });
            if (!class_addMethod(widgetClass, frameSel, frameOurs, method_getTypeEncoding(frameM))) {
                origSetFrame = (void *)method_setImplementation(frameM, frameOurs);
            }
        }
    }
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
    HookSidebarLayer();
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
        if (TitleBar(shell) && !close.hidden && close.alphaValue > 0.1 && NSMinX(close.superview.frame) >= 0) {
            CGFloat x = NSMinX([close convertRect:close.bounds toView:nil]);
            if (x > width / 2) return @"the window’s buttons moved to the right";
        }
        if (patch->on && TitleBar(shell) && IsCompact(shell) && !TrafficEarFor(shell, NO).earActive) {
            return @"the top-left traffic light ear isn’t active";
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
