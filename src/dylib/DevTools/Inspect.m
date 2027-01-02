// Only for scripts/inspect. Opens Settings, presses controls by name, then writes the view tree to a file.
//   RT_DUMP   output file
//   RT_LIGHT  set for light mode
//   RT_STEPS  names to press in order, separated by "|". key:up and key:down press an arrow key.
//             click:<place> clicks in the browser window, film:<name or url> records what that moves. open:<urls> opens pages. menu:<title> chooses a menu item. drag:A>B drags tab A to tab B, or use a
//             place like C+10 or 80,200. tabs writes down their order.
//             browser:close closes the browser window in front. window:close closes Settings, which then opens again. appearance switches light and dark.
#import "DevTools/DevTools.h"
#import "SafeMode/SafeMode.h"
#import "StdPatch/CEF.h"
#import "StdPatch/Sidebar.h"
#import <notify.h>
#import <objc/runtime.h>

static NSMutableString *problems;  // Radian swallows output, so these go in the file

static NSString *TextIn(NSView *view) {
    for (NSView *sub in view.subviews)
        if ([sub isKindOfClass:NSTextField.class] && !sub.hidden && [(NSTextField *)sub stringValue].length) return [(NSTextField *)sub stringValue];
    return view.accessibilityLabel;
}

static BOOL Press(NSView *view, NSString *name) {
    if ([view isKindOfClass:NSSwitch.class]) return [view.accessibilityLabel isEqualToString:name] && ([(NSSwitch *)view performClick:nil], YES);
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqualToString:name]) return [(NSButton *)view performClick:nil], YES;
    for (NSView *sub in view.subviews.reverseObjectEnumerator) if (!sub.hidden && Press(sub, name)) return YES;
    if (![TextIn(view) isEqualToString:name]) return NO;
    return [view accessibilityPerformPress];
}

static NSWindow *BrowserWindow(void) {
    for (NSWindow *window in NSApp.windows)
        if (window.visible && [NSStringFromClass(window.class) containsString:@"SwitchTrackingWindow"]) return window;
    return nil;
}

/// Another one, if there are two.
static NSWindow *OtherWindow(void) {
    for (NSWindow *window in NSApp.windows.reverseObjectEnumerator)
        if (window.visible && window != BrowserWindow() && [NSStringFromClass(window.class) containsString:@"SwitchTrackingWindow"]) return window;
    return nil;
}

static BOOL Choose(NSString *title, NSMenu *menu) {
    [menu update];
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu ? Choose(title, item.submenu) : item.enabled && [item.title isEqual:title]) {
            if (!item.submenu) [menu performActionForItemAtIndex:[menu indexOfItem:item]];
            return YES;
        }
    }
    return NO;
}

static NSWindow *Popup(void) {
    for (NSWindow *window in NSApp.windows)
        if (window.visible && [NSStringFromClass(window.class) hasSuffix:@"AlertPanel"]) return window;
    return nil;
}

static NSWindow *Settings(void) {
    for (NSWindow *window in NSApp.windows)
        if (window.visible && [NSStringFromClass(window.class) containsString:@"SettingsWindow"]) return window;
    return nil;
}

