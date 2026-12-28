// The transport is synthetic. No external display is opened.
#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <assert.h>
#include <string.h>
static int writes;
static IOReturn put(CFTypeRef s,uint32_t a,uint32_t b,void *buf,uint32_t len) {
    if (len==6) writes++;
    return 0;
}
static IOReturn get(CFTypeRef s,uint32_t a,uint32_t b,void *buf,uint32_t len) {
    const uint8_t reply[11]={0x6e,0x88,2,0,0x10,0,0,100,0,50,0xf2};
    assert(len==sizeof reply); memcpy(buf,reply,len); return 0;
}
static void *symbol(void *lib,const char *name) {
    if (!strcmp(name,"IOAVServiceReadI2C")) return get;
    if (!strcmp(name,"IOAVServiceWriteI2C")) return put;
    return NULL;
}
#define dlsym symbol
#define CGGetOnlineDisplayList(cap,ids,count) (*(count)=1,(ids)[0]=4,kCGErrorSuccess)
#define CGDisplayIsAsleep(id) false
#define CGDisplayIsActive(id) true
#define CGDisplayVendorNumber(id) 1
#define CGDisplayModelNumber(id) 2
#define CGDisplaySerialNumber(id) 3
#import "driver.m"
int main(void) {
    SDDDCSession s={.id=4,.hardware={1,2,3},.service=(void *)CFSTR("fixture"),.lock_fd=-1,.maximum=100,.last_written=80,.has_written=true};
    unsigned value=0;
    assert(sd_ddc_probe(&s,&value)==0 && value==50);
    assert(writes==0); // External brightness changes must survive a read.
    assert(sd_ddc_drag(&s,51)==0 && writes==SD_SET_REPETITIONS);
    assert(sd_ddc_probe(&s,&value)==0 && value==50 && writes==SD_SET_REPETITIONS);
    puts("DDC drag repeats Set VCP and readback stays read-only");
}
