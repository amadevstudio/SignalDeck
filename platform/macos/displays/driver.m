#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#include "driver.h"
#include "protocol.h"
#include "../log.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAX_DISPLAYS 64
#define DDC_ADDRESS 0x37u
#define DDC_REGISTER 0x51u
#define DDC_WAIT_US 50000u
#define DDC_SET_WAIT_US 60000u
#define DDC_DRAG_PACING_MS 30u

static uint64_t ddc_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

typedef bool (*CanBrightness)(CGDirectDisplayID);
typedef int (*GetBrightness)(CGDirectDisplayID, float *);
typedef int (*SetBrightness)(CGDirectDisplayID, float);
typedef struct {
    CanBrightness can;
    GetBrightness get;
    SetBrightness set;
} NativeBrightness;

typedef CFTypeRef (*CreateService)(CFAllocatorRef, io_service_t);
typedef IOReturn (*CopyEDID)(CFTypeRef, CFDataRef *);
typedef IOReturn (*I2C)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef struct {
    CreateService create;
    CopyEDID edid;
    I2C read, write;
} DDCTransport;

static void diagnostic(const char *format, ...) {
    if (!getenv("SD_DISPLAY_DIAGNOSTICS")) return;
    va_list args;
    va_start(args, format);
    vfprintf(stderr, format, args);
    va_end(args);
    fflush(stderr);
}

static NativeBrightness native_api(void) {
    static NativeBrightness cached = {0};
    static bool loaded = false;
    if (!loaded) {
        loaded = true;
        void *lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LOCAL | RTLD_LAZY);
        if (lib) {
            cached = (NativeBrightness){
                (CanBrightness)dlsym(lib, "DisplayServicesCanChangeBrightness"),
                (GetBrightness)dlsym(lib, "DisplayServicesGetBrightness"),
                (SetBrightness)dlsym(lib, "DisplayServicesSetBrightness")
            };
        }
    }
    return cached;
}

static DDCTransport ddc_api(void) {
    static DDCTransport cached = {0};
    static bool loaded = false;
    if (!loaded) {
        loaded = true;
        void *lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LOCAL | RTLD_LAZY);
        if (lib) {
            cached = (DDCTransport){
                (CreateService)dlsym(lib, "IOAVServiceCreateWithService"),
                (CopyEDID)dlsym(lib, "IOAVServiceCopyEDID"),
                (I2C)dlsym(lib, "IOAVServiceReadI2C"),
                (I2C)dlsym(lib, "IOAVServiceWriteI2C")
            };
        }
    }
    return cached;
}

static int online_ids(CGDirectDisplayID ids[MAX_DISPLAYS], uint32_t *count) {
    return CGGetOnlineDisplayList(MAX_DISPLAYS, ids, count) == kCGErrorSuccess ? 0 : -1;
}

static bool online(CGDirectDisplayID id) {
    CGDirectDisplayID ids[MAX_DISPLAYS];
    uint32_t count = 0;
    if (online_ids(ids, &count)) return false;
    for (uint32_t i = 0; i < count; i++) if (ids[i] == id) return true;
    return false;
}

static SDIdentity identity(CGDirectDisplayID id) {
    return (SDIdentity){CGDisplayVendorNumber(id), CGDisplayModelNumber(id), CGDisplaySerialNumber(id)};
}

static NSString *safe_name(NSString *name) {
    NSCharacterSet *controls = [NSCharacterSet controlCharacterSet];
    NSArray<NSString *> *parts = [name componentsSeparatedByCharactersInSet:controls];
    NSString *clean = [[parts componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Truncate on grapheme boundaries to keep the IPC valid UTF-8.
    __block NSUInteger limit = 0;
    [clean enumerateSubstringsInRange:NSMakeRange(0, clean.length)
                             options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
        (void)substring; (void)enclosing;
        if (NSMaxRange(range) > 160) { *stop = YES; return; }
        limit = NSMaxRange(range);
    }];
    return limit ? [clean substringToIndex:limit] : @"Display";
}

int sd_enumerate(void) {
    @autoreleasepool {
        CGDirectDisplayID ids[MAX_DISPLAYS];
        uint32_t count = 0;
        if (online_ids(ids, &count)) {
            fputs("Unable to enumerate displays\n", stderr);
            return 1;
        }
        NSArray<NSScreen *> *screens = NSScreen.screens;
        for (uint32_t i = 0; i < count; ++i) {
            CGDirectDisplayID id = ids[i];
            NSString *name = CGDisplayIsBuiltin(id) ? @"Built-in Display" : [NSString stringWithFormat:@"Display %u", id];
            for (NSScreen *screen in screens) {
                if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == id) {
                    name = screen.localizedName ?: name;
                    break;
                }
            }
            printf("%u\t%s\n", id, safe_name(name).UTF8String);
        }
        return 0;
    }
}

