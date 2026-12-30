#import "Patches/MediaControls/Volume.h"
#import "StdPatch/CEF.h"

static NSString *const kGroup = @"RTVolume";
static int sNumber;               // the page's browser
static NSString *sPlayers;        // DevTools' name for its list of players
static RTCounted *sRegistration;
static NSMutableDictionary<NSNumber *, void (^)(NSDictionary *)> *sWaiting;

#pragma mark Messages

static void Result(RTObserver *observer, RTCounted *browser, int message, int success, const void *json, size_t length) {
    void (^done)(NSDictionary *) = sWaiting[@(message)];
    if (done) {
        [sWaiting removeObjectForKey:@(message)];
        id result = success && json ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)json length:length freeWhenDone:NO] options:0 error:nil] : nil;
        done([result isKindOfClass:NSDictionary.class] && !result[@"exceptionDetails"] ? result : nil);
    }
    RTRelease(browser);
}

static RTObserver sObserver = { .result = Result };

/// done gets nil if it didn't work.
static void Send(NSString *method, NSDictionary *parameters, void (^done)(NSDictionary *result)) {
    static int last = 1 << 28;  // far from the numbers others use
    int number = ++last;
    if (done) sWaiting[@(number)] = done;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{ @"id" : @(number), @"method" : method, @"params" : parameters } options:0 error:nil];
    if (RTBrowserSend(sNumber, json) || !done) return;
    [sWaiting removeObjectForKey:@(number)];
    done(nil);
}

static void Call(NSString *function, NSArray *arguments, void (^done)(id value)) {
    if (!sPlayers) return done(nil);
    Send(@"Runtime.callFunctionOn", @{ @"functionDeclaration" : function, @"objectId" : sPlayers, @"arguments" : arguments, @"returnByValue" : @YES }, ^(NSDictionary *result) { done(result[@"result"][@"value"]); });
}

#pragma mark Players

// The players in the page itself, also inside its components and its own frames.
static NSString *const kInPage =
    @"(() => {"
     "  const found = [];"
     "  const look = (root) => {"
     "    for (const each of root.querySelectorAll('*')) {"
     "      if (each instanceof (each.ownerDocument.defaultView ?? window).HTMLMediaElement) found.push(each);"
     "      if (each.shadowRoot) look(each.shadowRoot);"
     "      if (each.localName === 'iframe') try { if (each.contentDocument) look(each.contentDocument); } catch {}"
     "    }"
     "  };"
     "  look(document);"
     "  return found;"
     "})()";

// Only what can be heard: a page can also have silent videos, and those stay silent. YouTube has a volume of its own,
// which its slider shows.
#define PLAYERS \
    "const youtube = (each) => { const player = each.closest('#movie_player'); return typeof player?.setVolume === 'function' && typeof player.getVolume === 'function' ? player : null; };" \
    "const isStarted = (each) => { try { return each.currentTime > 0 && !each.ended; } catch { return false; } };" /* a class isn't a player */ \
    "const started = this.filter(isStarted), playing = started.filter((each) => !each.paused);" \
    "const some = playing.length ? playing : started, loud = some.filter((each) => !each.muted);" \
    "const players = loud.length ? loud : some.length === 1 ? some : [];"

static NSString *const kGet =
    @"function () {" PLAYERS
     "  if (!players.length) return -1;"
     "  return Math.max(...players.map((each) => each.muted ? 0 : youtube(each) ? youtube(each).getVolume() / 100 : each.volume));"
     "}";

static NSString *const kSet =
    @"function (volume) {" PLAYERS
     "  for (const each of players) {"
     "    const player = youtube(each);"
     "    if (player) { if (volume > 0 && each.muted) player.unMute?.(); player.setVolume(Math.round(volume * 100)); }"
     "    else { each.volume = volume; if (volume > 0) each.muted = false; }"
     "  }"
     "}";

static void Forget(void) {
    if (sPlayers) Send(@"Runtime.releaseObjectGroup", @{ @"objectGroup" : kGroup }, nil);
    sPlayers = nil;
}

static void Read(void (^done)(double)) {
    Call(kGet, @[], ^(id value) { done([value isKindOfClass:NSNumber.class] ? [value doubleValue] : -1); });
}

/// Some players, like Spotify's, never put theirs in the page. Looking for those takes the browser engine a moment.
static void LookEverywhere(void (^done)(double)) {
    Send(@"Runtime.evaluate", @{ @"expression" : @"HTMLMediaElement.prototype", @"objectGroup" : kGroup }, ^(NSDictionary *prototype) {
        NSString *name = prototype[@"result"][@"objectId"];
        if (!name) return done(-1);
        Send(@"Runtime.queryObjects", @{ @"prototypeObjectId" : name, @"objectGroup" : kGroup }, ^(NSDictionary *found) {
            sPlayers = found[@"objects"][@"objectId"];
            Read(done);
        });
    });
}

void RTFindVolume(NSView *container, void (^done)(double)) {
    if (!sWaiting) sWaiting = [NSMutableDictionary dictionary];
    int number = RTBrowserIn(container);
    if (!number) return done(-1);
    if (number != sNumber) {
        Forget();
        RTRelease(sRegistration);
        [sWaiting removeAllObjects];
        sNumber = number;
        sObserver.base = RTObserverBase;
        sRegistration = RTBrowserObserve(number, &sObserver);
    }
    // The ones from last time, unless the page has moved on.
    Read(^(double volume) {
        if (volume >= 0) return done(volume);
        Forget();
        Send(@"Runtime.evaluate", @{ @"expression" : kInPage, @"objectGroup" : kGroup }, ^(NSDictionary *found) {
            sPlayers = found[@"result"][@"objectId"];
            Read(^(double volume) {
                if (volume >= 0) return done(volume);
                LookEverywhere(done);
            });
        });
    });
}

void RTSetVolume(double volume, void (^done)(void)) {
    Call(kSet, @[ @{ @"value" : @(volume) } ], ^(id value) { done(); });
}
