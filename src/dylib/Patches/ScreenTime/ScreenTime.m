// Every page gets a view over it, which covers it when Screen Time says so. There are two sides to that:
// - Apple's STWebpageController counts the time on a page and covers it once a limit is reached. Private pages never get
//   one: its suppressUsageRecording only keeps them out of STWebHistory, and macOS still saves their addresses. A page is
//   private unless Radian's list of normal profiles has its profile.
// - Blocked websites are in another part of macOS, which that doesn't look at. Safari asks WebContentRestrictions, and so
//   does this. It only answers, so private pages are asked about too.
#import "StdPatch/CEF.h"
#import "RadianTweaks-Swift.h"
#import <ScreenTime/ScreenTime.h>
#import <WebKit/WebKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

// Radian's own, and its bridge to CEF.
@interface NSObject (RTScreenTime)
- (NSObject *)profile;
- (NSObject *)delegate;
- (void)setAudioMuted:(BOOL)muted;
- (void)sessionDidClose;
- (void)sessionDidChangeAddress:(NSString *)address;
- (void)sessionPictureInPictureMediaDidChange:(NSDictionary *)media;
- (void)clearHistoryWithCompletion:(void (^)(void))done;
- (void)clearBrowsingDataWithCompletion:(void (^)(void))done;
- (void)profileHistoryDidDeleteURLs:(NSArray<NSString *> *)addresses from:(double)from to:(double)to all:(BOOL)all;
// WebContentRestrictions, which has no public side on a Mac. It answers before it returns.
- (void)evaluateURL:(NSURL *)url withCompletion:(void (^)(BOOL blocked, NSData *notice))answer;
@end

static RTPatch *sPatch;

/// The address without what a site or a person put after it. Nil if it isn't a website.
static NSURL *Reported(NSString *address) {
    NSURLComponents *parts = [NSURLComponents componentsWithString:address ?: @""];
    if (![@[ @"http", @"https" ] containsObject:parts.scheme.lowercaseString ?: @""] || !parts.host.length) return nil;
    parts.query = parts.fragment = parts.user = parts.password = nil;
    return parts.URL;
}

/// Answers on the main thread, with Apple's page to show instead if the website is blocked.
static void AskFilter(NSURL *url, void (^answer)(NSData *notice)) {
    static dispatch_queue_t queue;
    static NSObject *filter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.radiantweaks.screentime", DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL); });
    dispatch_async(queue, ^{
        if (!filter) {
            dlopen("/System/Library/PrivateFrameworks/WebContentRestrictions.framework/WebContentRestrictions", RTLD_LAZY);
            filter = [NSClassFromString(@"WCRBrowserEngineClient") new];
        }
        if (![filter respondsToSelector:@selector(evaluateURL:withCompletion:)]) return;
        [filter evaluateURL:url withCompletion:^(BOOL blocked, NSData *notice) {
            NSData *shown = blocked ? notice ?: NSData.data : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ answer(shown); });
        }];
    });
}

#pragma mark Pages

@interface RTTimedPage : NSView
/// Counts the time. Nil for a private page.
@property (readonly) STWebpageController *controller;
@property NSURL *url;
/// The whole address, which only the filter gets.
@property (nonatomic) NSURL *address;
/// Nil for a private page.
@property NSString *profile;
/// What Radian says about the page's video.
@property NSDictionary *media;
- (void)report;
- (void)askFilter;
- (void)end;
@end

@implementation RTTimedPage {
    __weak NSObject *_session;
    BOOL _muted;  // by this
    BOOL _ready;
    WKWebView *_notice;  // while the website is blocked
    NSData *_shown;
}

- (instancetype)initWithSession:(NSObject *)session in:(NSView *)container {
    self = [super initWithFrame:container.bounds];
    _session = session;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    return self;
}

- (void)load {
    if (_controller) return;
    _controller = [STWebpageController new];
    _controller.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_controller addObserver:self forKeyPath:@"URLIsBlocked" options:0 context:NULL];
    [self showWhenLoaded:50];
}