// Refuse concurrent operations on the same physical monitor. If an IOKit
// operation is uninterruptible it holds its own lock until exit; a second
// external display may still be queried on its independently matched channel.
static int ddc_lock(SDIdentity hardware) {
    char path[PATH_MAX];
    char temporary[PATH_MAX];
    size_t length=confstr(_CS_DARWIN_USER_TEMP_DIR,temporary,sizeof temporary);
    if (!length || length>sizeof temporary) return -1;
    int n = snprintf(path, sizeof path, "%s/signal-deck-ddc-%u-%u-%u-%u.lock", temporary, getuid(),
                     hardware.vendor, hardware.product, hardware.serial);
    if (n < 0 || (size_t)n >= sizeof path) return -1;
    int fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    struct stat status;
    if (fstat(fd, &status) || !S_ISREG(status.st_mode) || status.st_uid != getuid() ||
        (status.st_mode & 077) || flock(fd, LOCK_EX | LOCK_NB)) {
        close(fd);
        return -1;
    }
    return fd;
}

// AppleCLCD2 carries the cached identity under the physical display port.
// The matching DCP endpoint name starts with that port. Use this only to
// exclude unrelated buses. The chosen service must still pass EDID validation.
static bool parent_name(io_service_t child, io_name_t name) {
    io_registry_entry_t parent=0;
    if (IORegistryEntryGetParentEntry(child,kIOServicePlane,&parent)) return false;
    bool ok=IORegistryEntryGetName(parent,name)==KERN_SUCCESS;
    IOObjectRelease(parent);
    return ok;
}

static bool display_port(SDIdentity target, io_name_t port) {
    io_iterator_t iter=0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("AppleCLCD2"),&iter)) return false;
    io_service_t node;
    unsigned matches=0;
    while ((node=IOIteratorNext(iter))) {
        id attrs=CFBridgingRelease(IORegistryEntryCreateCFProperty(node,CFSTR("DisplayAttributes"),kCFAllocatorDefault,0));
        NSDictionary *product=[attrs isKindOfClass:NSDictionary.class] ? attrs[@"ProductAttributes"] : nil;
        if ([product isKindOfClass:NSDictionary.class]) {
            SDIdentity cached={[product[@"LegacyManufacturerID"] unsignedIntValue],
                               [product[@"ProductID"] unsignedIntValue],
                               [product[@"SerialNumber"] unsignedIntValue]};
            if (sd_identity_matches(target,cached) && parent_name(node,port)) matches++;
        }
        IOObjectRelease(node);
    }
    IOObjectRelease(iter);
    return matches==1 && *port;
}

