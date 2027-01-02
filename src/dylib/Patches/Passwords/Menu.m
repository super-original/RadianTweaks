#import "Patches/Passwords/Menu.h"

// As Radian lays out its row.
static const CGFloat kWidth = 275, kEdge = 6, kRowHeight = 44, kRowGap = 2, kCorner = 16, kGap = 8, kTallest = 5.5 * (kRowHeight + kRowGap);

static BOOL IsDark(NSView *view) {
    return [view.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
}

static BOOL IsReduced(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

@interface RTPasswordsFlipped : NSView
@end
@implementation RTPasswordsFlipped
- (BOOL)isFlipped { return YES; }
@end

#pragma mark Row

@interface RTPasswordsRow : NSView
@property (nonatomic, readonly) NSGlassEffectView *glass;
@property (nonatomic) BOOL active;
@property (nonatomic, copy) void (^onHover)(BOOL inside);
@property (nonatomic, copy) void (^onClick)(void);
@end

@implementation RTPasswordsRow {
    NSView *_radian;  // owns the layers
    CALayer *_highlight, *_returnKey, *_symbol;
    CATextLayer *_title, *_subtitle;
    NSImage *_image;  // the symbol's
    BOOL _busy, _dim;
}

- (instancetype)initWithItem:(NSDictionary *)item {
    if (!(self = [super initWithFrame:NSMakeRect(kEdge, 0, kWidth - 2 * kEdge, kRowHeight)])) return nil;
    _radian = [[RTClass(RTRadianPasswordRow) alloc] initWithFrame:NSZeroRect];
    [_radian viewDidChangeBackingProperties];  // lays it out, which it otherwise does in a window
    _glass = RTObject(_radian, "glass");
    _highlight = RTObject(_radian, "highlight");
    _returnKey = RTObject(_radian, "returnKey");
    _title = RTObject(_radian, "titleLayer");
    CALayer *icon = RTObject(_radian, "icon");
    if (![_glass isKindOfClass:NSGlassEffectView.class] || ![_title isKindOfClass:CATextLayer.class]
        || ![_highlight isKindOfClass:CALayer.class] || ![_returnKey isKindOfClass:CALayer.class] || ![icon isKindOfClass:CALayer.class]
        || !NSEqualSizes(_highlight.bounds.size, NSMakeSize(kWidth - 2 * kEdge, kRowHeight))) return nil;
    _busy = [item[@"busy"] boolValue];
    _dim = [item[@"dim"] boolValue];

    self.wantsLayer = YES;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    // Radian's have room for the edge of the glass.
    for (CALayer *layer in @[ _highlight, icon, _title, _returnKey ]) {
        layer.frame = CGRectOffset(layer.frame, -kEdge, -kEdge);
        [self.layer addSublayer:layer];
    }
    NSString *subtitle = item[@"subtitle"];
    _title.string = item[@"title"];
    if (subtitle.length) {
        _subtitle = [CATextLayer layer];
        _subtitle.font = (__bridge CFTypeRef)[NSFont systemFontOfSize:11];
        _subtitle.fontSize = 11;
        _subtitle.truncationMode = kCATruncationEnd;
        _subtitle.string = subtitle;
        [self.layer addSublayer:_subtitle];
        CGRect line = _title.frame;
        _title.frame = CGRectOffset(line, 0, -7);
        _subtitle.frame = CGRectMake(CGRectGetMinX(line), CGRectGetMinY(line) + 10, CGRectGetWidth(line), 14);
    }
    if (item[@"symbol"]) {
        _image = [[NSImage imageWithSystemSymbolName:item[@"symbol"] accessibilityDescription:nil]
            imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightRegular]];
        CALayer *mask = [CALayer layer];
        mask.contentsGravity = kCAGravityCenter;
        mask.frame = icon.bounds;
        _symbol = [CALayer layer];
        _symbol.frame = icon.frame;
        _symbol.mask = mask;
        [self.layer addSublayer:_symbol];
        icon.hidden = YES;
    }
    [CATransaction commit];

    if (_busy) {
        NSProgressIndicator *spinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(NSWidth(self.bounds) - 30, (kRowHeight - 16) / 2, 16, 16)];
        spinner.style = NSProgressIndicatorStyleSpinning;
        spinner.controlSize = NSControlSizeSmall;
        [spinner startAnimation:nil];
        [self addSubview:spinner];
    }
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityButtonRole;
    self.accessibilityLabel = subtitle.length ? [NSString stringWithFormat:@"%@, %@", item[@"title"], subtitle] : item[@"title"];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [self color];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)point { return NSPointInRect(point, self.frame) ? self : nil; }