- (void)showWhenLoaded:(int)tries {
    if (_controller.view.subviews.count || !tries) {
        _ready = YES;
        _controller.view.frame = self.bounds;
        [self addSubview:_controller.view positioned:NSWindowBelow relativeTo:_notice];
        return [self report];
    }
    __weak RTTimedPage *page = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [page showWhenLoaded:tries - 1]; });
}

- (void)dealloc { [_controller removeObserver:self forKeyPath:@"URLIsBlocked"]; }

- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (NSThread.isMainThread) [self blockedChanged];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self blockedChanged]; });
}

- (BOOL)blocked { return _notice || _controller.URLIsBlocked; }

- (void)askFilter {
    NSURL *asked = _address;
    __weak RTTimedPage *weak = self;
    AskFilter(asked, ^(NSData *notice) {
        RTTimedPage *page = weak;
        if ([page.address isEqual:asked]) [page showNotice:notice];
    });
}

- (void)showNotice:(NSData *)notice {
    if (_shown == notice || [_shown isEqual:notice]) return;
    _shown = notice;
    if (!notice) {
        [_notice removeFromSuperview];
        _notice = nil;
    } else {
        if (!_notice) {
            WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
            configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
            _notice = [[WKWebView alloc] initWithFrame:self.bounds configuration:configuration];
            _notice.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            _notice.underPageBackgroundColor = NSColor.textBackgroundColor;  // the page's own
            [self addSubview:_notice];
        }
        [_notice loadData:notice MIMEType:@"text/html" characterEncodingName:@"utf-8" baseURL:[NSURL URLWithString:@"about:blank"]];
    }
    self.needsDisplay = YES;
    [self report];
    [self blockedChanged];
}

/// Covers the page before the notice has loaded.
- (void)drawRect:(NSRect)rect {
    if (!_notice) return;
    [NSColor.textBackgroundColor setFill];
    NSRectFill(rect);
}

/// Apple's view lets every click through to what's below it, also while it covers the page.
- (NSView *)hitTest:(NSPoint)point {
    if (!self.blocked || ![super hitTest:point]) return nil;
    if (_notice) return [super hitTest:point];
    NSPoint inside = [_controller.view convertPoint:point fromView:self.superview];
    for (NSView *view in _controller.view.subviews.reverseObjectEnumerator) {
        NSView *hit = [view hitTest:inside];
        if (hit) return hit;
    }
    return self;
}
- (BOOL)mouseDownCanMoveWindow { return NO; }

/// Tells Apple's side. Its view starts loading once when it's made and again when it's shown, and the first of those
/// two would go on counting after the page is gone. So it's only shown, and told anything, when it has loaded.
- (void)report {
    if (_profile) [self load];
    if (!_ready || !_profile) return;
    // A blocked website isn't being used.
    NSURL *url = _notice ? nil : _url;
    // Or the new site would get the old one's video.
    if (![_controller.URL.host isEqual:url.host]) _controller.URLIsPlayingVideo = _controller.URLIsPictureInPicture = NO;
    _controller.profileIdentifier = _profile;
    if (_controller.URL != url && ![_controller.URL isEqual:url]) _controller.URL = url;
    // Time also counts while a video plays in a window that isn't in front.
    _controller.URLIsPlayingVideo = [_media[@"hasMetadata"] boolValue] && ![_media[@"paused"] boolValue];
    _controller.URLIsPictureInPicture = [_media[@"active"] boolValue];
}

- (void)blockedChanged {
    if (!self.blocked) return [self unmute];
    // The page would still get what's typed.
    NSView *focused = (NSView *)self.window.firstResponder;
    if ([focused isKindOfClass:NSView.class] && [focused isDescendantOf:self.superview] && ![focused isDescendantOf:self]) [self.window makeFirstResponder:nil];
    int browser = RTBrowserIn(self.superview);
    static int last = 1 << 27;  // far from the numbers others use
    NSDictionary *pause = @{ @"id" : @(++last), @"method" : @"Runtime.evaluate", @"params" : @{ @"expression" : @"document.querySelectorAll('video, audio').forEach((each) => each.pause())" } };
    if (browser) RTBrowserSend(browser, [NSJSONSerialization dataWithJSONObject:pause options:0 error:nil]);
    // Players inside a frame, and ones that start again.
    for (RTBrowserWindow *window in RTBrowserWindow.all) for (RTRadianTab *tab in window.tabs) {
        if (tab.session != _session || tab.muted) continue;
        [tab.bridge setAudioMuted:YES];
        _muted = YES;
    }
}

