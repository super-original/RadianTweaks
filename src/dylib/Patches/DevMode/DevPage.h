#import <AppKit/AppKit.h>
NS_ASSUME_NONNULL_BEGIN
/// Only attached while a person is using a tool on this page.
@interface RTDevPage : NSObject
- (nullable instancetype)initWithContainer:(NSView *)container;
- (void)request:(NSString *)method params:(NSDictionary *)params reply:(void (^)(NSDictionary * _Nullable))reply;
@end
NS_ASSUME_NONNULL_END

BOOL RTDevCanRefresh(NSView *_Nonnull field);
void RTDevRefresh(NSView *_Nonnull field, BOOL animated);
