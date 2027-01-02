// The menu under a login field, made of Radian's own iCloud Passwords row, one for each login, on its glass.
#import "StdPatch/StdPatch.h"

@interface RTPasswordsMenu : NSView
/// NO if an update has changed the row.
+ (BOOL)available;
/// Items have a title, and can have a subtitle, a symbol for the Passwords icon, busy for a spinner, and dim for a stand-in title.
- (instancetype)initWithItems:(NSArray<NSDictionary *> *)items selected:(NSInteger)selected;
/// Puts it where Radian puts its row: under the field, or over it if there's no room. NO if the field can't be seen.
- (BOOL)showAtField:(NSRect)field inViewport:(NSSize)viewport ofBrowser:(NSView *)browser replacing:(RTPasswordsMenu *)last;
- (void)close;
- (void)scrollToSelected;
@property (nonatomic) NSInteger selected;  // -1 for none
@property (nonatomic, copy) void (^onHover)(NSInteger index);  // -1 when the pointer leaves
@property (nonatomic, copy) void (^onClick)(NSInteger index);
@end

/// Keeps Radian's own row away while `hidden` says so. It would cover the menu, and take Return.
void RTHideRadianPasswordRow(BOOL (^hidden)(void));
/// Makes the rows Radian has open match that.
void RTUpdateRadianPasswordRow(void);
