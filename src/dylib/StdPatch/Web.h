#import "StdPatch/StdPatch.h"

@class RTPageScript;

/// The web page a message came from. If its tab has moved on or closed, nothing here does anything.
@interface RTWebPage : NSObject
@property (nonatomic, readonly) int tabID;
/// The site the page is on, like https://example.com. It's checked with the browser and not only the page.
/// Nil for a page people aren't typing or clicking in.
- (void)findOrigin:(void (^)(NSString *origin))done;
/// The page's full address, checked the same way.
- (void)findURL:(void (^)(NSString *url))done;
/// The browser's committed URL for this page, without requiring current focus.
- (void)findCommittedURL:(void (^)(NSString *url))done;
- (void)run:(NSString *)script then:(void (^)(id value))done;
/// Fires a CustomEvent in the page (or calls the isolated reply callback for isolated scripts).
- (void)send:(NSString *)event detail:(NSDictionary *)detail;
@end

BOOL RTHasWebPages(void);

/// Runs a script in every page of every tab, before the page's own, but not in frames inside a page. It's a
/// function that's given another function, for sending text to received.
/// received gets nil instead when the page is gone. failed is called if Radian's browser engine turns out to be different.
RTPageScript *RTInstallPageScript(NSString *function, void (^received)(RTWebPage *page, NSString *text), void (^failed)(void));

/// Like RTInstallPageScript, but runs in a private V8 isolated world invisible to page scripts. The function receives
/// `(send, onReply)` so answers never pass through window events or page-tamperable globals.
RTPageScript *RTInstallIsolatedPageScript(NSString *function, void (^received)(RTWebPage *page, NSString *text), void (^failed)(void));

/// Pages that are already open keep the script when it's turned off, so received still has to answer them.
void RTSetPageScriptOn(RTPageScript *script, BOOL on);

/// Observe top-level navigations independently of the persistent page script.
/// Pass nil when no navigation is pending.
BOOL RTWatchNavigation(void (^watch)(RTWebPage *page, NSString *url));

/// Check an already committed main frame when the browser missed its navigation event.
void RTCheckNavigation(NSView *container, NSString *expectedURL);
