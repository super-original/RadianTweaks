#import "Patches/Passwords/Menu.h"
#import "StdPatch/Web.h"
#import "StdPatch/CEF.h"
#import "RadianTweaks-Swift.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach-o/getsect.h>
#import <sys/stat.h>
#import <sys/xattr.h>

// Fills logins from Apple Passwords. Apple only answers browsers it has approved, so apple-passwords (src/passwords) runs
// one you have, without a window, and asks through that. The menu is over the page, not in it, so pages never see what's in it.

enum {
    kMaxPageMessageLength = 65536,
    kMaxBridgeLineLength = 1 << 20,
    kMaxUsernameLength = 1024,
    kMaxPasswordLength = 4096,
    kBridgeStartupTimeoutSeconds = 60,
};

static RTPatch *sPatch;
static RTPageScript *sScript;
static NSMutableSet<RTWebPage *> *sPages;

static RTPatch PasswordsIdle;
static RTPatch PasswordsAutoCode;
static NSTimer *sIdleTimer;
static NSUInteger sUserRequests;
static NSUInteger sAutoPinGen;
static BOOL sConfirmOpen;
static NSTask *sBridge;
static NSFileHandle *sBridgeInput;
static BOOL sBridgeReady;
static NSMutableArray<void (^)(BOOL ok, NSString *error)> *sBridgeWaiters;
static NSMutableDictionary<NSNumber *, void (^)(NSDictionary *reply)> *sPending;
static int sNextID;
static NSString *sState = @"disconnected";
static NSString *sLastError;
static BOOL sPinOpen;
static NSAlert *sPinAlert;
static NSTimeInterval sReturnPressed;  // on a keyboard

static NSString *StateDir(void) { return RTSupport(@"passwords"); }

static NSData *Embedded(const char *section) {
    Dl_info here;
    unsigned long size = 0;
    dladdr(&sPatch, &here);
    const uint8_t *bytes = getsectiondata(here.dli_fbase, "__TEXT", section, &size);
    return [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
}

/// apple-passwords is inside this add-on, because the installer of an older RadianTweaks leaves out files it doesn't know.
static NSString *Helper(void) {
    const char *test = getenv("RADIANTWEAKS_APPLE_PASSWORDS");
    if (test) return @(test);
    NSString *path = [StateDir() stringByAppendingPathComponent:@"apple-passwords"];
    NSData *helper = Embedded("__apple_pw");
    if (![helper isEqual:[NSData dataWithContentsOfFile:path]]) {
        [helper writeToFile:path atomically:YES];
        removexattr(path.fileSystemRepresentation, "com.apple.quarantine", 0);
        chmod(path.fileSystemRepresentation, 0700);
    }
    return path;
}
static BOOL Available(void) { return RTHasWebPages() && RTPasswordsMenu.available; }

static BOOL IsAllowedState(NSString *state) {
    return [@[ @"disconnected", @"needs_pin", @"unlocked", @"no_helper" ] containsObject:state ?: @""];
}

static BOOL IsValidFieldString(id value, NSUInteger maxLen, BOOL allowEmpty) {
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *text = value;
    if ((!allowEmpty && !text.length) || text.length > maxLen) return NO;
    return [text rangeOfString:@"\0"].location == NSNotFound;
}

static BOOL IsFiniteNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]);
}

static BOOL IsValidHelperExecutable(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    return S_ISREG(st.st_mode) && st.st_uid == getuid() && (st.st_mode & 0022) == 0;
}

static BOOL EnsurePrivateStateDir(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) {
        if (!S_ISDIR(st.st_mode) || st.st_uid != getuid()) return NO;
        return chmod(path.fileSystemRepresentation, 0700) == 0;
    }
    if (![NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions : @0700 } error:nil]) return NO;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == getuid() && chmod(path.fileSystemRepresentation, 0700) == 0;
}

static NSURLComponents *AllowedComponents(NSString *url) {
    if (![url isKindOfClass:NSString.class] || !url.length || url.length > 2048) return nil;
    NSCharacterSet *disallowed = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n"];
    if ([url rangeOfCharacterFromSet:disallowed].location != NSNotFound ||
        [url rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    NSURLComponents *comp = [NSURLComponents componentsWithString:url];
    if (!comp || comp.user.length || comp.password.length) return nil;
    NSString *scheme = comp.scheme.lowercaseString;
    NSString *host = comp.host.lowercaseString;
    if ([scheme isEqual:@"https"]) return host.length ? comp : nil;
    if ([scheme isEqual:@"http"] && [@[ @"localhost", @"127.0.0.1", @"[::1]", @"::1" ] containsObject:host]) return comp;
    return nil;
}

static BOOL IsAllowedURL(NSString *url) { return AllowedComponents(url) != nil; }

static NSString *OriginOfURL(NSString *url) {
    NSURLComponents *comp = AllowedComponents(url);
    if (!comp) return nil;
    NSString *scheme = comp.scheme.lowercaseString;
    NSString *host = comp.host.lowercaseString;
    if ([host containsString:@":"]) host = [NSString stringWithFormat:@"[%@]", host];
    NSNumber *port = comp.port;
    BOOL defaultPort = !port || ([scheme isEqual:@"https"] && port.intValue == 443) || ([scheme isEqual:@"http"] && port.intValue == 80);
    return defaultPort
        ? [NSString stringWithFormat:@"%@://%@", scheme, host]
        : [NSString stringWithFormat:@"%@://%@:%@", scheme, host, port];
}

static void Broadcast(NSString *channel, NSDictionary *detail) {
    for (RTWebPage *page in [sPages copy]) {
        [page send:channel detail:detail];
    }
}

static void BroadcastLock(void) { Broadcast(@"__lock", @{ @"locked" : @YES }); }

static void DismissPanel(BOOL notifyPage);
static void ResetIdleTimer(void);

static void SetState(NSString *next) {
    if (!IsAllowedState(next)) return;
    BOOL wasUnlocked = [sState isEqual:@"unlocked"];
    sState = next;
    if (wasUnlocked && ![next isEqual:@"unlocked"]) {
        DismissPanel(YES);
        BroadcastLock();
    }
}

#pragma mark Native Autofill Panel

static NSImage *PasswordsAppIcon(void) {
    static NSImage *img;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *appPath = @"/System/Applications/Passwords.app";
        if ([NSFileManager.defaultManager fileExistsAtPath:appPath]) {
            img = [NSWorkspace.sharedWorkspace iconForFile:appPath];
        }
    });
    return img;
}

static RTPasswordsMenu *sMenu;
static __weak RTWebPage *sPanelPage;
static __weak NSWindow *sPanelHostWindow;
static NSString *sPanelFieldId;
static NSString *sPanelFieldKind;
static NSString *sPanelExpectedOrigin;
static NSString *sPanelTyped = @"";
static BOOL sPanelIsNewPassword;
static BOOL sPanelHasPasswordField;
static BOOL sPanelHasValue;
static BOOL sPanelForce;
static BOOL sPanelLoading;
static NSInteger sPanelInputVersion;
static NSRect sPanelFieldRect;
static NSSize sPanelViewport;
static NSArray<NSDictionary *> *sAllLogins = @[];
static NSArray<NSDictionary *> *sAllOtps = @[];
static NSArray<NSDictionary *> *sPanelItems = @[];
static NSInteger sSelectedIndex = -1;
static NSUInteger sQueryGen;

static __weak RTWebPage *sUnlockPage;
static NSString *sUnlockFieldId;

static void ClearPendingUnlock(void) {
    sUnlockPage = nil;
    sUnlockFieldId = nil;
}

static void SendPanelState(void) {
    if (!sPanelPage) return;
    BOOL open = sMenu != nil;
    [sPanelPage send:@"__panel" detail:@{ @"open" : @(open), @"hasSelection" : @(open && sSelectedIndex >= 0 && (NSUInteger)sSelectedIndex < sPanelItems.count) }];
}

static void DismissPanel(BOOL notifyPage) {
    sQueryGen++;
    RTWebPage *prevPage = sPanelPage;
    BOOL wasOpen = sMenu != nil;
    [sMenu close];
    sMenu = nil;
    sPanelItems = @[];
    sSelectedIndex = -1;
    sPanelLoading = NO;
    sPanelHostWindow = nil;
    if (notifyPage && prevPage && wasOpen) {
        [prevPage send:@"__panel" detail:@{ @"open" : @NO, @"hasSelection" : @NO }];
    }
    sPanelPage = nil;
    sPanelFieldId = nil;
    sPanelFieldKind = nil;
    sPanelExpectedOrigin = nil;
}

static void Select(NSInteger index) {
    ResetIdleTimer();
    sMenu.selected = sSelectedIndex = index;
    SendPanelState();
}

