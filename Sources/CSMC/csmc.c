// SPDX-License-Identifier: CPAL-1.0
// Copyright (c) 2026 Daniel Cook (cook0001), d/b/a PatchCraft. All Rights Reserved.
//
// The contents of this file are subject to the Common Public Attribution License
// Version 1.0 (the "License"); you may not use this file except in compliance
// with the License. You may obtain a copy of the License at
// https://opensource.org/license/CPAL-1.0. The License is based on the Mozilla
// Public License Version 1.1 but Sections 14 and 15 have been added to cover use
// of software over a computer network and provide for limited attribution for
// the Original Developer. In addition, Exhibit A has been modified to be
// consistent with Exhibit B.
//
// Software distributed under the License is distributed on an "AS IS" basis,
// WITHOUT WARRANTY OF ANY KIND, either express or implied. See the License for
// the specific language governing rights and limitations under the License.
//
// The Original Code is ThermalCtl.
// The Initial Developer of the Original Code is Daniel Cook (cook0001).
// Commercial dual-licensing is available at https://patchcraft.dev/licensing/.

#include "csmc.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOMessage.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dispatch/dispatch.h>
#include <libproc.h>
#include <notify.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(SMCKeyData_t) == 80, "AppleSMC SMCKeyData_t must be 80 bytes");

enum {
    kSMCUserClientOpen = 0,
    kSMCUserClientClose = 1,
    kSMCHandleYPCEvent = 2,
    kSMCReadKey = 5,
    kSMCWriteKey = 6,
    kSMCGetKeyFromIndex = 8,
    kSMCGetKeyInfo = 9
};

static int smc_call(io_connect_t conn, const SMCKeyData_t *in_data, SMCKeyData_t *out_data) {
    size_t out_size = sizeof(SMCKeyData_t);
    memset(out_data, 0, sizeof(SMCKeyData_t));
    kern_return_t kr = IOConnectCallStructMethod(
        conn,
        kSMCHandleYPCEvent,
        in_data,
        sizeof(SMCKeyData_t),
        out_data,
        &out_size
    );
    if (kr != kIOReturnSuccess) {
        return (int)kr;
    }
    if (out_data->result != 0) {
        return -(int)(unsigned char)out_data->result;
    }
    return 0;
}

int csmc_open(io_connect_t *out_conn) {
    if (!out_conn) {
        return -1;
    }
    io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("AppleSMC")
    );
    if (!service) {
        return -2;
    }
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != kIOReturnSuccess) {
        return (int)kr;
    }
    *out_conn = conn;
    return 0;
}

void csmc_close(io_connect_t conn) {
    if (conn) {
        IOServiceClose(conn);
    }
}

int csmc_get_key_info(io_connect_t conn, uint32_t key, SMCKeyData_keyInfo_t *out_info) {
    if (!out_info) {
        return -1;
    }
    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    inp.key = key;
    inp.data8 = kSMCGetKeyInfo;
    int rc = smc_call(conn, &inp, &out);
    if (rc != 0) {
        return rc;
    }
    *out_info = out.keyInfo;
    return 0;
}

int csmc_read_key_with_info(
    io_connect_t conn,
    uint32_t key,
    const SMCKeyData_keyInfo_t *info,
    SMCReadResult_t *out_result
) {
    if (!info || !out_result) {
        return -1;
    }
    if (info->dataSize > 32) {
        return -3;
    }

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    inp.key = key;
    inp.keyInfo.dataSize = info->dataSize;
    inp.data8 = kSMCReadKey;
    int rc = smc_call(conn, &inp, &out);
    if (rc != 0) {
        return rc;
    }

    memset(out_result, 0, sizeof(*out_result));
    out_result->dataSize = info->dataSize;
    out_result->dataType = info->dataType;
    out_result->dataAttributes = (uint8_t)info->dataAttributes;
    memcpy(out_result->bytes, out.bytes, info->dataSize);
    return 0;
}

int csmc_write_key_with_info(
    io_connect_t conn,
    uint32_t key,
    const SMCKeyData_keyInfo_t *info,
    const unsigned char *bytes,
    uint32_t size
) {
    if (!info || !bytes || size == 0 || size > 32) {
        return -1;
    }
    if (info->dataSize != size) {
        return -4;
    }

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    inp.key = key;
    inp.keyInfo.dataSize = size;
    inp.data8 = kSMCWriteKey;
    memcpy(inp.bytes, bytes, size);
    return smc_call(conn, &inp, &out);
}

int csmc_read_key(io_connect_t conn, uint32_t key, SMCReadResult_t *out_result) {
    if (!out_result) {
        return -1;
    }
    SMCKeyData_keyInfo_t info;
    int rc = csmc_get_key_info(conn, key, &info);
    if (rc != 0) {
        return rc;
    }
    return csmc_read_key_with_info(conn, key, &info, out_result);
}

