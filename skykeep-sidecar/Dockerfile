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

# Bump SKYKEEP_DEB_URL and SKYKEEP_DEB_SHA256 to the release following v0.4.0 once published
# to pick up --edit-reminder and --delete-reminder (Skykeep PR #735).
ARG SKYKEEP_DEB_URL=https://github.com/YashwanthKamireddi/Skykeep/releases/download/v0.2.1/Skykeep-linux-amd64.deb
ARG SKYKEEP_DEB_SHA256=b7fb2ce364db5afbd3c7ca13b7fd923e3950d04ba4128814b884bad085d04f8d
RUN apt-get update \
    && curl -fsSL -o /tmp/skykeep.deb "${SKYKEEP_DEB_URL}" \
    && echo "${SKYKEEP_DEB_SHA256}  /tmp/skykeep.deb" | sha256sum -c - \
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
