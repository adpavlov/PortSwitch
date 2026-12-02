#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <IOKit/IOKitLib.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "port_switch_ddc.h"
#include "headers/ioregistry.h"
#include "headers/avservice.h"
#include "headers/i2c.h"

static void report_error(char *out, uint32_t size, const char *message) {
    if (out != NULL && size != 0) {
        snprintf(out, size, "%s", message != NULL ? message : "DDC failure");
    }
}

// getAVServiceInfos intentionally does not own CoreGraphics state. Match an
// online display only when vendor/model/numeric serial identify one candidate;
// inactive sinks retain displayID 0.
static void match_online_display_ids(AVServiceInfos *infos, int count) {
    CGDirectDisplayID ids[MAX_AVSERVICES] = {}; uint32_t idCount = 0;
    if (CGGetOnlineDisplayList(MAX_AVSERVICES, ids, &idCount) != kCGErrorSuccess) return;
    for (int i = 0; i < count; i++) {
        infos[i].displayID = 0; int matches = 0; CGDirectDisplayID match = 0;
        if (infos[i].edidStatus != kIOReturnSuccess) continue;
        for (uint32_t j = 0; j < idCount; j++) {
            CGDirectDisplayID id = ids[j];
            if (CGDisplayIsBuiltin(id) || CGDisplayVendorNumber(id) != infos[i].vendor || CGDisplayModelNumber(id) != infos[i].model || !infos[i].serial || CGDisplaySerialNumber(id) != infos[i].serial) continue;
            matches++; match = id;
        }
        if (matches == 1) infos[i].displayID = match;
    }
}

int port_switch_ddc_list_targets(char *output, uint32_t output_size) {
    if (output == NULL || output_size == 0) return -EINVAL;
    @autoreleasepool {
        output[0] = '\0';
        AVServiceInfos infos[MAX_AVSERVICES] = {};
        int count = getAVServiceInfos(infos, MAX_AVSERVICES);
        match_online_display_ids(infos, count);
        uint32_t used = 0;
        for (int i = 0; i < count; i++) {
            if (infos[i].edidStatus != kIOReturnSuccess) continue;
            NSString *serial = infos[i].alphNumSerial;
            if (serial.length == 0) serial = infos[i].serial ? [NSString stringWithFormat:@"%u", infos[i].serial] : [NSString stringWithFormat:@"%llu", infos[i].registryID];
            int same = 0;
            for (int j = 0; j < count; j++) if (infos[j].edidStatus == kIOReturnSuccess && infos[j].vendor == infos[i].vendor && infos[j].model == infos[i].model && infos[j].alphNumSerial.length != 0 && [infos[j].alphNumSerial isEqualToString:serial]) same++;
            NSString *token = same > 1 && infos[i].registryID ? [NSString stringWithFormat:@"%@-%llu", serial, infos[i].registryID] : serial;
            NSString *name = infos[i].productName ?: @"Unknown Display";
            NSString *line = [NSString stringWithFormat:@"%u:%u:%@:%u:%@\n", infos[i].vendor, infos[i].model, token, infos[i].displayID, name];
            NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
            if (used + data.length + 1 > output_size) { releaseAVServiceInfos(infos, count); return -ENOSPC; }
            memcpy(output + used, data.bytes, data.length); used += (uint32_t)data.length;
        }
        output[used] = '\0';
        releaseAVServiceInfos(infos, count);
        return (int)used;
    }
}

static AVServiceInfos *target_info(AVServiceInfos *infos, int count, const char *target, char *error, uint32_t error_size) {
    if (target == NULL || target[0] == '\0') { report_error(error, error_size, "Missing DDC target"); return NULL; }
    NSString *needle = [NSString stringWithUTF8String:target];
    NSArray<NSString *> *parts = [needle componentsSeparatedByString:@":"];
    if (parts.count < 3) { report_error(error, error_size, "Target must be vendor:model:token"); return NULL; }
    uint32_t vendor = (uint32_t)parts[0].integerValue, model = (uint32_t)parts[1].integerValue;
    NSString *token = parts[2]; AVServiceInfos *found = NULL;
    for (int i = 0; i < count; i++) {
        AVServiceInfos *info = &infos[i];
        if (info->edidStatus != kIOReturnSuccess || info->vendor != vendor || info->model != model) continue;
        NSString *serial = info->alphNumSerial;
        if (serial.length == 0) serial = info->serial ? [NSString stringWithFormat:@"%u", info->serial] : [NSString stringWithFormat:@"%llu", info->registryID];
        int duplicate = 0;
        for (int j = 0; j < count; j++) if (infos[j].edidStatus == kIOReturnSuccess && infos[j].vendor == vendor && infos[j].model == model && infos[j].alphNumSerial.length != 0 && [infos[j].alphNumSerial isEqualToString:serial]) duplicate++;
        NSString *candidate = duplicate > 1 && info->registryID ? [NSString stringWithFormat:@"%@-%llu", serial, info->registryID] : serial;
        if ([candidate isEqualToString:token]) { if (found) { report_error(error, error_size, "DDC target is ambiguous"); return NULL; } found = info; }
    }
    if (!found) report_error(error, error_size, "DDC target not found");
    return found;
}

