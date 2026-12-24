// zygote_exec: launches the guest zygote inside the pivoted container.
//
// Stands in for init's "service zygote" stanza: creates the zygote and
// usap_pool_primary sockets the way init would (bound, handed over as fds 3
// and 4 through ANDROID_SOCKET_*), points stdio at /dev/null and
// /data/zygote_stderr.log (only opened for setup errors), then execs
// app_process64 as zygote64.
//
// The environment is INHERITED from the caller (master_inner.sh), with the
// Android basics filled in only when missing. The original binary hardcoded
// the LineageOS 23.2 BOOTCLASSPATH/SYSTEMSERVERCLASSPATH, which made every
// other GSI unbootable (HyperOS needs its miui/xiaomi/mediatek boot jars);
// master_inner.sh now derives the classpaths from the guest's own fragments.
//
// Build (NDK, static so it needs nothing from the guest or the host):
//   aarch64-linux-android35-clang -static -O2 -s -o assets/zygote_exec native/zygote_exec.c

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define AID_SYSTEM 1000

static void log_fail(const char *fmt, ...) {
    int saved = errno;
    int fd = open("/data/zygote_stderr.log",
                  O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (fd < 0) fd = STDERR_FILENO;
    char msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);
    char line[640];
    int len = snprintf(line, sizeof(line), "zygote_exec: %s\n", msg);
    if (len > 0) {
        size_t n = (size_t)len < sizeof(line) ? (size_t)len : sizeof(line) - 1;
        ssize_t ignored = write(fd, line, n);
        (void)ignored;
    }
    if (fd != STDERR_FILENO) close(fd);
    errno = saved;
}

static int make_socket(const char *path, int target_fd) {
    struct sockaddr_un addr;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        log_fail("socket: %s", strerror(errno));
        return -1;
    }
    unlink(path);
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        log_fail("bind %s: %s", path, strerror(errno));
        close(fd);
        return -1;
    }
    // init's defaults for these sockets: 0660 root:system. ZygoteServer calls
    // listen() itself when it wraps the inherited fd.
    chown(path, 0, AID_SYSTEM);
    chmod(path, 0660);
    if (fd != target_fd) {
        if (dup2(fd, target_fd) < 0) {
            log_fail("dup2(%d, %d): %s", fd, target_fd, strerror(errno));
            close(fd);
            return -1;
        }
        close(fd);
    }
    // dup2 clears FD_CLOEXEC on the new fd, so it survives the exec below.
    return 0;
}

int main(void) {
    mkdir("/dev/socket", 0755);
    if (make_socket("/dev/socket/zygote", 3) < 0) return 1;
    if (make_socket("/dev/socket/usap_pool_primary", 4) < 0) return 1;

    // Zygote's fd sanitizer only allows 0-4 plus a short list of named sockets
    // and /dev/null. Any regular file leaked from the caller (shell script,
    // redirection, ...) makes nativeForkSystemServer abort, so point 0-2 at
    // /dev/null and close everything else before the exec.
    int nullfd = open("/dev/null", O_RDWR);
    if (nullfd < 0) {
        log_fail("open /dev/null: %s", strerror(errno));
        return 1;
    }
    if (nullfd != STDIN_FILENO && dup2(nullfd, STDIN_FILENO) < 0) {
        log_fail("dup2 stdin: %s", strerror(errno));
        return 1;
    }
    if (nullfd != STDOUT_FILENO && dup2(nullfd, STDOUT_FILENO) < 0) {
        log_fail("dup2 stdout: %s", strerror(errno));
        return 1;
    }
    if (nullfd != STDERR_FILENO && dup2(nullfd, STDERR_FILENO) < 0) {
        log_fail("dup2 stderr: %s", strerror(errno));
        return 1;
    }
    if (nullfd > 4) close(nullfd);
    long maxfd = sysconf(_SC_OPEN_MAX);
    if (maxfd < 0 || maxfd > 65536) maxfd = 4096;
    for (int fd = 5; fd < maxfd; fd++) close(fd);

    setenv("ANDROID_SOCKET_zygote", "3", 1);
    setenv("ANDROID_SOCKET_usap_pool_primary", "4", 1);

    // Defaults only: anything the caller exported wins.
    setenv("PATH", "/system/bin:/system/xbin", 0);
    setenv("ANDROID_ROOT", "/system", 0);
    setenv("ANDROID_DATA", "/data", 0);
    setenv("ANDROID_STORAGE", "/storage", 0);
    setenv("ANDROID_ART_ROOT", "/apex/com.android.art", 0);
    setenv("ANDROID_I18N_ROOT", "/apex/com.android.i18n", 0);
    setenv("ANDROID_TZDATA_ROOT", "/apex/com.android.tzdata", 0);
    setenv("EXTERNAL_STORAGE", "/sdcard", 0);
    setenv("ASEC_MOUNTPOINT", "/mnt/asec", 0);
    setenv("ANDROID_ASSETS", "/system/app", 0);

    char *argv[] = {
        "zygote64", "-Xzygote", "-Xforcejitzygote", "/system/bin",
        "--zygote", "--start-system-server", "--socket-name=zygote", NULL,
    };
    execv("/system/bin/app_process64", argv);
    log_fail("execv /system/bin/app_process64: %s", strerror(errno));
    return 1;
}
