FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed base-devel cmake ninja qt6-base qt6-declarative qt6-multimedia qt6-multimedia-ffmpeg qt6-wayland \
        layer-shell-qt qt6-shadertools qt6-svg ttf-dejavu mesa dbus procps-ng \
    && pacman -Scc --noconfirm
