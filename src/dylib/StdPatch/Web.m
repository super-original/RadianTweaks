#import "StdPatch/Web.h"
#import "StdPatch/CEF.h"
#import <dlfcn.h>

// Radian's pages are drawn by CEF. Radian calls sessionDidCreate for each new tab, before it loads a page. Right
// then, this adds its script through CEF's DevTools messages.
//
// Runtime.enable is left out on purpose, and Radian doesn't send it either: sites can tell, and some captchas
// then turn people away. Without it Runtime.addBinding is lost when a tab goes to another site. So each page is
// asked for its next message, and answers when it has one.

#pragma mark Tabs

@interface RTPageScript : NSObject {
@public
    NSString *source, *ask, *worldName, *askName, *replyName;
    void (^received)(RTWebPage *, NSString *);
    void (^failed)(void);
    BOOL on;
}
@end
@implementation RTPageScript
@end

@interface RTTabScript : NSObject {
@public
    NSString *identifier;  // DevTools' name for ours: nil = none, @"" = adding, non-empty = added
    int asked;             // the message that's waiting for the page's next one
    NSInteger contextId;   // isolated world executionContextId for current document (0 = unresolved/main)
    RTWebPage *page;       // current page handle for this script
}
@end
@implementation RTTabScript
@end

@interface RTTab : NSObject {
@public
    int number;
    RTCounted *registration;
    RTWebPage *navigationPage;
    NSString *frameID;
    NSUInteger generation;
    NSMutableDictionary<NSValue *, RTTabScript *> *scripts;
}
@end
@implementation RTTab
@end

@interface RTWebPage () {
@public
    int tab;
    NSUInteger generation;
    __weak RTTabScript *state;
    __weak RTPageScript *script;
}
@end

static NSMutableDictionary<NSNumber *, RTTab *> *sTabs;
static NSMutableDictionary<NSNumber *, void (^)(NSDictionary *)> *sWaiting;
static NSMutableArray<RTPageScript *> *sScripts;
static void (^sWatch)(RTWebPage *, NSString *);
static IMP sDidCreate;
static BOOL sBroken;

static RTTabScript *StateFor(RTTab *tab, RTPageScript *script, BOOL create) {
    NSValue *key = [NSValue valueWithNonretainedObject:script];
    RTTabScript *state = tab->scripts[key];
    if (!state && create) state = tab->scripts[key] = [RTTabScript new];
    return state;
}

/// done gets nil if it didn't work. If the tab closes first, it isn't called.
static int Send(int tab, NSString *method, NSDictionary *parameters, void (^done)(NSDictionary *result)) {
    static int last = 1 << 30;  // far from the numbers Radian and CEF use
    int number = ++last;
    if (done) sWaiting[@(number)] = done;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{ @"id" : @(number), @"method" : method, @"params" : parameters } options:0 error:nil];
    if (RTBrowserSend(tab, json)) return number;
    [sWaiting removeObjectForKey:@(number)];
    return 0;
}

static NSDictionary *Parse(const void *json, size_t length) {
    id value = json ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)json length:length freeWhenDone:NO] options:0 error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static void Result(RTObserver *observer, RTCounted *browser, int message, int success, const void *json, size_t length) {
    void (^done)(NSDictionary *) = sWaiting[@(message)];
    if (done) {
        [sWaiting removeObjectForKey:@(message)];
        done(success ? Parse(json, length) : nil);
    }
    RTRelease(browser);
}

