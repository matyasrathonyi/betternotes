#include "NibHangProbe.h"
#include <pthread.h>
#include <string.h>
#include <mach-o/loader.h>

mach_port_t nib_hang_current_thread(void) {
    return pthread_mach_thread_np(pthread_self());
}

#if defined(__arm64__)
/// Removes pointer authentication bits (arm64e system frameworks sign their saved link registers). XPACLRI is in
/// the hint space: a no-op on cores without pointer authentication.
static inline uintptr_t nib_strip(uintptr_t p) {
    register uintptr_t x30 __asm__("x30") = p;
    __asm__ volatile("xpaclri" : "+r"(x30));
    return x30;
}
#else
static inline uintptr_t nib_strip(uintptr_t p) { return p; }
#endif

/// Reads one frame record (saved frame pointer, return address) without faulting.
static int nib_read_frame(uintptr_t fp, uintptr_t frame[2]) {
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof(uintptr_t) * 2,
                                         (vm_address_t)frame, &got);
    return kr == KERN_SUCCESS && got == sizeof(uintptr_t) * 2;
}

int nib_hang_sample(mach_port_t thread, uintptr_t *out, int max) {
    if (max <= 0 || thread == MACH_PORT_NULL || thread == pthread_mach_thread_np(pthread_self())) return -1;
    if (thread_suspend(thread) != KERN_SUCCESS) return -1;
    int n = 0;
    uintptr_t pc = 0, lr = 0, fp = 0;
#if defined(__arm64__)
    arm_thread_state64_t st;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&st, &count) != KERN_SUCCESS) {
        thread_resume(thread);
        return -1;
    }
    pc = (uintptr_t)arm_thread_state64_get_pc(st);
    lr = (uintptr_t)arm_thread_state64_get_lr(st);
    fp = (uintptr_t)arm_thread_state64_get_fp(st);
#elif defined(__x86_64__)
    x86_thread_state64_t st;
    mach_msg_type_number_t count = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, x86_THREAD_STATE64, (thread_state_t)&st, &count) != KERN_SUCCESS) {
        thread_resume(thread);
        return -1;
    }
    pc = (uintptr_t)st.__rip;
    fp = (uintptr_t)st.__rbp;
#else
    thread_resume(thread);
    return -1;
#endif
    out[n++] = nib_strip(pc);
    if (lr && n < max) out[n++] = nib_strip(lr);
    uintptr_t frame[2];
    int first = 1;
    while (fp && (fp & (sizeof(uintptr_t) - 1)) == 0 && n < max) {
        if (!nib_read_frame(fp, frame)) break;
        uintptr_t ret = nib_strip(frame[1]);
        if (ret == 0) break;
        // A function that saved its frame returns to the address the link register still holds: keep one copy.
        if (!(first && lr && ret == nib_strip(lr))) out[n++] = ret;
        first = 0;
        // The stack grows down: the caller's frame is above this one. Anything else ends the walk.
        if (frame[0] <= fp) break;
        fp = frame[0];
    }
    thread_resume(thread);
    return n;
}

int nib_hang_image_uuid(const void *header, uint8_t out[16]) {
    if (!header) return 0;
    const struct mach_header_64 *h = (const struct mach_header_64 *)header;
    if (h->magic != MH_MAGIC_64) return 0;
    const uint8_t *p = (const uint8_t *)(h + 1);
    for (uint32_t i = 0; i < h->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_UUID) {
            memcpy(out, ((const struct uuid_command *)lc)->uuid, 16);
            return 1;
        }
        if (lc->cmdsize == 0) return 0;
        p += lc->cmdsize;
    }
    return 0;
}