static NSString *DisplayHost(NSString *url) {
    NSURLComponents *comp = [NSURLComponents componentsWithString:url ?: @""];
    return comp.host.lowercaseString ?: @"";
}

static NSArray<NSString *> *DisplayDomains(NSArray<NSDictionary *> *entries, NSString *fallbackHost) {
    NSMutableArray<NSString *> *raw = [NSMutableArray arrayWithCapacity:entries.count];
    NSMutableArray<NSString *> *clean = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries) {
        NSArray *sites = [entry[@"sites"] isKindOfClass:NSArray.class] ? entry[@"sites"] : nil;
        NSString *site = (sites.count && [sites.firstObject isKindOfClass:NSString.class] && [sites.firstObject length]) ? sites.firstObject : fallbackHost;
        [raw addObject:site];
        NSString *trimmed = site;
        if ([trimmed hasPrefix:@"www."]) trimmed = [trimmed substringFromIndex:4];
        else if ([trimmed hasPrefix:@"m."]) trimmed = [trimmed substringFromIndex:2];
        [clean addObject:trimmed];
    }
    for (NSUInteger i = 0; i < entries.count; i++) {
        for (NSUInteger j = 0; j < entries.count; j++) {
            if (i != j && [entries[i][@"username"] isEqual:entries[j][@"username"]] && [clean[i] isEqual:clean[j]]) {
                clean[i] = raw[i];
                break;
            }
        }
    }
    return clean;
}

static void ActivateItemAtIndex(NSInteger index);

static BOOL IsEligibleHostWindow(NSWindow *window) {
    return window && window.visible && !window.miniaturized && window.isKeyWindow && !window.attachedSheet && NSApp.active;
}

static void RenderPanel(void) {
    NSView *browserView = sPanelPage ? RTBrowserView(sPanelPage.tabID) : nil;
    if (!sPanelItems.count || browserView.hiddenOrHasHiddenAncestor || !IsEligibleHostWindow(browserView.window)) return DismissPanel(YES);
    RTPasswordsMenu *menu = [[RTPasswordsMenu alloc] initWithItems:sPanelItems selected:sSelectedIndex];
    __weak RTPasswordsMenu *weak = menu;
    menu.onHover = ^(NSInteger index) {
        if (weak == sMenu && !(index < 0 && sSelectedIndex < 0) && ![sPanelItems[MAX(index, 0)][@"busy"] boolValue]) Select(index);
    };
    menu.onClick = ^(NSInteger index) { if (weak == sMenu) ActivateItemAtIndex(index); };
    if (![menu showAtField:sPanelFieldRect inViewport:sPanelViewport ofBrowser:browserView replacing:sMenu]) return DismissPanel(YES);
    sMenu = menu;
    sPanelHostWindow = browserView.window;
    SendPanelState();
}

static void BuildUnlockedMenu(void) {
    NSString *typed = [sPanelFieldKind isEqual:@"username"] ? (sPanelTyped ?: @"") : @"";
    NSString *typedLower = typed.lowercaseString;
    NSString *localMatch = [typedLower containsString:@"@"] ? [typedLower componentsSeparatedByString:@"@"].firstObject : @"";
    NSString *fallbackHost = DisplayHost(sPanelExpectedOrigin);

    if ([sPanelFieldKind isEqual:@"otp"]) {
        NSMutableArray<NSDictionary *> *built = [NSMutableArray array];
        for (NSDictionary *e in sAllOtps) {
            if (![e isKindOfClass:NSDictionary.class]) continue;
            NSString *domain = [e[@"domain"] isKindOfClass:NSString.class] ? e[@"domain"] : @"";
            NSString *username = [e[@"username"] isKindOfClass:NSString.class] ? e[@"username"] : @"";
            NSString *source = [e[@"source"] isKindOfClass:NSString.class] ? e[@"source"] : @"";
            [built addObject:@{
                @"kind" : @"otp",
                @"username" : username,
                @"domain" : domain,
                @"source" : source,
                @"title" : @"Verification Code",
                @"subtitle" : username.length ? username : domain,
            }];
        }
        [built addObject:@{
            @"kind" : @"openPasswords",
            @"title" : @"Open Passwords App",
            @"symbol" : @"arrow.up.forward.app",
        }];
        sPanelItems = built;
        sSelectedIndex = sAllOtps.count ? 0 : -1;
        RenderPanel();
        return;
    }

    if ([sPanelFieldKind isEqual:@"password"] && sPanelIsNewPassword) {
        sPanelItems = @[ @{ @"kind" : @"createPassword", @"title" : @"New Strong Password", @"subtitle" : @"In the Passwords app" } ];
        sSelectedIndex = -1;
        RenderPanel();
        return;
    }

    NSArray<NSString *> *domains = DisplayDomains(sAllLogins, fallbackHost);
    NSMutableArray<NSDictionary *> *primary = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *secondary = [NSMutableArray array];
    for (NSUInteger i = 0; i < sAllLogins.count; i++) {
        NSDictionary *e = sAllLogins[i];
        NSString *u = [e[@"username"] isKindOfClass:NSString.class] ? e[@"username"] : @"";
        NSString *uLower = u.lowercaseString;
        NSDictionary *item = @{
            @"kind" : @"login",
            @"username" : u,
            @"dim" : @(u.length == 0),
            @"title" : u.length ? u : @"No Username",
            @"subtitle" : domains[i],
        };
        if (!typedLower.length || [uLower hasPrefix:typedLower]) [primary addObject:item];
        else if (localMatch.length && [uLower hasPrefix:localMatch]) [secondary addObject:item];
    }
    NSMutableArray<NSDictionary *> *matched = [NSMutableArray arrayWithArray:primary];
    [matched addObjectsFromArray:secondary];
    if (!matched.count && typed.length > 0) {
        DismissPanel(YES);
        return;
    }
    [matched addObject:@{
        @"kind" : @"openPasswords",
        @"title" : @"Open Passwords App",
        @"symbol" : @"arrow.up.forward.app",
    }];
    sPanelItems = matched;
    // The first one, as Radian does. But once you've typed, Return is for the page.
    sSelectedIndex = typed.length || sPanelHasValue ? -1 : 0;
    RenderPanel();
}

/// Until the code is on screen. The browser takes seconds to start, and longer the first time.
static void ShowBusyPanel(void) {
    sPanelItems = @[ @{
        @"kind" : @"busy",
        @"title" : @"Connecting…",
        @"busy" : @YES,
    } ];
    sPanelLoading = YES;
    sSelectedIndex = -1;
    RenderPanel();
}

static void ShowLockedPanel(void) {
    sPanelItems = @[ @{
        @"kind" : @"unlock",
        @"title" : @"iCloud Passwords",
    } ];
    sSelectedIndex = 0;
    RenderPanel();
}

#pragma mark Anonymous-Pipe Bridge

static NSString *const kNoBrowser = @"No browser that Apple has approved is installed.";

static void Explain(NSString *missing) {
    BOOL browser = [missing isEqual:@"browser"];
    NSAlert *alert = [NSAlert new];
    alert.messageText = browser ? @"Passwords Needs Another Browser" : @"Apple Passwords Didn’t Answer";
    alert.informativeText = browser
        ? @"Apple only shares passwords with browsers it has approved. Install Chrome, Firefox, Edge, Brave, Vivaldi, Zen or Helium. You don’t have to open it."
        : @"Make sure the Passwords app is set up on this Mac, then try again.";
    NSWindow *window = NSApp.mainWindow;
    if (window) [alert beginSheetModalForWindow:window completionHandler:nil];
    else [alert runModal];
}

static void FailAll(NSString *error) {
    NSArray *waiters = [sBridgeWaiters copy];
    [sBridgeWaiters removeAllObjects];
    for (void (^waiter)(BOOL, NSString *) in waiters) waiter(NO, error);

    NSDictionary *pending = [sPending copy];
    [sPending removeAllObjects];
    for (void (^reply)(NSDictionary *) in pending.allValues) reply(@{ @"ok" : @NO, @"error" : error ?: @"Passwords bridge stopped." });
}

static void StopBridge(NSString *error) {
    sAutoPinGen++;
    [sIdleTimer invalidate];
    sIdleTimer = nil;
    sAllLogins = @[];
    sAllOtps = @[];
    sPanelTyped = @"";
    DismissPanel(YES);
    BroadcastLock();
    [sBridgeInput closeAndReturnError:nil];
    sBridgeInput = nil;
    if (sBridge.running) [sBridge terminate];
    sBridge = nil;
    sBridgeReady = NO;
    sState = @"disconnected";
    if (sPinAlert) {
        NSWindow *sheet = sPinAlert.window;
        if (sheet.sheetParent) [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseAbort];
        else [NSApp abortModal];
        sPinAlert = nil;
    }
    sPinOpen = NO;
    ClearPendingUnlock();
    FailAll(error);
    sLastError = nil;
}

