#import <objc/runtime.h>
#import "StdPatch/StdPatch.h"
#import "RadianTweaks-Swift.h"

static void Install(RTPatch *patch) {
    if (RTClass("ToolbarClipView")) {
        __block void (*hide)(NSView *,SEL,BOOL);
        hide = (void *)RTHook("ToolbarClipView", @selector(setHidden:), imp_implementationWithBlock(^(NSView *clip, BOOL hidden) {
            if (hidden && patch->on && [RTDevCompactURL keepVisible:clip]) return;
            hide(clip,@selector(setHidden:),hidden);
        }));
    }
    if (RTClass(RTRadianSiteMenu)) {
        __block void (*nativeLayout)(NSView *, SEL);
        nativeLayout = (void *)RTHook(RTRadianSiteMenu, @selector(layout), imp_implementationWithBlock(^(NSView *menu) {
            [RTDevSiteRow reset:menu remove:!patch->on];
            nativeLayout(menu,@selector(layout));
            if (patch->on) [RTDevSiteRow place:menu];
        }));
    }
    __block void (*setFrame)(NSView *,SEL,NSRect);
    setFrame = (void *)RTHook(RTRadianPageHost, @selector(setFrame:), imp_implementationWithBlock(^(NSView *page, NSRect frame) {
        if (patch->on) frame = [RTDevMode adjust:page frame:frame];
        setFrame(page, @selector(setFrame:), frame);
    }));
    __block void (*layout)(NSView *,SEL);
    layout = (void *)RTHook(RTRadianTabRow, @selector(layout), imp_implementationWithBlock(^(NSView *row) {
        layout(row, @selector(layout));
        if (patch->on) [RTDevMode style:row];
    }));
    __block void (*moved)(NSView *,SEL);
    moved = (void *)RTHook(RTRadianPageHost, @selector(viewDidMoveToWindow), imp_implementationWithBlock(^(NSView *page) {
        moved(page, @selector(viewDidMoveToWindow));
        if (patch->on) [RTDevMode track:page];
    }));
}
static void Apply(RTPatch *patch) {
    for (NSView *menu in RTViews(RTRadianSiteMenu)) {
        [menu invalidateIntrinsicContentSize];
        menu.needsLayout = YES;
    }
    [RTDevMode enable:patch->on pages:RTViews(RTRadianPageHost) rows:RTViews(RTRadianTabRow)];
}
static NSString *Verify(RTPatch *patch) {
    return [RTDevMode verify:RTViews(RTRadianPageHost) enabled:patch->on];
}
RT_PATCH(DevMode) {
    .key = @"devMode",
    .order = 112,
    .title = @"Dev Mode",
    .detail = @"Inspect styles, measure distances, pick colors and capture elements. On by default for localhost. Use site controls to enable it on individual pages.",
    .section = @"Websites",
    .color = RTColorIndigo,
    .glyph = @"<path d='M14 14L6 22L14 30M30 14L38 22L30 30'/><path opacity='0.6' d='M25 9L19 35'/>",
    .classes = RTClasses(RTRadianPageHost, RTRadianTabRow, RTRadianSession),
    .install = Install, .apply = Apply, .verify = Verify,
};

#import <mach-o/dyld.h>

// Radian 27.5.9 (57), arm64. Its private Swift update entry has no exported
// name. Never use an offset on a different executable, even the same version.
typedef __attribute__((swiftcall)) void (*RefreshField)(bool animated, __attribute__((swift_context)) void *field);
static RefreshField NativeRefresh(void) {
    static RefreshField refresh;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct mach_header *image = _dyld_get_image_header(0);
        if (image->magic != MH_MAGIC_64 || image->cputype != CPU_TYPE_ARM64) return;
        const struct load_command *cmd = (const void *)((const struct mach_header_64 *)image + 1);
        for (uint32_t i = 0; i < image->ncmds; ++i) {
            if (cmd->cmd == LC_UUID) {
                NSUUID *id = [[NSUUID alloc] initWithUUIDBytes:((const struct uuid_command *)cmd)->uuid];
                if ([id.UUIDString isEqual:@"0085DDE7-9A62-3BB0-AA95-C3B2257D05DE"])
                    refresh = (RefreshField)((const char *)image + 0xa1c8e0);
                return;
            }
            cmd = (const void *)((const char *)cmd + cmd->cmdsize);
        }
    });
    return refresh;
}
BOOL RTDevCanRefresh(NSView *field) {
    return NativeRefresh() && field.class == RTClass("ToolbarOmniboxView");
}
void RTDevRefresh(NSView *field, BOOL animated) {
    if (RTDevCanRefresh(field)) NativeRefresh()(animated, (__bridge void *)field);
}
