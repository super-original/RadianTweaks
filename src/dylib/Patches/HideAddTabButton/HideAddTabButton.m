#import "StdPatch/TabList.h"

static void Apply(RTPatch *patch) { RTHideAddTab(patch->on); }
static NSString *Verify(RTPatch *patch) { return RTVerifyAddTab(); }

RT_PATCH(HideAddTabButton) {
    .key = @"hideAddTabButton",
    .order = 10,
    .title = @"Hide Add Tab Button",
    .section = @"Sidebar",
    .color = RTColorBlue,
    .glyph = @"<path clip-path='url(#slash)' opacity='0.6' d='M22 9.5V34.5M9.5 22H34.5'/><path d='M9.5 9.5L34.5 34.5'/>",
    .classes = RTTabListClasses,
    .hides = RTRadianAddTabRow,
    .apply = Apply,
    .verify = Verify,
};
