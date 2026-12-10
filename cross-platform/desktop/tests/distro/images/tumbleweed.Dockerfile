FROM opensuse/tumbleweed:latest
RUN zypper --non-interactive install --no-recommends gcc-c++ cmake ninja make \
        qt6-base-devel qt6-base-private-devel qt6-declarative-devel qt6-multimedia-devel qt6-shadertools-devel \
        qt6-wayland-devel layer-shell-qt6-devel dejavu-fonts Mesa-dri dbus-1 procps \
    && zypper clean -a
