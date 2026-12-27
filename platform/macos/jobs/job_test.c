#include "job.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>
static int start(unsigned slot,const char *path,const char *op,unsigned long long id,int percent){
    return sd_job_start(slot,(const uint8_t *)path,strlen(path),(const uint8_t *)op,strlen(op),id,percent);
}
static int finish(unsigned slot,char *out){
    for(int i=0;i<800;i++){int r=sd_job_poll(slot,(uint8_t*)out,65536);if(r!=0)return r;usleep(10000);}
    assert(!"worker exceeded test deadline");return -1;
}
int main(int argc,char **argv){
    assert(argc==6);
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
    sd_job_shutdown();
    puts("job supervisor regression checks passed");
}