int csmc_write_key(io_connect_t conn, uint32_t key, const unsigned char *bytes, uint32_t size) {
    if (!bytes || size == 0 || size > 32) {
        return -1;
    }
    SMCKeyData_keyInfo_t info;
    int rc = csmc_get_key_info(conn, key, &info);
    if (rc != 0) {
        return rc;
    }
    return csmc_write_key_with_info(conn, key, &info, bytes, size);
}

int csmc_key_at_index(io_connect_t conn, uint32_t index, uint32_t *out_key) {
    if (!out_key) {
        return -1;
    }
    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    inp.data8 = kSMCGetKeyFromIndex;
    inp.data32 = index;
    int rc = smc_call(conn, &inp, &out);
    if (rc != 0) {
        return rc;
    }
    *out_key = out.key;
    return 0;
}

int csmc_is_process_running(const char *target_name) {
    if (!target_name || target_name[0] == '\0') {
        return 0;
    }
    int bytes_needed = proc_listallpids(NULL, 0);
    if (bytes_needed <= 0) {
        return 0;
    }
    int cap = bytes_needed / (int)sizeof(pid_t) + 64;
    pid_t *pids = (pid_t *)malloc((size_t)cap * sizeof(pid_t));
    if (!pids) {
        return 0;
    }
    int actual_bytes = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    int count = actual_bytes > 0 ? (actual_bytes / (int)sizeof(pid_t)) : 0;
    int found = 0;
    char name_buf[256];
    for (int i = 0; i < count; i++) {
        if (pids[i] <= 0) {
            continue;
        }
        int n = proc_name(pids[i], name_buf, sizeof(name_buf));
        if (n > 0 && strcmp(name_buf, target_name) == 0) {
            found = 1;
            break;
        }
    }
    free(pids);
    return found;
}

int csmc_is_on_battery(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) {
        return -1;
    }
    CFStringRef source_type = IOPSGetProvidingPowerSourceType(info);
    int on_battery = 0;
    if (source_type && CFStringCompare(source_type, CFSTR(kIOPMBatteryPowerKey), 0) == kCFCompareEqualTo) {
        on_battery = 1;
    }
    CFRelease(info);
    return on_battery;
}

static int read_int_pm_prop(io_service_t service, CFStringRef dict_key, CFStringRef int_key, int *out_val) {
    if (!service || !out_val) {
        return 0;
    }
    CFTypeRef prop = IORegistryEntryCreateCFProperty(service, dict_key, kCFAllocatorDefault, 0);
    if (!prop) {
        return 0;
    }
    int ok = 0;
    if (CFGetTypeID(prop) == CFDictionaryGetTypeID()) {
        CFTypeRef num = CFDictionaryGetValue((CFDictionaryRef)prop, int_key);
        if (num && CFGetTypeID(num) == CFNumberGetTypeID()) {
            int val = 0;
            if (CFNumberGetValue((CFNumberRef)num, kCFNumberIntType, &val)) {
                *out_val = val;
                ok = 1;
            }
        }
    }
    CFRelease(prop);
    return ok;
}

int csmc_is_dark_wake(void) {
    io_service_t root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!root) {
        return 0;
    }

    int cur_state = -1;
    if (read_int_pm_prop(root, CFSTR("IOPowerManagement"), CFSTR("CurrentPowerState"), &cur_state) && cur_state < 4) {
        IOObjectRelease(root);
        return 1;
    }

    int wake_is_dark = 0;
    CFTypeRef wake_type = IORegistryEntryCreateCFProperty(root, CFSTR("Wake Type"), kCFAllocatorDefault, 0);
    if (wake_type) {
        if (CFGetTypeID(wake_type) == CFStringGetTypeID()) {
            CFStringRef s = (CFStringRef)wake_type;
            if (CFStringFind(s, CFSTR("DarkWake"), kCFCompareCaseInsensitive).location != kCFNotFound ||
                CFStringFind(s, CFSTR("Maintenance"), kCFCompareCaseInsensitive).location != kCFNotFound) {
                wake_is_dark = 1;
            }
        }
        CFRelease(wake_type);
    }
    IOObjectRelease(root);

    if (!wake_is_dark) {
        return 0;
    }

    // If Wake Type still reports DarkWake/Maintenance after a later promotion to full wake,
    // check IODisplayWrangler (Intel) to confirm whether the display has powered on.
    io_service_t wrangler = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
    if (wrangler) {
        int dev_state = -1;
        int ok = read_int_pm_prop(wrangler, CFSTR("IOPowerManagement"), CFSTR("DevicePowerState"), &dev_state);
        IOObjectRelease(wrangler);
        if (ok && dev_state >= 4) {
            return 0;
        }
    }
    return 1;
}

typedef struct {
    io_connect_t rootPort;
    IONotificationPortRef notifyPort;
    io_object_t rootNotifier;
    io_object_t displayNotifier;
    io_service_t displayService;
    dispatch_queue_t queue;
    int psNotifyToken;
    int displayNotifyToken;
    csmc_power_callback_t callback;
    void *context;
} CSMCPowerMonitor;

