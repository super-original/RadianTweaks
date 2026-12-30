#import "StdPatch/StdPatch.h"
#import "Patches/CommandLine/Tabs.h"
#import "Patches/MediaControls/Volume.h"
#import "RadianTweaks-Swift.h"
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>

// Radian's browser engine tells macOS what's playing, for Control Center and the keys on the keyboard, and does what
// those ask. This listens in on the first and asks the same way, so it works on every site they work on.

@interface MPRemoteCommand (RTPrivate)
- (MPRemoteCommandEvent *)newCommandEvent NS_RETURNS_RETAINED;
- (MPRemoteCommandEvent *)newCommandEventWithPositionTime:(double)time NS_RETURNS_RETAINED;
- (void)invokeCommandWithEvent:(MPRemoteCommandEvent *)event completion:(void (^)(id))done;
@end

static BOOL Available(void) {
    return [MPNowPlayingInfoCenter instancesRespondToSelector:@selector(setNowPlayingInfo:)]
        && [MPRemoteCommand instancesRespondToSelector:@selector(newCommandEvent)] && [MPRemoteCommand instancesRespondToSelector:@selector(invokeCommandWithEvent:completion:)]
        && [MPChangePlaybackPositionCommand instancesRespondToSelector:@selector(newCommandEventWithPositionTime:)];
}

static void Send(MPRemoteCommand *command, MPRemoteCommandEvent *event) {
    if (command.enabled && event) [command invokeCommandWithEvent:event completion:^(id status) {}];
}

/// Every window's sidebar, also ones that are out of sight.
static NSHashTable<NSView *> *sColumns;

static void HookCenter(SEL selector, IMP (^make)(IMP original)) {
    Method method = class_getInstanceMethod(MPNowPlayingInfoCenter.class, selector);
    method_setImplementation(method, make(method_getImplementation(method)));
}

/// The highlight moves when another tab is shown.
static void WatchSelection(NSView *list) {
    NSView *highlight = RTObject(list, "selector");
    static const void *kWatched = &kWatched;
    if (!highlight || objc_getAssociatedObject(highlight, kWatched)) return;
    objc_setAssociatedObject(highlight, kWatched, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    highlight.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:RTPlayer.class selector:@selector(updateSoon) name:NSViewFrameDidChangeNotification object:highlight];
}

static void Install(RTPatch *patch) {
    sColumns = [NSHashTable weakObjectsHashTable];
    for (NSView *column in RTViews(RTRadianSidebar)) [sColumns addObject:column];
    for (NSView *list in RTViews(RTRadianTabList)) WatchSelection(list);

    HookCenter(@selector(setNowPlayingInfo:), ^(IMP original) {
        return imp_implementationWithBlock(^(MPNowPlayingInfoCenter *center, NSDictionary *info) {
            ((void (*)(id, SEL, id))original)(center, @selector(setNowPlayingInfo:), info);
            dispatch_async(dispatch_get_main_queue(), ^{ [RTPlayer changed]; });
        });
    });
    HookCenter(@selector(setPlaybackState:), ^(IMP original) {
        return imp_implementationWithBlock(^(MPNowPlayingInfoCenter *center, MPNowPlayingPlaybackState state) {
            ((void (*)(id, SEL, MPNowPlayingPlaybackState))original)(center, @selector(setPlaybackState:), state);
            dispatch_async(dispatch_get_main_queue(), ^{ [RTPlayer changed]; });
        });
    });

    __block void (*audio)(id, SEL, BOOL);
    audio = (void *)RTHook(RTRadianSession, @selector(sessionDidChangeAudioPlaying:), imp_implementationWithBlock(^(NSObject *session, BOOL playing) {
        audio(session, @selector(sessionDidChangeAudioPlaying:), playing);
        [RTPlayer session:session isPlaying:playing];
    }));
    __block void (*layout)(id, SEL);
    layout = (void *)RTHook(RTRadianSidebar, @selector(layout), imp_implementationWithBlock(^(NSView *column) {
        layout(column, @selector(layout));
        [sColumns addObject:column];
        [RTPlayerCard layOutIn:column];
        [RTPlayer updateSoon];
    }));
    // Radian only knows about its own views in there. Suggestions below the address bar can be on top of the card.
    __block NSView *(*hitTest)(id, SEL, NSPoint);
    hitTest = (void *)RTHook(RTRadianSidebar, @selector(hitTest:), imp_implementationWithBlock(^NSView *(NSView *column, NSPoint point) {
        NSView *hit = hitTest(column, @selector(hitTest:), point);
        NSView *under = [RTPlayerCard hitTest:[column convertPoint:point fromView:column.superview] in:column];
        return under && (!hit || hit == column || [hit isDescendantOf:RTObject(column, "list")]) ? under : hit;
    }));
    __block void (*layoutList)(id, SEL);
    layoutList = (void *)RTHook(RTRadianTabList, @selector(layout), imp_implementationWithBlock(^(NSView *list) {
        layoutList(list, @selector(layout));
        WatchSelection(list);
        [RTPlayer updateSoon];
    }));
    // Radian fades the tabs out at the bottom of this, so that ends up behind the card.
    __block void (*setFrame)(id, SEL, NSRect);
    setFrame = (void *)RTHook(RTRadianSpaces, @selector(setFrame:), imp_implementationWithBlock(^(NSView *spaces, NSRect frame) {
        setFrame(spaces, @selector(setFrame:), [RTPlayerCard frameOf:spaces from:frame]);
    }));

    RTPlayer.columns = ^{ return sColumns.allObjects; };
    RTPlayer.open = ^(RTRadianTab *tab) {
        RTShowTab(tab);
        NSWindow *window = tab.container.window;
        if (!window.keyWindow) [window makeKeyAndOrderFront:nil];
    };
    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    RTPlayer.play = ^(BOOL plays) {
        MPRemoteCommand *command = plays ? center.playCommand : center.pauseCommand;
        Send(command, [command newCommandEvent]);
    };
    RTPlayer.skip = ^(BOOL forward) {
        MPRemoteCommand *command = forward ? center.nextTrackCommand : center.previousTrackCommand;
        Send(command, [command newCommandEvent]);
    };
    RTPlayer.findVolume = ^(RTRadianTab *tab, void (^done)(double)) { RTFindVolume(tab.container, done); };
    RTPlayer.setVolume = ^(double volume, void (^done)(void)) { RTSetVolume(volume, done); };
    RTPlayer.seek = ^(double time) { Send(center.changePlaybackPositionCommand, [center.changePlaybackPositionCommand newCommandEventWithPositionTime:time]); };
}

static void Apply(RTPatch *patch) { RTPlayer.isOn = patch->on; }
static NSString *Verify(RTPatch *patch) { return [RTPlayer problem]; }

RT_PATCH(MediaControls) {
    .key = @"mediaControls",
    .order = 25,
    .title = @"Media Controls",
    .section = @"Sidebar",
    .color = RTColorBlue,
    .glyph = @"<path fill='white' d='M16.5 9.5V25.5L30 17.5Z'/><path opacity='0.55' d='M25 34H35.5'/><path d='M8.5 34H20'/>",
    .classes = RTClasses(RTRadianSidebar, RTRadianSpaces, RTRadianTabList, RTRadianSession),
    .available = Available,
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
