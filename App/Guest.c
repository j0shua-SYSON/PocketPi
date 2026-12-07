#include "Guest.h"
#include <arpa/inet.h>
#include <TargetConditionals.h>
#include <netdb.h>
#include <resolv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <dispatch/dispatch.h>
#include <sys/socket.h>
#include <unistd.h>
#include "kernel/calls.h"
#include "kernel/init.h"
#include "fs/devices.h"
#include "fs/tty.h"
#include "fs/path.h"
#include "fs/real.h"
#include "tools/fakefs.h"

extern int do_wait(int, pid_t_, struct siginfo_ *, struct rusage_ *, int);
extern const char *uname_hostname_override;
static struct task *init_task;
static dispatch_source_t orphan_exits;
static void (*guest_activity_changed)(void);
static uint64_t launches[MAX_PID + 1];
static unsigned owners[MAX_PID + 1]; // protected by the guest's pids_lock

// Pi, the package manager and each terminal collect their own exit codes.
// PID 1 must still reap background jobs that outlive their original parents.
static void collect_orphans(void *context) {
    (void) context;
    current = init_task;
    for (;;) {
        pid_t_ pid = 0;
        lock(&pids_lock);
        struct task *child;
        list_for_each_entry(&init_task->children, child, siblings) {
            if (child->zombie && task_is_leader(child) && !owners[child->pid]) { pid = child->pid; break; }
        }
        unlock(&pids_lock);
        if (!pid) break;
        struct siginfo_ info = {0};
        if (do_wait(1, pid, &info, NULL, 4 | 1) < 0 || !info.child.pid) break;
    }
    current = NULL;
    if (guest_activity_changed) guest_activity_changed();
}
static void child_exited(struct task *task, int status) {
    (void)task; (void)status;
    dispatch_source_merge_data(orphan_exits, 1);
}
static void forget_child(int pid) {
    lock(&pids_lock);
    if (owners[pid]) owners[pid]--;
    unlock(&pids_lock);
    dispatch_source_merge_data(orphan_exits, 1);
}
static int start_owned_child(struct task *child) {
    int pid = child->pid;
    lock(&pids_lock);
    owners[pid]++;
    launches[pid]++;
    unlock(&pids_lock);
    int err = task_start(child);
    if (err) forget_child(pid);
    return err;
}

int pp_import(const char *archive, const char *destination, char *message, int size) {
    struct fakefsify_error error = {0};
    if (fakefs_import(archive, destination, &error, (struct progress){0})) return 0;
    snprintf(message, size, "%s", error.message ? error.message : "Guest installation failed");
    free(error.message);
    return -1;
}

int pp_export(const char *root, const char *archive, char *message, int size) {
    struct fakefsify_error error = {0};
    if (fakefs_export(root, archive, &error, (struct progress){0})) return 0;
    snprintf(message, size, "%s", error.message ? error.message : "Linux export failed");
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

void pp_refresh_dns(void) {
    if (!init_task) return;
    current = init_task;
    configure_dns();
    current = NULL;
}

int pp_boot(const char *root, const char *workspace, const char *state, const char *tools, const char *modules, void (*activity_changed)(void)) {
    // The Linux UTS field is 65 bytes. Darwin host names can be longer.
    uname_hostname_override = "pocketpi";
    int err = mount_root(&fakefs, root);
    if (!err) err = become_first_process();
    if (!err) err = do_mount(&procfs, "proc", "/proc", "", 0);
    if (!err) {
        generic_mkdirat(AT_PWD, "/dev/shm", 01777);
        generic_mkdirat(AT_PWD, "/dev/pts", 0755);
        generic_mknodat(AT_PWD, "/dev/tty", S_IFCHR | 0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_TTY_MINOR));
        generic_mknodat(AT_PWD, "/dev/ptmx", S_IFCHR | 0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_PTMX_MINOR));
        err = do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);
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
    if (!err) {
        configure_dns();
        init_task = current;
        dispatch_queue_t queue = dispatch_queue_create("PocketPi.Guest.Orphans", DISPATCH_QUEUE_SERIAL);
        orphan_exits = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, queue);
        dispatch_source_set_event_handler_f(orphan_exits, collect_orphans);
        dispatch_resume(orphan_exits);
        guest_activity_changed = activity_changed;
        exit_hook = child_exited;
    }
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

enum launch_mode { AGENT, LOGIN, INSTALL_PACKAGE, REMOVE_PACKAGE, NEW_AGENT, EXEC };

