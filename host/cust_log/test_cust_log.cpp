#include "cust_log.h"
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <cstdio>
#include <cstring>
#include <cerrno>

int main() {
    int fd = open("/dev/cust_log", O_RDWR);
    if (fd < 0) {
        fprintf(stderr, "Failed to open /dev/cust_log: %s\n", strerror(errno));
        return 1;
    }
    struct cust_log_info info = {};
    if (ioctl(fd, CUST_LOG_GET_INFO, &info) < 0) {
        fprintf(stderr, "ioctl CUST_LOG_GET_INFO failed: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("cust_log info: phys_addr=0x%llx, size=%llu bytes (%.2f GiB)\n",
           info.phys_addr, info.size, (double)info.size / (1ULL << 30));

    void *va = mmap(NULL, 1 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (va == MAP_FAILED) {
        fprintf(stderr, "mmap failed: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    printf("mmap succeeded at virtual address %p!\n", va);
    munmap(va, 1 << 20);
    close(fd);
    return 0;
}
