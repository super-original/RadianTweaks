#import <AppKit/AppKit.h>

/// A single evaluation in this container only. Completes with nil on failure or timeout.
void RTEvaluateFindPage(NSView * _Nonnull container, NSString * _Nonnull expression,
                        void (^ _Nonnull completion)(id _Nullable));