// Start counting once pairing and any user requests have finished. A site moving
// focus between fields or an incoming verification code shouldn't keep the browser alive.
static void ResetIdleTimer(void) {
    [sIdleTimer invalidate];
    sIdleTimer = nil;
    if (!PasswordsIdle.on || !sBridgeReady || sPinOpen || sUserRequests) return;
    sIdleTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:NO block:^(NSTimer *timer) {
        StopBridge(nil);
    }];
}

static void QueryAndShow(RTWebPage *page, NSString *fieldId, NSString *fieldKind);

static void HandleBridgeMessage(NSData *data) {
    NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![msg isKindOfClass:NSDictionary.class]) return;
    if ([msg[@"missing"] isKindOfClass:NSString.class]) {
        NSString *missing = msg[@"missing"];
        StopBridge(kNoBrowser);
        Explain(missing);
        return;
    }
    if ([msg[@"error"] isKindOfClass:NSString.class] && !msg[@"id"]) {
        sLastError = msg[@"error"];
        return;
    }
    if ([msg[@"event"] isEqual:@"state"]) {
        if ([msg[@"state"] isKindOfClass:NSString.class]) SetState(msg[@"state"]);
        return;
    }
    if ([msg[@"event"] isEqual:@"oneTimeCodeAvailable"]) {
        if (sPanelPage && [sPanelFieldKind isEqual:@"otp"] && sBridgeReady && [sState isEqual:@"unlocked"]) {
            QueryAndShow(sPanelPage, sPanelFieldId, @"otp");
        }
        return;
    }
    if ([msg[@"state"] isKindOfClass:NSString.class]) SetState(msg[@"state"]);

    NSNumber *identifier = [msg[@"id"] isKindOfClass:NSNumber.class] ? msg[@"id"] : nil;
    if (!identifier) return;
    void (^reply)(NSDictionary *) = sPending[identifier];
    if (!reply) return;
    [sPending removeObjectForKey:identifier];
    reply(msg);
}

static NSTimeInterval DeadlineSecondsForAction(NSString *action) {
    if ([action isEqual:@"getPassword"] || [action isEqual:@"readOneTimeCode"]) return 70;
    if ([action isEqual:@"verifyPin"]) return 20;
    return 10;
}

static void SendBridge(NSString *action, NSDictionary *params, void (^done)(NSDictionary *reply)) {
    if (!sBridgeInput) return done ? done(@{ @"ok" : @NO, @"error" : @"Not connected." }) : (void)0;
    if (!sBridgeReady && ![action isEqual:@"status"]) return done ? done(@{ @"ok" : @NO, @"error" : @"Bridge is starting." }) : (void)0;
    NSTimeInterval timeoutSeconds = DeadlineSecondsForAction(action);
    uint64_t deadlineMs = (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000.0) + (uint64_t)(timeoutSeconds * 1000.0);
    NSNumber *identifier = @(++sNextID);
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:params ?: @{}];
    payload[@"id"] = identifier;
    payload[@"action"] = action;
    payload[@"deadlineMs"] = @(deadlineMs);
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!json || json.length > kMaxBridgeLineLength) return done ? done(@{ @"ok" : @NO, @"error" : @"Invalid request." }) : (void)0;
    if (done) {
        sPending[identifier] = done;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            void (^expired)(NSDictionary *) = sPending[identifier];
            if (!expired) return;
            [sPending removeObjectForKey:identifier];
            expired(@{ @"ok" : @NO, @"error" : @"Timed out waiting for Apple Passwords." });
        });
    }
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    NSError *writeError = nil;
    if (![sBridgeInput writeData:line error:&writeError]) {
        StopBridge(@"The Passwords bridge disconnected.");
    }
}

// Apple may wait for Touch ID longer than the idle interval.
static void SendUserRequest(NSString *action, NSDictionary *params, void (^done)(NSDictionary *reply)) {
    sUserRequests++;
    ResetIdleTimer();
    SendBridge(action, params, ^(NSDictionary *reply) {
        sUserRequests--;
        ResetIdleTimer();
        done(reply);
    });
}

static void EnsureBridge(void (^done)(BOOL ok, NSString *error)) {
    if (sBridgeReady && sBridgeInput) return done(YES, nil);
    if (!sBridgeWaiters) sBridgeWaiters = [NSMutableArray array];
    if (!sPending) sPending = [NSMutableDictionary dictionary];
    [sBridgeWaiters addObject:done];
    if (sBridge) return;

    sLastError = nil;
    NSString *dir = StateDir();
    if (!EnsurePrivateStateDir(dir)) return StopBridge(@"Couldn’t prepare the Passwords folder.");
    NSString *helper = Helper();
    if (!IsValidHelperExecutable(helper)) return StopBridge(@"apple-passwords has invalid permissions.");

    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:helper];
    task.arguments = @[ @"--bridge", dir ];
    NSPipe *inPipe = [NSPipe pipe], *outPipe = [NSPipe pipe];
    task.standardInput = inPipe;
    task.standardOutput = outPipe;
    if (![task launchAndReturnError:nil]) return StopBridge(@"Couldn’t start apple-passwords.");

    sBridge = task;
    sBridgeInput = inPipe.fileHandleForWriting;
    sBridgeReady = NO;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileHandle *out = outPipe.fileHandleForReading;
        NSMutableData *buf = [NSMutableData data];
        for (;;) {
            NSData *chunk = [out availableData];
            if (!chunk.length) break;
            [buf appendData:chunk];
            for (;;) {
                NSRange nl = [buf rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, buf.length)];
                if (nl.location == NSNotFound) break;
                if (nl.location > kMaxBridgeLineLength) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (sBridge == task) StopBridge(@"Passwords bridge sent an oversized response.");
                    });
                    return;
                }
                NSData *line = [buf subdataWithRange:NSMakeRange(0, nl.location)];
                [buf replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
                if (!line.length) continue;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (sBridge != task) return;
                    NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
                    if ([msg isKindOfClass:NSDictionary.class] && [msg[@"ready"] boolValue]) {
                        SendBridge(@"status", nil, ^(NSDictionary *reply) {
                            if (sBridge != task) return;
                            BOOL ok = [reply[@"ok"] boolValue];
                            if ([reply[@"state"] isKindOfClass:NSString.class]) SetState(reply[@"state"]);
                            sBridgeReady = ok;
                            NSArray *waiters = [sBridgeWaiters copy];
                            [sBridgeWaiters removeAllObjects];
                            for (void (^waiter)(BOOL, NSString *) in waiters) {
                                waiter(ok, ok ? nil : (reply[@"error"] ?: @"Couldn’t connect to Apple Passwords."));
                            }
                            if (!ok) StopBridge(reply[@"error"] ?: @"Couldn’t connect to Apple Passwords.");
                        });
                        return;
                    }
                    HandleBridgeMessage(line);
                });
            }
            if (buf.length > kMaxBridgeLineLength) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (sBridge == task) StopBridge(@"Passwords bridge sent an oversized response.");
                });
                return;
            }
        }
        [task waitUntilExit];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sBridge != task) return;
            StopBridge(sLastError ?: @"The Passwords bridge stopped.");
        });
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kBridgeStartupTimeoutSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (sBridge == task && !sBridgeReady) StopBridge(sLastError ?: @"Timed out starting Apple Passwords.");
    });
}

#pragma mark Native 6-Digit PIN Dialog

static NSString *DigitsOnly(NSString *raw) {
    NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    return [[raw componentsSeparatedByCharactersInSet:nonDigits] componentsJoinedByString:@""];
}

@interface RTPINView : NSView
@property (nonatomic, copy, readonly) NSString *code;
@property (nonatomic, copy) void (^onComplete)(NSString *code);
- (void)clearDigits;
@end

@implementation RTPINView {
    unichar _digits[6];
    NSUInteger _cursor;
    BOOL _focused;
}

- (instancetype)init {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 260, 46)])) return nil;
    _cursor = 0;
    return self;
}

- (void)dealloc { memset_s(_digits, sizeof(_digits), 0, sizeof(_digits)); }

- (void)clearDigits {
    memset_s(_digits, sizeof(_digits), 0, sizeof(_digits));
    _cursor = 0;
    [self setNeedsDisplay:YES];
}

- (BOOL)acceptsFirstResponder { return YES; }

- (BOOL)canBecomeKeyView { return YES; }

