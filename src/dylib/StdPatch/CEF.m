#import "StdPatch/CEF.h"
#import <dlfcn.h>

// From include/capi/cef_browser_capi.h.
typedef struct Host {
    RTCounted base;
    void *unused[5];
    void *(*view)(struct Host *);
    void *unused2[20];
    int (*sendMessage)(struct Host *, const void *json, size_t length);
    void *executeMethod;
    RTCounted *(*addObserver)(struct Host *, RTObserver *);
    void *others[57];
} Host;

typedef struct Browser {
    RTCounted base;
    void *isValid;
    Host *(*host)(struct Browser *);
    void *unused[8];
    int (*number)(struct Browser *);
    void *others[10];
} Browser;

static Browser *(*sBrowser)(int number);

BOOL RTStartCEF(void) {
    if (sBrowser) return YES;
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"RadianKit.framework/RadianKit"];
    void *cef = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    int (*isOnThread)(int) = cef ? dlsym(cef, "cef_currently_on") : NULL;
    if (isOnThread && isOnThread(0)) sBrowser = dlsym(cef, "cef_browser_host_get_browser_by_identifier");
    return sBrowser != NULL;
}

void RTRelease(void *object) { if (object) ((RTCounted *)object)->release(object); }

static Host *FindHost(int number) {
    Browser *browser = RTStartCEF() ? sBrowser(number) : NULL;
    if (!browser) return NULL;
    Host *host = browser->base.size == sizeof(Browser) ? browser->host(browser) : NULL;
    RTRelease(browser);
    if (host && host->base.size == sizeof(Host)) return host;
    RTRelease(host);
    return NULL;
}

static BOOL IsOpen(int number) {
    Browser *browser = sBrowser(number);
    RTRelease(browser);
    return browser != NULL;
}

NSIndexSet *RTBrowsers(void) {
    static NSMutableIndexSet *open;
    static int last;
    static BOOL usable;
    if (!open) open = [NSMutableIndexSet indexSet];
    if (!RTStartCEF()) return open;
    [open.copy enumerateIndexesUsingBlock:^(NSUInteger number, BOOL *stop) { if (!IsOpen((int)number)) [open removeIndex:number]; }];
    // Some numbers are never used, so it looks a little further.
    for (int number = last + 1; number <= last + 64; number++) {
        if (!IsOpen(number)) continue;
        Host *host = usable ? NULL : FindHost(number);
        if (!usable && !host) {
            RTLog(@"CEF's browsers are different in this version of Radian");
            return nil;
        }
        RTRelease(host);
        usable = YES;
        last = number;
        [open addIndex:number];
    }
    return open.copy;
}

int RTBrowserNumber(RTCounted *browser) { return ((Browser *)browser)->number((Browser *)browser); }

BOOL RTBrowserSend(int number, NSData *json) {
    Host *host = FindHost(number);
    if (!host) return NO;
    int sent = host->sendMessage(host, json.bytes, json.length);
    RTRelease(host);
    return sent != 0;
}

RTCounted *RTBrowserObserve(int number, RTObserver *observer) {
    Host *host = FindHost(number);
    RTCounted *registration = host ? host->addObserver(host, observer) : NULL;
    RTRelease(host);
    return registration;
}

NSView *RTBrowserView(int number) {
    Host *host = FindHost(number);
    NSView *view = host ? (__bridge NSView *)host->view(host) : nil;
    RTRelease(host);
    return view;
}

int RTBrowserIn(NSView *container) {
    __block int number = 0;
    if (container) [RTBrowsers() enumerateIndexesUsingBlock:^(NSUInteger each, BOOL *stop) {
        if (RTBrowserView((int)each).superview == container) number = (int)each, *stop = YES;
    }];
    return number;
}

static void Retain(void *object) {}
static int NotLast(void *object) { return 0; }
static int Yes(void *object) { return 1; }
const RTCounted RTObserverBase = { sizeof(RTObserver), Retain, NotLast, NotLast, Yes };