// The state of every moving layer on each of the next 40 frames: "film:<name>" presses a row, then records.
static void Film(NSView *root, NSMutableString *out) {
    __block int frame = 0;
    [NSTimer scheduledTimerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *timer) {
        if (frame++ == 40) return [timer invalidate];
        [out appendFormat:@"FILM %02d", frame];
        void (^__block visit)(NSView *);
        void (^__block __weak weak)(NSView *);
        weak = visit = ^(NSView *view) {
            NSString *name = NSStringFromClass(view.class);
            for (NSString *moving in @[ @"SidebarSelector", @"SettingsPageView", @"SettingsSectionView", @"SettingsCrumbView", @"SidebarAddTabRow", @"SidebarTabRowView", @"SelectorGlass", @"SearchField" ]) {
                CALayer *layer = view.layer.presentationLayer;
                if ([name hasSuffix:moving] && !view.hiddenOrHasHiddenAncestor)
                    [out appendFormat:@" %@(%.0f,%.0f a%.2f s%.2f)", [moving substringFromIndex:[moving hasPrefix:@"Settings"] ? 8 : 0], layer.frame.origin.x, layer.frame.origin.y, layer.opacity, layer.transform.m11];
            }
            if ([name hasSuffix:@"SettingsButton"] && !view.hiddenOrHasHiddenAncestor && view.window.isVisible) {
                [out appendFormat:@" Button(%.1f a%.2f", view.layer.presentationLayer.frame.size.width, view.layer.presentationLayer.opacity];
                for (NSView *title in view.subviews) if ([title isKindOfClass:NSTextField.class] && !title.hidden) [out appendFormat:@" '%@' a%.2f", [(NSTextField *)title stringValue], title.layer.presentationLayer.opacity];
                [out appendString:@")"];
            }
            if ([view isKindOfClass:NSClipView.class] && NSWidth(view.frame) < 300) [out appendFormat:@" rows(%.1f)", -view.layer.presentationLayer.bounds.origin.y + view.subviews.firstObject.layer.presentationLayer.affineTransform.ty];
            for (NSView *sub in view.subviews) weak(sub);
        };
        visit(root);
        visit(BrowserWindow().contentView);
        [out appendString:@"\n"];
    }];
}

static void Scroll(NSView *view, CGFloat y) {
    if ([view isKindOfClass:NSClipView.class] && [view.superview isKindOfClass:NSScrollView.class] && NSWidth(view.frame) > 300) {
        [(NSClipView *)view scrollToPoint:NSMakePoint(0, y)];
        [(NSScrollView *)view.superview reflectScrolledClipView:(NSClipView *)view];
    }
    for (NSView *sub in view.subviews) Scroll(sub, y);
}

/// The tabs in the sidebar, from top to bottom.
static NSArray<NSView *> *Tabs(void) {
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSView *tab in RTViews(RTRadianTabRow)) if (tab.window == BrowserWindow() && !tab.hiddenOrHasHiddenAncestor) [tabs addObject:tab];
    [tabs sortUsingComparator:^NSComparisonResult(NSView *a, NSView *b) { return [@(-[a convertPoint:NSZeroPoint toView:nil].y) compare:@(-[b convertPoint:NSZeroPoint toView:nil].y)]; }];
    return tabs;
}

static NSString *TabName(NSView *tab) {
    for (NSView *view in tab.subviews) if (view.accessibilityLabel.length) return view.accessibilityLabel;
    return @"-";
}

/// "x,y" from the top left of the browser window, or the middle of a tab, or below it: "Name+10".
static NSPoint PlaceNamed(NSString *place) {
    if ([place containsString:@","]) {
        NSPoint point = NSPointFromString([NSString stringWithFormat:@"{%@}", place]);
        return NSMakePoint(point.x, NSHeight(BrowserWindow().frame) - point.y);
    }
    if ([place isEqual:@"Add Tab"])
        for (NSView *button in RTViews(RTRadianAddTabRow)) if (button.window == BrowserWindow()) return [button convertPoint:NSMakePoint(NSMidX(button.bounds), NSMidY(button.bounds)) toView:nil];
    NSScanner *scanner = [NSScanner scannerWithString:place];
    NSString *name = place;
    double below = 0;
    [scanner scanUpToCharactersFromSet:[NSCharacterSet characterSetWithCharactersInString:@"+-"] intoString:&name];
    [scanner scanDouble:&below];
    for (NSView *tab in Tabs())
        if ([TabName(tab) isEqual:name]) {
            NSPoint middle = [tab convertPoint:NSMakePoint(NSMidX(tab.bounds) - 20, NSMidY(tab.bounds)) toView:nil];
            return NSMakePoint(middle.x, middle.y - below);
        }
    [problems appendFormat:@"RT: no tab %@\n", name];
    return NSZeroPoint;
}

static NSValue *sPointer;  // on screen, once a step has moved it

