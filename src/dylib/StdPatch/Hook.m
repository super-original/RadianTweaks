#import "StdPatch/StdPatch.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <malloc/malloc.h>
#import <objc/runtime.h>
#import <sys/mman.h>

void RTLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSLog(@"RadianTweaks: %@", text);
}

// Private Swift classes have names like _TtC6RadianP33_<hash>18SettingsSidebarRow.
// The hash can change between versions, so they're matched by the part after it.
Class RTClass(const char *name) {
    static NSDictionary<NSString *, Class> *classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *found = [NSMutableDictionary dictionary];
        NSRegularExpression *mangled = [NSRegularExpression regularExpressionWithPattern:@"^_TtC6RadianP33_[0-9A-F]{32}[0-9]+(.+)$" options:0 error:nil];
        NSRegularExpression *inside = [NSRegularExpression regularExpressionWithPattern:@"^_TtCC6Radian[0-9]+(.+)P33_[0-9A-F]{32}[0-9]+(.+)$" options:0 error:nil];
        NSRegularExpression *shared = [NSRegularExpression regularExpressionWithPattern:@"^_TtC[CV]6Radian[0-9]+([A-Za-z]+)[0-9]+([A-Za-z]+)$" options:0 error:nil];
        unsigned count = 0;
        const char **names = objc_copyClassNamesForImage(_dyld_get_image_name(0), &count);
        for (unsigned i = 0; i < count; i++) {
            NSString *full = @(names[i]), *shortName = nil;
            if ([full hasPrefix:@"Radian."]) shortName = [full substringFromIndex:7];
            else if (![full hasPrefix:@"_Tt"]) shortName = full;  // written in Objective-C
            NSTextCheckingResult *match = [mangled firstMatchInString:full options:0 range:NSMakeRange(0, full.length)];
            if (match) shortName = [full substringWithRange:[match rangeAtIndex:1]];
            match = [inside firstMatchInString:full options:0 range:NSMakeRange(0, full.length)] ?: [shared firstMatchInString:full options:0 range:NSMakeRange(0, full.length)];
            if (match) shortName = [NSString stringWithFormat:@"%@.%@", [full substringWithRange:[match rangeAtIndex:1]], [full substringWithRange:[match rangeAtIndex:2]]];
            if (shortName && !found[shortName]) found[shortName] = objc_getClass(names[i]);
        }
        free(names);
        classes = found;
    });
    return classes[@(name)];
}

IMP RTHook(const char *className, SEL selector, IMP replacement) {
    Class class = RTClass(className);
    Method method = class ? class_getInstanceMethod(class, selector) : NULL;
    if (!method) {
        RTLog(@"%s -%@ is gone, so its hook was skipped", className, NSStringFromSelector(selector));
        return NULL;
    }
    // Gives the class its own copy first, so an inherited NSView method isn't changed for every view.
    IMP original = method_getImplementation(method);
    if (class_addMethod(class, selector, replacement, method_getTypeEncoding(method))) return original;
    return method_setImplementation(method, replacement);
}

// Radian calls these through pointers in its own data, and only that pointer is changed.
BOOL RTReplaceFunction(const char *name, void *replacement, void *original) {
    unsigned long size = 0;
    void *function = dlsym(RTLD_DEFAULT, name);
    void **slots = (void **)getsectiondata((const void *)_dyld_get_image_header(0), "__DATA_CONST", "__got", &size);
    for (unsigned long i = 0; function && slots && i < size / sizeof(void *); i++) {
        if (slots[i] != function) continue;
        void *page = (void *)((uintptr_t)&slots[i] & ~(vm_page_size - 1));
        if (mprotect(page, vm_page_size, PROT_READ | PROT_WRITE)) return NO;
        *(void **)original = function;
        slots[i] = replacement;
        mprotect(page, vm_page_size, PROT_READ);
        return YES;
    }
    return NO;
}

static void *Property(id object, const char *name) {
    Ivar ivar = object ? class_getInstanceVariable(object_getClass(object), name) : NULL;
    return ivar ? (char *)(__bridge void *)object + ivar_getOffset(ivar) : NULL;
}

id RTObject(id object, const char *name) {
    void **slot = Property(object, name);
    void *value = slot ? *slot : NULL;
    if (!value || ((uintptr_t)value & 7) || !malloc_zone_from_ptr(value)) return nil;
    return (__bridge id)value;
}

BOOL RTBool(id object, const char *name) {
    uint8_t *slot = Property(object, name);
    return slot && (*slot & 1);
}

void RTSetBool(id object, const char *name, BOOL value) {
    uint8_t *slot = Property(object, name);
    if (slot) *slot = value;
}

BOOL RTIsRadian(void *caller) {
    static uintptr_t start;
    static unsigned long size;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ start = (uintptr_t)getsectiondata((const void *)_dyld_get_image_header(0), "__TEXT", "__text", &size); });
    return (uintptr_t)caller - start < size;
}

static void Collect(NSView *view, Class class, NSMutableArray *found) {
    if ([view isKindOfClass:class]) [found addObject:view];
    for (NSView *sub in view.subviews) Collect(sub, class, found);
}

NSArray<NSView *> *RTViews(const char *className) {
    NSMutableArray *found = [NSMutableArray array];
    Class class = RTClass(className);
    if (class) for (NSWindow *window in NSApp.windows) if (window.contentView) Collect(window.contentView, class, found);
    return found;
}
