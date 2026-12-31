// HyperLinux return-chord monitor (runs on Android outside the chroot).
//
// Reads /dev/input/event* read-only (no grab), tracks KEY_VOLUMEUP and
// KEY_VOLUMEDOWN on all devices, and writes the return request file once both
// are held down together for HOLD_MS milliseconds (default 1500 ms; the supervisor passes HYPERLINUX_CHORD_MS=1000). Built for Android bionic (clang); rebuilt from source by custom/return-chord/build.sh.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define MAX_DEVICES 32

static int64_t mono_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int test_bit(const uint8_t *bits, int bit) {
    return (bits[bit / 8] >> (bit % 8)) & 1;
}

static int open_volume_devices(int *fds, int max, int *volup, int *voldown) {
    int n = 0;
    for (int i = 0; i < 64 && n < max; i++) {
        char path[64];
        snprintf(path, sizeof path, "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;

        uint8_t evbits[(EV_MAX + 7) / 8 + 1];
        uint8_t keybits[(KEY_MAX + 7) / 8 + 1];
        memset(evbits, 0, sizeof evbits);
        memset(keybits, 0, sizeof keybits);
        if (ioctl(fd, EVIOCGBIT(0, sizeof evbits), evbits) < 0 ||
            !test_bit(evbits, EV_KEY) ||
            ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keybits), keybits) < 0) {
            close(fd);
            continue;
        }
        int has_up = test_bit(keybits, KEY_VOLUMEUP);
        int has_down = test_bit(keybits, KEY_VOLUMEDOWN);
        if (!has_up && !has_down) {
            close(fd);
            continue;
        }
        char name[256];
        memset(name, 0, sizeof name);
        if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0) name[0] = '\0';
        fprintf(stderr, "chord: watching %s (%s)%s%s\n", path, name,
                has_up ? " volup" : "", has_down ? " voldown" : "");
        fds[n++] = fd;
        if (has_up) *volup = 1;
        if (has_down) *voldown = 1;
    }
    return n;
}

static int write_return(const char *path) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) {
        fprintf(stderr, "chord: cannot write %s: %s\n", path, strerror(errno));
        return -1;
    }
    const char *msg = "return\n";
    ssize_t n = write(fd, msg, strlen(msg));
    (void)n;
    close(fd);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s RETURN_FILE [HOLD_MS]\n", argv[0]);
        return 2;
    }
    const char *return_file = argv[1];
    long hold_ms = 1500;
    if (argc > 2) {
        char *end = NULL;
        long v = strtol(argv[2], &end, 10);
        if (end && *end == '\0' && v > 0 && v <= 10000) hold_ms = v;
    }
    signal(SIGPIPE, SIG_IGN);

    int fds[MAX_DEVICES];
    int volup = 0, voldown = 0;
    int n = open_volume_devices(fds, MAX_DEVICES, &volup, &voldown);
    if (n == 0) {
        fprintf(stderr, "chord: no volume-key input devices found under /dev/input\n");
        return 1;
    }
    if (!volup || !voldown) {
        fprintf(stderr, "chord: warning: missing %s key capability\n",
                !volup ? "KEY_VOLUMEUP" : "KEY_VOLUMEDOWN");
    }

    int up_down = 0, down_down = 0;
    int64_t chord_start = 0;
    int fired = 0;
    struct pollfd pfds[MAX_DEVICES];
    while (1) {
        for (int i = 0; i < n; i++) {
            pfds[i].fd = fds[i];
            pfds[i].events = POLLIN;
            pfds[i].revents = 0;
        }
        int pr = poll(pfds, (nfds_t)n, 100);
        if (pr > 0) {
            for (int i = 0; i < n; i++) {
                if (!(pfds[i].revents & (POLLIN | POLLERR | POLLHUP))) continue;
                struct input_event ev[64];
                for (;;) {
                    ssize_t rd = read(fds[i], ev, sizeof ev);
                    if (rd <= 0) break;
                    int cnt = (int)(rd / (ssize_t)sizeof(struct input_event));
                    for (int e = 0; e < cnt; e++) {
                        if (ev[e].type != EV_KEY) continue;
                        int down;
                        if (ev[e].code == KEY_VOLUMEUP) {
                            if (ev[e].value == 2) continue;
                            down = ev[e].value != 0;
                            if (down != up_down)
                                fprintf(stderr, "chord: KEY_VOLUMEUP %s\n", down ? "down" : "up");
                            up_down = down;
                        } else if (ev[e].code == KEY_VOLUMEDOWN) {
                            if (ev[e].value == 2) continue;
                            down = ev[e].value != 0;
                            if (down != down_down)
                                fprintf(stderr, "chord: KEY_VOLUMEDOWN %s\n", down ? "down" : "up");
                            down_down = down;
                        }
                    }
                }
            }
        }
        if (up_down && down_down) {
            if (!chord_start) chord_start = mono_ms();
            if (!fired && mono_ms() - chord_start >= hold_ms) {
                fired = 1;
                fprintf(stderr, "chord: Volume Up+Down held %ldms -> return request\n", hold_ms);
                if (write_return(return_file) != 0) return 1;
                return 0;
            }
        } else {
            chord_start = 0;
            fired = 0;
        }
    }
}
