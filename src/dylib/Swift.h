// What the Swift files can use.
#import "StdPatch/StdPatch.h"
#import "SafeMode/SafeMode.h"
#import "Updates/Updates.h"
#import "Patches/AskPage/AskPage.h"
#import "Patches/SwipeSpaces/SpaceDots.h"

// Swift can't see inside structs that hold Objective-C strings.
static inline NSString *RTPatchKey(RTPatch *patch) { return patch->key; }
static inline NSString *RTPatchTitle(RTPatch *patch) { return patch->title; }
static inline NSString *_Nullable RTPatchDetail(RTPatch *patch) { return patch->detail; }
static inline NSString *RTPatchSection(RTPatch *patch) { return patch->section; }
static inline NSString *_Nullable RTPatchPartOf(RTPatch *patch) { return patch->partOf; }
static inline RTColor RTPatchColor(RTPatch *patch) { return patch->color; }
static inline NSString *_Nullable RTPatchGlyph(RTPatch *patch) { return patch->glyph; }
static inline BOOL RTPatchUnavailable(RTPatch *patch) { return patch->unavailable; }
static inline BOOL RTPatchNeedsConfirm(RTPatch *patch) { return patch->confirm != NULL; }
static inline void RTConfirmPatch(RTPatch *patch, void (^ _Nonnull allow)(BOOL)) {
    if (patch->confirm) patch->confirm(patch, allow);
    else allow(YES);
}

int64_t RTPreviewMemory(NSView *container);
void RTEndPreviewMemory(void);
static inline BOOL RTPatchOn(NSString *key) { RTPatch *p = RTPatchNamed(key); return p && p->on; }
NSData * _Nonnull RTIconData(void);

#import "Patches/DevMode/DevPage.h"
static inline NSArray<NSView *> *RTDevRows(void) { return RTViews(RTRadianTabRow); }
static inline NSArray<NSView *> *RTDevToolbars(void) { return RTViews(RTRadianShellToolbar); }
