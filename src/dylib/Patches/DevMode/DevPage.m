#import "DevPage.h"
#import "StdPatch/CEF.h"

@interface RTDevPage ()
@property int number, pending;
@property RTCounted *registration;
@property (copy) void (^reply)(NSDictionary *);
@end

// Match both the request and browser. No listeners, page scripts or debugging
// endpoints persist after the tool closes.
static NSMapTable<NSNumber *,RTDevPage *> *requests;
static void Finish(RTDevPage *page, NSDictionary *value) {
    if (!page.reply) return;
    void (^reply)(NSDictionary *) = page.reply;
    [requests removeObjectForKey:@(page.pending)];
    page.reply = nil;
    reply(value);
}

static void Result(RTObserver *observer, RTCounted *browser, int message, int success, const void *json, size_t length) {
    RTDevPage *page = [requests objectForKey:@(message)];
    if (page && page.number == RTBrowserNumber(browser)) {
        id value = success && json ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)json length:length freeWhenDone:NO] options:0 error:nil] : nil;
        // Release the observer outside the CEF callback.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (page.pending == message) Finish(page, [value isKindOfClass:NSDictionary.class] ? value : nil);
        });
    }
    RTRelease(browser);
}
static RTObserver observer = { .result = Result };

@implementation RTDevPage
- (instancetype)initWithContainer:(NSView *)container {
    if (!(self = [super init]) || !container.window) return nil;
    NSUInteger index = [RTBrowsers() indexPassingTest:^BOOL(NSUInteger i, BOOL *stop) {
        return RTBrowserView((int)i).superview == container;
    }];
    if (index == NSNotFound || !index) return nil;
    if (!requests) {
        requests = [NSMapTable strongToWeakObjectsMapTable];
        observer.base = RTObserverBase;
    }
    _number = (int)index;
    _registration = RTBrowserObserve(_number, &observer);
    return _registration ? self : nil;
}
- (void)dealloc {
    [requests removeObjectForKey:@(_pending)];
    if (_registration) RTRelease(_registration);
}
- (void)request:(NSString *)method params:(NSDictionary *)params reply:(void (^)(NSDictionary *))reply {
    if (_reply) { reply(nil); return; }
    static int last = 0x50000000;
    if (last >= 0x5fffffff) last = 0x50000000;
    int message = _pending = ++last;
    self.reply = reply;
    [requests setObject:self forKey:@(message)];
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"id":@(message), @"method":method, @"params":params} options:0 error:nil];
    if (!RTBrowserSend(_number, json)) { Finish(self, nil); return; }
    __weak RTDevPage *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ([method isEqual:@"Page.captureScreenshot"] ? 12 : 4)*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        RTDevPage *page = weak;
        if (page.pending == message) Finish(page, nil);
    });
}
@end
