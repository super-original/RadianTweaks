// radianpatch puts RadianTweaks into Radian, takes it out, and keeps both up to date.
// The radiantweaks command and the Tweaks page in Radian's settings both use it.
#import "Answer.h"
#import "Release.h"
#import "Setup.h"
#import "Sparkle.h"
#include <sys/mount.h>

#pragma mark Installing

static NSString *pristinePath(void) {
    return inHome([NSString stringWithFormat:@"pristine/%@-%@", infoValue(@"CFBundleShortVersionString"), infoValue(@"CFBundleVersion")]);
}

/// Signals wait until the swap and the link are both done.
static void shielded(void (^work)(void)) {
    sigset_t signals, before;
    sigemptyset(&signals);
    for (int *signal = (int[]){ SIGINT, SIGTERM, SIGHUP, 0 }; *signal; signal++) sigaddset(&signals, *signal);
    sigprocmask(SIG_BLOCK, &signals, &before);
    work();
    sigprocmask(SIG_SETMASK, &before, NULL);
}

/// Puts a copy of `source` where Radian's Sparkle is. The copy is made next to it first, so the swap is one rename.
static BOOL replaceSparkle(NSString *source) {
    NSString *next = [sparklePath().stringByDeletingLastPathComponent stringByAppendingPathComponent:@".radianpatch"];
    BOOL ok = copyItem(source, next) && swapFolders(next, sparklePath());
    removeItem(next);
    return ok;
}

static BOOL patch(void) {
    struct statfs volume;
    if (!radianVersion()) return fail(@"There's no Radian at %@.", gApp);
    if (statfs(gApp.fileSystemRepresentation, &volume) == 0 && volume.f_flags & MNT_RDONLY)
        return fail(@"Radian is on a disk image. Move it to Applications first.");
    if (!exists(inHome(@"RadianTweaks.dylib"))) return fail(@"%@ is missing. Install RadianTweaks again.", inHome(@"RadianTweaks.dylib"));
    if (isPatched() && exists(inApp(kLink))) return YES;

    NSString *problem, *pristine = pristinePath(), *staged = inHome(@"staged/Sparkle");
    if (!isPatched()) {
        if (neverOpened()) return fail(@"Open Radian once, then try again.");
        if (!isOfficial(&problem)) return fail(@"%@ was changed by something else. Download Radian again, then try again.\n%@", gApp, problem);
        note(@"patching Radian %@", radianVersion());
        if (!removeItem(inHome(@"pristine")) || !copyItem(sparklePath(), pristine)) return NO;
        if (!copyItem(pristine, staged) || !patchSparkle(staged)) return NO;
    }
    __block BOOL ok = NO;
    shielded(^{
        NSError *error;
        removeItem(inApp(kLink));
        ok = [NSFileManager.defaultManager createSymbolicLinkAtPath:inApp(kLink) withDestinationPath:inHome(@"RadianTweaks.dylib") error:&error]
            || fail(@"Can't change %@: %@", gApp, error.localizedDescription);
        ok = ok && (isPatched() || replaceSparkle(staged));
        if (!ok) removeItem(inApp(kLink));
    });
    removeItem(staged);
    return ok;
}

static BOOL restore(void) {
    if (!radianVersion()) return fail(@"There's no Radian at %@.", gApp);
    __block BOOL ok = YES;
    if (isPatched()) {
        if (!exists(pristinePath())) return fail(@"The original files of Radian %@ are missing. Download Radian again to remove RadianTweaks.", radianVersion());
        shielded(^{ ok = replaceSparkle(pristinePath()); });
    }
    NSString *problem;
    return ok && removeItem(inApp(kLink)) && (isOfficial(&problem) || fail(@"Radian doesn't match its signature. Download it again.\n%@", problem));
}

static BOOL reopen(BOOL relaunch) { return relaunch ? quitRadian() && openRadian() : YES; }

