#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/close_range.h>
#include <linux/sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

static int failures;

static void result(const char *test, bool ok) {
    printf("%s %s\n", ok ? "PASS" : "FAIL", test);
    failures += !ok;
}

static void syscall_result(const char *test, long value) {
    if (value < 0) printf("     %s\n", strerror(errno));
    result(test, value >= 0);
}

static bool generated_code(long page_size) {
    uint32_t *code = mmap(NULL, (size_t)page_size, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (code == MAP_FAILED) return false;

    bool ok = true;
    int (*call)(void) = (int (*)(void))code;
    for (unsigned value = 42; value <= 43; value++) {
        code[0] = 0x52800000 | (value << 5); /* mov w0, #value */
        code[1] = 0xd65f03c0; /* ret */
        __builtin___clear_cache((char *)code, (char *)(code + 2));
        if (mprotect(code, (size_t)page_size, PROT_READ | PROT_EXEC) != 0 ||
            call() != (int)value ||
            mprotect(code, (size_t)page_size, PROT_READ | PROT_WRITE) != 0) {
            ok = false;
            break;
        }
    }
    munmap(code, (size_t)page_size);
    return ok;
}

int main(void) {
    struct utsname kernel;
    if (uname(&kernel) != 0) return 1;
    printf("%s %s %s  HWCAP=%#lx HWCAP2=%#lx\n", kernel.sysname, kernel.release,
           kernel.machine, getauxval(AT_HWCAP), getauxval(AT_HWCAP2));

    long page_size = sysconf(_SC_PAGESIZE);
    printf("     %ld bytes\n", page_size);
    result("4 KiB guest pages", page_size == 4096);
    result("AArch64 code generation and instruction-cache invalidation", generated_code(page_size));
    void *rwx = mmap(NULL, (size_t)page_size, PROT_READ | PROT_WRITE | PROT_EXEC,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    result("RWX mapping", rwx != MAP_FAILED);
    if (rwx != MAP_FAILED) munmap(rwx, (size_t)page_size);

    int mem = memfd_create("unios-probe", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    syscall_result("memfd_create", mem);
    if (mem >= 0) {
        syscall_result("memfd seals", fcntl(mem, F_ADD_SEALS, F_SEAL_GROW | F_SEAL_SHRINK));
        close(mem);
    }

    struct clone_args args = { .exit_signal = SIGCHLD };
    long child = syscall(SYS_clone3, &args, sizeof(args));
    if (child == 0) _exit(0);
    syscall_result("clone3", child);
    if (child > 0) waitpid((pid_t)child, NULL, 0);

    long pidfd = syscall(SYS_pidfd_open, getpid(), 0);
    syscall_result("pidfd_open", pidfd);
    if (pidfd >= 0) close((int)pidfd);

    const unsigned long features = getauxval(AT_HWCAP);
    result("AArch64 FEAT_FP and FEAT_CRC32", (features & 1) && (features & (1UL << 7)));
    result("AArch64 LSE atomics", features & (1UL << 8));
    return failures != 0;
}
