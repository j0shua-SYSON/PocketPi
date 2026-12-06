#include "Guest.h"
#include <arpa/inet.h>
#include <TargetConditionals.h>
#include <netdb.h>
#include <resolv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "kernel/calls.h"
#include "kernel/init.h"
#include "fs/devices.h"
#include "fs/path.h"
#include "fs/real.h"
#include "tools/fakefs.h"

extern int do_wait(int, pid_t_, struct siginfo_ *, struct rusage_ *, int);
extern const char *uname_hostname_override;
static struct task *init_task;

int pp_import(const char *archive, const char *destination, char *message, int size) {
    struct fakefsify_error error = {0};
    if (fakefs_import(archive, destination, &error, (struct progress){0})) return 0;
    snprintf(message, size, "%s", error.message ? error.message : "Guest installation failed");
    free(error.message);
    return -1;
}

static void configure_dns(void) {
    struct __res_state resolver = {0};
    if (res_ninit(&resolver) != 0) return;
    union res_sockaddr_union servers[NI_MAXSERV];
    int count = res_getservers(&resolver, servers, NI_MAXSERV);
    struct fd *file = generic_open("/etc/resolv.conf", O_WRONLY_ | O_CREAT_ | O_TRUNC_, 0644);
    if (!IS_ERR(file)) {
        for (int i = 0; i < count; i++) {
            char host[NI_MAXHOST], line[NI_MAXHOST + 16];
            struct sockaddr *addr = (struct sockaddr *)&servers[i];
            if (getnameinfo(addr, addr->sa_len, host, sizeof(host), NULL, 0, NI_NUMERICHOST) == 0) {
                int n = snprintf(line, sizeof(line), "nameserver %s\n", host);
                file->ops->write(file, line, n);
            }
        }
        fd_close(file);
    }
    res_ndestroy(&resolver);
}

int pp_boot(const char *root, const char *workspace, const char *state, const char *tools, const char *modules) {
    // The Linux UTS field is 65 bytes. Darwin host names can be longer.
    uname_hostname_override = "pocketpi";
    int err = mount_root(&fakefs, root);
    if (!err) err = become_first_process();
    if (!err) err = do_mount(&procfs, "proc", "/proc", "", 0);
    if (!err) {
        generic_mkdirat(AT_PWD, "/dev/shm", 01777);
        const char *nodes[] = {"/dev/null", "/dev/zero", "/dev/random", "/dev/urandom"};
        int minors[] = {3, 5, 8, 9};
        for (size_t i=0; i<4; i++) generic_mknodat(AT_PWD, nodes[i], S_IFCHR | 0666, dev_make(MEM_MAJOR, minors[i]));
        const char *points[] = {"/workspace","/state"};
        const char *sources[] = {workspace,state};
        for (size_t i=0; i<2 && !err; i++) {
            generic_mkdirat(AT_PWD, points[i], 0755);
            err = do_mount(&realfs, sources[i], points[i], "", 0);
        }
        // Update bundled native tool adapters on each app launch while preserving the installed guest.
        if (!err && modules[0]) err = do_mount(&realfs, modules, "/opt/pi/node_modules", "", MS_READONLY_);
        if (!err) err = do_mount(&realfs, tools, "/opt/pi/browser", "", MS_READONLY_);
    }
    if (!err) { configure_dns(); init_task = current; }
    current = NULL;
    return err;
}

int pp_folder(const char *source, const char *point) {
    if (!init_task || strncmp(point, "/mnt/", 5) || !point[5] || strchr(point + 5, '/') ||
            !strcmp(point + 5, ".") || !strcmp(point + 5, "..")) return _EINVAL;
    current = init_task;
    int err = 0;
    if (source) {
        generic_mkdirat(AT_PWD, "/mnt", 0755);
        err = generic_mkdirat(AT_PWD, point, 0755);
        if (err == _EEXIST) err = 0;
    }
    if (!err) {
        lock(&mounts_lock);
        err = source ? do_mount(&realfs, source, point, "", 0) : do_umount(point);
        unlock(&mounts_lock);
    }
    if (!source && !err) generic_rmdirat(AT_PWD, point);
    current = NULL;
    return err;
}

static int install_pipe(int source, int slot) {
    int copy = dup(source);
    if (copy < 0) return _EBADF;
    struct fd *fd = adhoc_fd_create(&realfs_fdops);
    if (!fd) { close(copy); return _ENOMEM; }
    fd->real_fd = copy;
    fd->stat.mode = S_IFIFO | 0600;
    fd->flags = slot == 0 ? O_RDONLY_ : O_WRONLY_;
    return f_install(fd, 0) == slot ? 0 : _EBADF;
}