- (void)mouseEntered:(NSEvent *)event { self.onHover(YES); }
- (void)mouseExited:(NSEvent *)event { self.onHover(NO); }
- (void)mouseDown:(NSEvent *)event {}
- (void)mouseUp:(NSEvent *)event {
    if (NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.visibleRect)) self.onClick();
}
- (BOOL)accessibilityPerformPress {
    self.onClick();
    return YES;
}

- (void)setActive:(BOOL)active {
    _active = active;
    [self color];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self color];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self sharpen];
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self sharpen];
}

- (void)sharpen {
    if (!self.window) return;
    CGFloat scale = self.window.backingScaleFactor;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _title.contentsScale = _subtitle.contentsScale = _symbol.mask.contentsScale = scale;
    _symbol.mask.contents = [_image layerContentsForContentsScale:scale];
    [CATransaction commit];
}

/// White on the highlight, which is all Radian's row ever is.
- (void)color {
    NSColor *ink = self.active || IsDark(self) ? NSColor.whiteColor : NSColor.blackColor;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _highlight.hidden = !self.active;
    _returnKey.hidden = !self.active || _busy;
    _title.foregroundColor = [ink colorWithAlphaComponent:_dim ? 0.6 : 1].CGColor;
    _subtitle.foregroundColor = [ink colorWithAlphaComponent:self.active ? 0.85 : 0.6].CGColor;
    _symbol.backgroundColor = [ink colorWithAlphaComponent:self.active ? 1 : 0.7].CGColor;
    [CATransaction commit];
}

@end

#pragma mark Menu

@implementation RTPasswordsMenu {
    NSArray<RTPasswordsRow *> *_rows;
    CGFloat _height;  // of everything in it
    BOOL _isClosing;
}

+ (BOOL)available {
    static BOOL available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ available = [[RTPasswordsRow alloc] initWithItem:@{ @"title" : @"" }] != nil; });
    return available;
}

- (instancetype)initWithItems:(NSArray<NSDictionary *> *)items selected:(NSInteger)selected {
    _height = 2 * kEdge + items.count * (kRowHeight + kRowGap) - kRowGap;
    if (!items.count || !(self = [super initWithFrame:NSMakeRect(0, 0, kWidth, _height)])) return nil;
    RTPasswordsFlipped *list = [[RTPasswordsFlipped alloc] initWithFrame:self.bounds];
    NSMutableArray *rows = [NSMutableArray array];
    __weak typeof(self) weak = self;
    for (NSUInteger i = 0; i < items.count; i++) {
        RTPasswordsRow *row = [[RTPasswordsRow alloc] initWithItem:items[i]];
        if (!row) return nil;
        [row setFrameOrigin:NSMakePoint(kEdge, kEdge + i * (kRowHeight + kRowGap))];
        row.onHover = ^(BOOL inside) { if (weak.onHover && weak.takesClicks) weak.onHover(inside ? (NSInteger)i : -1); };
        row.onClick = ^{ if (weak.onClick && weak.takesClicks) weak.onClick((NSInteger)i); };
        [list addSubview:row];
        [rows addObject:row];
    }
    _rows = rows;

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.verticalScrollElasticity = NSScrollElasticityNone;
    scroll.wantsLayer = YES;
    scroll.layer.cornerRadius = kCorner;
    scroll.layer.cornerCurve = kCACornerCurveContinuous;
    scroll.layer.masksToBounds = YES;
    scroll.documentView = list;

    NSGlassEffectView *glass = _rows.firstObject.glass;
    glass.frame = self.bounds;
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    glass.contentView = scroll;
    [self addSubview:glass];
    self.accessibilityElement = NO;
    self.accessibilityLabel = @"iCloud Passwords";
    self.selected = selected;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)takesClicks { return !_isClosing; }
- (NSView *)hitTest:(NSPoint)point { return _isClosing ? nil : [super hitTest:point]; }
- (void)mouseDown:(NSEvent *)event {}  // between rows, it isn't the page's

- (void)setSelected:(NSInteger)selected {
    _selected = selected;
    for (NSInteger i = 0; i < (NSInteger)_rows.count; i++) if (_rows[i].active != (i == selected)) _rows[i].active = i == selected;
}