static BOOL install(BOOL relaunch) {
    if (!patch()) return NO;
    linkCommands();
    if (relaunch && !reopen(YES)) return NO;
    return say(@"RadianTweaks is in Radian %@. %@", radianVersion(),
               relaunch || !radianPID() ? @"Open Settings > Tweaks to use it." : @"Quit and reopen Radian, then open Settings > Tweaks.");
}

/// Everything get.sh leaves to this, with the release it downloaded. Doing it again repairs or updates.
static BOOL setup(NSString *folder) {
    if (!radianVersion()) return fail(@"Radian isn't in your Applications folder. Get it from https://radian.to and open it once, then try again.");
    if (!waitForFirstOpen() || !waitForPermission() || !takeRelease(folder) || !applyRelease() || !patch()) return NO;
    linkCommands();
    showTweaks();
    return reopen(YES) && say(@"\nDone. Radian is opening its new Tweaks page. It's in Radian > Settings > Tweaks.");
}

static BOOL purge(void) {
    for (NSString *folder in linkFolders()) {
        for (NSString *command in @[ @"radiantweaks", @"radian" ]) {
            NSString *link = [folder stringByAppendingPathComponent:command];
            NSString *target = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:link error:nil];
            if ([target.stringByStandardizingPath isEqual:inHome([@"bin/" stringByAppendingString:command])] && !removeItem(link)) return NO;
        }
    }
    for (NSString *name in @[ @"bin", @"cli", @"passwords", @"RadianTweaks.dylib", @"patches.json", @"pristine", @"staged", @"release.plist", @"source-dir", @"safe-mode.plist", @"radianpatch.log", @".lock" ])
        if (!removeItem(inHome(name))) return NO;
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:env("RADIANTWEAKS_DOMAIN") ?: @"com.radiantweaks"];
    if (rmdir(gHome.fileSystemRepresentation) != 0) printf("Kept %s, because it has other files in it.\n", gHome.UTF8String);
    return YES;
}

static BOOL uninstall(BOOL relaunch, BOOL everything) {
    if (!restore() || !reopen(relaunch)) return NO;
    say(@"Radian %@ is back to the original.%@", radianVersion(), radianPID() && !relaunch ? @" Quit and reopen Radian to finish." : @"");
    return !everything || purge();
}

#pragma mark Updating Radian

/// macOS counts this process as part of the Radian that started it. When someone force quits Radian in the
/// Dock, this is asked to stop too, and the tweaks have to come back first.
static volatile sig_atomic_t sHurry;
static void hurry(int signal) { sHurry = 1; }

static BOOL backWithTweaks(NSString *news) {
    if (!testing()) sleep(2);  // let Radian finish bringing back its windows before it saves them again
    return quitRadian() && patch() && openRadian() && say(@"%@ The tweaks are back.", news);
}

/// Changes when Radian is replaced, even by a security update with the same version. Nil in between.
static NSString *radianCopy(void) {
    NSNumber *file = [NSFileManager.defaultManager attributesOfItemAtPath:inApp(@"Contents/MacOS/Radian") error:nil][NSFileSystemFileNumber];
    return radianVersion() && file ? [NSString stringWithFormat:@"%@ %@", radianVersion(), file] : nil;
}

/// Waits until Radian has updated and opened again, or was closed without updating.
static BOOL waitForUpdate(NSString *before, BOOL *updated) {
    int closed = 0;
    for (int seconds = 0; seconds < 24 * 60 * 60 && !sHurry; seconds++) {
        sleep(1);
        NSString *now = radianCopy();
        if (!now) continue;  // being replaced
        BOOL open = radianPID() != 0;
        *updated = ![now isEqual:before];
        if (*updated && open) return YES;
        // Radian's installer runs before Radian closes, so without one there's no update coming.
        closed = open || radianIsUpdating() ? 0 : closed + 1;
        if (!*updated && closed >= 3) return YES;
    }
    // Asked to stop. Changing Radian while its installer works would break the update.
    for (int i = 0; sHurry && i < 20 && radianPID(); i++) usleep(100000);
    return sHurry && !radianIsUpdating() ? YES : fail(@"Radian didn't finish updating. Run radiantweaks doctor to put the tweaks back.");
}

