// SPDX-License-Identifier: Apache-2.0
// Standalone CF probe: observe this process only, before any reuse or next malloc.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int snapshot(int fd, uintptr_t addr, size_t n, int expected) {
    unsigned char buf[4096];
    if (n > sizeof(buf) || pread(fd, buf, n, (off_t)addr) != (ssize_t)n) return -1;
    int bad = 0;
    for (size_t i = 0; i < n; ++i) bad += buf[i] != expected;
    return bad;
}

int main(void) {
    const size_t sizes[] = {64, 256, 1024, 4096};
    const int fd = open("/proc/self/mem", O_RDONLY | O_CLOEXEC);
    if (fd < 0) { perror("open"); return 2; }
    int failed = 0;
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); ++i) {
        const size_t n = sizes[i];
        unsigned char *p = malloc(n);
        if (!p) return 2;
        uintptr_t addr = (uintptr_t)p;
        int fresh = snapshot(fd, addr, n, 0);
        memset(p, 0xa5, n);
        int before = snapshot(fd, addr, n, 0xa5);
        free(p);
        int after = snapshot(fd, addr, n, 0);
        printf("bytes=%zu initial_nonzero=%d pattern_errors=%d freed_nonzero=%d\n",
               n, fresh, before, after);
        failed |= fresh != 0 || before != 0 || after != 0;
    }
    close(fd);
    puts(failed ? "SCUDO_ZERO=FAIL" : "SCUDO_ZERO=PASS");
    return failed;
}