- (BOOL)showAtField:(NSRect)field inViewport:(NSSize)viewport ofBrowser:(NSView *)browser replacing:(RTPasswordsMenu *)last {
    // Radian has a row ready in each page area, over the page. The CEF browser view extends behind
    // Simple mode's top toolbar (ShellToolbarSurfaceView), so inset the visible area below it.
    NSView *over = nil;
    for (NSView *each in RTViews(RTRadianPasswordRow)) if (each.superview && [browser isDescendantOf:each.superview]) over = each;
    NSView *area = over.superview ?: browser.superview;
    NSRect page = browser.visibleRect;
    if (!area || NSIsEmptyRect(page)) return NO;

    NSRect seen = [self flip:[area convertRect:page fromView:browser] in:area];
    for (NSView *sub in area.subviews) {
        if (sub.hidden || NSIsEmptyRect(sub.frame)) continue;
        if (![NSStringFromClass(sub.class) hasSuffix:@"ShellToolbarSurfaceView"]) continue;
        NSRect bar = [self flip:sub.frame in:area];
        if (NSMinY(bar) <= 1 && NSMaxY(bar) > NSMinY(seen) && NSMaxY(bar) < NSMaxY(seen)) {
            CGFloat inset = NSMaxY(bar) - NSMinY(seen);
            seen.origin.y += inset;
            seen.size.height -= inset;
        }
    }
    if (NSIsEmptyRect(seen)) return NO;

    CGFloat x = NSWidth(seen) / MAX(viewport.width, 1), y = NSHeight(seen) / MAX(viewport.height, 1);
    NSRect at = NSMakeRect(NSMinX(seen) + NSMinX(field) * x, NSMinY(seen) + NSMinY(field) * y, NSWidth(field) * x, NSHeight(field) * y);
    if (!NSIntersectsRect(NSInsetRect(at, -1, -1), seen)) return NO;

    CGFloat below = NSMaxY(seen) - kGap - (NSMaxY(at) + kGap), above = NSMinY(at) - kGap - (NSMinY(seen) + kGap);
    CGFloat height = MIN(_height, kTallest);
    BOOL isBelow = height <= below || below >= above;
    height = MIN(height, MAX(isBelow ? below : above, 2 * kEdge + kRowHeight));
    NSRect frame = NSMakeRect(MAX(NSMinX(seen) + kGap, MIN(NSMinX(at), NSMaxX(seen) - kWidth - kGap)),
                              isBelow ? NSMaxY(at) + kGap : NSMinY(at) - kGap - height, kWidth, height);

    // Radian gives its row the page's colors, not the window's.
    self.appearance = over.appearance;
    BOOL replaces = last.superview == area && last.takesClicks;
    if (replaces) [last removeFromSuperview];
    else [last close];
    self.frame = [self flip:frame in:area];
    [area addSubview:self positioned:NSWindowAbove relativeTo:over];
    if (replaces) return YES;

    self.alphaValue = 0;
    if (!IsReduced()) [self setFrameOrigin:[self flip:NSOffsetRect(frame, 0, isBelow ? -kGap : kGap) in:area].origin];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.2;
        context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
        self.animator.alphaValue = 1;
        [self.animator setFrameOrigin:[self flip:frame in:area].origin];
    }];
    return YES;
}

/// Between counting from the top and the way `area` counts.
- (NSRect)flip:(NSRect)rect in:(NSView *)area {
    if (!area.flipped) rect.origin.y = NSHeight(area.bounds) - NSMaxY(rect);
    return rect;
}

- (void)close {
    if (_isClosing) return;
    _isClosing = YES;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.12;
        self.animator.alphaValue = 0;
    } completionHandler:^{ [self removeFromSuperview]; }];
}

- (void)scrollToSelected {
    if (self.selected < 0) return;
    [_rows[self.selected] scrollRectToVisible:NSInsetRect(_rows[self.selected].bounds, 0, -kEdge)];
}

@end

#pragma mark Radian's own row

static BOOL (^sIsHidden)(void);
static NSWindow *(*Window)(NSView *, SEL);

/// Radian only shows it, and listens for Return, in the window in front.
static NSWindow *WindowForRow(NSView *row, SEL selector) {
    return RT_CALLED_BY_RADIAN && sIsHidden() ? nil : Window(row, selector);
}

void RTHideRadianPasswordRow(BOOL (^hidden)(void)) {
    sIsHidden = hidden;
    Window = (void *)RTHook(RTRadianPasswordRow, @selector(window), (IMP)WindowForRow);
}

void RTUpdateRadianPasswordRow(void) {
    for (NSView *row in RTViews(RTRadianPasswordRow)) {
        [row viewDidMoveToWindow];  // it stopped listening to its window
        [row setFrameSize:row.frame.size];
    }
}
