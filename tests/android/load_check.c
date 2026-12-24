/* Loads libsnip36_prover.so on an Android device from a plain process and calls three UniFFI
 * entry points through the C ABI: proves the library resolves, links against nothing but Bionic
 * (libc, libm, libdl) and answers. The proof itself is exercised by the Kotlin smoke test and, on
 * the device, by the spike binary. Built and run by scripts/android-load-check.sh. */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint64_t capacity; uint64_t len; uint8_t *data; } RustBuffer;
typedef struct { int8_t code; RustBuffer errorBuf; } RustCallStatus;

typedef uint32_t (*contract_fn)(void);
typedef uint32_t (*header_len_fn)(RustCallStatus *);
typedef uint64_t (*u64_fn)(RustCallStatus *);
typedef RustBuffer (*version_fn)(RustCallStatus *);
typedef void (*free_fn)(RustBuffer, RustCallStatus *);

static void *sym(void *h, const char *name) {
    void *p = dlsym(h, name);
    if (!p) { fprintf(stderr, "missing symbol %s: %s\n", name, dlerror()); exit(1); }
    return p;
}

int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1] : "libsnip36_prover.so";
    void *h = dlopen(path, RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 1; }
    contract_fn contract = sym(h, "ffi_snip36_prover_uniffi_contract_version");
    header_len_fn header_len = sym(h, "uniffi_snip36_prover_fn_func_header_len");
    u64_fn avail = sym(h, "uniffi_snip36_prover_fn_func_available_memory_bytes");
    u64_fn peak = sym(h, "uniffi_snip36_prover_fn_func_peak_rss_bytes");
    version_fn version = sym(h, "uniffi_snip36_prover_fn_func_version");
    free_fn rb_free = sym(h, "ffi_snip36_prover_rustbuffer_free");

    RustCallStatus st; memset(&st, 0, sizeof st);
    printf("uniffi contract version: %u\n", contract());
    printf("header_len: %u (status %d)\n", header_len(&st), st.code);
    printf("available_memory_bytes: %llu\n", (unsigned long long)avail(&st));
    printf("peak_rss_bytes: %llu\n", (unsigned long long)peak(&st));
    RustBuffer v = version(&st);
    /* UniFFI strings travel as a RustBuffer of UTF-8 bytes. */
    printf("version: %.*s (status %d)\n", (int)v.len, (const char *)v.data, st.code);
    rb_free(v, &st);
    puts(st.code == 0 ? "OK: library loads and answers on this device" : "FAILED");
    return st.code == 0 ? 0 : 1;
}