static void WithContext(RTTab *tab, RTPageScript *script, RTTabScript *state, NSUInteger generation, void (^done)(NSInteger contextId)) {
    if (tab->generation != generation || !state->page) return done(-1);
    if (!script->worldName) return done(0);
    if (state->contextId > 0) return done(state->contextId);

    void (^createWorld)(NSString *) = ^(NSString *frameID) {
        if (!frameID.length || tab->generation != generation || !state->page) return done(-1);
        Send(tab->number, @"Page.createIsolatedWorld", @{
            @"frameId" : frameID,
            @"worldName" : script->worldName,
            @"grantUniversalAccess" : @NO,
        }, ^(NSDictionary *result) {
            if (tab->generation != generation || !state->page) return done(-1);
            NSNumber *ctx = [result[@"executionContextId"] isKindOfClass:NSNumber.class] ? result[@"executionContextId"] : nil;
            if (!ctx || ctx.integerValue <= 0) return done(-1);
            state->contextId = ctx.integerValue;
            done(state->contextId);
        });
    };

    if (tab->frameID.length) return createWorld(tab->frameID);
    Send(tab->number, @"Page.getFrameTree", @{}, ^(NSDictionary *tree) {
        NSString *frameID = tree[@"frameTree"][@"frame"][@"id"];
        if ([frameID isKindOfClass:NSString.class] && frameID.length) tab->frameID = frameID;
        createWorld(tab->frameID);
    });
}

/// Waits for the page's next message.
static void Ask(RTTab *tab, RTPageScript *script, RTTabScript *state, int retriesLeft) {
    RTWebPage *page = state->page;
    NSUInteger gen = tab->generation;
    if (!page) return;
    WithContext(tab, script, state, gen, ^(NSInteger contextId) {
        if (contextId < 0 || state->page != page || tab->generation != gen) return;
        NSMutableDictionary *params = [@{ @"expression" : script->ask, @"awaitPromise" : @YES, @"returnByValue" : @YES } mutableCopy];
        if (contextId > 0) params[@"contextId"] = @(contextId);
        state->asked = Send(tab->number, @"Runtime.evaluate", params, ^(NSDictionary *result) {
            if (state->page != page || tab->generation != gen) return;
            id value = result[@"exceptionDetails"] ? nil : result[@"result"][@"value"];
            if ([value isKindOfClass:NSNumber.class] && ![value boolValue] && retriesLeft > 0) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    if (state->page == page && tab->generation == gen) Ask(tab, script, state, retriesLeft - 1);
                });
                return;
            }
            if (![value isKindOfClass:NSString.class]) return;
            Ask(tab, script, state, 25);
            script->received(page, value);
        });
    });
}

static void LosePage(RTTab *tab) {
    tab->generation++;
    tab->navigationPage = nil;
    for (RTPageScript *script in sScripts) {
        RTTabScript *state = StateFor(tab, script, NO);
        if (!state) continue;
        RTWebPage *page = state->page;
        state->page = nil;
        state->contextId = 0;
        BOOL had = state->asked != 0;
        [sWaiting removeObjectForKey:@(state->asked)];
        state->asked = 0;
        if (page && (script->on || state->identifier.length || had)) script->received(page, nil);
    }
}

static void StartPage(RTTab *tab, RTPageScript *script, RTTabScript *state) {
    RTWebPage *page = [RTWebPage new];
    page->tab = tab->number;
    page->generation = tab->generation;
    page->state = state;
    page->script = script;
    state->page = page;
    state->contextId = 0;
    Ask(tab, script, state, 25);
}

static void ShowsNewPage(RTTab *tab, NSString *frameID) {
    LosePage(tab);
    if (frameID.length) tab->frameID = frameID;
    for (RTPageScript *script in sScripts) {
        if (!script->on) continue;
        RTTabScript *state = StateFor(tab, script, NO);
        if (state && state->identifier.length) StartPage(tab, script, state);
    }
}

// Navigation callbacks use the main world and never share an isolated script's state.
static void NotifyNavigation(RTTab *tab, NSString *url) {
    if (!sWatch || ![url isKindOfClass:NSString.class] || !url.length) return;
    RTWebPage *page = [RTWebPage new];
    page->tab = tab->number;
    page->generation = tab->generation;
    tab->navigationPage = page;
    sWatch(page, url);
}

