#import "Patches/AskPage/AskPage.h"
#import "StdPatch/CEF.h"
#import <objc/runtime.h>
#import "RadianTweaks-Swift.h"

// Observe only the requested browser, only until its reply. This doesn't start a
// navigation watch or install scripts in other pages.
static NSMutableDictionary<NSNumber *, void (^)(id)> *sPending;

static void Result(RTObserver *observer, RTCounted *browser, int message, int success, const void *json, size_t length) {
    void (^finish)(id) = sPending[@(message)];
    if (finish) {
        id reply = success && json ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:length] options:0 error:nil] : nil;
        id result = [reply isKindOfClass:NSDictionary.class] && !reply[@"exceptionDetails"] ? reply[@"result"] : nil;
        finish([result isKindOfClass:NSDictionary.class] ? result[@"value"] : nil);
    }
    RTRelease(browser);
}

void RTEvaluateFindPage(NSView *container, NSString *expression, void (^completion)(id)) {
    __block int browser = 0;
    [RTBrowsers() enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        if (RTBrowserView((int)index).superview == container) browser = (int)index, *stop = YES;
    }];
    if (!browser) return completion(nil);
    static RTObserver observer = { .result = Result };
    observer.base = RTObserverBase;
    RTCounted *registration = RTBrowserObserve(browser, &observer);
    if (!registration) return completion(nil);
    static int last = 1 << 27;
    NSNumber *key = @(++last);
    if (!sPending) sPending = [NSMutableDictionary dictionary];
    sPending[key] = ^(id value) {
        [sPending removeObjectForKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{
            RTRelease(registration);
            completion(value);
        });
    };
    NSDictionary *request = @{@"id":key, @"method":@"Runtime.evaluate",
                              @"params":@{@"expression":expression, @"returnByValue":@YES, @"timeout":@2000}};
    BOOL sent = RTBrowserSend(browser, [NSJSONSerialization dataWithJSONObject:request options:0 error:nil]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, sent ? 3 * NSEC_PER_SEC : 0), dispatch_get_main_queue(), ^{
        void (^finish)(id) = sPending[key];
        if (finish) finish(nil);
    });
}

static RTPatch *sPatch;
static void (*sLayout)(NSView *, SEL);
static BOOL (*sCommand)(NSView *, SEL, NSControl *, NSTextView *, SEL);

// FindField posts its edit notification before Radian starts a new search.
// Keep Radian's query and identifier current but skip the page scan when
// a prefix already had a final zero. Explicit Find Next always reaches CEF.
@interface NSObject (RTFindResult)
- (void)sessionDidFindIdentifier:(NSInteger)identifier count:(NSInteger)count activeIndex:(NSInteger)index finalUpdate:(BOOL)final;
@end

static void (*sFind)(id, SEL, NSString *, NSInteger, BOOL, BOOL);

static void Find(id bridge, SEL cmd, NSString *text, NSInteger identifier, BOOL forward, BOOL next) {
    if (sPatch->on && !next && NSThread.isMainThread && [text isKindOfClass:NSString.class]) {
        NSObject *session = [RTAskPage cachedSession:bridge text:text identifier:identifier];
        if ([session respondsToSelector:@selector(sessionDidFindIdentifier:count:activeIndex:finalUpdate:)]) {
            [session sessionDidFindIdentifier:identifier count:0 activeIndex:0 finalUpdate:YES];
            return;
        }
    }
    sFind(bridge, cmd, text, identifier, forward, next);
}

static void Layout(NSView *bar, SEL cmd) {
    sLayout(bar, cmd);
    if (sPatch->on) [RTAskPage observe:bar];
}

static BOOL Command(NSView *bar, SEL cmd, NSControl *field, NSTextView *editor, SEL action) {
    if (sPatch->on && action == @selector(insertNewline:) && !editor.hasMarkedText &&
        !(NSApp.currentEvent.modifierFlags & (NSEventModifierFlagDeviceIndependentFlagsMask & ~NSEventModifierFlagCapsLock)) &&
        [RTAskPage submit:bar field:field]) return YES;
    return sCommand(bar, cmd, field, editor, action);
}

static void Install(RTPatch *patch) {
    sPatch = patch;
    // The Objective-C bridge is outside Radian's Swift class namespace.
    Method find = class_getInstanceMethod(objc_getClass(RTRadianFindBridge), @selector(findText:identifier:forward:findNext:));
    Method result = class_getInstanceMethod(RTClass(RTRadianSession), @selector(sessionDidFindIdentifier:count:activeIndex:finalUpdate:));
    if (find && result && method_getNumberOfArguments(find) == 6 && method_getNumberOfArguments(result) == 6)
        sFind = (void *)method_setImplementation(find, (IMP)Find);
    [NSNotificationCenter.defaultCenter addObserverForName:NSControlTextDidChangeNotification object:nil queue:nil
        usingBlock:^(NSNotification *note) {
            if (!sPatch->on || ![note.object isKindOfClass:NSTextField.class]) return;
            NSView *bar = (id)[(NSTextField *)note.object delegate];
            if ([bar isKindOfClass:RTClass(RTRadianFindBar)]) [RTAskPage edited:bar];
        }];
    sLayout = (void *)RTHook(RTRadianFindBar, @selector(layout), (IMP)Layout);
    sCommand = (void *)RTHook(RTRadianFindBar, @selector(control:textView:doCommandBySelector:), (IMP)Command);
}

static void Apply(RTPatch *patch) {
    if (!patch->on) return [RTAskPage stop];
    for (NSView *bar in RTViews(RTRadianFindBar)) [RTAskPage observe:bar];
}

RT_PATCH(AskPage) {
    .key = @"askPage", .order = 91, .title = @"Ask This Page", .section = @"Search",
    .detail = @"When Find has no matches, ask Apple Intelligence about the page on your Mac.",
    .color = RTColorPink,
    .glyph = @"<circle cx='18' cy='18' r='11'/><path opacity='0.55' d='M26 26L36 36'/><path d='M15 15C15 10 23 11 21 16C20 18 18 17 18 20M18 24V24.2'/>",
    .classes = RTClasses(RTRadianFindBar), .install = Install, .apply = Apply,
};
