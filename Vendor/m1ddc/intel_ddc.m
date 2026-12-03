// Intel fallback transport. Uses Apple's public IOI2CInterface API rather
// than private framebuffer calls; identity is taken from CoreGraphics and the
// EDID-backed display service. This file is selected only for x86_64 builds.
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/i2c/IOI2CInterface.h>
#import <IOKit/graphics/IOGraphicsLib.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "port_switch_ddc.h"

typedef io_service_t (*DisplayServiceFn)(CGDirectDisplayID);
static DisplayServiceFn display_service(void) { return (DisplayServiceFn)dlsym(RTLD_DEFAULT, "CGDisplayIOServicePort"); }

static io_service_t fallback_framebuffer(CGDirectDisplayID display) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    CFMutableDictionaryRef matching = IOServiceMatching("IODisplayConnect");
    if (!matching || IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) != kIOReturnSuccess) return IO_OBJECT_NULL;
    uint32_t vendor = CGDisplayVendorNumber(display), model = CGDisplayModelNumber(display), serial = CGDisplaySerialNumber(display);
    io_service_t result = IO_OBJECT_NULL, connect = IO_OBJECT_NULL; int matches = 0;
    while ((connect = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        CFDictionaryRef info = IODisplayCreateInfoDictionary(connect, kIODisplayOnlyPreferredName);
        CFNumberRef v = info ? CFDictionaryGetValue(info, CFSTR("DisplayVendorID")) : NULL;
        CFNumberRef m = info ? CFDictionaryGetValue(info, CFSTR("DisplayProductID")) : NULL;
        CFNumberRef s = info ? CFDictionaryGetValue(info, CFSTR("DisplaySerialNumber")) : NULL;
        int32_t vv = 0, mm = 0, ss = 0; if (v) CFNumberGetValue(v, kCFNumberSInt32Type, &vv); if (m) CFNumberGetValue(m, kCFNumberSInt32Type, &mm); if (s) CFNumberGetValue(s, kCFNumberSInt32Type, &ss);
        if ((uint32_t)vv == vendor && (uint32_t)mm == model && (uint32_t)ss == serial) {
            io_service_t parent = IO_OBJECT_NULL, node = connect;
            while (IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == kIOReturnSuccess) {
                if (IOObjectConformsTo(parent, "IOFramebuffer")) { if (result) { if (!IOObjectIsEqualTo(result, parent)) matches++; IOObjectRelease(parent); } else { result = parent; matches++; } break; }
                if (node != connect) IOObjectRelease(node); node = parent;
            }
            if (node != connect && node != result) IOObjectRelease(node);
        }
        if (info) CFRelease(info); IOObjectRelease(connect);
    }
    IOObjectRelease(iterator); if (matches != 1 && result) { IOObjectRelease(result); result = IO_OBJECT_NULL; } return result;
}

static int send(IOI2CConnectRef connect, uint8_t *bytes, uint32_t length) {
    IOI2CRequest request = {};
    request.sendTransactionType = kIOI2CSimpleTransactionType;
    request.sendAddress = 0x6e;
    request.sendBuffer = (uintptr_t)bytes;
    request.sendBytes = length;
    IOReturn status = IOI2CSendRequest(connect, 0, &request);
    return status == kIOReturnSuccess && request.result == kIOReturnSuccess ? 0 : EIO;
}

static int read_reply(IOI2CConnectRef connect, uint8_t *packet, uint32_t packetLength,
                      uint8_t *reply, uint32_t replyLength, bool combined) {
    IOI2CRequest request = {};
    request.replyAddress = 0x6f;
    request.replyBuffer = (uintptr_t)reply;
    request.replyBytes = replyLength;
    if (combined) {
        request.sendTransactionType = kIOI2CSimpleTransactionType;
        request.replyTransactionType = kIOI2CDDCciReplyTransactionType;
        request.sendAddress = 0x6e;
        request.sendBuffer = (uintptr_t)packet;
        request.sendBytes = packetLength;
        request.replySubAddress = 0x51;
        mach_timebase_info_data_t timebase = {};
        mach_timebase_info(&timebase);
        request.minReplyDelay = 50000000ULL * timebase.denom / timebase.numer;
    } else {
        // A variable-length capability reply can fail in the driver's combined
        // DDC/CI mode even when the framebuffer supports separate I²C reads.
        if (send(connect, packet, packetLength) != 0) return EIO;
        usleep(50000);
        request.replyTransactionType = kIOI2CSimpleTransactionType;
    }
    return IOI2CSendRequest(connect, 0, &request) == kIOReturnSuccess
        && request.result == kIOReturnSuccess ? 0 : EIO;
}

