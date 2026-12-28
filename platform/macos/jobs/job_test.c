#include "job.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>
#include <errno.h>
#include <signal.h>
#include <stdlib.h>
static int start(unsigned slot,const char *path,const char *op,unsigned long long id,int percent){
    return sd_job_start(slot,(const uint8_t *)path,strlen(path),(const uint8_t *)op,strlen(op),id,percent);
}
static int finish(unsigned slot,char *out){
    for(int i=0;i<800;i++){int r=sd_job_poll(slot,(uint8_t*)out,65536);if(r!=0)return r;usleep(10000);}
    assert(!"worker exceeded test deadline");return -1;
}
// Do not reap the child from the test, because it would steal ownership
// from the production supervisor. A zombie still answers kill(pid, 0).
static void assert_gone(pid_t pid) {
    assert(pid > 0);
    for(int i=0;i<500;i++) {
        if(kill(pid,0)<0 && errno==ESRCH) return;
        usleep(10000);
    }
    assert(!"detached child remained live or zombie");
}
static pid_t warm_pid(const char *path, char *out) {
    assert(start(1,path,"list",0,0)==0);
    assert(finish(1,out)==1);
    pid_t pid=(pid_t)strtol(out,NULL,10);
    assert(pid>0);
    return pid;
}
int main(int argc,char **argv){
    assert(argc==9);
    char out[65536];
    assert(start(5,argv[3],"_drag",4,49)==0);
    assert(start(6,argv[1],"_probe",2,0)==0);
    assert(finish(6,out)==1 && !strcmp(out,"_probe 2\n"));
    sd_job_cancel(5); assert(finish(5,out)==-1);
    assert(start(0,argv[1],"bogus",0,0)==-1);
    assert(start(0,argv[1],"select",12,0)==-1);
    assert(start(1,argv[1],"set",12,101)==-1);
    assert(start(1,argv[1],"set",0,30)==-1);
    assert(start(2,argv[1],"list",0,0)==-1);
    assert(start(3,argv[1],"xdr-run",3,10)==-1);
    assert(start(4,argv[1],"xdr-run",3,61)==-1);
    assert(start(4,argv[1],"xdr-run",3,30)==0);
    assert(finish(4,out)==1 && strstr(out,"xdr-run 3 30 "));
    assert(start(2,argv[1],"app-set",0,30)==-1);
    assert(start(2,argv[1],"app-set",42,20)==0);
    assert(finish(2,out)==1 && strstr(out," 42 20\n"));
    assert(start(2,argv[1],"apps",0,0)==0);
    assert(finish(2,out)==1 && !strncmp(out,"apps ",5));
    assert(start(3,argv[1],"xdr-list",0,0)==0);
    assert(finish(3,out)==1 && !strcmp(out,"xdr-list\n"));
    
    assert(start(0,argv[1],"list",0,0)==0);
    assert(start(0,argv[1],"list",0,0)==-1);
    assert(start(1,argv[1],"set",42,22)==0);
    assert(finish(0,out)==1 && !strcmp(out,"list\n"));
    assert(finish(1,out)==1 && !strcmp(out,"set 42 22\n"));
    assert(start(0,argv[2],"list",0,0)==0);
    assert(finish(0,out)==-1 && strstr(out,"device failure"));
    assert(start(1,argv[3],"list",0,0)==0);
    // The other module remains usable while a hung driver occupies slot 1.
    assert(start(0,argv[1],"list",0,0)==0);
    assert(finish(0,out)==1);
    sd_job_cancel(1);
    assert(finish(1,out)==-1 && strstr(out,"cancelled"));
    assert(start(0,argv[3],"list",0,0)==0);
    assert(finish(0,out)==-1 && strstr(out,"timed out"));
    assert(sd_job_poll(0,(uint8_t*)out,sizeof out)==-2);
    // A completed worker should not fail merely because UI tracking delayed polling.
    assert(start(0,argv[1],"list",0,0)==0);
    sleep(7);
    assert(finish(0,out)==1 && !strcmp(out,"list\n"));
    assert(start(4,argv[4],"xdr-run",3,15)==0);
    int32_t need=0;
    for(int i=0;i<400 && need==0;i++){need=sd_job_step(4);if(need==0)usleep(10000);}
    assert(need==(int32_t)sizeof("ready"));
    assert(sd_job_poll(4,(uint8_t*)out,(size_t)need)==2 && !strcmp(out,"ready"));
    assert(sd_job_step(4)==0);
    assert(sd_job_poll(4,(uint8_t*)out,sizeof out)==0);
    sd_job_cancel(4);
    assert(finish(4,out)==-1 && strstr(out,"cancelled"));
    assert(sd_job_step(4)==-2);
    assert(start(0,argv[1],"list",0,0)==0);
    need=0;
    for(int i=0;i<400 && need==0;i++){need=sd_job_step(0);if(need==0)usleep(10000);}
    assert(need==(int32_t)sizeof("list\n"));
    assert(sd_job_poll(0,(uint8_t*)out,(size_t)need)==1 && !strcmp(out,"list\n"));
    assert(sd_job_step(0)==-2);
    // Persistent watch slot (69) delivers repeated "changed" notifications.
    assert(start(69,argv[5],"watch",0,0)==0);
    assert(finish(69,out)==2 && !strcmp(out,"changed"));
    assert(finish(69,out)==2 && !strcmp(out,"changed"));
    sd_job_cancel(69);
    assert(finish(69,out)==-1 && strstr(out,"cancelled"));
    // A warm helper is reused normally, while a path mismatch terminates
    // and reaps the previous helper rather than silently abandoning it.
    pid_t a=warm_pid(argv[6],out);
    assert(warm_pid(argv[6],out)==a);
    pid_t b=warm_pid(argv[7],out);
    assert(b!=a);
    assert_gone(a);
    // Warm cancellation is immediately consumable, even before the helper
    // actually exits. Repeated start/cancel must not accumulate zombies.
    for(int i=0;i<20;i++) {
        pid_t pid=warm_pid(argv[7],out);
        assert(start(1,argv[7],"list",0,0)==0);
        sd_job_cancel(1);
        assert(finish(1,out)==-1);
        assert_gone(pid);
    }
    // A helper that exits immediately after the response must be reaped
    // during reuse (not killed as a stale PID).
    pid_t quick=warm_pid(argv[8],out);
    // No additional UI requests, polling or main-queue runloop while idle.
    // The independently exited warm helper must already be reaped.
    assert_gone(quick);
    // Now exit while the request is still busy: the child is reaped before
    // we consume the reply, but its final buffered frame must survive.
    assert(start(1,argv[8],"list",0,0)==0);
    usleep(200000);
    assert(finish(1,out)==1);
    pid_t quick2=(pid_t)strtol(out,NULL,10);
    assert(quick2!=quick);
    assert_gone(quick2);
    // Shutdown of completed/busy warm workers transfers reaping exactly once.
    pid_t last=warm_pid(argv[6],out);
    assert(start(1,argv[6],"list",0,0)==0);
    sd_job_shutdown();
    assert_gone(last);
    puts("job supervisor regression checks passed");
}
