#import "Patches/AskPage/AskPage.h"

// The optional live test exercises the AppKit controls with a local page fixture.
// Merely showing Ask or pressing Return on a stale result must never read a page.
void RTEvaluateFindPage(NSView *container, NSString *expression, void (^completion)(id)) {
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--live"]) abort();
    if ([expression containsString:@"innerText"]) {
        completion(@"The festival is held in Oaxaca, Mexico.");
    } else {
        assert([expression containsString:@"window.find"] && [expression containsString:@"Oaxaca"]);
        container.identifier = @"jumped";
        completion(@YES);
    }
}