static int transact(CGDirectDisplayID id, uint8_t vcp, int write, uint16_t value, uint16_t *result, uint16_t *maximum) {
    DisplayServiceFn getService = display_service();
    io_service_t framebuffer = getService ? getService(id) : IO_OBJECT_NULL;
    bool ownedFramebuffer = false;
    if (!framebuffer) { framebuffer = fallback_framebuffer(id); ownedFramebuffer = framebuffer != IO_OBJECT_NULL; }
    if (!framebuffer) return ENODEV;
    IOItemCount count = 0;
    if (IOFBGetI2CInterfaceCount(framebuffer, &count) != kIOReturnSuccess) { if (ownedFramebuffer) IOObjectRelease(framebuffer); return ENOTSUP; }
    for (IOOptionBits bus = 0; bus < count; bus++) {
        io_service_t interface = IO_OBJECT_NULL;
        if (IOFBCopyI2CInterfaceForBus(framebuffer, bus, &interface) != kIOReturnSuccess) continue;
        IOI2CConnectRef connect = NULL;
        IOReturn opened = IOI2CInterfaceOpen(interface, 0, &connect);
        IOObjectRelease(interface);
        if (opened != kIOReturnSuccess || connect == NULL) continue;
        uint8_t packet[13] = {};
        packet[0] = 0x51; // DDC/CI source address, required by IOI2CRequest
        packet[1] = write ? 0x84 : 0x82; packet[2] = write ? 0x03 : 0x01; packet[3] = vcp;
        if (write) { packet[4] = (uint8_t)(value >> 8); packet[5] = (uint8_t)value; }
        uint8_t checksum = 0x6E ^ packet[0] ^ packet[1] ^ packet[2] ^ packet[3];
        if (write) checksum ^= packet[4] ^ packet[5];
        packet[write ? 6 : 4] = checksum;
        int status = 0;
        if (write) status = send(connect, packet, 7);
        if (status == 0 && write) { IOI2CInterfaceClose(connect, 0); if (ownedFramebuffer) IOObjectRelease(framebuffer); return 0; }
        if (status == 0 && !write) {
            for (int attempt = 0; attempt < 2; attempt++) {
                uint8_t reply[11] = {};
                if (read_reply(connect, packet, 5, reply, sizeof reply, attempt == 0) != 0
                    || reply[0] != 0x6e || reply[1] != 0x88 || reply[2] != 0x02
                    || reply[4] != vcp || reply[3] != 0) continue;
                uint8_t check = 0x50; for (int i = 0; i < 10; i++) check ^= reply[i];
                if (check == reply[10]) { if (result) *result = ((uint16_t)reply[8] << 8) | reply[9]; if (maximum) *maximum = ((uint16_t)reply[6] << 8) | reply[7]; IOI2CInterfaceClose(connect, 0); if (ownedFramebuffer) IOObjectRelease(framebuffer); return 0; }
            }
        }
        IOI2CInterfaceClose(connect, 0);
    }
    if (ownedFramebuffer) IOObjectRelease(framebuffer);
    return EIO;
}

static int selected_for(const char *target, CGDirectDisplayID *id) {
    if (target == NULL || *target == '\0') return EINVAL;
    unsigned vendor = 0, model = 0; char token[64] = {};
    if (sscanf(target, "%u:%u:%63[^:]", &vendor, &model, token) != 3) return EINVAL;
    uint32_t max = 16, count = 0; CGDirectDisplayID ids[16] = {};
    if (CGGetOnlineDisplayList(max, ids, &count) != kCGErrorSuccess) return ENODEV;
    int found = 0;
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayIsBuiltin(ids[i])) continue;
        char serial[32]; snprintf(serial, sizeof serial, "%u", CGDisplaySerialNumber(ids[i]));
        if (CGDisplayVendorNumber(ids[i]) == vendor && CGDisplayModelNumber(ids[i]) == model && strcmp(serial, token) == 0) { *id = ids[i]; found++; }
    }
    return found == 1 ? 0 : (found > 1 ? EEXIST : ENODEV);
}

int port_switch_ddc_list_targets(char *out, uint32_t size) { if(!out||!size)return -EINVAL; uint32_t max=16,count=0;CGDirectDisplayID ids[16]={}; if(CGGetOnlineDisplayList(max,ids,&count)!=kCGErrorSuccess)return -ENODEV;uint32_t used=0;for(uint32_t i=0;i<count;i++)if(!CGDisplayIsBuiltin(ids[i])){int n=snprintf(out+used,size-used,"%u:%u:%u:%u:Display %u\n",CGDisplayVendorNumber(ids[i]),CGDisplayModelNumber(ids[i]),CGDisplaySerialNumber(ids[i]),ids[i],ids[i]);if(n<0||(uint32_t)n>=size-used)return -ENOSPC;used+=(uint32_t)n;}out[used]=0;return (int)used; }