/// For a Radian that can't update with tweaks in it. This puts the original back and opens it.
/// Without an update the tweaks come straight back. With one, they come back once Radian has updated. The new
/// version has been opened by then, which macOS wants before it accepts any change.
static BOOL updateRadian(BOOL relaunch) {
    NSString *before = radianVersion(), *copy = radianCopy(), *update;
    if (!isPatched()) return fail(@"RadianTweaks isn't in Radian, so Radian updates by itself.");
    signal(SIGTERM, hurry);
    forgetAnswer();
    if (!quitRadian() || !restore() || !openRadian()) return NO;
    say(@"Checking for a new Radian...");
    switch (waitForAnswer(&update)) {
        case AnswerCurrent: return backWithTweaks([NSString stringWithFormat:@"Radian %@ is the newest.", before]);
        case AnswerFailed: return backWithTweaks(@"Radian couldn't check for updates. Try again later.");
        case AnswerUpdate: say(@"Radian %@ is out. Install it in Radian, and the tweaks come back by themselves.", update ?: @""); break;
        case AnswerNone: if (radianPID()) say(@"Radian is open without tweaks. If it has an update, install it. If not, quit Radian. The tweaks come back either way."); break;
    }
    unlockHome();
    BOOL updated = NO;
    if (!waitForUpdate(copy, &updated)) return NO;
    if (updated && !sHurry) sleep(testing() ? 1 : 5);
    if (!lockHome() || !patch()) return NO;
    if (!updated) return say(@"Radian is still %@, and the tweaks are back.", before);
    if (!reopen(relaunch && !sHurry)) return NO;
    return say(@"Radian is now %@, and the tweaks are back%@.", radianVersion(), relaunch ? @"" : @" the next time it opens");
}

/// Radian has just quit to install an update by itself. The tweaks go into the new one before it opens.
static BOOL finishUpdate(BOOL relaunch) {
    signal(SIGTERM, hurry);
    for (int i = 0; radianIsUpdating() && i < 10 * 60 * 4; i++) usleep(250000);
    if (radianIsUpdating()) return fail(@"Radian didn't finish updating. Run radiantweaks doctor to put the tweaks back.");
    // macOS checks an app before it first opens, and calls it damaged if it's not the original then. This has it
    // check now. Without this tool, the original opens once before the tweaks go in.
    if (run(@[ @"/usr/bin/gktool", @"scan", gApp ], NULL) != 0) {
        if (!relaunch) return fail(@"macOS didn't check the new Radian. Open it, then run radiantweaks doctor to put the tweaks back.");
        if (!openRadian()) return NO;
        sleep(5);
    }
    if (!patch() || !reopen(relaunch)) return NO;
    if (relaunch) sleep(testing() ? 1 : 5);
    if (relaunch && !radianPID()) {
        restore();
        openRadian();
        return fail(@"Radian %@ didn't open with the tweaks, so it's open without them.", radianVersion());
    }
    return say(@"Radian is now %@, with the tweaks.", radianVersion());
}

#pragma mark Status

static BOOL status(BOOL online) {
    NSString *problem;
    NSDictionary *latest = online ? latestRelease(&problem) : nil;
    NSDictionary *result = @{
        @"app" : gApp,
        @"radian" : radianVersion() ?: NSNull.null,
        @"patched" : @((BOOL)(isPatched() && exists(inApp(kLink)))),
        @"open" : @((BOOL)(radianPID() != 0)),
        @"installed" : installedRelease()[@"tag"] ?: NSNull.null,
        @"staged" : stagedRelease()[@"tag"] ?: NSNull.null,
        @"latest" : latest[@"tag"] ?: NSNull.null,
        @"radianUpdate" : answeredUpdate() ?: NSNull.null,
        @"radianChecked" : answered() ? @(answered().timeIntervalSince1970) : NSNull.null,
        @"testedWith" : latest[@"radian"] ?: NSNull.null,
        @"available" : @((BOOL)isNewRelease(latest)),
        @"problem" : problem ?: NSNull.null,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys | NSJSONWritingPrettyPrinted | NSJSONWritingWithoutEscapingSlashes error:nil];
    printf("%.*s\n", (int)data.length, (const char *)data.bytes);
    return YES;
}

