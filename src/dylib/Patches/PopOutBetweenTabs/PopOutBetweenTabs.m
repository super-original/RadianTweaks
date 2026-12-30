#import "StdPatch/StdPatch.h"
#import <objc/runtime.h>

@interface NSObject (RTVideoPopOut)
- (void)appLeft;
@end

static BOOL Available(void) { return class_getInstanceMethod(RTClass(RTRadianVideoPopOut), @selector(appLeft)); }

/// Radian pops the video out itself when you go to another app. Changing tabs is up to its browser engine, so that still does.
static void Install(RTPatch *patch) {
    __block void (*appLeft)(id, SEL);
    appLeft = (void *)RTHook(RTRadianVideoPopOut, @selector(appLeft), imp_implementationWithBlock(^(id popOut) {
        if (!patch->on) appLeft(popOut, @selector(appLeft));
    }));
}

RT_PATCH(PopOutBetweenTabs) {
    .key = @"popOutBetweenTabs",
    .order = 120,
    .title = @"Pop Out Only Between Tabs",
    .detail = @"When you switch to another app, videos stay in their page.",
    .section = @"Websites",
    .color = RTColorGreen,
    .glyph = @"<path d='M36.5 18V15.5C36.5 12.5 34 10 31 10H13C10 10 7.5 12.5 7.5 15.5V28.5C7.5 31.5 10 34 13 34H16.5'/><rect x='21' y='23' width='17' height='12' rx='3.5' fill='white' stroke='none'/>",
    .classes = RTClasses(RTRadianVideoPopOut),
    .available = Available,
    .install = Install,
};