static void Event(RTObserver *observer, RTCounted *browser, const RTCEFString *name, const void *json, size_t length) {
    static const RTChar16 kNavigated[] = u"Page.frameNavigated";
    static const size_t kLength = sizeof(kNavigated) / sizeof(*kNavigated) - 1;
    if (name && name->length == kLength && !memcmp(name->text, kNavigated, kLength * sizeof(*kNavigated))) {
        RTTab *tab = sTabs[@(RTBrowserNumber(browser))];
        NSDictionary *frame = Parse(json, length)[@"frame"];
        if (tab && frame && !frame[@"parentId"]) {
            NSString *frameID = [frame[@"id"] isKindOfClass:NSString.class] ? frame[@"id"] : nil;
            ShowsNewPage(tab, frameID);
            NotifyNavigation(tab, frame[@"url"]);
        }
    }
    RTRelease(browser);
}

static void Closed(RTObserver *observer, RTCounted *browser) {
    RTTab *tab = sTabs[@(RTBrowserNumber(browser))];
    if (tab) LosePage(tab);
    RTRelease(browser);
}

// One observer, which is never freed, listens to every tab.
static RTObserver sObserver = { .result = Result, .event = Event, .detached = Closed };

static void Update(RTTab *tab, RTPageScript *script) {
    RTTabScript *state = StateFor(tab, script, script->on);
    if (!state) return;
    if (script->on && !state->identifier) {
        state->identifier = @"";
        NSMutableDictionary *params = [@{ @"source" : script->source, @"runImmediately" : @YES } mutableCopy];
        if (script->worldName) params[@"worldName"] = script->worldName;
        Send(tab->number, @"Page.addScriptToEvaluateOnNewDocument", params, ^(NSDictionary *result) {
            state->identifier = result[@"identifier"];
            if (!script->on) return Update(tab, script);
            // It runs in the page that's already there too.
            if (tab->generation > 0 && !state->page) StartPage(tab, script, state);
            else if (tab->generation == 0) ShowsNewPage(tab, nil);
        });
    } else if (!script->on && state->identifier.length) {
        Send(tab->number, @"Page.removeScriptToEvaluateOnNewDocument", @{ @"identifier" : state->identifier }, nil);
        state->identifier = nil;
    }
}

static void FindTabs(void) {
    if (sBroken) return;
    NSIndexSet *open = RTBrowsers();
    if (!open) {
        sBroken = YES;
        for (RTPageScript *script in sScripts.copy) if (script->failed) script->failed();
        return;
    }
    for (NSNumber *number in sTabs.allKeys) {
        if ([open containsIndex:number.intValue]) continue;
        RTTab *tab = sTabs[number];
        RTRelease(tab->registration);
        [sTabs removeObjectForKey:number];
        LosePage(tab);
    }
    [open enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        int number = (int)index;
        if (sTabs[@(number)]) return;
        RTTab *tab = [RTTab new];
        tab->number = number;
        tab->scripts = [NSMutableDictionary dictionary];
        sObserver.base = RTObserverBase;
        tab->registration = RTBrowserObserve(number, &sObserver);
        sTabs[@(number)] = tab;
        Send(number, @"Page.enable", @{}, nil);  // scripts for new pages only run with this on
    }];
}

static void DidCreate(id session, SEL selector) {
    // Before Radian's own, which can start loading the page.
    FindTabs();
    for (RTTab *tab in sTabs.allValues) for (RTPageScript *script in sScripts) Update(tab, script);
    ((void (*)(id, SEL))sDidCreate)(session, selector);
}

#pragma mark Pages

@implementation RTWebPage

- (int)tabID { return tab; }

- (void)run:(NSString *)scriptText then:(void (^)(id value))done {
    RTTab *current = sTabs[@(tab)];
    if (current && current->navigationPage == self && current->generation == generation) {
        Send(tab, @"Runtime.evaluate", @{ @"expression" : scriptText, @"returnByValue" : @YES },
             done ? ^(NSDictionary *result) { done(result[@"exceptionDetails"] ? nil : result[@"result"][@"value"]); } : nil);
        return;
    }
    RTTabScript *tabState = state;
    RTPageScript *pageScript = script;
    if (!current || !tabState || !pageScript || current->generation != generation || tabState->page != self) {
        return done ? done(nil) : (void)0;
    }
    WithContext(current, pageScript, tabState, generation, ^(NSInteger contextId) {
        if (contextId < 0 || current->generation != self->generation || tabState->page != self) {
            return done ? done(nil) : (void)0;
        }
        NSMutableDictionary *params = [@{ @"expression" : scriptText, @"returnByValue" : @YES } mutableCopy];
        if (contextId > 0) params[@"contextId"] = @(contextId);
        Send(self->tab, @"Runtime.evaluate", params,
             done ? ^(NSDictionary *result) { done(result[@"exceptionDetails"] ? nil : result[@"result"][@"value"]); } : nil);
    });
}

