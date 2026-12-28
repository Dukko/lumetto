FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=UTC \
    HOME=/home/ubuntu \
    DISPLAY=:99 \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/dbus-skykeep \
    XDG_RUNTIME_DIR=/tmp/xdg-ubuntu \
    WEBKIT_DISABLE_COMPOSITING_MODE=1 \
    WEBKIT_DISABLE_DMABUF_RENDERER=1

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    dbus \
    dbus-x11 \
    fonts-dejavu-core \
    gnome-keyring \
    libsecret-tools \
    novnc \
    openbox \
    procps \
    websockify \
    x11-utils \
    x11vnc \
    xvfb \
    && rm -rf /var/lib/apt/lists/*

# Skykeep v0.4.1+ includes --edit-reminder and --delete-reminder (Skykeep PR #735).
ARG TARGETARCH
ARG SKYKEEP_VERSION=0.4.1
ARG SKYKEEP_DEB_URL=""
ARG SKYKEEP_DEB_SHA256=""
ARG SKYKEEP_DEB_SHA256_AMD64=5568f40093d753bdd3ed7ec2b52d00e0039c682e76d4f0a546e46eaf46780d9c
ARG SKYKEEP_DEB_SHA256_ARM64=acdc80aeb975c2a34710d078576c8cd7df030b788ea1a2d7d8b0915c973820d5
RUN set -eu \
    && arch="${TARGETARCH:-$(dpkg --print-architecture)}" \
    && if [ -n "${SKYKEEP_DEB_URL}" ]; then \
         url="${SKYKEEP_DEB_URL}"; \
         sha256="${SKYKEEP_DEB_SHA256}"; \
         if [ -z "${sha256}" ]; then \
           echo "SKYKEEP_DEB_SHA256 is required when overriding SKYKEEP_DEB_URL." >&2; \
           exit 1; \
         fi; \
       else \
         case "${arch}" in \
           amd64) sha256="${SKYKEEP_DEB_SHA256:-${SKYKEEP_DEB_SHA256_AMD64}}" ;; \
           arm64) sha256="${SKYKEEP_DEB_SHA256:-${SKYKEEP_DEB_SHA256_ARM64}}" ;; \
           *) echo "Unsupported architecture for Skykeep .deb: ${arch}" >&2; exit 1 ;; \
         esac; \
         url="https://github.com/YashwanthKamireddi/Skykeep/releases/download/v${SKYKEEP_VERSION}/Skykeep-linux-${arch}.deb"; \
       fi \
    && apt-get update \
    && curl -fsSL -o /tmp/skykeep.deb "${url}" \
    && echo "${sha256}  /tmp/skykeep.deb" | sha256sum -c - \
    && apt-get install -y --no-install-recommends /tmp/skykeep.deb \
    && rm -f /tmp/skykeep.deb \
    && rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY skykeep-cli.sh /usr/local/bin/skykeep-cli
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/skykeep-cli \
    && mkdir -p /home/ubuntu \
    && chown -R ubuntu:ubuntu /home/ubuntu

USER ubuntu
WORKDIR /home/ubuntu

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
