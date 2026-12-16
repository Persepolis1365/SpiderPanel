
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# System dependencies
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       build-essential \
       git \
       curl \
       ca-certificates \
       libssl-dev \
       zlib1g-dev \
       pkg-config \
    && rm -rf /var/lib/apt/lists/*

# Detect the target architecture and build MTProxy where supported.
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) \
        git clone --depth 1 \
          https://github.com/TelegramMessenger/MTProxy.git /tmp/MTProxy; \
        if ! make -C /tmp/MTProxy; then \
          make -C /tmp/MTProxy clean || true; \
          echo "ERROR: MTProxy compilation failed on AMD64."; \
          exit 1; \
        fi; \
        install -m 0755 \
          /tmp/MTProxy/objs/bin/mtproto-proxy \
          /usr/local/bin/mtproto-proxy && install -m 0755 /tmp/MTProxy/objs/bin/mtproto-proxy /app/mtproto-proxy; \
        rm -rf /tmp/MTProxy \
        ;; \
      arm64) \
        git clone --depth 1 \
          https://github.com/TelegramMessenger/MTProxy.git /tmp/MTProxy; \
        sed -i 's/-mpclmul//g; s/-mcrc32//g; s/-march=core2//g; s/-mfpmath=sse//g; s/-mssse3//g; s/-msse3//g' /tmp/MTProxy/Makefile; \
        sed -i 's/^CFLAGS =/CFLAGS = -fcommon/' /tmp/MTProxy/Makefile; \
        printf '%s\n' '#include "common/cpuid.h"' '#include <string.h>' 'static kdb_cpuid_t arm_cpuid;' 'kdb_cpuid_t *kdb_cpuid (void) { memset (&arm_cpuid, 0, sizeof (arm_cpuid)); return &arm_cpuid; }' > /tmp/MTProxy/common/cpuid.c; \
        printf '%s\n' '#include "common/crc32c.h"' '#include <string.h>' 'unsigned int crc32c_table[256];' 'static int crc32c_ready;' 'static void crc32c_init (void) { if (crc32c_ready) return; crc32c_ready = 1; for (unsigned i = 0; i < 256; i++) { unsigned c = i; for (int k = 0; k < 8; k++) c = (c & 1) ? 0x82F63B78U ^ (c >> 1) : c >> 1; crc32c_table[i] = c; } }' 'unsigned crc32c_partial_sw (const void *data, long len, unsigned crc) { crc32c_init (); const unsigned char *p = data; while (len-- > 0) crc = crc32c_table[(crc ^ *p++) & 0xff] ^ (crc >> 8); return crc; }' 'crc32_partial_func_t crc32c_partial = crc32c_partial_sw;' 'unsigned crc32c_partial_four_tables (const void *data, long len, unsigned crc) { return crc32c_partial_sw (data, len, crc); }' 'static unsigned gf2_times (unsigned *mat, unsigned vec) { unsigned sum = 0; while (vec) { if (vec & 1) sum ^= *mat; vec >>= 1; mat++; } return sum; }' 'static void gf2_square (unsigned *sq, unsigned *mat) { for (int n = 0; n < 32; n++) sq[n] = gf2_times (mat, mat[n]); }' 'unsigned crc32c_combine_sw (unsigned crc1, unsigned crc2, long len2) { unsigned even[32], odd[32]; odd[0] = 0x82F63B78U; unsigned row = 1; for (int n = 1; n < 32; n++) { odd[n] = row; row <<= 1; } gf2_square (even, odd); gf2_square (odd, even); do { gf2_square (even, odd); if (len2 & 1) crc1 = gf2_times (even, crc1); len2 >>= 1; if (!len2) break; gf2_square (odd, even); if (len2 & 1) crc1 = gf2_times (odd, crc1); len2 >>= 1; } while (len2); return crc1 ^ crc2; }' 'crc32_combine_func_t crc32c_combine = crc32c_combine_sw;' > /tmp/MTProxy/common/crc32c.c; \
        printf '%s\n' '#include "common/crc32.h"' '#include <string.h>' 'static unsigned t32[256];' 'static uint64_t t64[256];' 'static int ready;' 'static void init_tables (void) { if (ready) return; ready = 1; for (unsigned i = 0; i < 256; i++) { unsigned c = i; for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320U ^ (c >> 1) : c >> 1; t32[i] = c; uint64_t d = i; for (int k = 0; k < 8; k++) d = (d & 1) ? 0x95AC9329AC4BC9B5ULL ^ (d >> 1) : d >> 1; t64[i] = d; } }' 'static unsigned partial32 (const void *data, long len, unsigned crc) { init_tables (); const unsigned char *p = data; while (len-- > 0) crc = t32[(crc ^ *p++) & 0xff] ^ (crc >> 8); return crc; }' 'unsigned crc32_partial_four_tables (const void *data, long len, unsigned crc) { return partial32 (data, len, crc); }' 'unsigned crc32_partial_one_table (const void *data, long len, unsigned crc) { return partial32 (data, len, crc); }' 'crc32_partial_func_t crc32_partial = partial32;' 'static uint64_t partial64 (const void *data, long len, uint64_t crc) { init_tables (); const unsigned char *p = data; while (len-- > 0) crc = t64[(crc ^ *p++) & 0xff] ^ (crc >> 8); return crc; }' 'uint64_t crc64_partial_one_table (const void *data, long len, uint64_t crc) { return partial64 (data, len, crc); }' 'uint64_t crc64_partial_clmul (const void *data, long len, uint64_t crc) { return partial64 (data, len, crc); }' 'crc64_partial_func_t crc64_partial = partial64;' 'uint64_t crc64_feed_byte (uint64_t crc, unsigned char byte) { init_tables (); return t64[(crc ^ byte) & 0xff] ^ (crc >> 8); }' 'static unsigned gf2_times32 (unsigned *mat, unsigned vec) { unsigned sum = 0; while (vec) { if (vec & 1) sum ^= *mat; vec >>= 1; mat++; } return sum; }' 'static void gf2_square32 (unsigned *sq, unsigned *mat) { for (int n = 0; n < 32; n++) sq[n] = gf2_times32 (mat, mat[n]); }' 'static unsigned combine32 (unsigned crc1, unsigned crc2, long len2) { unsigned even[32], odd[32]; odd[0] = 0xEDB88320U; unsigned row = 1; for (int n = 1; n < 32; n++) { odd[n] = row; row <<= 1; } gf2_square32 (even, odd); gf2_square32 (odd, even); do { gf2_square32 (even, odd); if (len2 & 1) crc1 = gf2_times32 (even, crc1); len2 >>= 1; if (!len2) break; gf2_square32 (odd, even); if (len2 & 1) crc1 = gf2_times32 (odd, crc1); len2 >>= 1; } while (len2); return crc1 ^ crc2; }' 'unsigned crc32_combine_generic (unsigned a, unsigned b, long l) { return combine32 (a, b, l); }' 'crc32_combine_func_t crc32_combine = combine32;' 'static uint64_t gf2_times64 (uint64_t *mat, uint64_t vec) { uint64_t sum = 0; while (vec) { if (vec & 1) sum ^= *mat; vec >>= 1; mat++; } return sum; }' 'void crc64_gf2_matrix_times (uint64_t *res, uint64_t *mat, uint64_t vec) { *res = gf2_times64 (mat, vec); }' 'void crc64_gf2_matrix_square (uint64_t *sq, uint64_t *mat) { for (int n = 0; n < 64; n++) sq[n] = gf2_times64 (mat, mat[n]); }' 'static uint64_t combine64 (uint64_t crc1, uint64_t crc2, long len2) { uint64_t even[64], odd[64]; odd[0] = 0x95AC9329AC4BC9B5ULL; uint64_t row = 1; for (int n = 1; n < 64; n++) { odd[n] = row; row <<= 1; } crc64_gf2_matrix_square (even, odd); crc64_gf2_matrix_square (odd, even); do { crc64_gf2_matrix_square (even, odd); if (len2 & 1) crc1 = gf2_times64 (even, crc1); len2 >>= 1; if (!len2) break; crc64_gf2_matrix_square (odd, even); if (len2 & 1) crc1 = gf2_times64 (odd, crc1); len2 >>= 1; } while (len2); return crc1 ^ crc2; }' 'uint64_t crc64_combine_clmul (uint64_t a, uint64_t b, long l) { return combine64 (a, b, l); }' 'uint64_t crc64_combine_generic (uint64_t a, uint64_t b, long l) { return combine64 (a, b, l); }' 'crc64_combine_func_t crc64_combine = combine64;' 'void crc64_compute_powers_generic (uint64_t *powers, int n, unsigned poly) { (void) poly; uint64_t odd[64], even[64]; odd[0] = 0x95AC9329AC4BC9B5ULL; uint64_t row = 1; for (int i = 1; i < 64; i++) { odd[i] = row; row <<= 1; } for (int i = 0; i < n; i++) { crc64_gf2_matrix_square (even, odd); memcpy (powers + i * 64, even, sizeof (even)); memcpy (odd, even, sizeof (odd)); } }' 'void crc64_compute_powers (uint64_t *powers, int n) { crc64_compute_powers_generic (powers, n, 0); }' 'int crc32_check_and_repair (void *input_, int len, unsigned *input_crc32, int force_exit) { unsigned char *input = input_; (void) force_exit; unsigned crc = partial32 (input, len, 0xffffffffU) ^ 0xffffffffU; if (crc == *input_crc32) return 0; for (long i = 0; i < len; i++) for (int b = 0; b < 8; b++) { input[i] ^= 1U << b; if ((partial32 (input, len, 0xffffffffU) ^ 0xffffffffU) == *input_crc32) return 1; input[i] ^= 1U << b; } for (int b = 0; b < 32; b++) if ((crc ^ (1U << b)) == *input_crc32) { *input_crc32 = crc; return 2; } *input_crc32 = crc; return -1; }' 'int crc32_check_and_repair_bit (void *input, int len, unsigned *input_crc32, int force_exit) { return crc32_check_and_repair (input, len, input_crc32, force_exit); }' > /tmp/MTProxy/common/crc32.c; \
        grep -rl 'sys/io.h' --include='*.c' --include='*.h' /tmp/MTProxy | xargs sed -i '/sys\/io.h/d'; \
        sed -i 's/asm volatile ("mfence": : :"memory");/__sync_synchronize ();/' /tmp/MTProxy/common/server-functions.h; \
        sed -i 's/#if defined(__i386__)/#if defined(__aarch64__)\nstatic inline unsigned long long rdtsc (void) { unsigned long long x; __asm__ volatile ("mrs %0, cntvct_el0" : "=r" (x)); return x; }\n#elif defined(__i386__)/' /tmp/MTProxy/common/precise-time.h; \
        if make -C /tmp/MTProxy; then \
          install -m 0755 \
            /tmp/MTProxy/objs/bin/mtproto-proxy \
            /usr/local/bin/mtproto-proxy && install -m 0755 /tmp/MTProxy/objs/bin/mtproto-proxy /app/mtproto-proxy; \
        else \
          echo "WARNING: MTProxy build failed on ARM64; sponsor engine disabled, direct fallback."; \
        fi; \
        rm -rf /tmp/MTProxy \
        ;; \
      *) \
        echo "Unsupported architecture: $arch"; \
        exit 1 \
        ;; \
    esac

# Python dependencies
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

# Application source
COPY . .

# Fail early if the main Python modules contain syntax errors.
RUN python -m py_compile main.py twp.py vercel_relay.py relays.py

EXPOSE 8080
EXPOSE 443

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080"]