int port_switch_ddc_get_input_for(const char *target, uint16_t *value, char *error, uint32_t size) { CGDirectDisplayID id; int r=selected_for(target,&id); if(!r)r=transact(id,0x60,0,0,value,NULL); if(r&&error)snprintf(error,size,"Intel DDC transport failed (%d)",r); return r; }
int port_switch_ddc_set_input_for(const char *target, uint16_t value, char *error, uint32_t size) { CGDirectDisplayID id; int r=selected_for(target,&id); if(!r)r=transact(id,0x60,1,value,NULL,NULL); if(r&&error)snprintf(error,size,"Intel DDC transport failed (%d)",r); return r; }
int port_switch_ddc_get_vcp_for(const char *target, uint8_t vcp, uint16_t *current, uint16_t *maximum, char *error, uint32_t size) { CGDirectDisplayID id; int r=selected_for(target,&id); if(!r)r=transact(id,vcp,0,0,current,maximum); if(r&&error)snprintf(error,size,"Intel DDC transport failed (%d)",r); return r; }
int port_switch_ddc_set_vcp_for(const char *target, uint8_t vcp, uint16_t value, char *error, uint32_t size) { CGDirectDisplayID id; int r=selected_for(target,&id); if(!r)r=transact(id,vcp,1,value,NULL,NULL); if(r&&error)snprintf(error,size,"Intel DDC transport failed (%d)",r); return r; }
int port_switch_ddc_capabilities_for(const char *target, char *output, uint32_t size) {
    if (!output || size == 0) return -EINVAL;
    CGDirectDisplayID id; int selected_status = selected_for(target, &id); if (selected_status) return -selected_status;
    DisplayServiceFn getService = display_service();
    io_service_t framebuffer = getService ? getService(id) : IO_OBJECT_NULL; bool ownedFramebuffer = false;
    if (!framebuffer) { framebuffer = fallback_framebuffer(id); ownedFramebuffer = framebuffer != IO_OBJECT_NULL; }
    if (!framebuffer) return -ENODEV;
#define CAP_RETURN(code) do { if (ownedFramebuffer) IOObjectRelease(framebuffer); return (code); } while (0)
    IOItemCount count = 0; if (IOFBGetI2CInterfaceCount(framebuffer, &count) != kIOReturnSuccess) CAP_RETURN(-ENOTSUP);
    output[0] = 0;
    for (IOOptionBits bus = 0; bus < count; bus++) {
        io_service_t interface = IO_OBJECT_NULL; if (IOFBCopyI2CInterfaceForBus(framebuffer, bus, &interface) != kIOReturnSuccess) continue;
        IOI2CConnectRef connect = NULL; IOReturn opened = IOI2CInterfaceOpen(interface, 0, &connect); IOObjectRelease(interface); if (opened != kIOReturnSuccess || !connect) continue;
        uint32_t used = 0;
        for (uint16_t offset = 0; offset < 1024; ) {
            uint8_t requestBytes[6] = { 0x51, 0x83, 0xF3, (uint8_t)(offset >> 8), (uint8_t)offset, 0 };
            requestBytes[5] = 0x6E ^ requestBytes[0] ^ requestBytes[1] ^ requestBytes[2] ^ requestBytes[3] ^ requestBytes[4];
            uint8_t reply[38] = {};
            uint16_t payloadLength = 0;
            for (int attempt = 0; attempt < 2; attempt++) {
                memset(reply, 0, sizeof reply);
                if (read_reply(connect, requestBytes, sizeof requestBytes, reply, sizeof reply, attempt != 0) != 0
                    || reply[0] != 0x6e || reply[2] != 0xe3
                    || reply[3] != requestBytes[3] || reply[4] != requestBytes[4]) continue;
                uint16_t length = reply[1] & 0x7f;
                if (length < 3 || length + 2U >= sizeof reply) continue;
                uint8_t checksum = 0x50;
                for (uint16_t i = 0; i < length + 2; i++) checksum ^= reply[i];
                if (checksum != reply[length + 2]) continue;
                payloadLength = length;
                break;
            }
            if (payloadLength == 0) break;
            uint16_t bytes = payloadLength - 3; if (bytes == 0) { IOI2CInterfaceClose(connect, 0); output[used] = 0; CAP_RETURN((int)used); }
            if (used + bytes + 1 > size) { IOI2CInterfaceClose(connect, 0); CAP_RETURN(-ENOSPC); }
            memcpy(output + used, reply + 5, bytes); used += bytes;
            offset = (uint16_t)(offset + bytes);
            if (memchr(reply + 5, 0, bytes) != NULL) { output[used] = 0; IOI2CInterfaceClose(connect, 0); CAP_RETURN((int)used); }
        }
        IOI2CInterfaceClose(connect, 0);
        output[0] = 0;
    }
    CAP_RETURN(-EIO);
#undef CAP_RETURN
}