enum launch_mode { AGENT, LOGIN, INSTALL_PACKAGE, REMOVE_PACKAGE };

static int start_process(int input, int output, int error, const char *cwd, enum launch_mode mode, const char *argument) {
    if (!init_task) return _EINVAL;
    current = init_task;
    int err = become_new_init_child();
    if (err < 0) { current = NULL; return err; }
    struct task *child = current;
    int pid = child->pid;
    const int descriptors[] = {input, output, error};
    for (int i=0; i<3 && !err; i++) err = install_pipe(descriptors[i], i);
    static const char argv[] = "sh\0-c\0cd \"$1\" && shift && exec /usr/local/bin/bun --preload /opt/pi/stdio.mjs "
        "/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js --mode rpc --offline "
        "-e /opt/pi/browser/pi.mjs --session-dir /state/sessions \"$@\"\0pocketpi\0";
    static const char env[] = "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\0HOME=/root\0"
        "PI_CODING_AGENT_DIR=/state\0PI_OFFLINE=1\0DO_NOT_TRACK=1\0TMPDIR=/tmp\0"
        "BUN_JSC_useJIT=0\0BUN_JSC_numberOfGCMarkers=1\0BUN_JSC_useConcurrentGC=0\0"
        "BUN_RUNTIME_TRANSPILER_CACHE_PATH=0\0";
    const char *arguments = argv;
#if DEBUG && TARGET_OS_SIMULATOR
    if (getenv("POCKETPI_TRACE_START")) {
        arguments = "sh\0-c\0cd \"$1\" && shift && exec /usr/local/bin/bun --preload /state/trace.mjs --preload /opt/pi/stdio.mjs "
            "/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js --mode rpc --offline "
            "-e /opt/pi/browser/pi.mjs --session-dir /state/sessions \"$@\" "
            "2>/state/guest-stderr.log\0pocketpi\0";
    }
#endif
    if (mode == LOGIN) arguments = "sh\0-c\0cd \"$1\" && exec /usr/local/bin/bun --preload /opt/pi/stdio.mjs /opt/pi/browser/login.mjs\0pocketpi\0";
    if (mode == INSTALL_PACKAGE || mode == REMOVE_PACKAGE) {
        arguments = "sh\0-c\0cd \"$1\" && shift && "
#if DEBUG && TARGET_OS_SIMULATOR
            "if [ -f /state/test-package-registry ]; then "
            "read -r NPM_CONFIG_REGISTRY < /state/test-package-registry; export NPM_CONFIG_REGISTRY; fi && "
#endif
            "exec /usr/local/bin/bun --preload /opt/pi/stdio.mjs "
            "/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js \"$@\"\0pocketpi\0";
    }
    size_t prefix = 0;
    for (int i = 0; i < 4; i++) prefix += strlen(arguments + prefix) + 1;
    char launch_args[4096];
    const char *tail[] = {cwd, argument[0] ? "--session" : "--continue", argument};
    int tail_count = mode == LOGIN ? 1 : (argument[0] ? 3 : 2);
    if (mode == INSTALL_PACKAGE || mode == REMOVE_PACKAGE) {
        tail[1] = mode == INSTALL_PACKAGE ? "install" : "remove";
        tail_count = 3;
    }
    memcpy(launch_args, arguments, prefix);
    size_t used = prefix;
    for (int i=0; i<tail_count && !err; i++) {
        size_t length = strlen(tail[i]) + 1;
        if (length >= sizeof(launch_args) - used) { err = _E2BIG; break; }
        memcpy(launch_args + used, tail[i], length);
        used += length;
    }
    launch_args[used] = 0;
    if (!err) err = do_execve("/bin/sh", 4 + tail_count, launch_args, env);
    if (!err) err = task_start(child);
    if (err < 0) task_discard_unstarted(child);
    current = NULL;
    return err < 0 ? err : pid;
}

int pp_start(int input, int output, int error, const char *cwd, int login, const char *session) {
    return start_process(input, output, error, cwd, login ? LOGIN : AGENT, session);
}

int pp_package(int input, int output, int install, const char *source) {
    return start_process(input, output, output, "/workspace", install ? INSTALL_PACKAGE : REMOVE_PACKAGE, source);
}

int pp_wait(int pid) {
    current = init_task;
    struct siginfo_ info = {0};
    int err;
    do { err = do_wait(1, pid, &info, NULL, 4); } while (err == _EINTR);
    current = NULL;
    return err < 0 ? err : info.child.status;
}
