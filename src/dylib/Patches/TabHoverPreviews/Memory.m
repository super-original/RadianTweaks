#import "StdPatch/CEF.h"
#import <dlfcn.h>

// include/capi/cef_task_manager_capi.h and include/internal/cef_types.h.
// The main renderer's footprint can include shared work and omit subframes.
typedef struct {
    size_t size;
    int64_t id;
    int type, killable;
    RTCEFString title;
    double cpu;
    int processors;
    int64_t memory, gpuMemory;
    int inflated;
} TaskInfo;

typedef struct Manager {
    RTCounted base;
    void *count, *list;
    int (*info)(struct Manager *, int64_t, TaskInfo *);
    void *unused;
    int64_t (*task)(struct Manager *, int);
} Manager;

static Manager *manager;
void RTEndPreviewMemory(void) { RTRelease(manager); manager = NULL; }

// 0 until the task manager has its first sample, and -1 if there won't be one.
int64_t RTPreviewMemory(NSView *container) {
    if (!container || !NSThread.isMainThread || !RTStartCEF()) return -1;
    static Manager *(*get)(void);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"RadianKit.framework/RadianKit"];
        void *cef = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
        if (cef) {
            get = dlsym(cef, "cef_task_manager_get");
            dlclose(cef);
        }
    });
    if (!get) return -1;
    NSIndexSet *browsers = RTBrowsers();
    if (!browsers) return -1;
    for (NSUInteger i = browsers.firstIndex; i != NSNotFound; i = [browsers indexGreaterThanIndex:i]) {
        if (RTBrowserView((int)i).superview != container) continue;
        if (!manager) manager = get();
        if (!manager) return -1;
        int64_t bytes = 0;
        if (manager->base.size == sizeof(Manager) && manager->task && manager->info) {
            int64_t task = manager->task(manager, (int)i);
            TaskInfo info = { .size = sizeof(TaskInfo) };
            if (task >= 0 && manager->info(manager, task, &info) && info.id == task && info.type == 5 && info.memory > 0)
                bytes = info.memory;
            if (info.title.free) info.title.free(info.title.text);
        }
        return bytes;
    }
    return -1;
}
