#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"
#import <objc/runtime.h>

static BOOL Available(void) {
    Class coordinator = RTClass(RTRadianFieldCoordinator);
    return class_getInstanceVariable(RTClass(RTRadianSearchSettings), "_preferences")
        && class_getInstanceMethod(coordinator, @selector(controlTextDidChange:));
}

static void Install(RTPatch *patch) {
    SEL changed = @selector(controlTextDidChange:);
    __block void (*change)(id, SEL, NSNotification *);
    change = (void *)RTHook(RTRadianFieldCoordinator, changed, imp_implementationWithBlock(^(id owner, NSNotification *note) {
        if (!patch->on) return change(owner, changed, note);
        [RTSearchAliases edit:note.object coordinator:owner run:^{ change(owner, changed, note); }];
    }));

    if (class_getInstanceMethod(RTClass(RTRadianSettingsTextField), changed)) {
        __block void (*edit)(id, SEL, NSNotification *);
        edit = (void *)RTHook(RTRadianSettingsTextField, changed, imp_implementationWithBlock(^(NSTextField *field, NSNotification *note) {
            if (!patch->on || ![RTAliasEditor change:field]) edit(field, changed, note);
        }));
    }
}

RT_PATCH(SearchAliases) {
    .key = @"searchAliases",
    .order = 80,
    .title = @"Smart Search Shortcuts",
    .detail = @"Type yt and press Tab to search YouTube. Add your own shortcuts in Website Search.",
    .section = @"Search",
    .color = RTColorPink,
    .glyph = @"<path d='M21 11.6A9.5 9.5 0 1 0 27.6 26'/><path d='M26.5 27.5L33.5 34.5'/><path fill='white' stroke-width='1.5' d='M31.5 7.5L25.5 15.5H29.5L28 21.5L34.5 13H30.5Z'/>",
    .classes = RTClasses(RTRadianFieldCoordinator, RTRadianSearchSettings, RTRadianSettingsTextField),
    .available = Available,
    .install = Install,
};
