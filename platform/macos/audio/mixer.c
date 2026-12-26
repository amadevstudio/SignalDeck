#include "identity.h"
#include "mixer.h"
#include "../log.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <sys/proc_info.h>
#include <mach-o/dyld.h>
#include <libproc.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>

#define MAX_WORKERS 16
static volatile sig_atomic_t stopping;
static void stop_signal(int sig) { (void)sig; stopping=1; }
static bool identity(pid_t pid, struct proc_bsdinfo *p) {
    return pid>1 && proc_pidinfo(pid,PROC_PIDTBSDINFO,0,p,sizeof(*p))==sizeof(*p) && p->pbi_uid==getuid();
}
bool sd_mixer_same_user(pid_t pid) { struct proc_bsdinfo p; return identity(pid,&p); }
static bool unchanged(pid_t pid, const struct proc_bsdinfo *p) {
    struct proc_bsdinfo q; return identity(pid,&q) && p->pbi_start_tvsec==q.pbi_start_tvsec && p->pbi_start_tvusec==q.pbi_start_tvusec;
}
static bool path_for(pid_t owner, struct sockaddr_un *a) {
    // macOS per-user temp directory (not untrusted environment).
    char dir[PATH_MAX]; size_t n=confstr(_CS_DARWIN_USER_TEMP_DIR,dir,sizeof(dir));
    struct stat s;
    if (!n || n>sizeof(dir) || stat(dir,&s) || !S_ISDIR(s.st_mode) || s.st_uid!=getuid() || (s.st_mode&0022)) return false;
    memset(a,0,sizeof(*a)); a->sun_family=AF_UNIX;
    int written=snprintf(a->sun_path,sizeof(a->sun_path),"%ssd-mix-%d.sock",dir,owner);
    if (written<0 || (size_t)written>=sizeof(a->sun_path)) return false;
    a->sun_len=sizeof(*a); return true;
}
static bool peer_same_user(int fd) { uid_t uid; gid_t gid; return getpeereid(fd,&uid,&gid)==0 && uid==getuid(); }
static void socket_timeouts(int fd) {
    struct timeval t={.tv_sec=0,.tv_usec=300000};
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&t,sizeof(t));
    setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&t,sizeof(t));
    int one=1; setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one));
    fcntl(fd,F_SETFD,FD_CLOEXEC);
}
static int conn(pid_t owner) {
    struct sockaddr_un a; if (!path_for(owner,&a)) return -1;
    int fd=socket(AF_UNIX,SOCK_STREAM,0); if(fd<0) return -1;
    socket_timeouts(fd);
    if(connect(fd,(struct sockaddr*)&a,sizeof(a)) || !peer_same_user(fd)) { close(fd); return -1; }
    return fd;
}
static bool request(int fd,const char *cmd,char *out,size_t cap) {
    if(write(fd,cmd,strlen(cmd))!=(ssize_t)strlen(cmd)) return false;
    shutdown(fd,SHUT_WR);
    size_t off=0; ssize_t n;
    while(off+1<cap && (n=read(fd,out+off,cap-off-1))>0) off+=(size_t)n;
    out[off]=0; return off>0;
}
static bool executable(char *path, uint32_t cap) { return _NSGetExecutablePath(path,&cap)==0; }
static int start_controller(pid_t owner) {
    char path[PATH_MAX],arg[32]; if(!executable(path,sizeof(path))) return -1;
    snprintf(arg,sizeof(arg),"%d",owner);
    pid_t pid=fork(); if(pid<0) return -1;
    if(pid==0) {
        if(setsid()<0) _exit(1);
        int null=open("/dev/null",O_RDWR); if(null<0) _exit(1);
        for(int i=0;i<3;i++) if(dup2(null,i)<0) _exit(1);
        if(null>2)close(null);
        execl(path,path,"mixer-serve",arg,(char*)NULL); _exit(127);
    }
    return 0;
}
int sd_mixer_set(pid_t owner,pid_t target,unsigned gain) {
    if(!sd_mixer_same_user(owner)||!sd_mixer_same_user(target)||!sd_allowed(target,owner)||gain>100) return 1;
    int fd=conn(owner);
    if(fd<0 && gain==100) { puts("restored"); return 0; }
    if(fd<0) {
        if(start_controller(owner)<0) return 1;
        for(int i=0;i<180 && fd<0;i++) { usleep(5000); fd=conn(owner); }
    }
    if(fd<0) { fputs("Mixer controller unavailable\n",stderr); return 1; }
    char cmd[64],result[128]; snprintf(cmd,sizeof(cmd),"set %d %u\n",target,gain);
    bool ok=request(fd,cmd,result,sizeof(result));close(fd);
    if(!ok||strncmp(result,"error",5)==0) { fputs(ok?result:"Mixer response timed out\n",stderr); return 1; }
    fputs(result,stdout);return 0;
}
int sd_mixer_stop(pid_t owner) {
    if(!sd_mixer_same_user(owner)) return 1;
    int fd=conn(owner); if(fd<0) return 0;
    char result[128]; bool ok=request(fd,"stop\n",result,sizeof(result));close(fd);return ok?0:1;
}
int sd_mixer_gain(pid_t owner,pid_t target) {
    int fd=conn(owner); if(fd<0)return -2;
    char cmd[48],out[32];snprintf(cmd,sizeof(cmd),"gain %d\n",target);
    bool ok=request(fd,cmd,out,sizeof(out));close(fd);
    int g; char tail; return ok && sscanf(out,"%d %c",&g,&tail)==1 && g>=-1 && g<=100 ? g : -1;
}
typedef struct {pid_t target, child; struct proc_bsdinfo identity; int input, output, gain; bool closing; time_t deadline; char line[256];size_t used; char error[128];} Worker;
static void close_worker(Worker *w) {
    if(w->input>=0)close(w->input);w->input=-1;w->closing=true;w->gain=-1;w->deadline=time(NULL)+5;
}
static void discard_worker(Worker *w) {
    if(w->input>=0)close(w->input); if(w->output>=0)close(w->output);
    memset(w,0,sizeof(*w));w->input=w->output=-1;
}
static bool new_worker(Worker *w,pid_t target,unsigned gain) {
    char path[PATH_MAX],pidarg[32],gainarg[32]; struct proc_bsdinfo p;
    if(!identity(target,&p)||!executable(path,sizeof(path)))return false;
    char *slash=strrchr(path,'/'); if(!slash || (size_t)(slash-path)+strlen("/sd-audio-tap")>=sizeof(path))return false;
    strcpy(slash+1,"sd-audio-tap"); snprintf(pidarg,sizeof(pidarg),"%d",target);snprintf(gainarg,sizeof(gainarg),"%u",gain);
    int in[2],out[2];if(pipe(in))return false;if(pipe(out)){close(in[0]);close(in[1]);return false;}
    for(int i=0;i<2;i++){fcntl(in[i],F_SETFD,FD_CLOEXEC);fcntl(out[i],F_SETFD,FD_CLOEXEC);}
    pid_t child=fork();
    if(child==0) {
        if(dup2(in[0],0)<0||dup2(out[1],1)<0||dup2(out[1],2)<0)_exit(1);
        close(in[0]);close(in[1]);close(out[0]);close(out[1]);
        execl(path,path,"--experimental",pidarg,gainarg,(char*)NULL);_exit(127);
    }
    close(in[0]);close(out[1]);
    if(child<0){close(in[1]);close(out[0]);return false;}
    fcntl(in[1],F_SETFL,O_NONBLOCK);fcntl(out[0],F_SETFL,O_NONBLOCK);
    *w=(Worker){.target=target,.child=child,.identity=p,.input=in[1],.output=out[0],.gain=-1,.deadline=time(NULL)+65};
    sd_logf("mixer", "spawn tap pid=%d target=%d gain=%u", (int)child, (int)target, gain);
    return true;
}
static void update_worker(Worker *w) {
    if(!w->child)return;
    char bytes[256];ssize_t n;
    while((n=read(w->output,bytes,sizeof(bytes)))>0)for(ssize_t i=0;i<n;i++) {
        if(bytes[i]=='\n') {
            w->line[w->used]=0;int gain;char extra;
            if(!w->closing&&sscanf(w->line,"gain %d %c",&gain,&extra)==1&&gain>=0&&gain<100) {w->gain=gain;w->error[0]=0;}
            else if(!w->closing && w->used){snprintf(w->error,sizeof(w->error),"%.127s",w->line);}
            w->used=0;
        }else if(w->used<sizeof(w->line)-1)w->line[w->used++]=bytes[i];
    }
    int status=0;
    if(waitpid(w->child,&status,WNOHANG)==w->child){
        pid_t target=w->target; char error[128];
        bool failed=!w->closing && (!WIFEXITED(status)||WEXITSTATUS(status)!=0);
        snprintf(error,sizeof(error),"%.127s",w->error[0]?w->error:"Relay exited before completion");
        discard_worker(w);
        if(failed){w->target=target;snprintf(w->error,sizeof(w->error),"%s",error);w->gain=100;}
        return;
    }
    if(!w->closing && (!unchanged(w->target,&w->identity)||(w->gain<0&&time(NULL)>w->deadline)))close_worker(w);
    if(w->closing&&time(NULL)>w->deadline)kill(w->child,SIGKILL);
}
static void handle(int fd,Worker *workers,pid_t owner) {
    char cmd[128]="",reply[128]="error invalid command\n";size_t off=0;ssize_t n;
    while(off+1<sizeof(cmd)&&(n=read(fd,cmd+off,sizeof(cmd)-off-1))>0){off+=(size_t)n;if(memchr(cmd,'\n',off))break;}
    cmd[off]=0;int pid;unsigned gain;char extra;Worker *w=NULL,*empty=NULL;
    for(int i=0;i<MAX_WORKERS;i++)if(!workers[i].child&&!empty)empty=&workers[i];
    if(!strcmp(cmd,"stop\n")){stopping=1;strcpy(reply,"stopping\n");}
    else if(sscanf(cmd,"status %d %c",&pid,&extra)==1&&pid>1){
        for(int i=0;i<MAX_WORKERS;i++)if(workers[i].target==pid)w=&workers[i];
        if(w&&w->error[0]&&!w->child)snprintf(reply,sizeof(reply),"error %.120s\n",w->error);
        else snprintf(reply,sizeof(reply),"%s\n",!w?"native":w->closing?"restoring":w->gain<0?"pending":"active");
    }
    else if(sscanf(cmd,"gain %d %c",&pid,&extra)==1&&pid>1){
        for(int i=0;i<MAX_WORKERS;i++)if(workers[i].target==pid)w=&workers[i];
        snprintf(reply,sizeof(reply),"%d\n",w?w->gain:100);
    }else if(sscanf(cmd,"set %d %u %c",&pid,&gain,&extra)==2&&pid>1&&gain<=100&&sd_allowed(pid,owner)&&sd_mixer_same_user(pid)){
        for(int i=0;i<MAX_WORKERS;i++)if(workers[i].target==pid)w=&workers[i];
        if(gain==100){if(w&&w->child&&!w->closing)close_worker(w);strcpy(reply,w&&w->child?"pending\n":"restored\n");if(w&&!w->child)discard_worker(w);}
        else if(w&&w->child&&w->closing)strcpy(reply,"error previous relay restoring\n");
        else if(w&&w->child&&!unchanged(pid,&w->identity))strcpy(reply,"error stale process\n");
        else if(w&&w->child&&w->gain==(int)gain){strcpy(reply,"active\n");}
        else if(w&&w->child){char line[16];int len=snprintf(line,sizeof(line),"%u\n",gain);if(write(w->input,line,(size_t)len)==len){w->gain=-1;w->deadline=time(NULL)+65;strcpy(reply,"pending\n");}else strcpy(reply,"error relay disconnected\n");}
        else if((w||empty)&&new_worker(w?w:empty,pid,gain))strcpy(reply,"starting\n");
        else strcpy(reply,"error cannot start relay\n");
    }
    (void)write(fd,reply,strlen(reply));
}
int sd_mixer_serve(pid_t owner) {
    struct proc_bsdinfo parent;struct sockaddr_un a;
    if(!identity(owner,&parent)||!path_for(owner,&a))return 1;
    // Serialize creation and stale socket replacement with an owner-only file.
    char lockpath[sizeof(a.sun_path)+8];snprintf(lockpath,sizeof(lockpath),"%s.lock",a.sun_path);
    int lock=open(lockpath,O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);struct stat st;
    if(lock<0)return 1;if(fstat(lock,&st)||!S_ISREG(st.st_mode)||st.st_uid!=getuid()||st.st_nlink!=1||(st.st_mode&0077)||flock(lock,LOCK_EX|LOCK_NB)){close(lock);return 1;}
    if(lstat(a.sun_path,&st)==0){if(!S_ISSOCK(st.st_mode)||st.st_uid!=getuid()){close(lock);return 1;}unlink(a.sun_path);}
    int fd=socket(AF_UNIX,SOCK_STREAM,0);if(fd<0){close(lock);return 1;}
    fcntl(fd,F_SETFD,FD_CLOEXEC);umask(0077);
    if(bind(fd,(struct sockaddr*)&a,sizeof(a))||listen(fd,8)){close(fd);close(lock);return 1;}
    signal(SIGTERM,stop_signal);signal(SIGINT,stop_signal);signal(SIGPIPE,SIG_IGN);
    Worker workers[MAX_WORKERS]={0};for(int i=0;i<MAX_WORKERS;i++)workers[i].input=workers[i].output=-1;
    time_t idle_since=0;
    while(!stopping&&unchanged(owner,&parent)){
        struct pollfd fds[MAX_WORKERS+1];
        nfds_t nfds=0;
        fds[nfds++]=(struct pollfd){.fd=fd,.events=POLLIN};
        bool any_active=false, any_closing=false, any_error=false;
        for(int i=0;i<MAX_WORKERS;i++){
            update_worker(&workers[i]);
            if(workers[i].child){
                any_active=true;
                if(workers[i].closing)any_closing=true;
                if(workers[i].output>=0)fds[nfds++]=(struct pollfd){.fd=workers[i].output,.events=POLLIN};
            }else if(workers[i].error[0]){
                any_error=true;
            }
        }
        if(!any_active && !any_error){
            time_t now=time(NULL);
            if(!idle_since)idle_since=now;
            else if(now-idle_since>=30)break;
        }else{
            idle_since=0;
        }
        int timeout=any_closing?100:(any_active?250:500);
        if(poll(fds,nfds,timeout)>0 && (fds[0].revents & POLLIN)){
            int client=accept(fd,NULL,NULL);
            if(client>=0){socket_timeouts(client);if(peer_same_user(client))handle(client,workers,owner);close(client);}
        }
    }
    close(fd);unlink(a.sun_path);
    for(int i=0;i<MAX_WORKERS;i++)if(workers[i].child)close_worker(&workers[i]);
    for(int tick=0;tick<60;tick++){bool any=false;for(int i=0;i<MAX_WORKERS;i++){update_worker(&workers[i]);any|=workers[i].child!=0;}if(!any)break;usleep(100000);}
    for(int i=0;i<MAX_WORKERS;i++)if(workers[i].child){kill(workers[i].child,SIGKILL);waitpid(workers[i].child,NULL,0);discard_worker(&workers[i]);}
    close(lock);return 0;
}

bool sd_mixer_status_text(pid_t owner,pid_t target,char *out,size_t cap) {
    if(!out||cap<2)return false;
    int fd=conn(owner);if(fd<0){snprintf(out,cap,"native");return true;}
    char cmd[64];snprintf(cmd,sizeof(cmd),"status %d\n",target);
    bool ok=request(fd,cmd,out,cap);close(fd);
    if(ok)out[strcspn(out,"\r\n\t")]=0;
    return ok;
}
int sd_mixer_status(pid_t owner,pid_t target) {
    char out[128];if(!sd_mixer_status_text(owner,target,out,sizeof(out)))return 1;
    puts(out);return 0;
}