- (void)findCommittedURL:(void (^)(NSString *))done {
    RTTab *current = sTabs[@(tab)];
    RTTabScript *tabState = state;
    if (!current || !tabState || current->generation != generation || tabState->page != self) return done(nil);
    Send(self->tab, @"Page.getNavigationHistory", @{}, ^(NSDictionary *history) {
        if (current->generation != self->generation || tabState->page != self) return done(nil);
        NSArray<NSDictionary *> *entries = history[@"entries"];
        NSUInteger currentIndex = [history[@"currentIndex"] unsignedIntegerValue];
        NSString *address = currentIndex < entries.count ? entries[currentIndex][@"url"] : nil;
        done([address isKindOfClass:NSString.class] ? address : nil);
    });
}

- (void)findVerified:(BOOL)fullURL done:(void (^)(NSString *))done {
    [self run:@"document.hasFocus() ? location.origin : ''" then:^(NSString *origin) {
        if (![origin isKindOfClass:NSString.class] || !origin.length) return done(nil);
        // The page's own process said that, so ask the browser too.
        [self findCommittedURL:^(NSString *address) {
            if (!address.length) return done(nil);
            NSURLComponents *claimed = [NSURLComponents componentsWithString:origin];
            NSURLComponents *committed = [NSURLComponents componentsWithString:address];
            if (claimed.user || claimed.password || committed.user || committed.password ||
                claimed.path.length || claimed.query || claimed.fragment || !claimed.host.length) return done(nil);
            NSString *scheme = claimed.scheme.lowercaseString;
            if (![scheme isEqual:@"https"] && ![scheme isEqual:@"http"]) return done(nil);
            NSNumber *defaultPort = [scheme isEqual:@"https"] ? @443 : @80;
            BOOL match = [scheme isEqual:committed.scheme.lowercaseString] &&
                [claimed.host.lowercaseString isEqual:committed.host.lowercaseString] &&
                [(claimed.port ?: defaultPort) isEqual:(committed.port ?: defaultPort)];
            done(match ? (fullURL ? address : origin) : nil);
        }];
    }];
}

- (void)findOrigin:(void (^)(NSString *))done { [self findVerified:NO done:done]; }
- (void)findURL:(void (^)(NSString *))done { [self findVerified:YES done:done]; }

- (void)send:(NSString *)event detail:(NSDictionary *)detail {
    RTPageScript *pageScript = script;
    if (!pageScript) return;
    NSDictionary *body = detail ?: @{};
    if (!pageScript->worldName) body = @{ @"detail" : body };
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[ event, body ] options:0 error:nil];
    if (!json) return;
    NSString *payload = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    payload = [payload stringByReplacingOccurrencesOfString:@"\u2028" withString:@"\\u2028"];
    payload = [payload stringByReplacingOccurrencesOfString:@"\u2029" withString:@"\\u2029"];
    NSString *expression = pageScript->worldName
        ? [NSString stringWithFormat:@"globalThis['%@']?.(...%@)", pageScript->replyName, payload]
        : [NSString stringWithFormat:@"dispatchEvent(new CustomEvent(...%@))", payload];
    [self run:expression then:nil];
}

@end

BOOL RTHasWebPages(void) { return dlsym(RTLD_DEFAULT, "cef_browser_host_get_browser_by_identifier") && [RTClass("CEFSession") instancesRespondToSelector:@selector(sessionDidCreate)]; }

static void InstallObserver(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sTabs = [NSMutableDictionary dictionary];
        sWaiting = [NSMutableDictionary dictionary];
        sScripts = [NSMutableArray array];
        sDidCreate = RTHook("CEFSession", @selector(sessionDidCreate), (IMP)DidCreate);
    });
}