static const char kUsage[] =
    "usage: radianpatch <command>\n"
    "  setup <folder>                     install the release in that folder, and have Radian show the Tweaks page\n"
    "  install [--relaunch]               put RadianTweaks into Radian; --relaunch quits and reopens Radian\n"
    "  uninstall [--relaunch] [--purge]   put the original Radian back; --purge also deletes RadianTweaks and its settings\n"
    "  update-radian [--relaunch]         check for a new Radian, let it update itself, then put RadianTweaks back\n"
    "  finish-update [--relaunch]         put RadianTweaks into the Radian that's being installed\n"
    "  self-update                        download the latest RadianTweaks release\n"
    "  apply [--relaunch]                 install a downloaded release\n"
    "  status                             what's installed, as JSON\n"
    "  check                              the same, and whether there's a new release\n"
    "--wait <pid> waits for that process to quit first.\n"
    "For tests: RADIANPATCH_HOME, RADIANPATCH_APP, RADIANPATCH_REQUIREMENT, RADIANPATCH_RELEASES, RADIANPATCH_ANSWERS, RADIANTWEAKS_DOMAIN, RADIANTWEAKS_LINK_DIR.\n";

static NSString *findRadian(void) {
    NSString *home = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/Radian.app"];
    return !exists(@"/Applications/Radian.app") && exists(home) ? home : @"/Applications/Radian.app";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        gHome = (env("RADIANPATCH_HOME") ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/RadianTweaks"]).stringByStandardizingPath;
        gApp = (env("RADIANPATCH_APP") ?: findRadian()).stringByStandardizingPath;
        NSString *command = argc > 1 ? @(argv[1]) : @"";
        NSMutableSet<NSString *> *options = [NSMutableSet set];
        pid_t pid = 0;
        BOOL valid = [@[ @"install", @"uninstall", @"update-radian", @"finish-update", @"self-update", @"apply", @"status", @"check" ] containsObject:command];
        NSString *folder = [command isEqual:@"setup"] && argc == 3 ? @(argv[2]) : nil;
        if (folder) valid = YES, argc = 2;
        for (int i = 2; i < argc; i++) {
            if (!strcmp(argv[i], "--wait") && i + 1 < argc) pid = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--relaunch") || !strcmp(argv[i], "--purge")) [options addObject:@(argv[i])];
            else valid = NO;
        }
        if (!valid) return fputs(kUsage, stderr), 2;
        if ([command isEqual:@"status"]) return !status(NO);
        if ([command isEqual:@"check"]) return !status(YES);
        if (geteuid() == 0) return fputs("Don't use sudo. RadianTweaks installs into your own account.\n", stderr), 1;

        // Radian started this and is about to quit, so don't quit with it.
        if (pid) setsid();
        if (pid && !waitForQuit(pid, 60)) return !fail(@"Radian didn't quit, so nothing was changed.");
        if (!lockHome()) return 1;
        BOOL relaunch = [options containsObject:@"--relaunch"], wasOpen = pid || radianPID(), ok = NO;
        if (folder) ok = setup(folder);
        if ([command isEqual:@"install"]) ok = install(relaunch);
        if ([command isEqual:@"uninstall"]) ok = uninstall(relaunch, [options containsObject:@"--purge"]);
        if ([command isEqual:@"update-radian"]) ok = updateRadian(relaunch);
        if ([command isEqual:@"finish-update"]) ok = finishUpdate(relaunch);
        if ([command isEqual:@"self-update"]) ok = stageRelease();
        if ([command isEqual:@"apply"]) ok = applyRelease() && reopen(relaunch);
        // Radian must come back even when something went wrong after it quit.
        if (!ok && wasOpen && (relaunch || !pid) && !radianPID()) openRadian();
        return !ok;
    }
}
