// Everything a tweak uses. A tweak is one RT_PATCH in its own folder in Patches.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "StdPatch/Radian.h"

#pragma mark Tweaks

/// The colors of Radian's settings icons, and what it uses them for.
typedef NS_ENUM(NSInteger, RTColor) {
    RTColorGray,      // shortcuts and tools
    RTColorBlue,      // the window and sidebar
    RTColorDeepBlue,  // privacy and updates
    RTColorIndigo,    // tabs and downloads
    RTColorPink,      // search and the command bar
    RTColorOrange,    // extensions
    RTColorYellow,    // links
    RTColorGreen,     // websites and profiles
};

typedef struct RTPatch RTPatch;
struct RTPatch {
    __unsafe_unretained NSString *key;      // saved in people's settings, so never rename it
    int order;                              // where it's listed; the first tweak of a section places the section
    __unsafe_unretained NSString *title, *section;
    __unsafe_unretained NSString *detail;   // only if the title doesn't say it all
    RTColor color;                          // of its icon
    __unsafe_unretained NSString *glyph;    // what's on that: SVG on a 44 by 44 grid, drawn with white 3 wide lines. Options have none.
    __unsafe_unretained NSString *partOf;   // the key of the tweak it's an option of. Its switch is off limits while that's off.
    __unsafe_unretained NSString *pointlessWith;  // the key of a tweak that leaves it nothing to do. Its switch is off limits while that's on.
    BOOL onByDefault;                       // on for people who haven't touched its switch
    const char *const *classes;             // what it needs from Radian. Without them it's off and unavailable.
    const char *hides;                      // a view class to make invisible and unclickable. Its space stays.
    BOOL (*available)(void);                // the same, for anything that isn't a class
    void (*confirm)(RTPatch *patch, void (^allow)(BOOL));  // asked before turning on in Settings
    void (*install)(RTPatch *patch);        // adds hooks, once, the first time the tweak is on
    void (*apply)(RTPatch *patch);          // makes open windows match patch->on
    NSString *(*verify)(RTPatch *patch);    // nil if Radian's views match patch->on, else what's wrong
    BOOL on, unavailable;
};

#define RTClasses(...) ((const char *const []){__VA_ARGS__, NULL})

/// Defines and registers a tweak: RT_PATCH(HideFoo) { .key = @"hideFoo", ... };
#define RT_PATCH(name)                                                                             \
    static RTPatch name;                                                                           \
    __attribute__((used, section("__DATA,__rtpatches"))) static RTPatch *const name##Entry = &name; \
    static RTPatch name =

extern RTPatch **RTPatches;
extern NSInteger RTPatchCount;
RTPatch *RTPatchNamed(NSString *key);
void RTLoadPatches(void);
void RTInstallPatches(void);

/// The saved switch. patch->on is what's applied, which also depends on pausing and safe mode.
BOOL RTSavedOn(RTPatch *patch);
void RTSavePatch(RTPatch *patch, BOOL on);
/// NO if it's an option of a tweak that's off, or another one leaves it nothing to do.
BOOL RTSwitchWorks(RTPatch *patch);
/// Makes every tweak match its saved switch, pausing and safe mode.
void RTApplySaved(void);
/// Turns a tweak on or off without saving it. For tests.
void RTSetPatch(RTPatch *patch, BOOL on);

/// Posted on the main thread when a switch, pausing, safe mode or an update changes.
extern NSNotificationName const RTStateChanged;
void RTPostStateChanged(void);

/// Writes the list of tweaks for the radiantweaks command.
BOOL RTWriteManifest(NSString *path);

#pragma mark State

/// Shared with the radiantweaks command. Changes from either side apply straight away.
NSUserDefaults *RTDefaults(void);
BOOL RTPaused(void);
void RTSetPaused(BOOL paused);

/// A file in RadianTweaks' folder, the one the add-on itself is in.
NSString *RTSupport(NSString *name);

#pragma mark Radian

void RTLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

/// Finds one of Radian's classes by its Swift name, private ones included. One in another is "Outer.Inner".
Class RTClass(const char *name);

/// Replaces a method on this class only. Returns the original, or NULL if Radian no longer has it.
IMP RTHook(const char *className, SEL selector, IMP replacement);

/// Replaces a function Radian uses from one of macOS's libraries, for Radian only. `original` is set first.
/// NO if Radian doesn't use it.
BOOL RTReplaceFunction(const char *name, void *replacement, void *original);

/// Reads a Swift property. Nil or NO if it's gone, or doesn't hold an object.
id RTObject(id object, const char *property);
BOOL RTBool(id object, const char *property);
/// Writes a Swift Bool without telling the views that read it. Put it back before they draw.
void RTSetBool(id object, const char *property, BOOL value);

/// If Radian itself called a hook. macOS asks views the same questions.
BOOL RTIsRadian(void *caller);
#define RT_CALLED_BY_RADIAN RTIsRadian(__builtin_return_address(0))

/// Every view of a class, in all windows.
NSArray<NSView *> *RTViews(const char *className);

/// Part of the Swift runtime. Values.swift uses it to look up a property's type.
const void *swift_getTypeByMangledNameInContext(const void *name, size_t length, const void *context, const void *arguments);
