// Launch-at-login shim over SMAppService.mainAppService (macOS 13+).
//
// Narrow C ABI consumed by the `LoginItemSys` extern service in
// loginitem.blood. Status is returned as the raw SMAppServiceStatus
// integer (0 notRegistered, 1 enabled, 2 requiresApproval,
// 3 notFound; -1 when the OS is older than macOS 13). Register and
// unregister report failures as the NSError localizedDescription
// copied (NUL-terminated) into the caller buffer, so the Blood side
// can surface the OS's own wording instead of failing mute.
//
// Registration only has a real effect for an installed app bundle
// (build-app.sh output); from an unbundled binary SMAppService
// reports notFound / an error, which the UI presents as-is.

#import <Foundation/Foundation.h>
#import <ServiceManagement/ServiceManagement.h>
#include <stdint.h>
#include <string.h>

static void login_copy_cstr(uint8_t *buf, uint64_t cap, uint64_t *out_len, const char *text) {
    if (out_len != NULL) {
        *out_len = 0;
    }
    if (buf == NULL || cap == 0 || out_len == NULL || text == NULL) {
        return;
    }
    uint64_t len = strlen(text);
    if (len >= cap) {
        len = cap - 1;
    }
    memcpy(buf, text, len);
    buf[len] = '\0';
    *out_len = len;
}

int64_t scourmb_login_status(void) {
    @autoreleasepool {
        if (@available(macOS 13.0, *)) {
            return (int64_t)SMAppService.mainAppService.status;
        }
        return -1;
    }
}

int32_t scourmb_login_set(uint8_t *errbuf, uint64_t errcap, uint64_t *errlen, int32_t enable) {
    if (errlen != NULL) {
        *errlen = 0;
    }
    @autoreleasepool {
        if (@available(macOS 13.0, *)) {
            NSError *error = nil;
            BOOL ok = enable ? [SMAppService.mainAppService registerAndReturnError:&error]
                             : [SMAppService.mainAppService unregisterAndReturnError:&error];
            if (!ok) {
                const char *text = error != nil ? error.localizedDescription.UTF8String
                                                : "unknown SMAppService error";
                login_copy_cstr(errbuf, errcap, errlen,
                                text != NULL ? text : "unknown SMAppService error");
                return -1;
            }
            return 0;
        }
        login_copy_cstr(errbuf, errcap, errlen,
                        "launch-at-login requires macOS 13 or later");
        return -1;
    }
}
