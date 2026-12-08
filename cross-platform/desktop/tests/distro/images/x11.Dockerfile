# Linux Mint 22.3: Xvfb with muffin (Cinnamon's window manager), plus openbox as the plain-WM fallback.
FROM reelbrief-distro/mint22
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends xvfb x11-utils x11-apps xdotool imagemagick \
        openbox muffin cinnamon cinnamon-settings-daemon python3-gi gir1.2-glib-2.0 dbus-x11 \
    && rm -rf /var/lib/apt/lists/*
