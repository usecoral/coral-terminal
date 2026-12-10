// Coral's own crash note. See CoralCrashHandler.h and docs/15-crash-reports.md.
//
// Everything that runs inside the signal handler is async-signal-safe: access, open, write, close, sigaction, raise,
// getpid, time, and vm_read_overwrite (a Mach call that fails instead of faulting on a bad address). No malloc,
// no locks, no Objective-C or Swift. All buffers are static and filled before any crash.
//
// What the note holds: the signal, its code and fault address, the crashed thread's return addresses (walked
// from the frame pointers) and, for each image those addresses fall in, its load address, size and path. The
// next launch turns that into a report through an allow-list (CrashReportBuilder), shows it, and sends it only
// when the user says so. Nothing here touches the network.

#include "CoralCrashHandler.h"

#include <TargetConditionals.h>
#if TARGET_OS_OSX

#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define CORAL_MAX_PATH 1024
#define CORAL_MAX_HEADER 512
#define CORAL_MAX_IMAGES 2048
#define CORAL_IMAGE_PATH 200
#define CORAL_MAX_FRAMES 128
#define CORAL_ALT_STACK (128 * 1024)

static const int coral_signals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP, SIGABRT, SIGSYS };
#define CORAL_SIGNAL_COUNT (sizeof(coral_signals) / sizeof(coral_signals[0]))

static char coral_path[CORAL_MAX_PATH];
static char coral_header[CORAL_MAX_HEADER];
// While a file is at this path, no note is written (`coral_crash_set_off_path`).
static char coral_off_path[CORAL_MAX_PATH];
static char coral_exception[128];
static struct sigaction coral_previous[CORAL_SIGNAL_COUNT];
static atomic_bool coral_installed = false;
static atomic_bool coral_handling = false;

// Loaded images, appended by dyld's add-image callback (outside any signal). An entry is complete before the
// count that covers it is published, so the handler only reads finished entries.
typedef struct {
    uintptr_t base;
    uintptr_t size;
    char path[CORAL_IMAGE_PATH];
} coral_image;

static coral_image coral_images[CORAL_MAX_IMAGES];
static atomic_int coral_image_count = 0;
static atomic_bool coral_images_registered = false;

static uintptr_t coral_text_size(const struct mach_header *header) {
    if (header->magic != MH_MAGIC_64) return 0;
    const uint8_t *cursor = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)cursor;
            if (strncmp(segment->segname, "__TEXT", 16) == 0) return (uintptr_t)segment->vmsize;
        }
        cursor += command->cmdsize;
    }
    return 0;
}

static void coral_add_image(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    static atomic_int next_slot = 0;
    Dl_info info;
    if (dladdr(header, &info) == 0 || info.dli_fname == NULL) return;
    // The callback can run on any thread that loads a library: claim a slot, fill it, then publish it.
    int slot = atomic_fetch_add(&next_slot, 1);
    if (slot >= CORAL_MAX_IMAGES) return;
    coral_images[slot].base = (uintptr_t)header;
    coral_images[slot].size = coral_text_size(header);
    strlcpy(coral_images[slot].path, info.dli_fname, CORAL_IMAGE_PATH);
    // Publish in order: wait until every earlier slot is published, then cover this one.
    int expected = slot;
    while (!atomic_compare_exchange_weak(&coral_image_count, &expected, slot + 1)) expected = slot;
}

// ---- Writing, async-signal-safe ----------------------------------------------------------------------------

static void coral_write(int fd, const char *s) {
    size_t length = strlen(s);
    while (length > 0) {
        ssize_t written = write(fd, s, length);
        if (written <= 0) return;
        s += written;
        length -= (size_t)written;
    }
}

static void coral_write_hex(int fd, uint64_t value) {
    char buffer[19];
    int i = 18;
    buffer[i] = '\0';
    do {
        buffer[--i] = "0123456789abcdef"[value & 0xf];
        value >>= 4;
    } while (value != 0 && i > 2);
    buffer[--i] = 'x';
    buffer[--i] = '0';
    coral_write(fd, buffer + i);
}

static void coral_write_dec(int fd, int64_t value) {
    char buffer[24];
    int i = 23;
    buffer[i] = '\0';
    bool negative = value < 0;
    uint64_t magnitude = negative ? (uint64_t)(-(value + 1)) + 1 : (uint64_t)value;
    do {
        buffer[--i] = (char)('0' + magnitude % 10);
        magnitude /= 10;
    } while (magnitude != 0 && i > 1);
    if (negative) buffer[--i] = '-';
    coral_write(fd, buffer + i);
}

static void coral_line(int fd, const char *key, int64_t value) {
    coral_write(fd, key);
    coral_write(fd, " ");
    coral_write_dec(fd, value);
    coral_write(fd, "\n");
}

static bool coral_read(uintptr_t address, void *into, size_t size) {
    vm_size_t read = 0;
    kern_return_t result = vm_read_overwrite(mach_task_self(), (vm_address_t)address, (vm_size_t)size,
                                             (vm_address_t)into, &read);
    return result == KERN_SUCCESS && read == size;
}

// Return addresses on arm64e carry a pointer signature in the high bits; user addresses fit in 47 bits.
static uintptr_t coral_strip(uintptr_t address) { return address & 0x00007FFFFFFFFFFFULL; }

static int coral_image_for(uintptr_t pc, int count) {
    for (int i = 0; i < count; i++) {
        if (pc >= coral_images[i].base && pc < coral_images[i].base + coral_images[i].size) return i;
    }
    return -1;
}

