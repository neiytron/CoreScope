#include "CSensorKit.h"
#include <stdlib.h>
#include <string.h>
#include <mach/mach_time.h>

// Private libIOReport API.
typedef struct IOReportSubscription *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c);
extern void IOReportMergeChannels(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef c);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *a, CFMutableDictionaryRef desired, CFMutableDictionaryRef *subbed, uint64_t channelID, CFTypeRef b);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub, CFMutableDictionaryRef channels, CFTypeRef a);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef prev, CFDictionaryRef cur, CFTypeRef a);

struct cs_ioreport {
    CFMutableDictionaryRef desired;
    CFMutableDictionaryRef subscribed;
    IOReportSubscriptionRef subscription;
    CFDictionaryRef last;
    uint64_t lastTime;
};

static double ticks_to_seconds(uint64_t ticks) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)ticks * (double)tb.numer / (double)tb.denom / 1e9;
}

cs_ioreport *cs_ioreport_create(void) {
    cs_ioreport *r = calloc(1, sizeof(cs_ioreport));
    return r;
}

extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef channel);

int cs_ioreport_add_group(cs_ioreport *r, const char *group, const char *subgroup) {
    return cs_ioreport_add_group_filtered(r, group, subgroup, NULL);
}

static bool name_in_list(CFStringRef name, const char *names) {
    if (!name || !names) return false;
    char buf[256];
    if (!CFStringGetCString(name, buf, sizeof buf, kCFStringEncodingUTF8)) return false;
    size_t len = strlen(buf);
    const char *p = names;
    while (*p) {
        const char *comma = strchr(p, ',');
        size_t n = comma ? (size_t)(comma - p) : strlen(p);
        if (n == len && strncmp(p, buf, n) == 0) return true;
        if (!comma) break;
        p = comma + 1;
    }
    return false;
}

int cs_ioreport_add_group_filtered(cs_ioreport *r, const char *group, const char *subgroup, const char *names) {
    if (!r || !group) return 0;
    CFStringRef g = CFStringCreateWithCString(kCFAllocatorDefault, group, kCFStringEncodingUTF8);
    CFStringRef sg = subgroup ? CFStringCreateWithCString(kCFAllocatorDefault, subgroup, kCFStringEncodingUTF8) : NULL;
    CFDictionaryRef channels = IOReportCopyChannelsInGroup(g, sg, 0, 0, 0);
    CFRelease(g);
    if (sg) CFRelease(sg);
    if (!channels) return 0;
    if (names) {
        // Keep only the requested channels: fewer channels make every sample and delta cheaper.
        CFArrayRef all = CFDictionaryGetValue(channels, CFSTR("IOReportChannels"));
        CFMutableDictionaryRef filtered = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels);
        CFMutableArrayRef kept = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        if (all) {
            for (CFIndex i = 0; i < CFArrayGetCount(all); i++) {
                CFDictionaryRef ch = CFArrayGetValueAtIndex(all, i);
                if (name_in_list(IOReportChannelGetChannelName(ch), names)) CFArrayAppendValue(kept, ch);
            }
        }
        CFDictionarySetValue(filtered, CFSTR("IOReportChannels"), kept);
        CFRelease(kept);
        CFRelease(channels);
        channels = filtered;
    }
    int count = 0;
    CFArrayRef list = CFDictionaryGetValue(channels, CFSTR("IOReportChannels"));
    if (list) count = (int)CFArrayGetCount(list);
    if (count > 0) {
        if (!r->desired) {
            r->desired = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels);
        } else {
            IOReportMergeChannels(r->desired, channels, NULL);
        }
    }
    CFRelease(channels);
    return count;
}

bool cs_ioreport_subscribe(cs_ioreport *r) {
    if (!r || !r->desired) return false;
    CFMutableDictionaryRef subscribed = NULL;
    r->subscription = IOReportCreateSubscription(NULL, r->desired, &subscribed, 0, NULL);
    if (!r->subscription) return false;
    r->subscribed = subscribed;
    return true;
}

CFDictionaryRef cs_ioreport_copy_sample(cs_ioreport *r) {
    if (!r || !r->subscription) return NULL;
    CFMutableDictionaryRef channels = r->subscribed ? r->subscribed : r->desired;
    return IOReportCreateSamples(r->subscription, channels, NULL);
}

CFDictionaryRef cs_ioreport_copy_delta(cs_ioreport *r, double *outElapsed) {
    if (!r || !r->subscription) return NULL;
    CFDictionaryRef current = cs_ioreport_copy_sample(r);
    uint64_t now = mach_absolute_time();
    if (!current) return NULL;
    CFDictionaryRef delta = NULL;
    if (r->last) {
        delta = IOReportCreateSamplesDelta(r->last, current, NULL);
        if (outElapsed) *outElapsed = ticks_to_seconds(now - r->lastTime);
        CFRelease(r->last);
    } else if (outElapsed) {
        *outElapsed = 0;
    }
    r->last = current;
    r->lastTime = now;
    return delta;
}

void cs_ioreport_destroy(cs_ioreport *r) {
    if (!r) return;
    if (r->last) CFRelease(r->last);
    if (r->subscribed) CFRelease(r->subscribed);
    if (r->desired) CFRelease(r->desired);
    if (r->subscription) CFRelease((CFTypeRef)r->subscription);
    free(r);
}
