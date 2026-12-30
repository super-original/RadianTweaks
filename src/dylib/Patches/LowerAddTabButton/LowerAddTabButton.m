#import "StdPatch/TabList.h"

static void Apply(RTPatch *patch) { RTLowerAddTab(patch->on); }
static NSString *Verify(RTPatch *patch) { return RTVerifyAddTab(); }

RT_PATCH(LowerAddTabButton) {
    .key = @"lowerAddTabButton",
    .order = 15,
    .title = @"Move Add Tab Button to the Bottom",
    .section = @"Sidebar",
    .pointlessWith = @"hideAddTabButton",
    .color = RTColorBlue,
    .glyph = @"<path stroke-width='5' opacity='0.55' d='M11.5 10.5H32.5M11.5 18.5H32.5'/><path d='M22 24.5V36.5M16 30.5H28'/>",
    .classes = RTTabListClasses,
    .apply = Apply,
    .verify = Verify,
};
