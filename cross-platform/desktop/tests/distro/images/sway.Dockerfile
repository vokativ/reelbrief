# Generic wlroots: Debian 13's sway (and swaybar, a real StatusNotifier tray host) on a headless output.
FROM reelbrief-distro/debian13
RUN apt-get update && apt-get install -y --no-install-recommends sway grim wayland-utils \
        python3-gi gir1.2-glib-2.0 imagemagick \
    && rm -rf /var/lib/apt/lists/*