- (BOOL)becomeFirstResponder {
    _focused = YES;
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder {
    _focused = NO;
    [self setNeedsDisplay:YES];
    return YES;
}

- (NSString *)code {
    NSMutableString *out = [NSMutableString stringWithCapacity:6];
    for (NSUInteger i = 0; i < 6; i++) if (_digits[i]) [out appendFormat:@"%C", _digits[i]];
    return out;
}

- (BOOL)isComplete {
    for (NSUInteger i = 0; i < 6; i++) if (!_digits[i]) return NO;
    return YES;
}

- (void)fireIfComplete {
    if ([self isComplete] && self.onComplete) self.onComplete(self.code);
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    _cursor = MIN(5, (NSUInteger)MAX(0, floor(pt.x / 44.0)));
    [self setNeedsDisplay:YES];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.modifierFlags & NSEventModifierFlagCommand) && [event.charactersIgnoringModifiers.lowercaseString isEqual:@"v"]) {
        [self paste:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)paste:(id)sender {
    NSString *digits = DigitsOnly([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]);
    if (!digits.length) return;
    NSUInteger start = digits.length >= 6 ? 0 : _cursor;
    for (NSUInteger i = 0; i < digits.length && start + i < 6; i++) {
        _digits[start + i] = [digits characterAtIndex:i];
        _cursor = MIN(5, start + i + 1);
    }
    [self setNeedsDisplay:YES];
    [self fireIfComplete];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = event.characters;
    if (!chars.length) return;
    unichar ch = [chars characterAtIndex:0];
    if (ch >= '0' && ch <= '9') {
        _digits[_cursor] = ch;
        if (_cursor < 5) _cursor++;
        [self setNeedsDisplay:YES];
        [self fireIfComplete];
        return;
    }
    if (ch == NSDeleteCharacter || ch == NSBackspaceCharacter || ch == 0x7f) {
        if (_digits[_cursor]) _digits[_cursor] = 0;
        else if (_cursor > 0) {
            _cursor--;
            _digits[_cursor] = 0;
        }
        [self setNeedsDisplay:YES];
        return;
    }
    if (ch == NSLeftArrowFunctionKey) { if (_cursor > 0) _cursor--; [self setNeedsDisplay:YES]; return; }
    if (ch == NSRightArrowFunctionKey) { if (_cursor < 5) _cursor++; [self setNeedsDisplay:YES]; return; }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirtyRect {
    CGFloat boxW = 36, boxH = 42, gap = 8;
    CGFloat y = (NSHeight(self.bounds) - boxH) / 2.0;
    NSDictionary *attrs = @{
        NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:22 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : NSColor.labelColor,
    };
    for (NSUInteger i = 0; i < 6; i++) {
        NSRect rect = NSMakeRect(i * (boxW + gap) + 1, y, boxW, boxH);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:6 yRadius:6];
        [NSColor.textBackgroundColor setFill];
        [path fill];
        BOOL active = _focused && i == _cursor;
        [active ? NSColor.controlAccentColor : [NSColor.separatorColor colorWithAlphaComponent:0.8] setStroke];
        path.lineWidth = active ? 2.0 : 1.0;
        [path stroke];
        if (_digits[i]) {
            NSString *s = [NSString stringWithCharacters:&_digits[i] length:1];
            NSSize sz = [s sizeWithAttributes:attrs];
            [s drawAtPoint:NSMakePoint(NSMidX(rect) - sz.width / 2.0, NSMidY(rect) - sz.height / 2.0) withAttributes:attrs];
        }
    }
}

@end

static void ShowAlert(NSString *title, NSString *message, NSWindow *hostWindow) {
    if (!message.length) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = title ?: @"Apple Passwords";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"OK"];
    NSWindow *window = (hostWindow && hostWindow.visible && !hostWindow.miniaturized && !hostWindow.attachedSheet)
        ? hostWindow
        : ((NSApp.keyWindow && !NSApp.keyWindow.attachedSheet) ? NSApp.keyWindow : nil);
    if (window) [alert beginSheetModalForWindow:window completionHandler:nil];
    else [alert runModal];
}

static void ShowUnlockError(NSString *error, NSWindow *hostWindow) {
    ShowAlert(@"Couldn’t Unlock Apple Passwords", error, hostWindow);
}

static BOOL IsHelperOrSelfFrontmost(void) {
    NSString *front = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier;
    if (!front.length || [front isEqual:NSBundle.mainBundle.bundleIdentifier]) return YES;
    for (NSString *prefix in @[
        @"com.apple.PasswordManager",
        @"com.apple.Passwords",
        @"com.apple.AuthenticationServices",
        @"com.apple.CoreServicesUIAgent",
        @"com.apple.UserNotificationCenter",
        @"com.apple.notificationcenterui",
    ]) {
        if ([front hasPrefix:prefix]) return YES;
    }
    return NO;
}

static void OpenAccessibilitySettings(void) {
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt : (__bridge id)kCFBooleanTrue });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
    });
}

static void PromptPIN(NSWindow *hostWindow, NSString *message, void (^done)(BOOL unlocked, NSString *error, BOOL explained)) {
    NSAlert *alert = [NSAlert new];
    NSImage *icon = PasswordsAppIcon();
    if (icon) alert.icon = icon;
    alert.messageText = @"Enable Password AutoFill";
    alert.informativeText = message ?: @"A verification code has been generated by your Mac. Enter the code to continue.";
    RTPINView *pinView = [RTPINView new];
    alert.accessoryView = pinView;
    [alert addButtonWithTitle:@"Unlock"];
    [alert addButtonWithTitle:@"Cancel"];
    BOOL offerSettings = PasswordsAutoCode.on && !AXIsProcessTrusted();
    if (offerSettings) [alert addButtonWithTitle:@"Open Settings"];
    __weak NSAlert *weakAlert = alert;
    pinView.onComplete = ^(NSString *code) { [weakAlert.buttons.firstObject performClick:nil]; };
    [alert layout];
    alert.window.initialFirstResponder = pinView;
    NSDate *openedAt = [NSDate date];
    __block BOOL reclaiming = NO;
    __block NSMutableArray *observers = [NSMutableArray array];

    void (^removeObservers)(void) = ^{
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        NSNotificationCenter *wnc = NSWorkspace.sharedWorkspace.notificationCenter;
        for (id obs in observers) {
            [nc removeObserver:obs];
            [wnc removeObserver:obs];
        }
        [observers removeAllObjects];
    };

    void (^focusPIN)(BOOL allowActivate) = ^(BOOL allowActivate) {
        if (sPinAlert != alert || !alert.window.isVisible) return;
        if (!NSApp.active) {
            if (!allowActivate || !IsHelperOrSelfFrontmost()) return;
            [NSApp activate];
        }
        if (!alert.window.isKeyWindow) [alert.window makeKeyAndOrderFront:nil];
        if (alert.window.firstResponder != pinView) [alert.window makeFirstResponder:pinView];
    };

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    NSNotificationCenter *wnc = NSWorkspace.sharedWorkspace.notificationCenter;
    [observers addObject:[nc addObserverForName:NSWindowDidBecomeKeyNotification object:alert.window queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if (sPinAlert == alert && alert.window.firstResponder != pinView) {
            [alert.window makeFirstResponder:pinView];
        }
    }]];
    // Apple's PasswordManagerBrowserExtensionHelper (LSUIElement) can steal focus shortly after
    // requestChallenge displays the 6-digit code; reclaim focus once settled, without fighting
    // the user if they switch to another regular app.
    void (^maybeReclaim)(void) = ^{
        if (sPinAlert != alert || reclaiming || -[openedAt timeIntervalSinceNow] > 2.5) return;
        if (!IsHelperOrSelfFrontmost()) return;
        reclaiming = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            reclaiming = NO;
            focusPIN(YES);
        });
    };
    [observers addObject:[nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        maybeReclaim();
    }]];
    [observers addObject:[wnc addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        maybeReclaim();
    }]];
    // Stop retrying once the user has left Radian after the initial pairing handoff.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (sPinAlert != alert) return;
        for (id obs in [observers copy]) {
            [nc removeObserver:obs];
            [wnc removeObserver:obs];
        }
        [observers removeAllObjects];
    });

    [NSApp activate];

    void (^handled)(NSModalResponse) = ^(NSModalResponse response) {
        removeObservers();
        sPinAlert = nil;
        NSString *pin = DigitsOnly(pinView.code);
        [pinView clearDigits];
        if (response != NSAlertFirstButtonReturn) {
            if (response != NSModalResponseAbort && sBridgeReady) SendBridge(@"cancelChallenge", nil, nil);
            sPinOpen = NO;
            if (offerSettings && response == NSAlertThirdButtonReturn) OpenAccessibilitySettings();
            return done(NO, nil, YES);
        }
        if (pin.length != 6) {
            dispatch_async(dispatch_get_main_queue(), ^{
                PromptPIN(hostWindow, @"Enter the 6-digit verification code.", done);
            });
            return;
        }
        SendBridge(@"verifyPin", @{ @"pin" : pin }, ^(NSDictionary *reply) {
            if ([reply[@"state"] isKindOfClass:NSString.class]) SetState(reply[@"state"]);
            if ([reply[@"ok"] boolValue] && [sState isEqual:@"unlocked"]) {
                sPinOpen = NO;
                return done(YES, nil, NO);
            }
            if ([sState isEqual:@"no_helper"] || !sBridgeReady) {
                sPinOpen = NO;
                if ([sState isEqual:@"no_helper"]) Explain(@"no_helper");
                return done(NO, reply[@"error"] ?: @"Apple Passwords helper disconnected.", [sState isEqual:@"no_helper"]);
            }
            NSString *nextMsg = [reply[@"newCode"] boolValue]
                ? @"That code didn’t work. Enter the new 6-digit code shown on your screen."
                : (reply[@"error"] ?: @"Incorrect code. Try again.");
            dispatch_async(dispatch_get_main_queue(), ^{
                PromptPIN(hostWindow, nextMsg, done);
            });
        });
    };

    sPinAlert = alert;
    NSWindow *window = (hostWindow && hostWindow.visible && !hostWindow.miniaturized && !hostWindow.attachedSheet)
        ? hostWindow
        : ((NSApp.keyWindow && !NSApp.keyWindow.attachedSheet) ? NSApp.keyWindow : nil);
    dispatch_async(dispatch_get_main_queue(), ^{ focusPIN(YES); });
    if (window) {
        [window makeKeyAndOrderFront:nil];
        [alert beginSheetModalForWindow:window completionHandler:handled];
        for (NSNumber *ms in @[ @50, @200, @450, @900 ]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ms.integerValue * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                focusPIN(YES);
            });
        }
    } else {
        handled([alert runModal]);
    }
}

