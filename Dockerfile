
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
          /usr/local/bin/mtproto-proxy; \
        rm -rf /tmp/MTProxy \
        ;; \
      arm64) \
        git clone --depth 1 \
          https://github.com/TelegramMessenger/MTProxy.git /tmp/MTProxy; \
        sed -i 's/-mpclmul -mcrc32 -march=core2 -mssse3 -msse3//' /tmp/MTProxy/Makefile; \
        sed -i 's/^CFLAGS =/CFLAGS = -fcommon/' /tmp/MTProxy/Makefile; \
        printf '%s\n' '#include "common/cpuid.h"' '#include <string.h>' 'struct cpuid_t my_cpuid;' 'void init_cpuid (void) { memset (&my_cpuid, 0, sizeof (my_cpuid)); }' > /tmp/MTProxy/common/cpuid.c; \
        if make -C /tmp/MTProxy; then \
          install -m 0755 \
            /tmp/MTProxy/objs/bin/mtproto-proxy \
            /usr/local/bin/mtproto-proxy; \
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