// Appends the app's extra environment ("KEY=VALUE\0...\0", from project secrets) after the fixed entries,
// so it can add variables but never replace PATH, HOME or Pi's own settings. Returns NULL if out of memory.
static char *with_extra_environment(const char *base, size_t base_size, const char *extra) {
    size_t extra_size = 0;
    if (extra) while (extra[extra_size]) extra_size += strlen(extra + extra_size) + 1;
    char *merged = malloc(base_size + extra_size);
    if (!merged) return NULL;
    memcpy(merged, base, base_size - 1);
    if (extra_size) memcpy(merged + base_size - 1, extra, extra_size);
    merged[base_size - 1 + extra_size] = 0;
    return merged;
}

static int start_process(int input, int output, int error, const char *cwd, enum launch_mode mode, const char *argument, const char *extra_env) {
    if (!init_task) return _EINVAL;
    current = init_task;
    int err = become_new_init_child();
    if (err < 0) { current = NULL; return err; }
    struct task *child = current;
    int pid = child->pid;
    const int descriptors[] = {input, output, error};
    for (int i=0; i<3 && !err; i++) err = install_pipe(descriptors[i], i);
    // Bun caches its transpiled copy of Pi's large bundle here, so later launches skip transpiling it under emulation.
    // --tools adds Pi's read-only grep, find and ls tools to its default read, bash, edit and write, in new and
    // resumed chats alike. They run the fd and rg binaries bundled in /usr/local/bin.
    static const char argv[] = "sh\0-c\0mkdir -p /root/.cache/bun-transpiler 2>/dev/null; cd \"$1\" && shift && exec /usr/local/bin/bun --preload /opt/pi/stdio.mjs "
        "/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js --mode rpc --offline --tools +grep,+find,+ls "
        "-e /opt/pi/browser/pi.mjs -e /opt/pi/browser/memory.mjs --session-dir /state/sessions \"$@\"\0pocketpi\0";
    static const char env[] = "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\0HOME=/root\0"
        "PI_CODING_AGENT_DIR=/state\0PI_OFFLINE=1\0DO_NOT_TRACK=1\0TMPDIR=/tmp\0"
        "BUN_JSC_useJIT=0\0BUN_JSC_numberOfGCMarkers=1\0BUN_JSC_useConcurrentGC=0\0"
        "BUN_RUNTIME_TRANSPILER_CACHE_PATH=/root/.cache/bun-transpiler\0";
    const char *arguments = argv;
#if DEBUG && TARGET_OS_SIMULATOR
    if (getenv("POCKETPI_TRACE_START")) {
        arguments = "sh\0-c\0cd \"$1\" && shift && exec /usr/local/bin/bun --preload /state/trace.mjs --preload /opt/pi/stdio.mjs "
            "/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js --mode rpc --offline --tools +grep,+find,+ls "
            "-e /opt/pi/browser/pi.mjs -e /opt/pi/browser/memory.mjs --session-dir /state/sessions \"$@\" "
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
    // A one-off command from the app (Source Control, setup scripts): run it with sh in the given folder.
    if (mode == EXEC) arguments = "sh\0-c\0cd \"$1\" || exit 127; shift; exec /bin/sh -c \"$1\"\0pocketpi\0";
    size_t prefix = 0;
    for (int i = 0; i < 4; i++) prefix += strlen(arguments + prefix) + 1;
    char launch_args[4096];
    const char *tail[] = {cwd, argument[0] ? "--session" : "--continue", argument};
    int tail_count = mode == LOGIN || mode == NEW_AGENT ? 1 : (argument[0] ? 3 : 2);
    if (mode == INSTALL_PACKAGE || mode == REMOVE_PACKAGE) {
        tail[1] = mode == INSTALL_PACKAGE ? "install" : "remove";
        tail_count = 3;
    }
    if (mode == EXEC) {
        tail[1] = argument;
        tail_count = 2;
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
    char *environment = NULL;
    if (!err) {
        environment = with_extra_environment(env, sizeof(env), mode == AGENT || mode == NEW_AGENT || mode == EXEC ? extra_env : NULL);
        if (!environment) err = _ENOMEM;
    }
    if (!err) err = do_execve("/bin/sh", 4 + tail_count, launch_args, environment);
    free(environment);
    if (!err) err = start_owned_child(child);
    if (err < 0) task_discard_unstarted(child);
    current = NULL;
    return err < 0 ? err : pid;
}

int pp_start_env(int input, int output, int error, const char *cwd, int login, const char *session, const char *environment) {
    return start_process(input, output, error, cwd, login == 2 ? NEW_AGENT : login == 1 ? LOGIN : AGENT, session, environment);
}

int pp_start(int input, int output, int error, const char *cwd, int login, const char *session) {
    return pp_start_env(input, output, error, cwd, login, session, NULL);
}

int pp_package(int input, int output, int install, const char *source) {
    return start_process(input, output, output, "/workspace", install ? INSTALL_PACKAGE : REMOVE_PACKAGE, source, NULL);
}

int pp_exec(int input, int output, int error, const char *cwd, const char *command, const char *environment) {
    return start_process(input, output, error, cwd, EXEC, command, environment);
}

uint64_t pp_launch_id(int pid) {
    if (pid <= 1 || pid > MAX_PID) return 0;
    lock(&pids_lock);
    uint64_t id = owners[pid] ? launches[pid] : 0;
    unlock(&pids_lock);
    return id;
}

void pp_end_process(int pid, uint64_t id) {
    if (pid <= 1 || pid > MAX_PID) return;
    lock(&pids_lock);
    if (id && owners[pid] && launches[pid] == id) {
        for (int candidate = 2; candidate <= MAX_PID; candidate++) {
            struct task *task = pid_get_task(candidate);
            if (task && task_is_leader(task) && (task->pid == pid || task->group->sid == pid))
                send_signal(task, SIGKILL_, SIGINFO_NIL);
        }
    }
    unlock(&pids_lock);
}

int pp_wait(int pid) {
    current = init_task;
    struct siginfo_ info = {0};
    int err;
    do { err = do_wait(1, pid, &info, NULL, 4); } while (err == _EINTR);
    forget_child(pid);
    current = NULL;
    return err < 0 ? err : info.child.status;
}

struct pp_pty {
    struct tty *tty;
    int pid;
    uint64_t launch;
};

// ios-linuxkit's line discipline owns input editing, foreground jobs and signals.
// The host socket carries display bytes only. Its reader applies backpressure.
static int display_write(struct tty *tty, const void *data, size_t length, bool unused) {
    (void) unused;
    int socket = (int)(intptr_t)tty->data - 1;
    const char *bytes = data;
    for (size_t offset = 0; offset < length;) {
        ssize_t n = write(socket, bytes + offset, length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return _EIO;
        offset += n;
    }
    return (int)length;
}

static void display_cleanup(struct tty *tty) {
    if (tty->data) close((int)(intptr_t)tty->data - 1);
}
static const struct tty_driver_ops display_ops = {.write = display_write, .cleanup = display_cleanup};
static struct tty_driver display_driver = {.ops = &display_ops};

int pp_pty_foreground_job(struct pp_pty *handle) {
    lock(&handle->tty->lock);
    int foreground = handle->tty->fg_group;
    unlock(&handle->tty->lock);
    return foreground > 0 && foreground != handle->pid;
}

void pp_pty_resize(struct pp_pty *handle, int columns, int rows) {
    if (columns < 1 || rows < 1 || columns > UINT16_MAX || rows > UINT16_MAX) return;
    struct tty *tty = handle->tty;
    lock(&tty->lock);
    bool changed = tty->winsize.col != columns || tty->winsize.row != rows;
    tty->winsize = (struct winsize_){.col = columns, .row = rows};
    pid_t_ group = tty->fg_group;
    unlock(&tty->lock);
    if (changed && group) send_group_signal(group, SIGWINCH_, SIGINFO_NIL);
}

void pp_pty_release(struct pp_pty *handle) {
    struct tty *tty = handle->tty;
    shutdown((int)(intptr_t)tty->data - 1, SHUT_WR);
    lock(&tty->lock);
    tty_hangup(tty);
    unlock(&tty->lock);
    lock(&ttys_lock);
    tty_release(tty);
    unlock(&ttys_lock);
    free(handle);
}

int pp_pty_start_env(const char *cwd, int columns, int rows, struct pp_pty **out, int *reader, const char *extra_env) {
    if (!init_task) return _EINVAL;
    struct pp_pty *handle = calloc(1, sizeof(*handle));
    if (!handle) return _ENOMEM;
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) != 0) { free(handle); return _EIO; }
    int enabled = 1;
    if (setsockopt(sockets[1], SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) != 0) {
        close(sockets[0]); close(sockets[1]); free(handle); return _EIO;
    }
    current = init_task;
    int err = become_new_init_child();
    if (err < 0) goto fail;
    struct task *child = current;
    struct tty *tty = pty_open_fake(&display_driver);
    if (IS_ERR(tty)) { err = (int)PTR_ERR(tty); goto discard; }
    handle->tty = tty;
    handle->pid = child->pid;
    tty->data = (void *)(intptr_t)(sockets[1] + 1);
    pp_pty_resize(handle, columns, rows);
    char path[64];
    snprintf(path, sizeof(path), "/dev/pts/%d", tty->num);
    struct fd *slave = generic_open(path, O_RDWR_, 0);
    if (IS_ERR(slave)) { err = (int)PTR_ERR(slave); goto discard; }
    if (!S_ISCHR(slave->type)) { fd_close(slave); err = _ENOTTY; goto discard; }
    for (int slot = 0; slot < 3; slot++) {
        current->files->files[slot] = fd_retain(slave);
        current->files->generation[slot]++;
    }
    fd_close(slave);
    static const char shell[] = "sh\0-c\0cd \"$1\" && exec /bin/sh -i\0pocketpi\0";
    static const char environment[] = "TERM=xterm-256color\0COLORTERM=truecolor\0ENV=/root/.profile\0HOME=/root\0LANG=C.UTF-8\0"
        "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\0PI_CODING_AGENT_DIR=/state\0"
        "PI_OFFLINE=1\0DO_NOT_TRACK=1\0BUN_JSC_useJIT=0\0BUN_JSC_numberOfGCMarkers=1\0"
        "BUN_JSC_useConcurrentGC=0\0BUN_RUNTIME_TRANSPILER_CACHE_PATH=/root/.cache/bun-transpiler\0";
    char argv[2048];
    size_t size = strlen(cwd) + 1;
    if (sizeof(shell) + size > sizeof(argv)) err = _E2BIG;
    if (!err) {
        memcpy(argv, shell, sizeof(shell) - 1);
        memcpy(argv + sizeof(shell) - 1, cwd, size);
        argv[sizeof(shell) - 1 + size] = 0;
        char *merged = with_extra_environment(environment, sizeof(environment), extra_env);
        if (!merged) err = _ENOMEM;
        else { err = do_execve("/bin/sh", 5, argv, merged); free(merged); }
    }
    if (!err) err = start_owned_child(child);
    if (!err) {
        handle->launch = pp_launch_id(handle->pid);
        *out = handle;
        *reader = sockets[0];
        current = NULL;
        return 0;
    }
discard:
    task_discard_unstarted(child);
fail:
    current = NULL;
    close(sockets[0]);
    if (handle->tty) pp_pty_release(handle);
    else { close(sockets[1]); free(handle); }
    return err;
}

int pp_pty_start(const char *cwd, int columns, int rows, struct pp_pty **out, int *reader) {
    return pp_pty_start_env(cwd, columns, rows, out, reader, NULL);
}

int pp_pty_input(struct pp_pty *handle, const unsigned char *bytes, int count) {
    if (count <= 0) return 0;
    struct tty *tty = handle->tty;
    lock(&tty->lock);
    if (tty->termios.lflags & ICANON_) {
        int room = (int)sizeof(tty->buf) - (int)tty->bufsize - 1;
        if (room > 0) {
            if (count > room) count = room;
        } else if (memchr(tty->buf_flag, true, tty->bufsize)) {
            // A completed line is available. Let the program consume it before accepting more.
            unlock(&tty->lock);
            return 0;
        } else {
            // Reserve the final byte for the delimiter, as Linux does for canonical lines.
            // Erase, kill and signal characters must still reach the line discipline.
            unsigned char *cc = tty->termios.cc;
            int skip = 0;
            while (skip < count) {
                unsigned char ch = bytes[skip];
                if (ch == '\r' || ch == '\n' || (ch && (ch == cc[VEOF_] || ch == cc[VEOL_] ||
                    ch == cc[VERASE_] || ch == cc[VKILL_] || ((tty->termios.lflags & ISIG_) &&
                    (ch == cc[VINTR_] || ch == cc[VSUSP_] || ch == cc[VQUIT_]))))) break;
                skip++;
            }
            if (skip) { unlock(&tty->lock); return skip; }
            count = 1;
        }
    }
    unlock(&tty->lock);
    ssize_t n = tty_input(tty, (const char *)bytes, (size_t)count, false);
    return n == _EAGAIN || n == _EINTR ? 0 : (int)n;
}

// Used when a window or its mounted workspace is retired. A second signal
// is only needed for a program that ignores the terminal hangup.
void pp_pty_end(struct pp_pty *handle, int force) {
    lock(&pids_lock);
    if (launches[handle->pid] != handle->launch) { unlock(&pids_lock); return; }
    for (int id = 2; id <= MAX_PID; id++) {
        struct task *task = pid_get_task(id);
        if (!task || !task_is_leader(task) || task->group->sid != handle->pid) continue;
        send_signal(task, force ? SIGKILL_ : SIGHUP_, SIGINFO_NIL);
        if (!force) send_signal(task, SIGCONT_, SIGINFO_NIL);
    }
    unlock(&pids_lock);
}

// Called once on a dedicated shell waiter. Guest PID 1 wakes it on exit.
int pp_pty_wait(struct pp_pty *handle) {
    int raw = pp_wait(handle->pid);
    if (raw < 0) return raw;
    return (raw & 0x7f) ? 128 + (raw & 0x7f) : (raw >> 8) & 0xff;
}