/// Some of Radian asks macOS where the pointer is, not the event.
static void MovePointer(NSWindow *window, NSPoint point) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method method = class_getClassMethod(NSEvent.class, @selector(mouseLocation));
        NSPoint (*real)(id, SEL) = (void *)method_getImplementation(method);
        method_setImplementation(method, imp_implementationWithBlock(^NSPoint(id type) { return sPointer ? sPointer.pointValue : real(type, @selector(mouseLocation)); }));
    });
    sPointer = @([window convertPointToScreen:point]);
}

static void Mouse(NSWindow *window, NSPoint point, NSEventType type) {
    MovePointer(window, point);
    [NSApp postEvent:[NSEvent mouseEventWithType:type location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1] atStart:NO];
}

static void ClickAt(NSWindow *window, NSPoint point) {
    Mouse(window, point, NSEventTypeLeftMouseDown);
    Mouse(window, point, NSEventTypeLeftMouseUp);
}

static void Areas(NSView *view, NSPoint point, NSMutableArray<NSTrackingArea *> *areas) {
    if (view.hidden) return;
    NSPoint here = [view convertPoint:point fromView:nil];
    for (NSTrackingArea *area in view.trackingAreas)
        if (NSPointInRect(here, area.options & NSTrackingInVisibleRect ? view.visibleRect : NSIntersectionRect(area.rect, view.visibleRect))) [areas addObject:area];
    for (NSView *sub in view.subviews) Areas(sub, point, areas);
}

/// Moves the pointer to a place in the browser window, for everything there that follows it, like macOS does. The real one stays where it is.
static void PointAt(NSString *place) {
    static NSArray<NSTrackingArea *> *last;
    NSWindow *window = BrowserWindow();
    NSPoint point = PlaceNamed(place);
    MovePointer(window, point);
    NSMutableArray<NSTrackingArea *> *areas = [NSMutableArray array];
    Areas(window.contentView, point, areas);
    void (^cross)(NSTrackingArea *, NSEventType) = ^(NSTrackingArea *area, NSEventType type) {
        if (!(area.options & NSTrackingMouseEnteredAndExited)) return;
        NSEvent *event = [NSEvent enterExitEventWithType:type location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil eventNumber:0 trackingNumber:(NSInteger)area userData:NULL];
        if (type == NSEventTypeMouseEntered) [area.owner mouseEntered:event]; else [area.owner mouseExited:event];
    };
    for (NSTrackingArea *area in last) if (![areas containsObject:area]) cross(area, NSEventTypeMouseExited);
    for (NSTrackingArea *area in areas) if (![last containsObject:area]) cross(area, NSEventTypeMouseEntered);
    last = areas;
    NSEvent *moved = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0];
    for (NSTrackingArea *area in areas) if (area.options & NSTrackingMouseMoved) [area.owner mouseMoved:moved];
}

/// "80,200,-30" moves two fingers 30 points down there, in five steps.
static void Wheel(NSString *text) {
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@","];
    NSWindow *window = BrowserWindow();
    NSPoint point = PlaceNamed([NSString stringWithFormat:@"%@,%@", parts[0], parts[1]]);
    NSView *under = [window.contentView hitTest:[window.contentView.superview convertPoint:point fromView:nil]];
    for (int i = 0; i < 5; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, parts[2].intValue / 5);
        [under scrollWheel:[NSEvent eventWithCGEvent:event]];
        CFRelease(event);
    });
}

/// Runs a script in every tab, as if someone had clicked there.
static void RunScript(NSString *script) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{ @"id" : @(1 << 29), @"method" : @"Runtime.evaluate", @"params" : @{ @"expression" : script, @"userGesture" : @YES } } options:0 error:nil];
    [RTBrowsers() enumerateIndexesUsingBlock:^(NSUInteger number, BOOL *stop) { RTBrowserSend((int)number, json); }];
}

/// Return on a keyboard, for tests that can only ask from outside: notifyutil -p com.radiantweaks.test.return
__attribute__((constructor)) static void ListenForReturn(void) {
    static int token;
    notify_register_dispatch("com.radiantweaks.test.return", &token, dispatch_get_main_queue(), ^(int _) {
        NSWindow *window = BrowserWindow();
        for (NSNumber *type in @[ @(NSEventTypeKeyDown), @(NSEventTypeKeyUp) ])
            [NSApp postEvent:[NSEvent keyEventWithType:type.unsignedIntegerValue location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                windowNumber:window.windowNumber context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36] atStart:NO];
    });
}