- (void)unmute {
    if (_muted) [RTObject(_session, "bridge") setAudioMuted:NO];
    _muted = NO;
}

- (void)end {
    [self unmute];
    _url = _address = nil;
    [self report];
    [self removeFromSuperview];
}

@end

static const void *kPage = &kPage, *kMedia = &kMedia;
static RTTimedPage *PageOf(NSObject *session) { return objc_getAssociatedObject(session, kPage); }

static void End(NSObject *session) {
    [PageOf(session) end];
    objc_setAssociatedObject(session, kPage, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void Update(NSObject *session, NSString *address) {
    NSObject *bridge = RTObject(session, "bridge");
    NSView *container = RTObject(session, "container");
    NSURL *url = Reported(address);
    if (!url || !bridge || !container) return End(session);
    RTTimedPage *page = PageOf(session);
    if (!page) {
        page = [[RTTimedPage alloc] initWithSession:session in:container];
        page.media = objc_getAssociatedObject(session, kMedia);
        objc_setAssociatedObject(session, kPage, page, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [container addSubview:page];
    } else if (![page.url.host isEqual:url.host]) {
        page.media = nil;
    }
    page.url = url;
    page.address = [NSURL URLWithString:address];
    page.profile = [RTProfiles identifierOf:bridge.profile.delegate];
    [page report];
    [page askFilter];
}

/// Its time on websites in Screen Time. What's deleted from its history goes from there too, like in Safari. Nil for a private profile.
static STWebHistory *HistoryOf(NSObject *engine) {
    NSString *profile = [RTProfiles identifierOf:engine];
    return profile ? [[STWebHistory alloc] initWithProfileIdentifier:profile] : nil;
}

#pragma mark Tweak

static BOOL Available(void) {
    Class session = RTClass(RTRadianSession), profile = RTClass(RTRadianEngineProfile), bridge = RTClass(RTRadianBridgeProfile);
    return [session instancesRespondToSelector:@selector(sessionDidChangeAddress:)] && [session instancesRespondToSelector:@selector(sessionDidClose)]
        && [profile instancesRespondToSelector:@selector(profileHistoryDidDeleteURLs:from:to:all:)]
        && [bridge instancesRespondToSelector:@selector(clearHistoryWithCompletion:)] && [bridge instancesRespondToSelector:@selector(clearBrowsingDataWithCompletion:)];
}

static void Install(RTPatch *patch) {
    sPatch = patch;
    // Someone may be back from changing what's blocked.
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        for (RTBrowserWindow *window in RTBrowserWindow.all) for (RTRadianTab *tab in window.tabs) [PageOf(tab.session) askFilter];
    }];
    __block void (*address)(id, SEL, NSString *);
    address = (void *)RTHook(RTRadianSession, @selector(sessionDidChangeAddress:), imp_implementationWithBlock(^(NSObject *session, NSString *to) {
        address(session, @selector(sessionDidChangeAddress:), to);
        if (sPatch->on) Update(session, to);
    }));
    __block void (*closed)(id, SEL);
    closed = (void *)RTHook(RTRadianSession, @selector(sessionDidClose), imp_implementationWithBlock(^(NSObject *session) {
        End(session);
        closed(session, @selector(sessionDidClose));
    }));
    if ([RTClass(RTRadianSession) instancesRespondToSelector:@selector(sessionPictureInPictureMediaDidChange:)]) {
        __block void (*media)(id, SEL, NSDictionary *);
        media = (void *)RTHook(RTRadianSession, @selector(sessionPictureInPictureMediaDidChange:), imp_implementationWithBlock(^(NSObject *session, NSDictionary *now) {
            media(session, @selector(sessionPictureInPictureMediaDidChange:), now);
            objc_setAssociatedObject(session, kMedia, now, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            PageOf(session).media = now;
            [PageOf(session) report];
        }));
    }
    // Radian clears a profile's history with these two. It hears about everything else that deletes some.
    for (NSString *name in @[ @"clearHistoryWithCompletion:", @"clearBrowsingDataWithCompletion:" ]) {
        SEL clear = NSSelectorFromString(name);
        __block void (*cleared)(id, SEL, id);
        cleared = (void *)RTHook(RTRadianBridgeProfile, clear, imp_implementationWithBlock(^(NSObject *bridge, id done) {
            [HistoryOf(bridge.delegate) deleteAllHistory];
            cleared(bridge, clear, done);
        }));
    }
    __block void (*deleted)(id, SEL, NSArray *, double, double, BOOL);
    deleted = (void *)RTHook(RTRadianEngineProfile, @selector(profileHistoryDidDeleteURLs:from:to:all:), imp_implementationWithBlock(^(NSObject *engine, NSArray<NSString *> *addresses, double from, double to, BOOL all) {
        deleted(engine, @selector(profileHistoryDidDeleteURLs:from:to:all:), addresses, from, to, all);
        STWebHistory *history = HistoryOf(engine);
        if (all) return [history deleteAllHistory];
        // The addresses are the ones that have no visits left.
        if (to > from) [history deleteHistoryDuringInterval:[[NSDateInterval alloc] initWithStartDate:[NSDate dateWithTimeIntervalSince1970:from] endDate:[NSDate dateWithTimeIntervalSince1970:to]]];
        NSMutableSet<NSURL *> *urls = [NSMutableSet set];
        for (NSString *address in addresses) if (Reported(address)) [urls addObject:Reported(address)];
        for (NSURL *url in urls) [history deleteHistoryForURL:url];
    }));
}

/// Radian only loads a tab's page once it's shown, and that gives its address.
static BOOL HasPage(RTRadianTab *tab) { return tab.session && tab.container.subviews.count; }

static void Apply(RTPatch *patch) {
    for (RTBrowserWindow *window in RTBrowserWindow.all) for (RTRadianTab *tab in window.tabs) {
        if (!HasPage(tab)) continue;
        if (patch->on) Update(tab.session, tab.url);
        else End(tab.session);
    }
}

static NSString *Verify(RTPatch *patch) {
    for (RTBrowserWindow *window in RTBrowserWindow.all) for (RTRadianTab *tab in window.tabs) {
        if (!HasPage(tab)) continue;
        RTTimedPage *page = PageOf(tab.session);
        BOOL covered = patch->on && Reported(tab.url);
        if (page.controller && window.isPrivate) return @"a private page is in Screen Time";
        if (covered && (!page || (!page.controller && !window.isPrivate))) return @"a page isn't in Screen Time";
        if (!covered && page) return @"a page is still in Screen Time";
        if (page && (page.superview != tab.container || !NSEqualRects(page.frame, tab.container.bounds))) return @"a page isn't covered by Screen Time";
    }
    return nil;
}

RT_PATCH(ScreenTime) {
    .key = @"screenTime",
    .order = 125,
    .title = @"Screen Time",
    .detail = @"Counts time on websites, and covers ones you limit or block. Private windows aren’t counted.",
    .section = @"Websites",
    .color = RTColorGreen,
    .glyph = @"<path d='M12.5 8.5H31.5M12.5 35.5H31.5M15.5 8.5V12C15.5 17 21 18.5 21 22C21 25.5 15.5 27 15.5 32V35.5M28.5 8.5V12C28.5 17 23 18.5 23 22C23 25.5 28.5 27 28.5 32V35.5'/>",
    .classes = RTClasses(RTRadianSession, RTRadianEngineProfile, RTRadianBridgeProfile),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