static BOOL IsDescendantOfPID(pid_t pid, pid_t ancestor) {
    if (pid <= 1 || ancestor <= 1) return NO;
    pid_t current = pid;
    uid_t me = getuid();
    for (int depth = 0; depth < 8; depth++) {
        if (current == ancestor) return YES;
        if (current <= 1) return NO;
        struct proc_bsdinfo info;
        if (proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) return NO;
        if (info.pbi_uid != me) return NO;
        current = (pid_t)info.pbi_ppid;
    }
    return NO;
}

static NSString *PairingPINFromText(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length < 6 || text.length > 16) return nil;
    NSMutableString *digits = [NSMutableString stringWithCapacity:6];
    NSCharacterSet *ws = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            if (digits.length == 6) return nil;
            [digits appendFormat:@"%C", ch];
        } else if (![ws characterIsMember:ch]) {
            return nil;
        }
    }
    return digits.length == 6 ? digits : nil;
}

static void CollectPairingPINs(AXUIElementRef element, NSUInteger depth, NSUInteger *visited, NSMutableSet<NSString *> *found) {
    if (!element || depth > 8 || *visited >= 64) return;
    (*visited)++;

    CFTypeRef roleRef = NULL;
    if (AXUIElementCopyAttributeValue(element, kAXRoleAttribute, &roleRef) == kAXErrorSuccess && roleRef) {
        NSString *role = CFBridgingRelease(roleRef);
        if ([role isKindOfClass:NSString.class] && [role isEqual:(__bridge NSString *)kAXStaticTextRole]) {
            CFTypeRef valueRef = NULL;
            if (AXUIElementCopyAttributeValue(element, kAXValueAttribute, &valueRef) == kAXErrorSuccess && valueRef) {
                NSString *pin = PairingPINFromText(CFBridgingRelease(valueRef));
                if (pin) [found addObject:pin];
            }
        }
    }

    CFTypeRef childrenRef = NULL;
    if (AXUIElementCopyAttributeValue(element, kAXChildrenAttribute, &childrenRef) == kAXErrorSuccess && childrenRef) {
        NSArray *children = CFBridgingRelease(childrenRef);
        if ([children isKindOfClass:NSArray.class]) {
            for (id child in children) {
                if (*visited >= 64) break;
                if (CFGetTypeID((__bridge CFTypeRef)child) == AXUIElementGetTypeID()) {
                    CollectPairingPINs((__bridge AXUIElementRef)child, depth + 1, visited, found);
                }
            }
        }
    }
}

static NSArray<NSNumber *> *HelperPIDsForBridge(pid_t bridgePID) {
    if (bridgePID <= 1) return @[];
    NSMutableArray<NSNumber *> *pids = [NSMutableArray array];
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.PasswordManagerBrowserExtensionHelper"]) {
        NSString *path = app.bundleURL.path;
        if (![path hasPrefix:@"/System/"]) continue;
        pid_t pid = app.processIdentifier;
        if (IsDescendantOfPID(pid, bridgePID)) [pids addObject:@(pid)];
    }
    return pids;
}

static NSString *ReadPairingPINFromPIDs(NSArray<NSNumber *> *pids) {
    if (!pids.count || !AXIsProcessTrusted()) return nil;
    NSMutableSet<NSString *> *found = [NSMutableSet set];
    for (NSNumber *pidNum in pids) {
        AXUIElementRef axApp = AXUIElementCreateApplication((pid_t)pidNum.intValue);
        if (!axApp) continue;
        AXUIElementSetMessagingTimeout(axApp, 0.25f);
        CFTypeRef windowsRef = NULL;
        if (AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute, &windowsRef) == kAXErrorSuccess && windowsRef) {
            NSArray *windows = CFBridgingRelease(windowsRef);
            if ([windows isKindOfClass:NSArray.class]) {
                for (id window in windows) {
                    if (CFGetTypeID((__bridge CFTypeRef)window) != AXUIElementGetTypeID()) continue;
                    NSUInteger visited = 0;
                    CollectPairingPINs((__bridge AXUIElementRef)window, 0, &visited, found);
                }
            }
        }
        CFRelease(axApp);
    }
    return found.count == 1 ? found.anyObject : nil;
}

static dispatch_queue_t AutoPINQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.radiantweaks.passwords.ax", DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL);
    });
    return queue;
}

static void PollAutoPIN(NSUInteger gen, NSUInteger attempt, NSWindow *hostWindow, void (^done)(BOOL unlocked, NSString *error, BOOL explained)) {
    if (gen != sAutoPinGen || !sBridgeReady || !sPinOpen || !sBridge.running) return;
    if (!PasswordsAutoCode.on || !AXIsProcessTrusted()) return PromptPIN(hostWindow, nil, done);
    NSArray<NSNumber *> *pids = HelperPIDsForBridge(sBridge.processIdentifier);
    dispatch_async(AutoPINQueue(), ^{
        NSString *pin = ReadPairingPINFromPIDs(pids);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != sAutoPinGen || !sBridgeReady || !sPinOpen) return;
            if (pin.length == 6) {
                SendBridge(@"verifyPin", @{ @"pin" : pin }, ^(NSDictionary *reply) {
                    if ([reply[@"state"] isKindOfClass:NSString.class]) SetState(reply[@"state"]);
                    if ([reply[@"ok"] boolValue] && [sState isEqual:@"unlocked"]) {
                        sPinOpen = NO;
                        if (!NSApp.active && IsHelperOrSelfFrontmost()) [NSApp activate];
                        return done(YES, nil, NO);
                    }
                    if ([sState isEqual:@"no_helper"] || !sBridgeReady) {
                        sPinOpen = NO;
                        if ([sState isEqual:@"no_helper"]) Explain(@"no_helper");
                        return done(NO, reply[@"error"] ?: @"Apple Passwords helper disconnected.", [sState isEqual:@"no_helper"]);
                    }
                    NSString *nextMsg = [reply[@"newCode"] boolValue]
                        ? @"Couldn’t enter the code automatically. Enter the new 6-digit code shown on your screen."
                        : @"Couldn’t enter the code automatically. Enter the 6-digit code shown on your screen.";
                    PromptPIN(hostWindow, nextMsg, done);
                });
                return;
            }
            if (attempt + 1 < 70) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    PollAutoPIN(gen, attempt + 1, hostWindow, done);
                });
            } else {
                PromptPIN(hostWindow, nil, done);
            }
        });
    });
}

/// Reads the 6-digit code from our helper's Apple verification window using Accessibility and submits it once.
/// Falls back to the manual PIN prompt if the window isn't found in time or verification fails, so it never loops into lockout.
static void AutoVerifyPIN(NSWindow *hostWindow, void (^done)(BOOL unlocked, NSString *error, BOOL explained)) {
    PollAutoPIN(++sAutoPinGen, 0, hostWindow, done);
}