static void Click(NSString *place) { ClickAt(BrowserWindow(), PlaceNamed(place)); }

/// Types into Settings as a keyboard would. One character with "cmd-" in front is a shortcut.
static void Type(NSWindow *window, NSString *text) {
    BOOL command = [text hasPrefix:@"cmd-"];
    if (command) text = [text substringFromIndex:4];
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *key = [text substringWithRange:NSMakeRange(i, 1)];
        NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:command ? NSEventModifierFlagCommand : 0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:window.windowNumber context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:[key isEqual:@"\r"] ? 36 : [key isEqual:@"\x1b"] ? 53 : [key isEqual:@"\x7f"] ? 51 : 0];
        if (command) [window performKeyEquivalent:event]; else [window sendEvent:event];
    }
}

/// "cmd-f", or "cmd-shift-j", in the browser window.
static void Shortcut(NSString *text) {
    NSWindow *window = BrowserWindow();
    NSString *key = [text componentsSeparatedByString:@"-"].lastObject;
    NSEventModifierFlags flags = NSEventModifierFlagCommand | ([text containsString:@"shift-"] ? NSEventModifierFlagShift : 0) | ([text containsString:@"alt-"] ? NSEventModifierFlagOption : 0);
    static const struct { char key; unsigned short code; } codes[] = { { 'f', 3 }, { 'i', 34 }, { 'j', 38 }, { 'l', 37 }, { 's', 1 }, { 't', 17 }, { 'y', 16 } };
    unsigned short code = 0;
    for (size_t i = 0; i < sizeof codes / sizeof *codes; i++) if (codes[i].key == [key characterAtIndex:0]) code = codes[i].code;
    [window makeKeyAndOrderFront:nil];
    [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:window.windowNumber context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code]];
}

/// From one place to the next, "a>b>c", and lets go at the last one.
static void Drag(NSString *places) {
    NSWindow *window = BrowserWindow();
    NSMutableArray<NSValue *> *path = [NSMutableArray array];
    NSPoint last = NSZeroPoint;
    for (NSString *place in [places componentsSeparatedByString:@">"]) {
        NSPoint point = PlaceNamed(place);
        for (int i = 1; path.count && i < 30; i++) [path addObject:@(NSMakePoint(last.x + (point.x - last.x) * i / 30, last.y + (point.y - last.y) * i / 30))];
        [path addObject:@(point)];
        last = point;
    }
    [window makeKeyAndOrderFront:nil];
    __block NSUInteger step = 0;
    NSTimer *timer = [NSTimer timerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *timer) {
        BOOL up = step >= path.count + 20;  // rests before letting go
        MovePointer(window, path[MIN(step, path.count - 1)].pointValue);
        if (step == 0 || step < path.count || up)
            [NSApp postEvent:[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : step ? NSEventTypeLeftMouseDragged : NSEventTypeLeftMouseDown location:path[MIN(step, path.count - 1)].pointValue modifierFlags:0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:up ? 0 : 1] atStart:NO];
        if (up) [timer invalidate];
        step++;
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];  // also while the mouse is down
}

