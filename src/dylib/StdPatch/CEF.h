#import "StdPatch/StdPatch.h"

// Radian's pages are drawn by CEF. This is the part of CEF's C interface tweaks use to talk to them, through DevTools
// messages. CEF numbers its browsers from 1. Tabs, extension pop-ups and DevTools all count.
//
// Never send Runtime.enable without a tool asking for it: sites can tell, and some captchas then turn people away.

typedef __CHAR16_TYPE__ RTChar16;
typedef struct { RTChar16 *text; size_t length; void (*free)(RTChar16 *); } RTCEFString;

/// The start of everything CEF returns or passes to a callback, which all has to be released.
typedef struct {
    size_t size;
    void (*retain)(void *);
    int (*release)(void *), (*hasOneReference)(void *), (*hasReferences)(void *);
} RTCounted;

typedef struct RTObserver {
    RTCounted base;
    /// Returns 1 to keep the message from the other observers and callbacks.
    int (*message)(struct RTObserver *, RTCounted *browser, const void *json, size_t length);
    void (*result)(struct RTObserver *, RTCounted *browser, int message, int success, const void *json, size_t length);
    void (*event)(struct RTObserver *, RTCounted *browser, const RTCEFString *name, const void *json, size_t length);
    void *attached;
    void (*detached)(struct RTObserver *, RTCounted *browser);
} RTObserver;

/// For an observer that's never freed.
extern const RTCounted RTObserverBase;

/// NO until Radian has started CEF. Calling it before that crashes.
BOOL RTStartCEF(void);
void RTRelease(void *object);

/// The numbers of the open ones. Nil if CEF is different in this version of Radian.
NSIndexSet *RTBrowsers(void);
int RTBrowserNumber(RTCounted *browser);
/// NO once it has closed.
BOOL RTBrowserSend(int number, NSData *json);
/// Released when it's no longer needed, which ends it.
RTCounted *RTBrowserObserve(int number, RTObserver *observer);
/// CEF's own view.
NSView *RTBrowserView(int number);
/// The one whose view is in a tab's container. 0 if there's none.
int RTBrowserIn(NSView *container);
