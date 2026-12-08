FROM debian@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update && apt-get install -y --no-install-recommends \
    binutils-x86-64-linux-gnu ca-certificates curl erofs-utils=1.8.6-1 \
    gnupg makepkg pacman-package-manager=7.0.0-1+b1 python3 xz-utils zstd \
    && rm -rf /var/lib/apt/lists/*
