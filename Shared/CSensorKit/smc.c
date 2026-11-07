#include "CSensorKit.h"
#include <string.h>
#include <pthread.h>

// Layout of the AppleSMC user-client parameter block (selector 2, "kSMCHandleYPCEvent").
typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} cs_smc_vers;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} cs_smc_plimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} cs_smc_keyinfo;

typedef struct {
    uint32_t key;
    cs_smc_vers vers;
    cs_smc_plimit pLimitData;
    cs_smc_keyinfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} cs_smc_param;

_Static_assert(sizeof(cs_smc_param) == 80, "AppleSMC parameter block must be 80 bytes");

enum {
    kSMCSelector = 2,
    kSMCCmdReadBytes = 5,
    kSMCCmdReadIndex = 8,
    kSMCCmdReadKeyInfo = 9,
};

static io_connect_t g_conn = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;

int cs_smc_open(void) {
    pthread_mutex_lock(&g_lock);
    if (g_conn != 0) {
        pthread_mutex_unlock(&g_lock);
        return 0;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == 0) {
        pthread_mutex_unlock(&g_lock);
        return -1;
    }
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &g_conn);
    IOObjectRelease(service);
    pthread_mutex_unlock(&g_lock);
    return kr == KERN_SUCCESS ? 0 : (int)kr;
}

void cs_smc_close(void) {
    pthread_mutex_lock(&g_lock);
    if (g_conn != 0) {
        IOServiceClose(g_conn);
        g_conn = 0;
    }
    pthread_mutex_unlock(&g_lock);
}

static bool smc_call(cs_smc_param *in, cs_smc_param *out) {
    if (g_conn == 0) return false;
    size_t outSize = sizeof(cs_smc_param);
    kern_return_t kr = IOConnectCallStructMethod(g_conn, kSMCSelector, in, sizeof(cs_smc_param), out, &outSize);
    return kr == KERN_SUCCESS && out->result == 0;
}

bool cs_smc_key_info(uint32_t key, uint32_t *outSize, uint32_t *outType, uint8_t *outAttributes) {
    cs_smc_param in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.key = key;
    in.data8 = kSMCCmdReadKeyInfo;
    pthread_mutex_lock(&g_lock);
    bool ok = smc_call(&in, &out);
    pthread_mutex_unlock(&g_lock);
    if (!ok) return false;
    if (outSize) *outSize = out.keyInfo.dataSize;
    if (outType) *outType = out.keyInfo.dataType;
    if (outAttributes) *outAttributes = out.keyInfo.dataAttributes;
    return true;
}

bool cs_smc_read(uint32_t key, uint32_t size, uint8_t *outBytes) {
    if (size == 0 || size > 32) return false;
    cs_smc_param in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.key = key;
    in.keyInfo.dataSize = size;
    in.data8 = kSMCCmdReadBytes;
    pthread_mutex_lock(&g_lock);
    bool ok = smc_call(&in, &out);
    pthread_mutex_unlock(&g_lock);
    if (!ok) return false;
    memcpy(outBytes, out.bytes, 32);
    return true;
}

uint32_t cs_smc_key_count(void) {
    uint32_t size = 0, type = 0;
    const uint32_t key = ('#' << 24) | ('K' << 16) | ('E' << 8) | 'Y';
    if (!cs_smc_key_info(key, &size, &type, NULL)) return 0;
    uint8_t bytes[32] = {0};
    if (!cs_smc_read(key, size, bytes)) return 0;
    return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) | ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
}

bool cs_smc_key_at_index(uint32_t index, uint32_t *outKey) {
    cs_smc_param in, out;
    memset(&in, 0, sizeof in);
    memset(&out, 0, sizeof out);
    in.data8 = kSMCCmdReadIndex;
    in.data32 = index;
    pthread_mutex_lock(&g_lock);
    bool ok = smc_call(&in, &out);
    pthread_mutex_unlock(&g_lock);
    if (!ok) return false;
    *outKey = out.key;
    return true;
}
