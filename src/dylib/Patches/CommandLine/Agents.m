#import "Agents.h"
#import "Layout.h"
#import "Methods.h"
#import "Tabs.h"
#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"

// A tab is an agent's if an agent opened it, and it's still in their folder. So taking one out of the folder takes it
// away from them, and putting one of your own in doesn't give it to them.

static BOOL sApart;
static NSMutableOrderedSet<NSString *> *sWaiting;            // tabs that aren't in the folder yet
static NSMutableDictionary<NSString *, NSNumber *> *sTries;  // how often that didn't work
static NSMutableSet<NSString *> *sItems, *sFolders;          // the ones in it, and the folder of each space. Both are saved.
static NSMutableSet<NSString *> *sSeen;                      // which of those Radian has had since it opened
static NSMutableSet<NSString *> *sOpen;                      // the ones that have been open since then
static NSTimer *sTimer;
static BOOL sFiling, sCollapsed;
static int sEmpty;

static NSString *const kItems = @"agentTabs", *const kFolders = @"agentFolders";
static const int kLinger = 10;  // seconds an empty folder stays, so it doesn't come and go while an agent works

BOOL RTAgentsApart(void) { return sApart; }

static void Save(void) {
    [RTDefaults() setObject:sItems.allObjects forKey:kItems];
    [RTDefaults() setObject:sFolders.allObjects forKey:kFolders];
}

static BOOL Within(RTSavedItem *item, NSDictionary<NSString *, RTSavedItem *> *all) {
    for (int depth = 0; item && depth < 100; item = all[item.folder ?: @""], depth++) if (item.isFolder && [sFolders containsObject:item.identifier]) return YES;
    return NO;
}

/// Everything in the agents' folders, also what someone else put there.
static NSArray<RTSavedItem *> *Contents(RTBrowserWindow *window) {
    NSArray<RTSavedItem *> *saved = window.saved;
    NSDictionary *all = [NSDictionary dictionaryWithObjects:saved forKeys:[saved valueForKey:@"identifier"]];
    return [saved filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(RTSavedItem *item, id bindings) { return Within(item, all); }]];
}

NSArray<RTSavedItem *> *RTSavedForAgents(RTBrowserWindow *window) {
    if (!sApart) return window.saved;
    NSMutableSet<NSString *> *closed = [sOpen mutableCopy];  // what Tidy is about to take away
    for (RTBrowserWindow *each in RTNormalWindows()) for (RTRadianTab *tab in each.tabs) if (tab.saved) [closed removeObject:tab.saved];
    return [Contents(window) filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(RTSavedItem *item, id bindings) {
        return item.isFolder || ([sItems containsObject:item.identifier] && ![closed containsObject:item.identifier]);
    }]];
}

NSArray<RTRadianTab *> *RTTabsForAgents(RTBrowserWindow *window) {
    if (!sApart) return window.tabs;
    if (!sItems.count && !sWaiting.count) return @[];
    NSSet *saved = [NSSet setWithArray:[RTSavedForAgents(window) valueForKey:@"identifier"]];
    return [window.tabs filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(RTRadianTab *tab, id bindings) {
        return [sWaiting containsObject:tab.identifier] || (tab.saved && [saved containsObject:tab.saved]);
    }]];
}

NSString *RTAgentFolder(RTBrowserWindow *window, NSInteger space) {
    for (RTSavedItem *item in window.saved) if (item.space == space && [sFolders containsObject:item.identifier]) return item.identifier;
    return nil;
}

#pragma mark Putting tabs in the folder

static void File(void) {
    if (sFiling || !sApart) return;
    for (RTBrowserWindow *window in RTNormalWindows()) {
        NSMutableArray<NSString *> *tabs = [NSMutableArray array];
        // Radian only changes the space that's showing. The others wait.
        for (RTRadianTab *tab in window.tabs) if (tab.space == window.space && [sWaiting containsObject:tab.identifier] && sTries[tab.identifier].intValue < 10) [tabs addObject:tab.identifier];
        if (!tabs.count) continue;
        sFiling = YES;
        RTFileAgentTabs(tabs, window, sCollapsed, ^(BOOL worked) {
            sFiling = NO;
            if (!worked) for (NSString *tab in tabs) sTries[tab] = @(sTries[tab].intValue + 1);
            if (worked && sWaiting.count) dispatch_async(dispatch_get_main_queue(), ^{ File(); });
        });
        return;
    }
}

