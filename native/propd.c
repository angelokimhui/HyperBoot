// propd: a private property area and property service for the guest.
//
// HyperOS's init owns the real /dev/__properties__ and property_service. The
// guest must never write to them, so this builds a second area in a tmpfs that
// only the guest's mount namespace sees and answers set requests there.
//
// Usage: propd <rootfs>   (run inside a private mount namespace, as root)
//
// Seed order: the guest's build.prop files win; anything else (vendor, odm,
// hardware) is copied from a snapshot of the host's properties, minus HyperOS
// runtime state. ctl.* and sys.powerctl requests are acknowledged and logged,
// never acted on.
//
// Build (NDK, static): see native/build_native.sh.

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/system_properties.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/xattr.h>
#include <unistd.h>

// init-only parts of bionic, available from the static libc.
int __system_property_area_init(void);
int __system_property_add(const char *, unsigned int, const char *, unsigned int);
int __system_property_update(prop_info *, const char *, unsigned int);

#define DIR_PROPS "/dev/__properties__"
#define INFO DIR_PROPS "/property_info"
#define SOCK "/dev/socket/property_service"
#define MSG_SETPROP 1u
#define MSG_SETPROP2 0x00020001u
#define OK 0
#define ERR_READ_DATA 0x0008
#define ERR_READ_ONLY 0x000B
#define ERR_INVALID_NAME 0x0010
#define ERR_INVALID_VALUE 0x0014
#define ERR_INVALID_CMD 0x001B
#define ERR_SET_FAILED 0x0024
#define MAX_PROPS 8192

struct prop { char *name, *value; };
static struct prop seed[MAX_PROPS];
static int nseed;

static struct prop *lookup(const char *name) {
    for (int i = 0; i < nseed; i++)
        if (strcmp(seed[i].name, name) == 0) return &seed[i];
    return NULL;
}

static void put(const char *name, const char *value, int overwrite) {
    struct prop *p = lookup(name);
    if (p) {
        if (!overwrite) return;
        free(p->value);
        p->value = strdup(value);
    } else if (nseed < MAX_PROPS) {
        seed[nseed].name = strdup(name);
        seed[nseed++].value = strdup(value);
    }
}

static int runtime_state(const char *n) {
    static const char *skip[] = {"sys.", "init.svc", "ctl.", "service.", "dev.",
                                 "persist.sys.", "ro.boottime.", "ro.miui.",
                                 "ro.mi.", NULL};
    for (int i = 0; skip[i]; i++)
        if (strncmp(n, skip[i], strlen(skip[i])) == 0) return 1;
    return 0;
}

static struct prop host[MAX_PROPS];
static int nhost;

static void keep(void *cookie, const char *name, const char *value, uint32_t serial) {
    (void)cookie;
    (void)serial;
    if (runtime_state(name) || nhost >= MAX_PROPS) return;
    host[nhost].name = strdup(name);
    host[nhost++].value = strdup(value);
}

static void each(const prop_info *pi, void *cookie) {
    __system_property_read_callback(pi, keep, cookie);
}

static void load_build_prop(const char *path) {
    FILE *f = fopen(path, "r");
    char line[1024];
    if (!f) {
        fprintf(stderr, "propd: no %s\n", path);
        return;
    }
    while (fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = 0;
        char *eq = strchr(line, '=');
        if (line[0] == '#' || strncmp(line, "import ", 7) == 0 || !eq || eq == line)
            continue;
        *eq = 0;
        int overwrite = 1;
        if (eq[-1] == '?') {
            eq[-1] = 0;
            overwrite = 0;
        }
        put(line, eq + 1, overwrite);
    }
    fclose(f);
}

static int set_prop(const char *name, const char *value) {
    size_t n = strlen(name), v = strlen(value);
    if (n == 0) return ERR_INVALID_NAME;
    if (strncmp(name, "ctl.", 4) == 0 || strcmp(name, "sys.powerctl") == 0) {
        fprintf(stderr, "propd: ignored %s=%s\n", name, value);
        return OK;
    }
    int ro = strncmp(name, "ro.", 3) == 0;
    if (!ro && v >= PROP_VALUE_MAX) return ERR_INVALID_VALUE;
    prop_info *pi = (prop_info *)__system_property_find(name);
    if (pi) {
        if (ro) return ERR_READ_ONLY;
        return __system_property_update(pi, value, v) == 0 ? OK : ERR_SET_FAILED;
    }
    return __system_property_add(name, n, value, v) == 0 ? OK : ERR_SET_FAILED;
}

