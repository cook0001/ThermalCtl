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
