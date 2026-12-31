/* SPDX-License-Identifier: MIT */
/*
 * hb_bpfuid: chroot / set SELinux exec context / drop privileges and exec.
 *
 * Used by HyperBoot to launch guest daemons inside the guest root with the
 * Android UID, group list and SELinux domain that init would normally apply.
 * For netbpfload it runs as AID_SYSTEM with all capabilities in the bpfloader
 * domain, because HyperOS has already loaded its own BPF objects (the root
 * "no BPF objects yet" check would fail), while the guest BPF objects must be
 * created from the bpfloader domain so system_server can bpf_obj_get() them.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <linux/capability.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef PR_CAP_AMBIENT
#define PR_CAP_AMBIENT 47
#endif
#ifndef PR_CAP_AMBIENT_RAISE
#define PR_CAP_AMBIENT_RAISE 2
#endif

#define HB_MAX_GROUPS 32

static int cap_last(void) {
    int last = 40;
    FILE *f = fopen("/proc/sys/kernel/cap_last_cap", "re");
    if (f) {
        if (fscanf(f, "%d", &last) != 1) last = 40;
        fclose(f);
    }
    if (last < 0) last = 0;
    if (last > 63) last = 63;
    return last;
}

static int set_caps(unsigned long long mask, int all) {
    int last = cap_last();
    if (all) {
        mask = (last == 63) ? ~0ULL : ((1ULL << (last + 1)) - 1);
    }

    struct __user_cap_header_struct hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.version = _LINUX_CAPABILITY_VERSION_3;
    hdr.pid = 0;

    struct __user_cap_data_struct data[2];
    memset(data, 0, sizeof(data));
    for (int cap = 0; cap <= last; cap++) {
        if (!((mask >> cap) & 1ULL)) continue;
        unsigned int idx = (unsigned int)cap / 32;
        unsigned int bit = (unsigned int)cap % 32;
        data[idx].effective |= 1u << bit;
        data[idx].permitted |= 1u << bit;
        data[idx].inheritable |= 1u << bit;
    }
    if (syscall(SYS_capset, &hdr, data) != 0) {
        fprintf(stderr, "hb_bpfuid: capset: %s\n", strerror(errno));
        return -1;
    }
    /* Drop any stale ambient caps inherited from the caller. */
    prctl(PR_CAP_AMBIENT, 4 /* PR_CAP_AMBIENT_CLEAR_ALL */, 0, 0, 0);
    for (int cap = 0; cap <= last; cap++) {
        if (!((mask >> cap) & 1ULL)) continue;
        if (prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_RAISE, cap, 0, 0) != 0) {
            fprintf(stderr, "hb_bpfuid: ambient cap %d: %s\n", cap, strerror(errno));
            return -1;
        }
    }
    return 0;
}

static int write_proc_context(const char *path, const char *context) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        fprintf(stderr, "hb_bpfuid: open %s: %s\n", path, strerror(errno));
        return -1;
    }
    size_t len = strlen(context);
    ssize_t n = write(fd, context, len);
    int saved = errno;
    close(fd);
    if (n != (ssize_t)len) {
        fprintf(stderr, "hb_bpfuid: write %s: %s\n", path, strerror(n < 0 ? saved : EIO));
        return -1;
    }
    return 0;
}