static int read_all(int fd, void *buf, size_t n) {
    char *p = buf;
    while (n) {
        ssize_t r = recv(fd, p, n, 0);
        if (r <= 0) return -1;
        p += r;
        n -= r;
    }
    return 0;
}

static int read_string(int fd, char *buf, size_t cap) {
    uint32_t len;
    if (read_all(fd, &len, 4) || len >= cap || read_all(fd, buf, len)) return -1;
    buf[len] = 0;
    return 0;
}

static void serve(int c) {
    static char name[1024], value[8192];
    struct timeval tv = {2, 0};
    uint32_t cmd;
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    if (read_all(c, &cmd, 4)) return;
    if (cmd == MSG_SETPROP) {  // old protocol: fixed fields, no reply
        char old[32 + 92];
        if (read_all(c, old, sizeof(old))) return;
        old[31] = 0;
        old[sizeof(old) - 1] = 0;
        set_prop(old, old + 32);
        return;
    }
    int32_t res = ERR_INVALID_CMD;
    if (cmd == MSG_SETPROP2) {
        if (read_string(c, name, sizeof(name)) || read_string(c, value, sizeof(value))) {
            res = ERR_READ_DATA;
        } else {
            res = set_prop(name, value);
            if (res != OK) fprintf(stderr, "propd: set %s=%s failed 0x%x\n", name, value, res);
        }
    }
    send(c, &res, 4, MSG_NOSIGNAL);
}

// Guest processes run in the host policy's Android domains (system_server and
// so on), which only reach init's property files and socket under init's labels.
static void label(const char *path, const char *context) {
    if (lsetxattr(path, "security.selinux", context, strlen(context) + 1, 0))
        fprintf(stderr, "propd: label %s %s: %s\n", path, context, strerror(errno));
}

// Label for sockets this thread creates next; NULL restores the default. It
// decides who may "connectto" them.
static void socket_context(const char *context) {
    int fd = open("/proc/thread-self/attr/sockcreate", O_WRONLY);
    if (fd < 0 || write(fd, context, context ? strlen(context) + 1 : 0) < 0)
        fprintf(stderr, "propd: sockcreate: %s\n", strerror(errno));
    if (fd >= 0) close(fd);
}

// system_server waits seconds for lmkd on every process start when nothing
// answers, so app startup times out. The real lmkd would kill HyperOS
// processes; this stand-in accepts the connection and never kills anything.
#define LMKD_SOCK "/dev/socket/lmkd"
#define LMK_GETKILLCNT 4
#define LMK_UPDATE_PROPS 7
#define LMK_BOOT_COMPLETED 10

static int lmkd_listen(void) {
    struct sockaddr_un addr;
    socket_context("u:r:lmkd:s0");
    int s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    socket_context(NULL);
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, LMKD_SOCK, sizeof(addr.sun_path) - 1);
    unlink(LMKD_SOCK);
    if (s < 0 || bind(s, (struct sockaddr *)&addr, sizeof(addr)) ||
        chown(LMKD_SOCK, 1000, 1000) || chmod(LMKD_SOCK, 0660) || listen(s, 4)) {
        perror("propd: lmkd socket");
        if (s >= 0) close(s);
        return -1;
    }
    label(LMKD_SOCK, "u:object_r:lmkd_socket:s0");
    fprintf(stderr, "propd: lmkd stand-in listening\n");
    return s;
}

// Packets are big-endian int32s; only these commands expect an answer.
static int lmkd_serve(int c) {
    int32_t in[64], out[2];
    ssize_t n = recv(c, in, sizeof(in), MSG_DONTWAIT | MSG_TRUNC);
    if (n <= 0) return -1;
    if (n < 4) return 0;
    uint32_t cmd = ntohl(in[0]);
    if (cmd != LMK_GETKILLCNT && cmd != LMK_UPDATE_PROPS && cmd != LMK_BOOT_COMPLETED)
        return 0;
    out[0] = in[0];
    out[1] = 0;
    send(c, out, sizeof(out), MSG_DONTWAIT | MSG_NOSIGNAL);
    return 0;
}