// IOAV service order does not reliably match CGDisplay order. Verify hardware
// identity from EDID before issuing ANY DDC transaction. Duplicate display IDs
// with identical EDIDs, missing EDIDs, or multiple matches are not safe to set.
static CFTypeRef matched_service(DDCTransport t, CGDirectDisplayID id) {
    if (!t.create || !t.edid || !t.read || !t.write || CGDisplayIsBuiltin(id)) {
        diagnostic("IOAVService unavailable\n");
        return NULL;
    }
    SDIdentity target = identity(id);
    CGDirectDisplayID ids[MAX_DISPLAYS];
    uint32_t count = 0;
    if (online_ids(ids, &count)) return NULL;
    unsigned same = 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (!CGDisplayIsBuiltin(ids[i]) && sd_identity_matches(identity(ids[i]), target)) ++same;
    }
    if (same != 1) { diagnostic("display identity ambiguous: %u matches\n", same); return NULL; }
    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("DCPAVServiceProxy"), &iter) != kIOReturnSuccess) return NULL;
    io_name_t port={0};
    bool scoped=display_port(target,port);
    diagnostic("port scope %s\n",scoped?port:"all");
    CFTypeRef found = NULL;
    unsigned matches = 0;
    bool complete = true;
    io_service_t node;
    while ((node = IOIteratorNext(iter))) {
        CFTypeRef location = IORegistryEntryCreateCFProperty(node, CFSTR("Location"), kCFAllocatorDefault, 0);
        bool external = location && CFEqual(location, CFSTR("External"));
        if (location) CFRelease(location);
        io_name_t endpoint={0};
        if (external && scoped && parent_name(node,endpoint) && strchr(endpoint,':') &&
            !sd_framebuffer_port(endpoint,port)) external=false;
        if (external) {
            CFTypeRef service = t.create(kCFAllocatorDefault, node);
            if (!service) { diagnostic("IOAVService open failed\n"); complete = false; }
            else {
                CFDataRef bytes = NULL;
                SDIdentity actual = {0};
                diagnostic("reading external EDID\n");
                bool known = t.edid(service, &bytes) == kIOReturnSuccess &&
                    bytes && sd_edid_identity(CFDataGetBytePtr(bytes), (size_t)CFDataGetLength(bytes), &actual);
                diagnostic("external EDID verified=%d match=%d\n", known, known && sd_identity_matches(target, actual));
                if (known && sd_identity_matches(target, actual)) {
                    ++matches;
                    if (!found) found = CFRetain(service);
                }
                // Failed EDID on another service doesn't automatically mean
                // identity collision. But an unidentified service could be the
                // same physical display: refuse writes rather than guess.
                if (!known) complete = false;
                if (bytes) CFRelease(bytes);
                CFRelease(service);
            }
        }
        IOObjectRelease(node);
    }
    IOObjectRelease(iter);
    if (matches != 1 || !complete) {
        diagnostic("DDC identity unsafe: matches=%u complete=%d\n", matches, complete);
        if (found) CFRelease(found);
        return NULL;
    }
    return found;
}

static bool display_awake(CGDirectDisplayID id) {
    return online(id) && !CGDisplayIsAsleep(id) &&
           (CGDisplayIsActive(id) || CGDisplayIsInMirrorSet(id));
}

static bool native_read(NativeBrightness api, CGDirectDisplayID id, float *brightness) {
    if (!api.can || !api.get || !api.set || !display_awake(id)) return false;
    if (!api.can(id) || api.get(id, brightness) != 0) return false;
    return isfinite(*brightness) && *brightness >= 0.0f && *brightness <= 1.0f;
}

static bool get_ddc(DDCTransport t, CFTypeRef service, SDVCP *value) {
    // Limit retry to a single alternative checksum, and never retry driver
    // errors (which may already represent a bus stall).
    for (unsigned attempt = 0; attempt < 2; ++attempt) {
        uint8_t request[4], reply[11] = {0};
        sd_ddc_get_packet(request, attempt != 0);
        diagnostic("requesting DDC VCP 0x10, attempt %u\n", attempt + 1);
        IOReturn code = t.write(service, DDC_ADDRESS, DDC_REGISTER, request, sizeof request);
        if (code != kIOReturnSuccess) { diagnostic("DDC get request failed: 0x%08x\n", (unsigned)code); return false; }
        usleep(DDC_WAIT_US);
        diagnostic("reading DDC VCP reply\n");
        code = t.read(service, DDC_ADDRESS, 0, reply, sizeof reply);
        if (code != kIOReturnSuccess) { diagnostic("DDC read failed: 0x%08x\n", (unsigned)code); return false; }
        if (sd_ddc_parse_reply(reply, sizeof reply, value)) {
            diagnostic("VCP %u/%u\n",value->current,value->maximum);
            return true;
        }
        diagnostic("invalid DDC reply: %02x %02x %02x %02x %02x\n", reply[0], reply[1], reply[2],reply[3],reply[4]);
        usleep(DDC_WAIT_US);
    }
    return false;
}