static int parse_groups(const char *arg, gid_t *groups, int *count) {
    char *copy = strdup(arg);
    if (!copy) return -1;
    int n = 0;
    char *save = NULL;
    for (char *tok = strtok_r(copy, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
        if (n >= HB_MAX_GROUPS) break;
        char *end = NULL;
        unsigned long v = strtoul(tok, &end, 0);
        if (!end || *end || v > 0xffffffffUL) {
            free(copy);
            return -1;
        }
        groups[n++] = (gid_t)v;
    }
    free(copy);
    *count = n;
    return 0;
}

int main(int argc, char **argv) {
    const char *root = NULL;
    const char *context = NULL;
    const char *current_context = NULL;
    const char *groups_arg = NULL;
    int kmsg_fd = 0;
    const char *caps_arg = "all";
    unsigned long uid = 1000;
    unsigned long gid = 1000;
    int i = 1;
    while (i < argc) {
        if (!strcmp(argv[i], "--chroot") && i + 1 < argc) {
            root = argv[++i];
        } else if (!strcmp(argv[i], "--context") && i + 1 < argc) {
            context = argv[++i];
        } else if (!strcmp(argv[i], "--current-context") && i + 1 < argc) {
            current_context = argv[++i];
        } else if (!strcmp(argv[i], "--kmsg-fd")) {
            kmsg_fd = 1;
        } else if (!strcmp(argv[i], "--uid") && i + 1 < argc) {
            uid = strtoul(argv[++i], NULL, 0);
        } else if (!strcmp(argv[i], "--gid") && i + 1 < argc) {
            gid = strtoul(argv[++i], NULL, 0);
        } else if (!strcmp(argv[i], "--groups") && i + 1 < argc) {
            groups_arg = argv[++i];
        } else if (!strcmp(argv[i], "--caps") && i + 1 < argc) {
            caps_arg = argv[++i];
        } else if (!strcmp(argv[i], "--")) {
            i++;
            break;
        } else {
            break;
        }
        i++;
    }
    if (i >= argc) {
        fprintf(stderr, "usage: %s [--chroot DIR] [--context SELINUX] [--current-context SELINUX] "
                        "[--kmsg-fd] [--uid N] [--gid N] [--groups G1,G2] [--caps all|none|MASK] PROGRAM [ARGS...]\n",
                argv[0]);
        return 2;
    }
    if (getuid() != 0) {
        fprintf(stderr, "hb_bpfuid: must start as root (uid %u)\n", (unsigned int)getuid());
        return 1;
    }

    int all_caps = 1;
    unsigned long long cap_mask = 0;
    if (!strcmp(caps_arg, "none")) {
        all_caps = 0;
    } else if (!strcmp(caps_arg, "all")) {
        all_caps = 1;
    } else {
        char *end = NULL;
        cap_mask = strtoull(caps_arg, &end, 0);
        if (!end || *end) {
            fprintf(stderr, "hb_bpfuid: bad --caps value: %s\n", caps_arg);
            return 2;
        }
        all_caps = 0;
    }

    gid_t groups[HB_MAX_GROUPS];
    int ngroups = 0;
    if (groups_arg && parse_groups(groups_arg, groups, &ngroups) != 0) {
        fprintf(stderr, "hb_bpfuid: bad --groups value: %s\n", groups_arg);
        return 2;
    }

    if (context && write_proc_context("/proc/self/attr/exec", context) != 0) return 1;
    if (prctl(PR_SET_KEEPCAPS, 1, 0, 0, 0) != 0) {
        fprintf(stderr, "hb_bpfuid: PR_SET_KEEPCAPS: %s\n", strerror(errno));
        return 1;
    }
    if (root && chdir(root) != 0) {
        fprintf(stderr, "hb_bpfuid: chdir %s: %s\n", root, strerror(errno));
        return 1;
    }
    if (root && chroot(".") != 0) {
        fprintf(stderr, "hb_bpfuid: chroot %s: %s\n", root, strerror(errno));
        return 1;
    }
    if (chdir("/") != 0) {
        fprintf(stderr, "hb_bpfuid: chdir /: %s\n", strerror(errno));
        return 1;
    }
    if (setgroups(ngroups, ngroups ? groups : NULL) != 0 ||
        setresgid((gid_t)gid, (gid_t)gid, (gid_t)gid) != 0 ||
        setresuid((uid_t)uid, (uid_t)uid, (uid_t)uid) != 0) {
        fprintf(stderr, "hb_bpfuid: drop ids (%lu:%lu): %s\n", uid, gid, strerror(errno));
        return 1;
    }
    if (set_caps(cap_mask, all_caps) != 0) return 1;
    if (current_context &&
        write_proc_context("/proc/self/attr/current", current_context) != 0)
        return 1;
    if (kmsg_fd) {
        int k = open("/dev/kmsg", O_WRONLY);
        if (k >= 0) {
            dup2(k, 1);
            dup2(k, 2);
            if (k > 2) close(k);
        }
        int n = open("/dev/null", O_RDONLY);
        if (n >= 0) {
            dup2(n, 0);
            if (n > 0) close(n);
        }
        setenv("ANDROID_FILE__dev_kmsg", "2", 1);
    }

    char **nargv = &argv[i];
    if (strchr(nargv[0], '/'))
        execv(nargv[0], nargv);
    else
        execvp(nargv[0], nargv);
    fprintf(stderr, "hb_bpfuid: exec %s: %s\n", nargv[0], strerror(errno));
    return 127;
}