BOOL RTWatchNavigation(void (^watch)(RTWebPage *, NSString *)) {
    if (watch) {
        InstallObserver();
        FindTabs();
        if (!sDidCreate || sBroken) return NO;
    }
    sWatch = [watch copy];
    return YES;
}

void RTCheckNavigation(NSView *container, NSString *expectedURL) {
    if (!sWatch || !container || !expectedURL.length) return;
    int number = RTBrowserIn(container);
    if (!number) return;
    if (!sTabs[@(number)]) FindTabs();
    RTTab *tab = sTabs[@(number)];
    if (!tab) return;
    NSUInteger generation = tab->generation;
    Send(number, @"Page.getFrameTree", @{}, ^(NSDictionary *result) {
        if (!sWatch || sTabs[@(number)] != tab || tab->generation != generation) return;
        NSString *url = result[@"frameTree"][@"frame"][@"url"];
        if ([expectedURL isEqual:url]) NotifyNavigation(tab, url);
    });
}

static RTPageScript *InstallScript(NSString *function, BOOL isolated, void (^received)(RTWebPage *, NSString *), void (^failed)(void)) {
    InstallObserver();
    RTPageScript *script = [RTPageScript new];
    NSString *event = NSUUID.UUID.UUIDString;
    if (isolated) {
        script->worldName = [@"Radian-" stringByAppendingString:NSUUID.UUID.UUIDString];
        script->askName = [@"__rtAsk_" stringByAppendingString:NSUUID.UUID.UUIDString];
        script->replyName = [@"__rtReply_" stringByAppendingString:NSUUID.UUID.UUIDString];
        script->ask = [NSString stringWithFormat:@"typeof globalThis['%@'] === 'function' ? new Promise(take => globalThis['%@'](take)) : false", script->askName, script->askName];
        script->source = [NSString stringWithFormat:
            @"if (top === window && !globalThis['%@'] && !globalThis['%@']) (() => {"
             "  const messages = []; let take; const listeners = new Map();"
             "  const next = () => { if (take && messages.length) { take(messages.shift()); take = null; } };"
             "  Object.defineProperty(globalThis, '%@', { value: (fn) => { take = fn; next(); } });"
             "  Object.defineProperty(globalThis, '%@', { value: (id, detail) => { const fn = listeners.get(id); if (fn) fn(detail); } });"
             "  (%@)((text) => { messages.push(text); next(); }, (id, fn) => { if (fn) listeners.set(id, fn); else listeners.delete(id); });"
             "})()", script->askName, script->replyName, script->askName, script->replyName, function];
    } else {
        // Ask fires an event only the script knows the name of, with a function that takes one message.
        script->ask = [NSString stringWithFormat:@"new Promise(take => dispatchEvent(new CustomEvent('%@', { detail: take })))", event];
        script->source = [NSString stringWithFormat:
            @"if (top === window) (() => {"
             "  const messages = []; let take;"
             "  const next = () => { if (take && messages.length) { take(messages.shift()); take = null; } };"
             "  addEventListener('%@', (event) => { event.stopImmediatePropagation(); take = event.detail; next(); });"
             "  (%@)((text) => { messages.push(text); next(); });"
             "})()", event, function];
    }
    script->received = received;
    script->failed = failed;
    [sScripts addObject:script];
    if (sBroken && failed) failed();
    return script;
}

RTPageScript *RTInstallPageScript(NSString *function, void (^received)(RTWebPage *, NSString *), void (^failed)(void)) {
    return InstallScript(function, NO, received, failed);
}

RTPageScript *RTInstallIsolatedPageScript(NSString *function, void (^received)(RTWebPage *, NSString *), void (^failed)(void)) {
    return InstallScript(function, YES, received, failed);
}

void RTSetPageScriptOn(RTPageScript *script, BOOL on) {
    if (!script) return;
    script->on = on;
    FindTabs();
    for (RTTab *tab in sTabs.allValues) Update(tab, script);
}