static void Unlock(NSWindow *hostWindow, void (^done)(BOOL unlocked, NSString *error, BOOL explained)) {
    if (sPinOpen) return done(NO, @"Pairing is already open.", YES);
    sPinOpen = YES;
    ResetIdleTimer();
    EnsureBridge(^(BOOL ok, NSString *error) {
        if (!ok) {
            sPinOpen = NO;
            BOOL explained = [error isEqual:kNoBrowser];
            return done(NO, error, explained);
        }
        if ([sState isEqual:@"unlocked"]) {
            sPinOpen = NO;
            return done(YES, nil, NO);
        }
        if ([sState isEqual:@"no_helper"]) {
            sPinOpen = NO;
            Explain(@"no_helper");
            return done(NO, @"Apple Passwords helper unavailable.", YES);
        }
        SendBridge(@"requestChallenge", @{ @"ifNeeded" : @YES }, ^(NSDictionary *reply) {
            if ([reply[@"state"] isKindOfClass:NSString.class]) SetState(reply[@"state"]);
            if ([sState isEqual:@"unlocked"]) {
                sPinOpen = NO;
                return done(YES, nil, NO);
            }
            if (![reply[@"ok"] boolValue]) {
                sPinOpen = NO;
                return done(NO, reply[@"error"] ?: @"Couldn’t start pairing.", NO);
            }
            if (PasswordsAutoCode.on) {
                if (AXIsProcessTrusted()) {
                    AutoVerifyPIN(hostWindow, done);
                    return;
                }
                PromptPIN(hostWindow, @"Accessibility permission isn’t enabled for Radian. Enter the 6-digit code shown on your screen, or enable Accessibility in System Settings.", done);
                return;
            }
            PromptPIN(hostWindow, nil, done);
        });
    });
}

#pragma mark Panel Actions & Page Protocol

static void QueryAndShow(RTWebPage *page, NSString *fieldId, NSString *fieldKind) {
    NSUInteger gen = ++sQueryGen;
    if (!sBridgeReady || ![sState isEqual:@"unlocked"]) {
        sPanelLoading = NO;
        if (sPanelHasValue && !sPanelForce) DismissPanel(YES);
        else ShowLockedPanel();
        return;
    }
    sPanelLoading = YES;
    [page findURL:^(NSString *url) {
        NSString *expectedOrigin = OriginOfURL(url);
        if (gen != sQueryGen || sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
        if (!expectedOrigin || !NSApp.active) return DismissPanel(YES);
        sPanelExpectedOrigin = expectedOrigin;
        if ([fieldKind isEqual:@"otp"]) {
            SendBridge(@"getOneTimeCodes", @{ @"tabId" : @(page.tabID), @"url" : url }, ^(NSDictionary *reply) {
                if (gen != sQueryGen || sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
                sPanelLoading = NO;
                if (![reply[@"ok"] boolValue]) {
                    if (![sState isEqual:@"unlocked"]) ShowLockedPanel();
                    else DismissPanel(YES);
                    return;
                }
                [page findCommittedURL:^(NSString *currentURL) {
                    if (gen != sQueryGen || sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
                    if (![OriginOfURL(currentURL) isEqual:expectedOrigin]) return DismissPanel(YES);
                    NSArray *entries = [reply[@"entries"] isKindOfClass:NSArray.class] ? reply[@"entries"] : @[];
                    sAllOtps = entries;
                    BuildUnlockedMenu();
                }];
            });
        } else {
            SendBridge(@"getLogins", @{ @"tabId" : @(page.tabID), @"url" : url }, ^(NSDictionary *reply) {
                if (gen != sQueryGen || sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
                sPanelLoading = NO;
                if (![reply[@"ok"] boolValue]) {
                    if (![sState isEqual:@"unlocked"]) ShowLockedPanel();
                    else DismissPanel(YES);
                    return;
                }
                [page findCommittedURL:^(NSString *currentURL) {
                    if (gen != sQueryGen || sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
                    if (![OriginOfURL(currentURL) isEqual:expectedOrigin]) return DismissPanel(YES);
                    NSArray *logins = [reply[@"logins"] isKindOfClass:NSArray.class] ? reply[@"logins"] : @[];
                    sAllLogins = logins;
                    BuildUnlockedMenu();
                }];
            });
        }
    }];
}

static NSDictionary *MatchUniqueOtp(NSArray *entries, NSString *username, NSString *domain, NSString *source) {
    if (![entries isKindOfClass:NSArray.class] || !entries.count) return nil;
    BOOL anyUser = NO, anyDomain = NO, anySource = NO;
    for (id item in entries) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        if ([item[@"username"] isKindOfClass:NSString.class] && [item[@"username"] length]) anyUser = YES;
        if ([item[@"domain"] isKindOfClass:NSString.class] && [item[@"domain"] length]) anyDomain = YES;
        if ([item[@"source"] isKindOfClass:NSString.class] && [item[@"source"] length]) anySource = YES;
    }
    NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
    NSMutableSet<NSString *> *codes = [NSMutableSet set];
    for (id item in entries) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *u = [item[@"username"] isKindOfClass:NSString.class] ? item[@"username"] : @"";
        NSString *d = [item[@"domain"] isKindOfClass:NSString.class] ? item[@"domain"] : @"";
        NSString *s = [item[@"source"] isKindOfClass:NSString.class] ? item[@"source"] : @"";
        NSString *code = [item[@"code"] isKindOfClass:NSString.class] ? item[@"code"] : @"";
        if (!code.length) continue;
        if ((username.length && u.length && ![u isEqual:username]) || (username.length && anyUser && !u.length)) continue;
        if ((domain.length && d.length && ![d isEqual:domain]) || (domain.length && anyDomain && !d.length)) continue;
        if ((source.length && s.length && ![s isEqual:source]) || (source.length && anySource && !s.length)) continue;
        [matches addObject:item];
        [codes addObject:code];
    }
    return (matches.count && codes.count == 1) ? matches.firstObject : nil;
}

static void OpenPasswordsFallback(void) {
    NSString *appPath = @"/System/Applications/Passwords.app";
    if ([NSFileManager.defaultManager fileExistsAtPath:appPath]) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:appPath]];
    }
}