static void csmc_power_callback(void *refcon, io_service_t service, uint32_t messageType, void *messageArgument) {
    (void)service;
    CSMCPowerMonitor *mon = (CSMCPowerMonitor *)refcon;
    if (!mon) {
        return;
    }
    switch (messageType) {
    case kIOMessageCanSystemSleep:
        IOAllowPowerChange(mon->rootPort, (intptr_t)messageArgument);
        break;
    case kIOMessageSystemWillSleep:
        if (mon->callback) {
            mon->callback(CSMC_POWER_WILL_SLEEP, mon->context);
        }
        IOAllowPowerChange(mon->rootPort, (intptr_t)messageArgument);
        break;
    case kIOMessageSystemWillNotSleep:
    case kIOMessageSystemHasPoweredOn:
        if (mon->callback) {
            mon->callback(CSMC_POWER_DID_WAKE, mon->context);
        }
        break;
    default:
        break;
    }
}

static void csmc_display_callback(void *refcon, io_service_t service, uint32_t messageType, void *messageArgument) {
    (void)service;
    (void)messageArgument;
    CSMCPowerMonitor *mon = (CSMCPowerMonitor *)refcon;
    if (!mon || !mon->callback) {
        return;
    }
    if (messageType == kIOMessageDeviceHasPoweredOn) {
        mon->callback(CSMC_POWER_DISPLAY_WAKE, mon->context);
    }
}

void *csmc_power_monitor_start(csmc_power_callback_t callback, void *context) {
    CSMCPowerMonitor *mon = (CSMCPowerMonitor *)calloc(1, sizeof(CSMCPowerMonitor));
    if (!mon) {
        return NULL;
    }
    mon->callback = callback;
    mon->context = context;
    mon->psNotifyToken = -1;
    mon->displayNotifyToken = -1;
    mon->queue = dispatch_queue_create("com.cook0001.thermalctld.power", DISPATCH_QUEUE_SERIAL);

    mon->rootPort = IORegisterForSystemPower(mon, &mon->notifyPort, csmc_power_callback, &mon->rootNotifier);
    if (mon->rootPort == 0 || !mon->notifyPort) {
        csmc_power_monitor_stop(mon);
        return NULL;
    }
    IONotificationPortSetDispatchQueue(mon->notifyPort, mon->queue);

    io_service_t wrangler = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
    if (wrangler) {
        mon->displayService = wrangler;
        IOServiceAddInterestNotification(
            mon->notifyPort,
            wrangler,
            kIOGeneralInterest,
            csmc_display_callback,
            mon,
            &mon->displayNotifier
        );
    }

    // Observe HID display-on transitions so Apple Silicon (which has no IODisplayWrangler)
    // exits dark_wake promptly when the display powers on.
    int disp_token = -1;
    uint32_t disp_status = notify_register_dispatch("com.apple.iokit.hid.displayStatus", &disp_token, mon->queue, ^(int t) {
        uint64_t state = 0;
        if (notify_get_state(t, &state) == NOTIFY_STATUS_OK && state != 0 && mon->callback) {
            mon->callback(CSMC_POWER_DISPLAY_WAKE, mon->context);
        }
    });
    if (disp_status == NOTIFY_STATUS_OK) {
        mon->displayNotifyToken = disp_token;
    }

    int token = -1;
    uint32_t status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, mon->queue, ^(int t) {
        (void)t;
        if (mon->callback) {
            mon->callback(CSMC_POWER_SOURCE_CHANGED, mon->context);
        }
    });
    if (status == NOTIFY_STATUS_OK) {
        mon->psNotifyToken = token;
    }

    return mon;
}

void csmc_power_monitor_stop(void *handle) {
    CSMCPowerMonitor *mon = (CSMCPowerMonitor *)handle;
    if (!mon) {
        return;
    }
    if (mon->psNotifyToken >= 0) {
        notify_cancel(mon->psNotifyToken);
        mon->psNotifyToken = -1;
    }
    if (mon->displayNotifyToken >= 0) {
        notify_cancel(mon->displayNotifyToken);
        mon->displayNotifyToken = -1;
    }
    if (mon->displayNotifier) {
        IOObjectRelease(mon->displayNotifier);
        mon->displayNotifier = 0;
    }
    if (mon->displayService) {
        IOObjectRelease(mon->displayService);
        mon->displayService = 0;
    }
    if (mon->rootNotifier) {
        IODeregisterForSystemPower(&mon->rootNotifier);
        mon->rootNotifier = 0;
    }
    if (mon->notifyPort) {
        IONotificationPortDestroy(mon->notifyPort);
        mon->notifyPort = NULL;
    }
    if (mon->rootPort) {
        IOServiceClose(mon->rootPort);
        mon->rootPort = 0;
    }
    if (mon->queue) {
        dispatch_sync(mon->queue, ^{});
        dispatch_release(mon->queue);
        mon->queue = NULL;
    }
    free(mon);
}