int sd_probe(uint32_t id, bool allow_ddc) {
    @autoreleasepool {
        if (!online(id)) { diagnostic("display offline\n"); return 1; }
        NativeBrightness native = native_api();
        float brightness = 0;
        if (native_read(native, id, &brightness)) {
            printf("%u\n", (unsigned)lroundf(brightness * 100));
            return 0;
        }
        if (!allow_ddc) return 1;
        // Never try DDC against Apple's embedded panel or a powered-off screen.
        if (CGDisplayIsBuiltin(id) || !display_awake(id)) {
            diagnostic("native control unavailable, or display inactive/asleep\n");
            return 1;
        }
        SDIdentity hardware = identity(id);
        int lock = ddc_lock(hardware);
        if (lock < 0) { diagnostic("DDC lock busy or unavailable\n"); return 1; }
        DDCTransport transport = ddc_api();
        CFTypeRef service = matched_service(transport, id);
        SDVCP value = {0};
        bool valid = service && get_ddc(transport, service, &value);
        if (service) CFRelease(service);
        close(lock);
        if (!valid) return 1;
        printf("%u\n", sd_percent(value));
        return 0;
    }
}

int sd_set_native(uint32_t id, unsigned percent) {
    @autoreleasepool {
        if (!display_awake(id)) {
            fputs("Display is inactive or asleep; no change made\n", stderr);
            return 1;
        }
        NativeBrightness native = native_api();
        float brightness;
        if (!native_read(native, id, &brightness)) {
            fputs("Native brightness control unavailable\n", stderr);
            return 1;
        }
        if (native.set(id, (float)percent / 100.0f) != 0) {
            fputs("DisplayServices rejected brightness change\n", stderr);
            return 1;
        }
        return 0;
    }
}

int sd_set(uint32_t id, unsigned percent, bool verify) {
    @autoreleasepool {
        if (!online(id)) {
            fputs("Display is not connected; refresh the list\n", stderr);
            return 1;
        }
        if (!display_awake(id)) {
            fputs("Display is inactive or asleep; no change made\n", stderr);
            return 1;
        }
        NativeBrightness native = native_api();
        float brightness;
        if (native_read(native, id, &brightness)) {
            if (native.set(id, (float)percent / 100.0f) != 0) {
                fputs("DisplayServices rejected brightness change\n", stderr);
                return 1;
            }
            return 0;
        }
        if (CGDisplayIsBuiltin(id)) {
            fputs("Built-in brightness control unavailable\n", stderr);
            return 1;
        }
        SDIdentity hardware = identity(id);
        int lock = ddc_lock(hardware);
        if (lock < 0) {
            fputs("DDC channel busy or lock unavailable\n", stderr);
            return 1;
        }
        DDCTransport transport = ddc_api();
        CFTypeRef service = matched_service(transport, id);
        SDVCP value = {0};
        int status = 1;
        if (!service || !get_ddc(transport, service, &value)) {
            fputs("No unambiguous readable DDC brightness channel; no change made\n", stderr);
        } else {
            // Scale against the monitor's own maximum, which may not be 100.
            uint16_t desired = sd_scaled(percent, value.maximum);
            if (!online(id) || !sd_identity_matches(hardware, identity(id))) {
                fputs("Display identity changed during request; no write sent\n", stderr);
            } else if (desired == value.current) status = 0;
            else {
                // Some panels acknowledge but ignore a single Set VCP. Repeat
                // the same absolute value, then allow the backlight to settle.
                uint8_t packet[6];
                sd_ddc_set_packet(packet,desired);
                unsigned sent=0;
                for (;sent<SD_SET_REPETITIONS;sent++) {
                    usleep(DDC_SET_WAIT_US);
                    if (!display_awake(id) ||
                        !sd_identity_matches(hardware,identity(id))) break;
                    if (transport.write(service, DDC_ADDRESS, DDC_REGISTER, packet, sizeof packet) != kIOReturnSuccess) break;
                }
                // Interactive writes are verified once by the per-screen
                // scheduler after the last drag update.
                if (!verify) { CFRelease(service); close(lock); return sent ? 0 : 1; }
                SDVCP after={0};
                usleep(160000);
                if (sent && get_ddc(transport,service,&after) &&
                    after.maximum==value.maximum && after.current==desired) status=0;
                if (status) fputs("DDC write unconfirmed; refresh\n",stderr);
            }
        }
        if (service) CFRelease(service);
        close(lock);
        return status;
    }
}

