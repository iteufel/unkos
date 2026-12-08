FROM debian@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update && apt-get install -y --no-install-recommends \
    bc bison build-essential ca-certificates cmake curl flex git libedit-dev libffi-dev \
    libcurl4-openssl-dev libncurses-dev libxml2-dev libzstd-dev ninja-build python3 rsync \
    zlib1g-dev xz-utils clang-22=1:22.1.8-1~deb13u5 lld-22=1:22.1.8-1~deb13u5 \
    llvm-22=1:22.1.8-1~deb13u5 llvm-22-dev=1:22.1.8-1~deb13u5 \
    && rm -rf /var/lib/apt/lists/*
ENV PATH="/usr/lib/llvm-22/bin:${PATH}"