static int dir_empty(const char *path) {
    DIR *d = opendir(path);
    struct dirent *e;
    int empty = 1;
    if (!d) return 0;
    while ((e = readdir(d)))
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) empty = 0;
    closedir(d);
    return empty;
}

int main(int argc, char **argv) {
    static char info[1 << 20];
    if (argc != 2) return 2;

    // Snapshot the host before anything covers it.
    if (__system_property_foreach(each, NULL)) {
        fprintf(stderr, "propd: cannot read host properties\n");
        return 1;
    }
    int fd = open(INFO, O_RDONLY);
    ssize_t len = fd < 0 ? -1 : read(fd, info, sizeof(info));
    if (fd >= 0) close(fd);
    if (len <= 0 || len == sizeof(info)) {
        fprintf(stderr, "propd: cannot read %s\n", INFO);
        return 1;
    }

    if (chroot(argv[1]) || chdir("/")) {
        perror("propd: chroot");
        return 1;
    }
    // Never continue unless a fresh, empty tmpfs covers the host's area.
    if (mount("tmpfs", DIR_PROPS, "tmpfs", 0, "mode=0711") || !dir_empty(DIR_PROPS)) {
        perror("propd: mount " DIR_PROPS);
        return 1;
    }
    chmod(DIR_PROPS, 0711);
    label(DIR_PROPS, "u:object_r:properties_device:s0");
    fd = open(INFO, O_WRONLY | O_CREAT | O_EXCL, 0444);
    if (fd < 0 || write(fd, info, len) != len) {
        perror("propd: write property_info");
        return 1;
    }
    fchmod(fd, 0444);
    close(fd);
    label(INFO, "u:object_r:property_info:s0");
    // A failure here can be just a label that could not be set; the adds below
    // show whether the area works.
    if (__system_property_area_init())
        fprintf(stderr, "propd: area init reported an error: %s\n", strerror(errno));

    load_build_prop("/system/build.prop");
    load_build_prop("/system_ext/etc/build.prop");
    load_build_prop("/product/etc/build.prop");
    for (int i = 0; i < nhost; i++) put(host[i].name, host[i].value, 0);
    put("ro.property_service.version", "2", 1);

    int added = 0;
    for (int i = 0; i < nseed; i++)
        if (set_prop(seed[i].name, seed[i].value) == OK) added++;
    fprintf(stderr, "propd: %d of %d properties (%d from host)\n", added, nseed, nhost);
    if (!added) return 1;

    struct sockaddr_un addr;
    label("/dev/socket", "u:object_r:socket_device:s0");
    chmod("/dev/socket", 0755);
    int lmkd = lmkd_listen();
    socket_context("u:r:init:s0");
    int s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    socket_context(NULL);
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, SOCK, sizeof(addr.sun_path) - 1);
    unlink(SOCK);
    if (s < 0 || bind(s, (struct sockaddr *)&addr, sizeof(addr)) || chmod(SOCK, 0666) || listen(s, 64)) {
        perror("propd: socket");
        return 1;
    }
    label(SOCK, "u:object_r:property_socket:s0");
    // 0: property service, 1: lmkd listener, the rest: lmkd clients.
    struct pollfd fds[6];
    int nfds = 2;
    fds[0] = (struct pollfd){s, POLLIN, 0};
    fds[1] = (struct pollfd){lmkd, POLLIN, 0};  // poll skips a negative fd
    for (;;) {
        if (poll(fds, nfds, -1) < 0) continue;
        for (int i = nfds - 1; i >= 2; i--) {
            if (fds[i].revents && lmkd_serve(fds[i].fd)) {
                close(fds[i].fd);
                fds[i] = fds[--nfds];
            }
        }
        if (fds[1].revents & POLLIN) {
            int c = accept4(lmkd, NULL, NULL, SOCK_CLOEXEC);
            if (c >= 0 && nfds < 6) fds[nfds++] = (struct pollfd){c, POLLIN, 0};
            else if (c >= 0) close(c);
        }
        if (fds[0].revents & POLLIN) {
            int c = accept(s, NULL, NULL);
            if (c < 0) continue;
            serve(c);
            close(c);
        }
    }
}
