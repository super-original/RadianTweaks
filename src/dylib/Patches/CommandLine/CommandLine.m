#import "Control.h"
#import "DevTools.h"
#import "Methods.h"
#import "StdPatch/CEF.h"

// Lets the radian command, and anything else that runs as the same user, control Radian. The control socket gives them
// the port and token of a DevTools connection. Both are only there while this is on.

static RTListener *sControl, *sDevTools;

static NSString *File(NSString *name) { return [RTSupport(@"cli") stringByAppendingPathComponent:name]; }
static NSString *Description(void) { return File(@"Chromium/RadianControl.json"); }

static void Stop(void) {
    if (sControl) [NSFileManager.defaultManager removeItemAtPath:File(@"RadianControl.sock") error:nil];
    RTRemoveFiles();
    [sControl close];
    [sDevTools close];
    sControl = sDevTools = nil;
    RTControlClose();
    RTDevToolsClose();
}

static BOOL Start(void) {
    NSDictionary *mine = @{ NSFilePosixPermissions : @0700 };
    NSFileManager *files = NSFileManager.defaultManager;
    RTRemoveFiles();  // left by a crash
    if (![files createDirectoryAtPath:File(@"Chromium") withIntermediateDirectories:YES attributes:mine error:nil]) return NO;
    [files setAttributes:mine ofItemAtPath:RTSupport(@"cli") error:nil];
    NSMutableData *random = [NSMutableData dataWithLength:32];
    arc4random_buf(random.mutableBytes, random.length);
    NSString *token = [[random base64EncodedStringWithOptions:0] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"="]];
    token = [[token stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    NSString *path = [@"/devtools/browser/" stringByAppendingString:RTDevToolsBrowser()];
    sDevTools = [RTListener webSockets:path token:token answer:^(NSString *asked) {
        return [asked isEqual:@"/radian/active"] ? RTControlActive() : nil;
    } accepted:^(RTConnection *connection) { RTDevToolsAccept(connection); }];
    static int generation;
    NSDictionary *endpoint = @{ @"port" : @(sDevTools.port), @"token" : token, @"generation" : @(++generation) };
    sControl = sDevTools ? [RTListener lines:File(@"RadianControl.sock") accepted:^(RTConnection *connection) { RTControlAccept(connection, endpoint); }] : nil;
    // The token isn't in it: only the socket gives it out.
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{ @"port" : @(sDevTools.port), @"browser" : path, @"pid" : @(getpid()), @"generation" : @(generation) } options:0 error:nil];
    return sControl && [files createFileAtPath:Description() contents:json attributes:@{ NSFilePosixPermissions : @0600 }];
}

static void Begin(void) {
    if (Start()) return;
    RTLog(@"the radian command can't be let in");
    Stop();
}

void RTRestartCommandLine(void) {
    if (!sControl) return;
    Stop();
    Begin();
}

static void Apply(RTPatch *patch) {
    if (patch->on == (sControl != nil)) return;
    patch->on ? Begin() : Stop();
}

static void Install(RTPatch *patch) {
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) { Stop(); }];
}

static NSString *Verify(RTPatch *patch) {
    BOOL there = [NSFileManager.defaultManager fileExistsAtPath:File(@"RadianControl.sock")] && [NSFileManager.defaultManager fileExistsAtPath:Description()];
    if (there != patch->on) return patch->on ? @"programs can't get in" : @"programs can still get in";
    return nil;
}

RT_PATCH(CommandLine) {
    .key = @"commandLine",
    .order = 130,
    .title = @"Command Line",
    .detail = @"Lets agents and scripts use any page you’re signed in to.",
    .section = @"Agents",
    .color = RTColorGray,
    .glyph = @"<rect x='7.5' y='10.5' width='29' height='23' rx='7'/><path d='M14 18L18 22L14 26M22.5 26H28.5'/>",
    .classes = RTClasses("CEFSession"),
    .install = Install,
    .apply = Apply,
    .verify = Verify,
};