static void Finish(NSString *path) {
    RTLaunchSurvived();  // dev/run kills the app next, which would count as a failed launch
    NSMutableString *out = [problems mutableCopy];
    for (NSWindow *window in NSApp.windows)
        if (window.visible) [out appendFormat:@"WINDOW %ld %@ '%@' %@\n", window.windowNumber, window.class, window.title, NSStringFromRect(window.frame)];
    [out appendString:RTViewTree()];
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

__attribute__((constructor)) static void Inspect(void) {
    const char *file = getenv("RT_DUMP"), *steps = getenv("RT_STEPS");
    if (!file) return;
    NSString *path = @(file);
    problems = [NSMutableString string];
    NSMutableArray *names = [NSMutableArray array];
    if (steps && *steps) [names addObjectsFromArray:[@(steps) componentsSeparatedByString:@"|"]];
    __block int tick = 0, wait = -1;
    NSTimer *stepping = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        NSWindow *window = Settings();
        if (!window) {
            if (tick++ % 4 == 0)
                for (NSMenuItem *top in NSApp.mainMenu.itemArray)
                    for (NSMenuItem *item in top.submenu.itemArray)
                        if ([item.keyEquivalent isEqual:@","]) [NSApp sendAction:item.action to:item.target from:item];
            return;
        }
        if (wait < 0) {
            NSApp.appearance = [NSAppearance appearanceNamed:getenv("RT_LIGHT") ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
            for (NSWindow *each in NSApp.windows) if (each.appearance) each.appearance = NSApp.appearance;
            wait = 4;
        }
        NSString *shot = [path stringByAppendingString:@".shot"];  // dev/run takes the picture, then deletes this
        if (wait-- > 0 || [NSFileManager.defaultManager fileExistsAtPath:shot]) return;
        if (!names.count) return [timer invalidate], Finish(path);
        if ([names.firstObject hasPrefix:@"shot:"])
            // One that starts with "browser" is of that window.
            [[NSString stringWithFormat:@"%ld %@\n", ([names.firstObject hasPrefix:@"shot:popup"] ? Popup() : [names.firstObject hasPrefix:@"shot:browser"] ? BrowserWindow() : [names.firstObject hasPrefix:@"shot:other"] ? OtherWindow() : window).windowNumber, [names.firstObject substringFromIndex:5]] writeToFile:shot atomically:YES encoding:NSUTF8StringEncoding error:nil];
        else if ([names.firstObject isEqual:@"window:close"]) [window close];
        else if ([names.firstObject isEqual:@"browser:close"]) [BrowserWindow() close];
        else if ([names.firstObject hasPrefix:@"size:"]) [BrowserWindow() setContentSize:NSSizeFromString([NSString stringWithFormat:@"{%@}", [names.firstObject substringFromIndex:5]])];
        else if ([names.firstObject hasPrefix:@"click:"]) Click([names.firstObject substringFromIndex:6]);
        else if ([names.firstObject hasPrefix:@"press:"]) Mouse(BrowserWindow(), PlaceNamed([names.firstObject substringFromIndex:6]), NSEventTypeLeftMouseDown);
        else if ([names.firstObject hasPrefix:@"release:"]) Mouse(BrowserWindow(), PlaceNamed([names.firstObject substringFromIndex:8]), NSEventTypeLeftMouseUp);
        else if ([names.firstObject hasPrefix:@"wheel:"]) Wheel([names.firstObject substringFromIndex:6]);
        else if ([names.firstObject hasPrefix:@"list:"]) {
            for (NSView *list in RTViews(RTRadianTabListContent)) {
                NSClipView *clip = (NSClipView *)list.superview;
                [clip scrollToPoint:NSMakePoint(0, MIN([[names.firstObject substringFromIndex:5] doubleValue], NSHeight(list.frame) - NSHeight(clip.bounds)))];
                [(NSScrollView *)clip.superview reflectScrolledClipView:clip];
            }
        } else if ([names.firstObject hasPrefix:@"point:"]) PointAt([names.firstObject substringFromIndex:6]);
        else if ([names.firstObject hasPrefix:@"js:"]) RunScript([names.firstObject substringFromIndex:3]);
        else if ([names.firstObject hasPrefix:@"wait:"]) {
            wait = [[names.firstObject substringFromIndex:5] doubleValue] * 4;
            [names removeObjectAtIndex:0];
            return;
        } else if ([names.firstObject hasPrefix:@"tap:"]) {
            NSPoint point = NSPointFromString([NSString stringWithFormat:@"{%@}", [names.firstObject substringFromIndex:4]]);
            ClickAt(window, NSMakePoint(point.x, NSHeight(window.frame) - point.y));
        } else if ([names.firstObject hasPrefix:@"type:"]) Type(window, [names.firstObject substringFromIndex:5]);
        else if ([names.firstObject hasPrefix:@"shortcut:"]) Shortcut([names.firstObject substringFromIndex:9]);
        else if ([names.firstObject isEqual:@"key:return"]) Type(window, @"\r");
        else if ([names.firstObject isEqual:@"key:escape"]) Type(window, @"\x1b");
        else if ([names.firstObject hasPrefix:@"drag:"]) Drag([names.firstObject substringFromIndex:5]);
        else if ([names.firstObject hasPrefix:@"pick:"]) {
            NSArray<NSString *> *parts = [[names.firstObject substringFromIndex:5] componentsSeparatedByString:@">"];
            BOOL picked = NO;
            for (NSView *tab in Tabs()) if (!picked && parts.count == 2 && [TabName(tab) isEqual:parts[0]]) picked = RTPickForTab(tab, parts[1]);
            if (!picked) [problems appendFormat:@"RT: can't %@\n", names.firstObject];
        } else if ([names.firstObject isEqual:@"tabs"]) {
            [problems appendString:@"TABS"];
            for (NSView *tab in Tabs()) [problems appendFormat:@" %@", TabName(tab)];
            [problems appendString:@"\n"];
        } else if ([names.firstObject hasPrefix:@"menu:"]) {
            // They're about the window that has the keyboard in Radian, even while another app is in front.
            static int tries;
            [BrowserWindow() makeMainWindow];
            [BrowserWindow() makeKeyWindow];
            if (!Choose([names.firstObject substringFromIndex:5], NSApp.mainMenu) && tries++ < 20) return;
            if (tries > 20) [problems appendFormat:@"RT: can't choose %@\n", names.firstObject];
            tries = 0;
        }
        else if ([names.firstObject hasPrefix:@"app:"]) RTLeaveApp([names.firstObject isEqual:@"app:leave"]);
        else if ([names.firstObject hasPrefix:@"open:"])
            for (NSString *url in [[names.firstObject substringFromIndex:5] componentsSeparatedByString:@" "]) [NSApp.delegate application:NSApp openURLs:@[ [NSURL URLWithString:url] ]];
        else if ([names.firstObject hasPrefix:@"scroll:"]) Scroll(window.contentView, [[names.firstObject substringFromIndex:7] doubleValue]);
        else if ([names.firstObject hasPrefix:@"film:"]) {
            NSString *name = [names.firstObject substringFromIndex:5];
            Film(window.contentView, problems);
            if ([name hasPrefix:@"http"]) [NSApp.delegate application:NSApp openURLs:@[ [NSURL URLWithString:name] ]];
            else if (!Press(window.contentView, name) && !Press(BrowserWindow().contentView, name)) [problems appendFormat:@"RT: nothing called %@\n", name];
        } else if ([names.firstObject isEqual:@"appearance"]) {
            BOOL dark = [NSApp.appearance.name isEqual:NSAppearanceNameDarkAqua];
            NSApp.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
            for (NSWindow *each in NSApp.windows) if (each.appearance) each.appearance = NSApp.appearance;
        } else if ([names.firstObject hasPrefix:@"key:"]) {
            unichar key = [names.firstObject isEqual:@"key:up"] ? NSUpArrowFunctionKey : NSDownArrowFunctionKey;
            NSString *text = [NSString stringWithCharacters:&key length:1];
            [window sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagFunction | NSEventModifierFlagNumericPad
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil characters:text charactersIgnoringModifiers:text
                isARepeat:NO keyCode:key == NSUpArrowFunctionKey ? 126 : 125]];
        } else if (!Press((Popup() ?: window.attachedSheet ?: window).contentView, names.firstObject)) [problems appendFormat:@"RT: nothing called %@\n", names.firstObject];
        wait = [names.firstObject hasPrefix:@"open:"] ? 7 : [names.firstObject hasPrefix:@"film:"] || [names.firstObject hasPrefix:@"drag:"] ? 5 : 2;
        [names removeObjectAtIndex:0];
    }];
    // Also while a button is held down.
    [NSRunLoop.mainRunLoop addTimer:stepping forMode:NSRunLoopCommonModes];
}