static void ActivateItemAtIndex(NSInteger index) {
    if (index < 0 || (NSUInteger)index >= sPanelItems.count || !sPanelPage) return;
    NSDictionary *item = sPanelItems[index];
    RTWebPage *page = sPanelPage;
    NSString *fieldId = sPanelFieldId;
    NSString *expectedOrigin = sPanelExpectedOrigin;
    BOOL hasPasswordField = sPanelHasPasswordField;
    NSInteger inputVersion = sPanelInputVersion;
    NSString *kind = item[@"kind"];
    if ([kind isEqual:@"busy"]) return;
    ResetIdleTimer();

    if ([kind isEqual:@"unlock"] && !sBridgeReady && !sPinOpen && !sUnlockPage) ShowBusyPanel();
    else DismissPanel(YES);

    if ([kind isEqual:@"unlock"]) {
        if (sPinOpen || sUnlockPage != nil) return;
        NSWindow *hostWindow = RTBrowserView(page.tabID).window;
        // The view inside the browser view that has the keyboard. The browser view itself doesn't pass keys on.
        __weak NSView *typing = [hostWindow.firstResponder isKindOfClass:NSView.class] ? (NSView *)hostWindow.firstResponder : nil;
        [page findURL:^(NSString *url) {
            if (sPinOpen || sUnlockPage != nil || !IsAllowedURL(url) || !NSApp.active) return DismissPanel(YES);
            sUnlockPage = page;
            sUnlockFieldId = fieldId;
            Unlock(hostWindow, ^(BOOL unlocked, NSString *error, BOOL explained) {
                RTWebPage *pendingPage = sUnlockPage;
                NSString *pendingFieldId = sUnlockFieldId;
                if (pendingPage == page && [pendingFieldId isEqual:fieldId]) ClearPendingUnlock();
                if (sPanelItems.count && [sPanelItems[0][@"kind"] isEqual:@"busy"]) DismissPanel(YES);
                if (sBridgeReady && !unlocked) StopBridge(nil);
                else ResetIdleTimer();
                if (!unlocked) {
                    if (!explained && error.length) ShowUnlockError(error, hostWindow);
                    return;
                }
                if (pendingPage != page || ![sPages containsObject:page]) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSView *bv = RTBrowserView(page.tabID);
                    NSWindow *win = bv.window;
                    if (bv && win && !bv.hiddenOrHasHiddenAncestor && (NSApp.active || IsHelperOrSelfFrontmost())) {
                        if (!NSApp.active) [NSApp activate];
                        [win makeKeyAndOrderFront:nil];
                        [win makeFirstResponder:[typing isDescendantOf:bv] ? typing : bv];
                    }
                    // Wait briefly for CEF to finish restoring focus after the sheet closes, then refresh
                    // fresh geometry/inputVersion from the active field (so clicks always pass findURL:).
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                        if (![sPages containsObject:page] || ![sState isEqual:@"unlocked"]) return;
                        if (sPanelPage && sPanelPage != page) return;
                        [page send:@"__refresh" detail:@{ @"fieldId" : pendingFieldId ?: @"", @"force" : @YES }];
                    });
                });
            });
        }];
        return;
    }

    if ([kind isEqual:@"openPasswords"] || [kind isEqual:@"createPassword"]) {
        NSString *paramKey = [kind isEqual:@"createPassword"] ? @"newPasswordUrl" : @"searchUrl";
        [page findURL:^(NSString *url) {
            if (!IsAllowedURL(url) || !NSApp.active) return;
            EnsureBridge(^(BOOL ok, NSString *error) {
                if (!ok) return OpenPasswordsFallback();
                SendUserRequest(@"launchPasswordsApp", @{ paramKey : url }, ^(NSDictionary *reply) {
                    if (![reply[@"ok"] boolValue]) OpenPasswordsFallback();
                });
            });
        }];
        return;
    }

    if ([kind isEqual:@"login"]) {
        NSString *username = [item[@"username"] isKindOfClass:NSString.class] ? item[@"username"] : @"";
        if (!hasPasswordField && username.length) {
            [page send:@"__fill" detail:@{ @"kind" : @"username", @"fieldId" : fieldId, @"username" : username, @"inputVersion" : @(inputVersion) }];
            return;
        }
        if (!sBridgeReady || ![sState isEqual:@"unlocked"]) return;
        NSWindow *hostWindow = RTBrowserView(page.tabID).window;
        [page findURL:^(NSString *url) {
            NSString *origin = OriginOfURL(url);
            if (!origin || !NSApp.active || (expectedOrigin && ![origin isEqual:expectedOrigin])) return;
            SendUserRequest(@"getPassword", @{ @"tabId" : @(page.tabID), @"url" : url, @"username" : username }, ^(NSDictionary *reply) {
                if (![reply[@"ok"] boolValue]) {
                    ShowAlert(@"Couldn’t Fill Password", reply[@"error"] ?: @"Apple Passwords didn’t return a password.", hostWindow);
                    return;
                }
                id credObj = reply[@"credential"];
                if (![credObj isKindOfClass:NSDictionary.class]) {
                    ShowAlert(@"Couldn’t Fill Password", @"Multiple or unavailable passwords matched this username. Open the Passwords app to choose one.", hostWindow);
                    return;
                }
                NSString *credUser = [credObj[@"username"] isKindOfClass:NSString.class] ? credObj[@"username"] : @"";
                NSString *credPass = [credObj[@"password"] isKindOfClass:NSString.class] ? credObj[@"password"] : @"";
                if (!credPass.length) {
                    ShowAlert(@"Couldn’t Fill Password", @"That saved account has no password. Open the Passwords app to inspect it.", hostWindow);
                    return;
                }
                [page findCommittedURL:^(NSString *currentURL) {
                    if (![sPages containsObject:page] || ![OriginOfURL(currentURL) isEqual:origin]) return;
                    [page send:@"__fill" detail:@{
                        @"kind" : @"password",
                        @"fieldId" : fieldId,
                        @"username" : credUser,
                        @"password" : credPass,
                        @"inputVersion" : @(inputVersion),
                    }];
                }];
            });
        }];
        return;
    }

    if ([kind isEqual:@"otp"]) {
        if (!sBridgeReady || ![sState isEqual:@"unlocked"]) return;
        NSString *username = [item[@"username"] isKindOfClass:NSString.class] ? item[@"username"] : @"";
        NSString *domain = [item[@"domain"] isKindOfClass:NSString.class] ? item[@"domain"] : @"";
        NSString *source = [item[@"source"] isKindOfClass:NSString.class] ? item[@"source"] : @"";
        NSWindow *hostWindow = RTBrowserView(page.tabID).window;
        [page findURL:^(NSString *url) {
            NSString *origin = OriginOfURL(url);
            if (!origin || !NSApp.active || (expectedOrigin && ![origin isEqual:expectedOrigin])) return;
            SendUserRequest(@"readOneTimeCode", @{ @"tabId" : @(page.tabID), @"url" : url, @"username" : username }, ^(NSDictionary *reply) {
                if (![reply[@"ok"] boolValue]) {
                    ShowAlert(@"Couldn’t Fill Verification Code", reply[@"error"] ?: @"Apple Passwords didn’t return a verification code.", hostWindow);
                    return;
                }
                NSDictionary *match = MatchUniqueOtp(reply[@"entries"], username, domain, source);
                NSString *code = match[@"code"];
                if (!code.length) {
                    ShowAlert(@"Couldn’t Fill Verification Code", @"No unique verification code matched this account. Open the Passwords app to copy it.", hostWindow);
                    return;
                }
                [page findCommittedURL:^(NSString *currentURL) {
                    if (![sPages containsObject:page] || ![OriginOfURL(currentURL) isEqual:origin]) return;
                    [page send:@"__fill" detail:@{
                        @"kind" : @"otp",
                        @"fieldId" : fieldId,
                        @"code" : code,
                        @"inputVersion" : @(inputVersion),
                    }];
                }];
            });
        }];
    }
}

/// Also YES if its window is gone, because then nobody knows.
static BOOL IsPrivate(RTWebPage *page) {
    NSWindow *window = RTBrowserView(page.tabID).window;
    for (RTBrowserWindow *each in RTBrowserWindow.all) if (each.window == window) return each.isPrivate;
    return YES;
}

static BOOL ParseGeometry(NSDictionary *msg, NSRect *outRect, NSSize *outViewport) {
    NSDictionary *r = [msg[@"rect"] isKindOfClass:NSDictionary.class] ? msg[@"rect"] : nil;
    NSDictionary *v = [msg[@"viewport"] isKindOfClass:NSDictionary.class] ? msg[@"viewport"] : nil;
    if (!r || !v) return NO;
    if (!IsFiniteNumber(r[@"x"]) || !IsFiniteNumber(r[@"y"]) || !IsFiniteNumber(r[@"width"]) || !IsFiniteNumber(r[@"height"])) return NO;
    if (!IsFiniteNumber(v[@"width"]) || !IsFiniteNumber(v[@"height"])) return NO;
    double vw = [v[@"width"] doubleValue], vh = [v[@"height"] doubleValue];
    if (vw <= 0 || vh <= 0 || vw > 20000 || vh > 20000) return NO;
    *outRect = NSMakeRect([r[@"x"] doubleValue], [r[@"y"] doubleValue], [r[@"width"] doubleValue], [r[@"height"] doubleValue]);
    *outViewport = NSMakeSize(vw, vh);
    return YES;
}

