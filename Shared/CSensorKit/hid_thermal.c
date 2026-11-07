#include "CSensorKit.h"
#include <string.h>
#include <pthread.h>

// Private IOHIDEventSystem API (IOKit). Used by Apple Silicon to expose PMU die / NAND / gas gauge temperatures.
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

#define kCSHIDEventTypeTemperature 15

static pthread_mutex_t g_hid_lock = PTHREAD_MUTEX_INITIALIZER;
static IOHIDEventSystemClientRef g_temp_client = NULL;

static IOHIDEventSystemClientRef temperature_client(void) {
    if (g_temp_client) return g_temp_client;
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return NULL;
    int page = 0xff00, usage = 5;
    CFNumberRef p = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef u = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *values[] = { p, u };
    CFDictionaryRef match = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
                                               &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOHIDEventSystemClientSetMatching(client, match);
    CFRelease(match);
    CFRelease(p);
    CFRelease(u);
    g_temp_client = client;
    return client;
}

int cs_hid_read_sensors(int kind, cs_hid_reading *out, int maxCount) {
    if (kind != 0 || out == NULL || maxCount <= 0) return 0;
    pthread_mutex_lock(&g_hid_lock);
    IOHIDEventSystemClientRef client = temperature_client();
    if (!client) {
        pthread_mutex_unlock(&g_hid_lock);
        return 0;
    }
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (!services) {
        pthread_mutex_unlock(&g_hid_lock);
        return 0;
    }
    int written = 0;
    CFIndex count = CFArrayGetCount(services);
    for (CFIndex i = 0; i < count && written < maxCount; i++) {
        IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        if (!service) continue;
        CFTypeRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
        if (!product) continue;
        if (CFGetTypeID(product) != CFStringGetTypeID()) {
            CFRelease(product);
            continue;
        }
        IOHIDEventRef event = IOHIDServiceClientCopyEvent(service, kCSHIDEventTypeTemperature, 0, 0);
        if (event) {
            cs_hid_reading *r = &out[written];
            memset(r->name, 0, sizeof r->name);
            CFStringGetCString((CFStringRef)product, r->name, sizeof r->name, kCFStringEncodingUTF8);
            r->value = IOHIDEventGetFloatValue(event, kCSHIDEventTypeTemperature << 16);
            written++;
            CFRelease(event);
        }
        CFRelease(product);
    }
    CFRelease(services);
    pthread_mutex_unlock(&g_hid_lock);
    return written;
}

int cs_thermal_pressure_level(void) {
    static int token = -1;
    static bool registered = false;
    if (!registered) {
        if (notify_register_check("com.apple.system.thermalpressurelevel", &token) != NOTIFY_STATUS_OK) {
            return -1;
        }
        registered = true;
    }
    uint64_t state = 0;
    if (notify_get_state(token, &state) != NOTIFY_STATUS_OK) return -1;
    return (int)state;
}