static int transact_for(const char *target, uint8_t vcp, BOOL write, uint16_t value, uint16_t *result, uint16_t *maximum, char *error, uint32_t error_size) {
    AVServiceInfos infos[MAX_AVSERVICES] = {}; int count = getAVServiceInfos(infos, MAX_AVSERVICES);
    match_online_display_ids(infos, count);
    AVServiceInfos *info = target_info(infos, count, target, error, error_size);
    if (!info) { releaseAVServiceInfos(infos, count); return ENODEV; }
    DDCTransport transport = getAVServiceDDCTransport(info);
    if (!transport.service) { report_error(error, error_size, "Target has no DDC transport"); releaseAVServiceInfos(infos, count); return ENODEV; }
    DDCPacket packet = createDDCPacket(vcp); int status = 0;
    if (write) {
        prepareDDCWrite(&packet, value);
        if (performDDCWriteAtChipAddress(transport.service, transport.chipAddress, &packet) != kIOReturnSuccess) { report_error(error, error_size, "DDC write failed"); status = EIO; }
    } else {
        DDCValue attr = { -1, -1 }; prepareDDCRead(&packet);
        for (int attempt = 0; attempt < DDC_READ_ATTEMPTS && attr.curValue < 0; attempt++) {
            if (attempt) usleep(DDC_RETRY_WAIT);
            if (performDDCWriteAtChipAddress(transport.service, transport.chipAddress, &packet) != kIOReturnSuccess) continue;
            DDCPacket reply = {}; reply.inputAddr = packet.inputAddr;
            if (performDDCReadAtChipAddress(transport.service, transport.chipAddress, &reply) == kIOReturnSuccess && checkDDCReply(reply.data, vcp) == DDC_REPLY_OK) attr = convertI2CtoDDC((char *)reply.data);
        }
        if (attr.curValue < 0) { report_error(error, error_size, "No valid DDC reply"); status = EIO; } else { if (result) *result = (uint16_t)attr.curValue; if (maximum) *maximum = (uint16_t)attr.maxValue; }
    }
    CFRelease(transport.service); releaseAVServiceInfos(infos, count); return status;
}

int port_switch_ddc_get_input_for(const char *target, uint16_t *value, char *error, uint32_t error_size) { @autoreleasepool { return transact_for(target, INPUT, NO, 0, value, NULL, error, error_size); } }
int port_switch_ddc_set_input_for(const char *target, uint16_t value, char *error, uint32_t error_size) { @autoreleasepool { return transact_for(target, INPUT, YES, value, NULL, NULL, error, error_size); } }
int port_switch_ddc_get_vcp_for(const char *target, uint8_t vcp, uint16_t *current, uint16_t *maximum, char *error, uint32_t size) { @autoreleasepool { return transact_for(target, vcp, NO, 0, current, maximum, error, size); } }
int port_switch_ddc_set_vcp_for(const char *target, uint8_t vcp, uint16_t value, char *error, uint32_t size) { @autoreleasepool { return transact_for(target, vcp, YES, value, NULL, NULL, error, size); } }

int port_switch_ddc_capabilities_for(const char *target, char *output, uint32_t output_size) {
    if (!output || output_size == 0) return -EINVAL;
    @autoreleasepool {
        output[0] = '\0'; AVServiceInfos infos[MAX_AVSERVICES] = {}; int count = getAVServiceInfos(infos, MAX_AVSERVICES); char error[128] = {};
        match_online_display_ids(infos, count);
        AVServiceInfos *info = target_info(infos, count, target, error, sizeof error);
        if (!info) { releaseAVServiceInfos(infos, count); return -ENODEV; }
        DDCTransport transport = getAVServiceDDCTransport(info); if (!transport.service) { releaseAVServiceInfos(infos, count); return -ENODEV; }
        int result = -EIO; uint32_t used = 0;
        for (uint16_t offset = 0; offset < 1024 && used + 1 < output_size; ) {
            UInt8 request[5] = { 0x83, 0xF3, (UInt8)(offset >> 8), (UInt8)offset, 0 };
            request[4] = 0x6E ^ DEFAULT_INPUT_ADDRESS ^ request[0] ^ request[1] ^ request[2] ^ request[3];
            UInt8 reply[38] = {}; IOReturn wr = IOAVServiceWriteI2C(transport.service, transport.chipAddress, DEFAULT_INPUT_ADDRESS, request, sizeof request); usleep(50000);
            IOReturn rd = wr == kIOReturnSuccess ? IOAVServiceReadI2C(transport.service, transport.chipAddress, DEFAULT_INPUT_ADDRESS, reply, sizeof reply) : wr;
            if (rd != kIOReturnSuccess || reply[0] != 0x6E || reply[2] != 0xE3 || reply[3] != request[2] || reply[4] != request[3]) break;
            uint32_t packetLength = reply[1] & 0x7F, checksumIndex = packetLength + 2;
            if (checksumIndex >= sizeof reply || checksumIndex < 5) break;
            UInt8 checksum = 0x50; for (uint32_t i = 0; i < checksumIndex; i++) checksum ^= reply[i];
            if (checksum != reply[checksumIndex]) break;
            uint32_t chunk = checksumIndex - 5; if (chunk == 0) { result = (int)used; break; }
            uint32_t copy = MIN(chunk, output_size - 1 - used); memcpy(output + used, reply + 5, copy); used += copy; output[used] = '\0'; result = (int)used;
            if (copy != chunk || memchr(reply + 5, 0, chunk) != NULL) break;
            offset += (uint16_t)chunk;
        }
        CFRelease(transport.service); releaseAVServiceInfos(infos, count); return result;
    }
}