static void Received(RTWebPage *page, NSString *text) {
    if (!text) {
        if (sPanelPage == page) DismissPanel(NO);
        [sPages removeObject:page];
        return;
    }
    if (text.length > kMaxPageMessageLength) return;
    [sPages addObject:page];
    NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![msg isKindOfClass:NSDictionary.class]) return;
    NSString *kind = [msg[@"kind"] isKindOfClass:NSString.class] ? msg[@"kind"] : nil;
    if (!kind || !sPatch->on) return;

    if ([kind isEqual:@"dismiss"]) {
        NSString *fieldId = [msg[@"fieldId"] isKindOfClass:NSString.class] ? msg[@"fieldId"] : nil;
        if (sPanelPage == page && (!fieldId || [sPanelFieldId isEqual:fieldId])) DismissPanel(YES);
        return;
    }

    if ([kind isEqual:@"focus"]) {
        NSString *fieldId = [msg[@"fieldId"] isKindOfClass:NSString.class] ? msg[@"fieldId"] : nil;
        NSString *fieldKind = [msg[@"field"] isKindOfClass:NSString.class] ? msg[@"field"] : nil;
        if (!IsValidFieldString(fieldId, 64, NO) || ![@[ @"username", @"password", @"otp" ] containsObject:fieldKind ?: @""]) return;
        NSRect rect;
        NSSize viewport;
        if (!ParseGeometry(msg, &rect, &viewport)) return;
        NSString *typed = [msg[@"value"] isKindOfClass:NSString.class] ? msg[@"value"] : @"";
        if (typed.length > kMaxUsernameLength) return;

        // Avoid cancelling or flickering an active PIN pairing flow on the same field when focus returns.
        if (sPinOpen && sUnlockPage == page && [sUnlockFieldId isEqual:fieldId]) {
            sPanelFieldRect = rect;
            sPanelViewport = viewport;
            sPanelTyped = typed;
            sPanelInputVersion = [msg[@"inputVersion"] isKindOfClass:NSNumber.class] ? [msg[@"inputVersion"] integerValue] : sPanelInputVersion;
            return;
        }

        DismissPanel(YES);
        sPanelPage = page;
        sPanelFieldId = fieldId;
        sPanelFieldKind = fieldKind;
        sPanelIsNewPassword = [msg[@"isNewPassword"] boolValue];
        sPanelHasPasswordField = [msg[@"hasPasswordField"] boolValue];
        sPanelHasValue = [msg[@"hasValue"] boolValue];
        sPanelForce = [msg[@"force"] boolValue];
        sPanelTyped = typed;
        sPanelInputVersion = [msg[@"inputVersion"] isKindOfClass:NSNumber.class] ? [msg[@"inputVersion"] integerValue] : 0;
        sPanelFieldRect = rect;
        sPanelViewport = viewport;
        sAllLogins = @[];
        sAllOtps = @[];
        QueryAndShow(page, fieldId, fieldKind);
        return;
    }

    if ([kind isEqual:@"update"]) {
        NSString *fieldId = [msg[@"fieldId"] isKindOfClass:NSString.class] ? msg[@"fieldId"] : nil;
        if (sPanelPage != page || ![sPanelFieldId isEqual:fieldId]) return;
        NSRect rect;
        NSSize viewport;
        if (!ParseGeometry(msg, &rect, &viewport)) return;
        NSString *typed = [msg[@"value"] isKindOfClass:NSString.class] ? msg[@"value"] : @"";
        if (typed.length > kMaxUsernameLength) return;
        sPanelHasValue = [msg[@"hasValue"] boolValue];
        sPanelTyped = typed;
        sPanelFieldRect = rect;
        sPanelViewport = viewport;
        sPanelInputVersion = [msg[@"inputVersion"] isKindOfClass:NSNumber.class] ? [msg[@"inputVersion"] integerValue] : sPanelInputVersion;
        ResetIdleTimer();
        if (sPanelLoading) return;
        if (sBridgeReady && [sState isEqual:@"unlocked"]) BuildUnlockedMenu();
        else if (!typed.length) ShowLockedPanel();
        else DismissPanel(YES);
        return;
    }

    if ([kind isEqual:@"key"]) {
        NSString *fieldId = [msg[@"fieldId"] isKindOfClass:NSString.class] ? msg[@"fieldId"] : nil;
        NSString *key = [msg[@"key"] isKindOfClass:NSString.class] ? msg[@"key"] : nil;
        if (sPanelPage != page || ![sPanelFieldId isEqual:fieldId] || !sMenu) return;
        if ([key isEqual:@"Escape"]) return DismissPanel(YES);
        if ([key isEqual:@"ArrowDown"]) {
            Select((sSelectedIndex + 1) % (NSInteger)sPanelItems.count);
            return [sMenu scrollToSelected];
        }
        if ([key isEqual:@"ArrowUp"]) {
            Select(sSelectedIndex <= 0 ? (NSInteger)sPanelItems.count - 1 : sSelectedIndex - 1);
            return [sMenu scrollToSelected];
        }
        if ([key isEqual:@"Enter"] && sSelectedIndex >= 0 && NSProcessInfo.processInfo.systemUptime - sReturnPressed < 1) {
            sReturnPressed = 0;
            ActivateItemAtIndex(sSelectedIndex);
        }
        return;
    }

    if ([kind isEqual:@"save"]) {
        if (!sBridgeReady || ![sState isEqual:@"unlocked"] || IsPrivate(page)) return;
        NSString *username = [msg[@"username"] isKindOfClass:NSString.class] ? msg[@"username"] : @"";
        NSString *password = [msg[@"password"] isKindOfClass:NSString.class] ? msg[@"password"] : nil;
        if (!IsValidFieldString(username, kMaxUsernameLength, YES) || !IsValidFieldString(password, kMaxPasswordLength, NO)) return;
        [page findURL:^(NSString *url) {
            if (!IsAllowedURL(url) || !NSApp.active) return;
            SendUserRequest(@"saveLogin", @{ @"tabId" : @(page.tabID), @"url" : url, @"username" : username, @"password" : password }, ^(NSDictionary *reply) {
                (void)reply;
            });
        }];
    }
}

static void Install(RTPatch *patch) {
    sPatch = patch;
    sPages = [NSMutableSet set];
    RTHideRadianPasswordRow(^BOOL { return sPatch->on; });
    // Programs can press keys in pages with the radian command. Those don't come through here, and mustn't fill a password they could read.
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        if (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter) sReturnPressed = NSProcessInfo.processInfo.systemUptime;
        return event;
    }];
    sScript = RTInstallIsolatedPageScript([[NSString alloc] initWithData:Embedded("__passwords_js") encoding:NSUTF8StringEncoding], ^(RTWebPage *page, NSString *text) { Received(page, text); }, ^{
        sPatch->unavailable = YES;
        RTSetPatch(sPatch, NO);
        RTPostStateChanged();
    });
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        DismissPanel(YES);
    }];
    NSNotificationCenter *wnc = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[ NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification ]) {
        [wnc addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            DismissPanel(YES);
        }];
    }
    for (NSNotificationName name in @[
        NSWindowDidResignKeyNotification,
        NSWindowWillCloseNotification,
        NSWindowWillBeginSheetNotification,
        NSWindowDidChangeScreenNotification,
        NSWindowDidResizeNotification,
        NSWindowDidMoveNotification,
    ]) {
        [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (sPanelHostWindow && note.object == sPanelHostWindow) DismissPanel(YES);
        }];
    }
    [nc addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        StopBridge(nil);
    }];
}

static void Apply(RTPatch *patch) {
    if (!patch->on) {
        StopBridge(nil);
        NSString *folder = StateDir();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [NSFileManager.defaultManager removeItemAtPath:folder error:nil]; });
    }
    RTUpdateRadianPasswordRow();
    Broadcast(@"__state", @{ @"enabled" : @(patch->on) });
    RTSetPageScriptOn(sScript, patch->on);
}

RT_PATCH(Passwords) {
    .key = @"passwords",
    .order = 115,
    .title = @"Passwords",
    .detail = @"Fills and saves logins and verification codes with Apple Passwords. Needs Chrome, Firefox or another browser Apple has approved.",
    .section = @"Websites",
    .color = RTColorGreen,
    .glyph = @"<circle cx='16' cy='22' r='7.5'/><path d='M23.5 22H37M31.5 22V28M37 22V27'/>",
    .classes = RTClasses(RTRadianPasswordRow),
    .available = Available,
    .install = Install,
    .apply = Apply,
};

static void ApplyIdle(RTPatch *patch) { ResetIdleTimer(); }

RT_PATCH(PasswordsIdle) {
    .key = @"passwordsIdle",
    .order = 116,
    .title = @"Disconnect After 1 Minute of Inactivity",
    .detail = @"Quits the background browser to free memory. Without automatic code entry, you’ll need a new 6-digit code next time.",
    .section = @"Websites",
    .partOf = @"passwords",
    .apply = ApplyIdle,
};

static void ConfirmAutoCode(RTPatch *patch, void (^allow)(BOOL)) {
    if (sConfirmOpen) return allow(NO);
    sConfirmOpen = YES;
    BOOL trusted = AXIsProcessTrusted();
    NSAlert *alert = [NSAlert new];
    NSImage *icon = PasswordsAppIcon();
    if (icon) alert.icon = icon;
    alert.messageText = @"Enter Verification Code Automatically?";
    alert.informativeText = trusted
        ? @"When Apple Passwords shows a 6-digit verification code, Radian will use Accessibility to read the code from Apple’s window and submit it on your behalf.\n\nRadian already has Accessibility permission. Only allow this if you want Radian to approve Passwords pairing automatically."
        : @"When Apple Passwords shows a 6-digit verification code, Radian will use Accessibility to read the code from Apple’s window and submit it on your behalf.\n\nNext, System Settings will open to Privacy & Security → Accessibility so you can allow Radian.";
    [alert addButtonWithTitle:@"Allow"];
    [alert addButtonWithTitle:@"Cancel"];
    void (^finish)(NSModalResponse) = ^(NSModalResponse response) {
        sConfirmOpen = NO;
        if (response != NSAlertFirstButtonReturn) return allow(NO);
        if (!AXIsProcessTrusted()) OpenAccessibilitySettings();
        allow(YES);
    };
    NSWindow *window = RTViews(RTRadianSettingsSidebar).firstObject.window ?: NSApp.keyWindow ?: NSApp.mainWindow;
    if (window && window.visible && !window.attachedSheet) [alert beginSheetModalForWindow:window completionHandler:finish];
    else finish([alert runModal]);
}

static void ApplyAutoCode(RTPatch *patch) {
    if (!patch->on) sAutoPinGen++;
}

RT_PATCH(PasswordsAutoCode) {
    .key = @"passwordsAutoCode",
    .order = 117,
    .title = @"Enter Verification Code Automatically",
    .detail = @"Reads the 6-digit code from Apple’s window using Accessibility so you don’t have to type it. Requires Accessibility permission.",
    .section = @"Websites",
    .partOf = @"passwords",
    .confirm = ConfirmAutoCode,
    .apply = ApplyAutoCode,
};
