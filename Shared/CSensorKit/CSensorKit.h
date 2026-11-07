#ifndef CSENSORKIT_H
#define CSENSORKIT_H

#include <stdint.h>
#include <stdbool.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <ifaddrs.h>
#include <notify.h>

#pragma mark - AppleSMC

/// Opens the AppleSMC user client (no privileges required for reading). Returns 0 on success.
int cs_smc_open(void);
void cs_smc_close(void);
/// Total number of SMC keys ("#KEY"), 0 on failure.
uint32_t cs_smc_key_count(void);
bool cs_smc_key_at_index(uint32_t index, uint32_t *outKey);
bool cs_smc_key_info(uint32_t key, uint32_t *outSize, uint32_t *outType, uint8_t *outAttributes);
/// Reads `size` (<= 32) raw bytes of `key` into `outBytes` (must hold 32 bytes).
bool cs_smc_read(uint32_t key, uint32_t size, uint8_t *outBytes);

#pragma mark - IOHIDEventSystem sensors (Apple Silicon PMU / NAND / battery gauge)

typedef struct {
    char name[128];
    double value;
} cs_hid_reading;

/// kind 0 = temperature (°C). Returns number of readings written to `out`.
int cs_hid_read_sensors(int kind, cs_hid_reading *out, int maxCount);

#pragma mark - Thermal pressure (com.apple.system.thermalpressurelevel)

/// 0 nominal, 1 moderate, 2 heavy, 3 trapping, 4 sleeping, -1 unavailable.
int cs_thermal_pressure_level(void);

#pragma mark - IOReport (private, /usr/lib/libIOReport.dylib)

typedef struct cs_ioreport cs_ioreport;

cs_ioreport *cs_ioreport_create(void);
/// Adds the channels of `group` (and optional `subgroup`, may be NULL). Returns number of channels added.
int cs_ioreport_add_group(cs_ioreport *r, const char *group, const char *subgroup);
/// Same, but keeps only channels whose names are listed in the comma-separated `names`.
int cs_ioreport_add_group_filtered(cs_ioreport *r, const char *group, const char *subgroup, const char *names);
/// Creates the subscription after groups were added. Returns true on success.
bool cs_ioreport_subscribe(cs_ioreport *r);
/// Takes a new sample and returns the delta against the previous one (NULL on the first call).
/// `outElapsed` receives the elapsed seconds between the two samples.
CFDictionaryRef cs_ioreport_copy_delta(cs_ioreport *r, double *outElapsed) CF_RETURNS_RETAINED;
/// Takes a sample without computing a delta (absolute counter values). Caller releases.
CFDictionaryRef cs_ioreport_copy_sample(cs_ioreport *r) CF_RETURNS_RETAINED;
void cs_ioreport_destroy(cs_ioreport *r);

CF_IMPLICIT_BRIDGING_ENABLED
CFStringRef IOReportChannelGetGroup(CFDictionaryRef channel) CF_RETURNS_NOT_RETAINED;
CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef channel) CF_RETURNS_NOT_RETAINED;
CFStringRef IOReportChannelGetChannelName(CFDictionaryRef channel) CF_RETURNS_NOT_RETAINED;
CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef channel) CF_RETURNS_NOT_RETAINED;
int32_t IOReportChannelGetFormat(CFDictionaryRef channel);
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef channel, int32_t index);
int32_t IOReportStateGetCount(CFDictionaryRef channel);
CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef channel, int32_t index) CF_RETURNS_NOT_RETAINED;
int64_t IOReportStateGetResidency(CFDictionaryRef channel, int32_t index);
CF_IMPLICIT_BRIDGING_DISABLED

#endif
