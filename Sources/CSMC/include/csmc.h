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

#ifndef CSMC_H
#define CSMC_H

#include <stdint.h>
#include <stddef.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    unsigned char bytes[32];
} SMCKeyData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
    unsigned char bytes[32];
} SMCReadResult_t;

int csmc_open(io_connect_t *out_conn);
void csmc_close(io_connect_t conn);
int csmc_get_key_info(io_connect_t conn, uint32_t key, SMCKeyData_keyInfo_t *out_info);
int csmc_read_key_with_info(io_connect_t conn, uint32_t key, const SMCKeyData_keyInfo_t *info, SMCReadResult_t *out_result);
int csmc_write_key_with_info(io_connect_t conn, uint32_t key, const SMCKeyData_keyInfo_t *info, const unsigned char *bytes, uint32_t size);
int csmc_read_key(io_connect_t conn, uint32_t key, SMCReadResult_t *out_result);
int csmc_write_key(io_connect_t conn, uint32_t key, const unsigned char *bytes, uint32_t size);
int csmc_key_at_index(io_connect_t conn, uint32_t index, uint32_t *out_key);

typedef enum {
    CSMC_POWER_WILL_SLEEP = 1,
    CSMC_POWER_DID_WAKE = 2,
    CSMC_POWER_DISPLAY_WAKE = 3,
    CSMC_POWER_SOURCE_CHANGED = 4
} CSMCPowerEvent_t;

typedef void (*csmc_power_callback_t)(CSMCPowerEvent_t event, void *context);

int csmc_is_process_running(const char *target_name);
int csmc_is_on_battery(void);
int csmc_is_dark_wake(void);
void *csmc_power_monitor_start(csmc_power_callback_t callback, void *context);
void csmc_power_monitor_stop(void *handle);

#ifdef __cplusplus
}
#endif

#endif
