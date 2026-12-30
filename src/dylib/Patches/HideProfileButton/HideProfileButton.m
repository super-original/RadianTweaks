#import "StdPatch/StdPatch.h"

RT_PATCH(HideProfileButton) {
    .key = @"hideProfileButton",
    .order = 20,
    .title = @"Hide Profile Button",
    .detail = @"For Compact mode only.",
    .section = @"Sidebar",
    .color = RTColorBlue,
    .glyph = @"<g clip-path='url(#slash)' opacity='0.6' fill='white' stroke='none'><circle cx='22' cy='14.5' r='6.5'/>"
              "<path d='M22 23.5C29 23.5 34 27.5 34 32.5V33C34 34.7 32.7 36 31 36H13C11.3 36 10 34.7 10 33V32.5C10 27.5 15 23.5 22 23.5Z'/></g>"
              "<path d='M9.5 9.5L34.5 34.5'/>",
    .hides = RTRadianProfileButton,
};