void RTAgentFiled(NSArray<NSString *> *tabs, NSString *folder) {
    if (folder) [sFolders addObject:folder];
    for (NSString *identifier in tabs) {
        NSString *saved = RTTabWithIdentifier(identifier, NULL).saved;
        if (!saved) continue;
        [sWaiting removeObject:identifier];
        [sTries removeObjectForKey:identifier];
        [sItems addObject:saved];
        [sOpen addObject:saved];
    }
    Save();
}

#pragma mark Tidying up

/// Radian keeps a saved tab when its page closes. Agents' don't need to stay.
static void Tidy(void) {
    if (!sApart || sFiling) return;
    NSMutableSet<NSString *> *tabs = [NSMutableSet set], *open = [NSMutableSet set], *there = [NSMutableSet set];
    NSArray<RTBrowserWindow *> *windows = RTNormalWindows();
    for (RTBrowserWindow *window in windows) for (RTRadianTab *tab in window.tabs) {
        [tabs addObject:tab.identifier];
        if (tab.saved) [open addObject:tab.saved];
    }
    if (!windows.count) return;
    [sWaiting intersectSet:tabs];
    for (NSString *item in open) if ([sItems containsObject:item]) [sOpen addObject:item];

    RTBrowserWindow *window = windows.firstObject;
    NSArray<RTSavedItem *> *contents = Contents(window);
    NSMutableArray<RTSavedItem *> *left = [NSMutableArray array];
    BOOL used = sWaiting.count > 0;
    for (RTSavedItem *item in contents) {
        if (item.isFolder) continue;
        if ([open containsObject:item.identifier] || ![sItems containsObject:item.identifier] || ![sOpen containsObject:item.identifier]) used = YES;
        else [left addObject:item];
    }
    // These could still be on their way when Radian opens, so only what was there can be gone.
    for (RTSavedItem *item in window.saved) [there addObject:item.identifier];
    NSUInteger before = sItems.count + sFolders.count;
    for (NSMutableSet<NSString *> *mine in @[ sItems, sFolders ]) for (NSString *item in mine.allObjects) {
        if ([there containsObject:item]) [sSeen addObject:item];
        else if ([sSeen containsObject:item]) [mine removeObject:item];
    }
    if (sItems.count + sFolders.count != before) Save();
    // While its folder is closed, what's left in it doesn't show, and goes with the folder or once that's opened.
    for (RTSavedItem *item in left) RTForgetSaved(item.identifier, window);

    NSString *folder = RTAgentFolder(window, window.space);
    if (folder) sCollapsed = ![window.expanded containsObject:folder];
    sEmpty = used || !folder ? 0 : sEmpty + 1;
    if (sEmpty <= kLinger) return;
    sEmpty = 0;
    RTDeleteFolder(folder, window);
}

static void Start(void) {
    if (sTimer) return;
    sTimer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        File();
        Tidy();
        if (sWaiting.count || sItems.count || sFolders.count) return;
        [sTimer invalidate];
        sTimer = nil;
    }];
    sTimer.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:sTimer forMode:NSRunLoopCommonModes];
}

void RTTidyAgents(void) {
    if (sApart) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ Tidy(); });
}

void RTAgentOpened(NSString *tab) {
    if (!sApart || !tab) return;
    [sWaiting addObject:tab];
    sEmpty = 0;
    Start();
    dispatch_async(dispatch_get_main_queue(), ^{ File(); });
}

void RTAgentClosed(NSString *saved) {
    if (!sApart || ![sItems containsObject:saved]) return;
    [sOpen addObject:saved];
    RTTidyAgents();
}

#pragma mark The switch

static void Install(RTPatch *patch) {
    sWaiting = [NSMutableOrderedSet orderedSet];
    sTries = [NSMutableDictionary dictionary];
    sItems = [NSMutableSet setWithArray:[RTDefaults() stringArrayForKey:kItems] ?: @[]];
    sFolders = [NSMutableSet setWithArray:[RTDefaults() stringArrayForKey:kFolders] ?: @[]];
    sSeen = [NSMutableSet set];
    sOpen = [NSMutableSet set];
}

static void Apply(RTPatch *patch) {
    sApart = patch->on;
    [sWaiting removeAllObjects];
    [sTimer invalidate];
    sTimer = nil;
    if (sApart && (sItems.count || sFolders.count)) Start();
    RTRestartCommandLine();  // nothing a program already had stays open to it
}

RT_PATCH(AgentFolder) {
    .key = @"agentFolder",
    .order = 131,
    .title = @"Keep Agents in Their Own Folder",
    .section = @"Agents",
    .partOf = @"commandLine",
    .classes = RTClasses("CEFSession"),
    .install = Install,
    .apply = Apply,
};
