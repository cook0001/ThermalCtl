#include "csmc.h"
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

int csmc_read_key(io_connect_t conn, uint32_t key, SMCReadResult_t *out_result) {
    if (!out_result) {
        return -1;
    }
    SMCKeyData_keyInfo_t info;
    int rc = csmc_get_key_info(conn, key, &info);
    if (rc != 0) {
        return rc;
    }
    if (info.dataSize > 32) {
        return -3;
    }

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    inp.key = key;
    inp.keyInfo.dataSize = info.dataSize;
    inp.data8 = kSMCReadKey;
    rc = smc_call(conn, &inp, &out);
    if (rc != 0) {
        return rc;
    }

    memset(out_result, 0, sizeof(*out_result));
    out_result->dataSize = info.dataSize;
    out_result->dataType = info.dataType;
    out_result->dataAttributes = (uint8_t)info.dataAttributes;
    memcpy(out_result->bytes, out.bytes, info.dataSize);
    return 0;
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
    if (info.dataSize != size) {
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