void sd_ddc_close(SDDDCSession *session) {
    if (!session) return;
    if (session->service) {
        CFRelease((CFTypeRef)session->service);
        session->service = NULL;
    }
    if (session->lock_fd >= 0) {
        close(session->lock_fd);
        session->lock_fd = -1;
    }
    session->id = 0;
    session->maximum = 0;
    session->has_written = false;
}

bool sd_ddc_open(SDDDCSession *session, uint32_t id, unsigned *out_percent) {
    if (!session) return false;
    @autoreleasepool {
        sd_ddc_close(session);
        if (CGDisplayIsBuiltin(id) || !display_awake(id))
            return false;
        SDIdentity hardware = identity(id);
        int lock = ddc_lock(hardware);
        if (lock < 0) return false;
        DDCTransport transport = ddc_api();
        CFTypeRef service = matched_service(transport, id);
        SDVCP value = {0};
        if (!service || !get_ddc(transport, service, &value)) {
            if (service) CFRelease(service);
            close(lock);
            return false;
        }
        session->id = id;
        session->hardware = hardware;
        session->lock_fd = lock;
        session->service = (void *)service;
        session->maximum = value.maximum;
        session->last_written = value.current;
        session->has_written = true;
        session->last_i2c_ms = ddc_now_ms();
        if (out_percent) *out_percent = sd_percent(value);
        sd_logf("ddc", "open id=%u val=%u/%u", id, value.current, value.maximum);
        return true;
    }
}

int sd_ddc_drag(SDDDCSession *session, unsigned percent) {
    if (!session || !session->service || !session->maximum) return 1;
    @autoreleasepool {
        if (!display_awake(session->id) ||
            !sd_identity_matches(session->hardware, identity(session->id))) {
            sd_ddc_close(session);
            fputs("Display identity changed during drag; no write sent\n", stderr);
            return 1;
        }
        uint16_t desired = sd_scaled(percent, session->maximum);
        if (session->has_written && desired == session->last_written) return 0;
        uint64_t elapsed = ddc_now_ms() - session->last_i2c_ms;
        if (elapsed < DDC_DRAG_PACING_MS) usleep((useconds_t)((DDC_DRAG_PACING_MS - elapsed) * 1000u));
        DDCTransport transport = ddc_api();
        uint8_t packet[6];
        sd_ddc_set_packet(packet, desired);
        // Repeat the same absolute Set VCP (matching sd_set) because panels
        // such as ZQE-CBA may acknowledge yet ignore a single write, while
        // sd_ddc_probe stays strictly read-only.
        for (unsigned sent = 0; sent < SD_SET_REPETITIONS; sent++) {
            if (sent > 0) {
                usleep(DDC_SET_WAIT_US);
                if (!display_awake(session->id) ||
                    !sd_identity_matches(session->hardware, identity(session->id))) {
                    sd_ddc_close(session);
                    fputs("Display identity changed during drag; write stopped\n", stderr);
                    return 1;
                }
            }
            IOReturn rc = transport.write((CFTypeRef)session->service, DDC_ADDRESS, DDC_REGISTER, packet, sizeof packet);
            session->last_i2c_ms = ddc_now_ms();
            if (rc != kIOReturnSuccess) {
                sd_ddc_close(session);
                fputs("DDC drag write failed\n", stderr);
                return 1;
            }
        }
        session->last_written = desired;
        session->has_written = true;
        return 0;
    }
}

int sd_ddc_probe(SDDDCSession *session, unsigned *out_percent) {
    if (!session || !session->service || !out_percent) return 1;
    @autoreleasepool {
        if (!display_awake(session->id) ||
            !sd_identity_matches(session->hardware, identity(session->id))) {
            sd_ddc_close(session);
            return 1;
        }
        uint64_t elapsed = ddc_now_ms() - session->last_i2c_ms;
        if (elapsed < 50u) usleep((useconds_t)((50u - elapsed) * 1000u));
        DDCTransport transport = ddc_api();
        SDVCP value = {0};
        if (!get_ddc(transport, (CFTypeRef)session->service, &value)) {
            sd_ddc_close(session);
            return 1;
        }
        // A probe is read-only. Another controller or the monitor OSD can
        // change brightness while this session is warm. Trust the readback.
        session->maximum = value.maximum;
        session->last_written = value.current;
        session->has_written = true;
        session->last_i2c_ms = ddc_now_ms();
        *out_percent = sd_percent(value);
        return 0;
    }
}
