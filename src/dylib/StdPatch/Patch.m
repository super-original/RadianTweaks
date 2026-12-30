#import "StdPatch/Hide.h"
#import "SafeMode/SafeMode.h"
#import <mach-o/getsect.h>

NSNotificationName const RTStateChanged = @"RTStateChanged";
RTPatch **RTPatches;
NSInteger RTPatchCount;
static NSMutableSet<NSString *> *sInstalled;
static NSString *const kPaused = @"paused";

extern RTPatch *const FirstPatch __asm__("section$start$__DATA$__rtpatches");
extern RTPatch *const LastPatch __asm__("section$end$__DATA$__rtpatches");

static int InOrder(const void *a, const void *b) {
    return (*(RTPatch *const *)a)->order - (*(RTPatch *const *)b)->order;
}

void RTLoadPatches(void) {
    if (RTPatches) return;
    RTPatchCount = &LastPatch - &FirstPatch;
    RTPatches = malloc((size_t)RTPatchCount * sizeof(RTPatch *));
    memcpy(RTPatches, &FirstPatch, (size_t)RTPatchCount * sizeof(RTPatch *));
    qsort(RTPatches, (size_t)RTPatchCount, sizeof(RTPatch *), InOrder);
}

void RTSetPatch(RTPatch *patch, BOOL on) {
    on = on && !patch->unavailable;
    if (patch->on == on) return;
    patch->on = on;
    // A tweak that has never been on adds no hooks.
    if (on && ![sInstalled containsObject:patch->key]) {
        [sInstalled addObject:patch->key];
        if (patch->hides) RTInstallHide(patch);
        if (patch->install) patch->install(patch);
    }
    if (patch->hides) RTApplyHide(patch);
    if (patch->apply) patch->apply(patch);
}

void RTPostStateChanged(void) { [NSNotificationCenter.defaultCenter postNotificationName:RTStateChanged object:nil]; }

#pragma mark Saved switches

NSUserDefaults *RTDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *domain = getenv("RADIANTWEAKS_DOMAIN");
        defaults = [[NSUserDefaults alloc] initWithSuiteName:domain && *domain ? @(domain) : @"com.radiantweaks"];
    });
    return defaults;
}

void RTApplySaved(void) {
    BOOL running = !RTPaused() && !RTSafeMode;
    for (NSInteger i = 0; i < RTPatchCount; i++) RTSetPatch(RTPatches[i], running && RTSavedOn(RTPatches[i]));
    RTPostStateChanged();
}

RTPatch *RTPatchNamed(NSString *key) {
    for (NSInteger i = 0; i < RTPatchCount; i++) if ([RTPatches[i]->key isEqual:key]) return RTPatches[i];
    return NULL;
}

BOOL RTSwitchWorks(RTPatch *patch) {
    RTPatch *whole = patch->partOf ? RTPatchNamed(patch->partOf) : NULL;
    RTPatch *other = patch->pointlessWith ? RTPatchNamed(patch->pointlessWith) : NULL;
    return (!whole || RTSavedOn(whole)) && (!other || !RTSavedOn(other));
}

BOOL RTSavedOn(RTPatch *patch) { return [RTDefaults() objectForKey:patch->key] ? [RTDefaults() boolForKey:patch->key] : patch->onByDefault; }

void RTSavePatch(RTPatch *patch, BOOL on) { [RTDefaults() setBool:on forKey:patch->key]; }

BOOL RTPaused(void) { return [RTDefaults() boolForKey:kPaused]; }

void RTSetPaused(BOOL paused) { [RTDefaults() setBool:paused forKey:kPaused]; }

/// Sees changes made here and by the radiantweaks command.
@interface RTSavedSwitches : NSObject
@end

@implementation RTSavedSwitches
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (NSThread.isMainThread) RTApplySaved();
    else dispatch_async(dispatch_get_main_queue(), ^{ RTApplySaved(); });
}
@end

void RTInstallPatches(void) {
    static RTSavedSwitches *watcher;
    sInstalled = [NSMutableSet set];
    for (NSInteger i = 0; i < RTPatchCount; i++) {
        RTPatch *patch = RTPatches[i];
        if (patch->hides && !RTClass(patch->hides)) patch->unavailable = YES;
        for (const char *const *name = patch->classes; name && *name; name++) if (!RTClass(*name)) patch->unavailable = YES;
        if (patch->available && !patch->available()) patch->unavailable = YES;
        if (patch->unavailable) RTLog(@"%@ needs an update for this version of Radian", patch->key);
    }
    RTApplySaved();
    watcher = [RTSavedSwitches new];
    [RTDefaults() addObserver:watcher forKeyPath:kPaused options:0 context:NULL];
    for (NSInteger i = 0; i < RTPatchCount; i++) [RTDefaults() addObserver:watcher forKeyPath:RTPatches[i]->key options:0 context:NULL];
}

BOOL RTWriteManifest(NSString *path) {
    RTLoadPatches();
    NSMutableArray *patches = [NSMutableArray array];
    for (NSInteger i = 0; i < RTPatchCount; i++) {
        RTPatch *patch = RTPatches[i];
        [patches addObject:@{ @"key" : patch->key, @"title" : patch->title, @"detail" : patch->detail ?: @"", @"section" : patch->section, @"onByDefault" : @(patch->onByDefault),
            @"partOf" : patch->partOf ?: @"", @"glyph" : patch->glyph ?: @"" }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"patches" : patches } options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    return [data writeToFile:path atomically:YES];
}
