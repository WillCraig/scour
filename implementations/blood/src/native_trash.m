// Narrow C/ObjC wrapper around NSFileManager trashItemAtURL (issue #51).
//
// Blood extern signature (see trashnative.blood):
//   fn trash_item(path: [u8], mut out: [u8]) -> i32 = "scour_trash_item"
// Each Blood slice expands to (ptr, len), so the C signature is
//   int scour_trash_item(const char *path, size_t path_len,
//                        char *out, size_t out_cap)
// Returns the number of bytes written into `out` (the resulting Trash
// path, no NUL terminator needed) on success, or -1 on any failure.
// Any NSException is caught and reported as -1: callers must fail
// closed (deleted=false), never fall back to a hard delete.
#import <Foundation/Foundation.h>
#include <string.h>

int scour_trash_item(const char *path, unsigned long path_len, char *out, unsigned long out_cap) {
    if (!path || !out || out_cap == 0) return -1;
    @try {
        @autoreleasepool {
            NSString *p = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
            if (!p) return -1;
            NSURL *url = [NSURL fileURLWithPath:p];
            if (!url) return -1;
            NSURL *result = nil;
            NSError *err = nil;
            BOOL ok = [[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:&result error:&err];
            if (!ok) return -1;
            NSString *rp = result ? [result path] : [url path];
            if (!rp) return -1;
            const char *s = [rp UTF8String];
            if (!s) return -1;
            unsigned long len = (unsigned long)strlen(s);
            if (len == 0 || len + 1 > out_cap) return -1;
            memcpy(out, s, len);
            return (int)len;
        }
    } @catch (NSException *e) {
        (void)e;
        return -1;
    }
    return -1;
}