static void coral_handler(int sig, siginfo_t *info, void *context) {
    bool already = atomic_exchange(&coral_handling, true);
    bool off = coral_off_path[0] != '\0' && access(coral_off_path, F_OK) == 0;
    if (!already && !off && coral_path[0] != '\0') {
        int fd = open(coral_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (fd >= 0) {
            coral_write(fd, "coral-crash 1\n");
            coral_write(fd, coral_header);
            coral_line(fd, "pid", getpid());
            coral_line(fd, "time", (int64_t)time(NULL));
            coral_line(fd, "signal", sig);
            coral_line(fd, "code", info ? info->si_code : 0);
            coral_write(fd, "address ");
            coral_write_hex(fd, info ? (uint64_t)(uintptr_t)info->si_addr : 0);
            coral_write(fd, "\n");
            if (coral_exception[0] != '\0') {
                coral_write(fd, "exception ");
                coral_write(fd, coral_exception);
                coral_write(fd, "\n");
            }

            uintptr_t frames[CORAL_MAX_FRAMES];
            int count = 0;
            ucontext_t *uc = (ucontext_t *)context;
            if (uc != NULL && uc->uc_mcontext != NULL) {
#if defined(__arm64__)
                uintptr_t pc = coral_strip((uintptr_t)uc->uc_mcontext->__ss.__pc);
                uintptr_t lr = coral_strip((uintptr_t)uc->uc_mcontext->__ss.__lr);
                uintptr_t fp = (uintptr_t)uc->uc_mcontext->__ss.__fp;
                frames[count++] = pc;
                if (lr != 0 && lr != pc) frames[count++] = lr;
#elif defined(__x86_64__)
                uintptr_t pc = (uintptr_t)uc->uc_mcontext->__ss.__rip;
                uintptr_t fp = (uintptr_t)uc->uc_mcontext->__ss.__rbp;
                frames[count++] = pc;
#else
                uintptr_t fp = 0;
#endif
                // Each frame record is {previous fp, return address}.
                while (fp != 0 && count < CORAL_MAX_FRAMES) {
                    uintptr_t record[2];
                    if (!coral_read(fp, record, sizeof record)) break;
                    uintptr_t ret = coral_strip(record[1]);
                    if (ret == 0) break;
                    if (count == 0 || frames[count - 1] != ret) frames[count++] = ret;
                    if (record[0] <= fp) break;  // The stack grows down; a frame chain only goes up.
                    fp = record[0];
                }
            }
            for (int i = 0; i < count; i++) {
                coral_write(fd, "frame ");
                coral_write_hex(fd, frames[i]);
                coral_write(fd, "\n");
            }

            // The images the frames fall in, each once.
            int images = atomic_load(&coral_image_count);
            for (int i = 0; i < count; i++) {
                int index = coral_image_for(frames[i], images);
                if (index < 0) continue;
                bool seen = false;
                for (int j = 0; j < i; j++) {
                    if (coral_image_for(frames[j], images) == index) { seen = true; break; }
                }
                if (seen) continue;
                coral_write(fd, "image ");
                coral_write_hex(fd, coral_images[index].base);
                coral_write(fd, " ");
                coral_write_hex(fd, coral_images[index].size);
                coral_write(fd, " ");
                coral_write(fd, coral_images[index].path);
                coral_write(fd, "\n");
            }
            coral_write(fd, "end\n");
            close(fd);
        }
    }

    // Hand the signal back to whatever handled it before (usually the default action), so the process dies
    // as it would have and macOS writes its own report from the original fault.
    for (size_t i = 0; i < CORAL_SIGNAL_COUNT; i++) {
        if (coral_signals[i] == sig) sigaction(sig, &coral_previous[i], NULL);
    }
    raise(sig);
}

bool coral_crash_install(const char *path, const char *header) {
    if (path == NULL || header == NULL) return false;
    if (strlen(path) >= CORAL_MAX_PATH || strlen(header) >= CORAL_MAX_HEADER) return false;
    strlcpy(coral_path, path, CORAL_MAX_PATH);
    strlcpy(coral_header, header, CORAL_MAX_HEADER);

    if (!atomic_exchange(&coral_images_registered, true)) {
        // Also calls back once for every image already loaded.
        _dyld_register_func_for_add_image(coral_add_image);
    }
    if (atomic_load(&coral_installed)) return true;

    // A stack of its own, so a stack overflow on the main thread can still be noted.
    static void *alternate = NULL;
    if (alternate == NULL) alternate = malloc(CORAL_ALT_STACK);
    if (alternate != NULL) {
        stack_t stack = { .ss_sp = alternate, .ss_size = CORAL_ALT_STACK, .ss_flags = 0 };
        sigaltstack(&stack, NULL);
    }

    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_sigaction = coral_handler;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < CORAL_SIGNAL_COUNT; i++) {
        sigaction(coral_signals[i], &action, &coral_previous[i]);
    }
    atomic_store(&coral_installed, true);
    return true;
}

void coral_crash_uninstall(void) {
    if (!atomic_exchange(&coral_installed, false)) return;
    for (size_t i = 0; i < CORAL_SIGNAL_COUNT; i++) {
        sigaction(coral_signals[i], &coral_previous[i], NULL);
    }
    coral_path[0] = '\0';
}

bool coral_crash_set_off_path(const char *path) {
    if (path == NULL || strlen(path) >= CORAL_MAX_PATH) return false;
    strlcpy(coral_off_path, path, CORAL_MAX_PATH);
    return true;
}

void coral_crash_note_exception(const char *name) {
    if (name == NULL) return;
    strlcpy(coral_exception, name, sizeof coral_exception);
}

#endif
