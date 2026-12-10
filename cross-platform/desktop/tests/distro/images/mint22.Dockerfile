FROM linuxmintd/mint22.3-amd64
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends build-essential cmake ninja-build \
        qt6-base-dev qt6-base-private-dev qt6-declarative-dev qt6-declarative-dev-tools qt6-multimedia-dev qt6-wayland \
        qt6-wayland-dev libgl1-mesa-dev libxkbcommon-dev \
        qml6-module-qtquick qml6-module-qtquick-window qml6-module-qtquick-shapes qml6-module-qtquick-dialogs \
        qml6-module-qtqml qml6-module-qtqml-models qml6-module-qtqml-workerscript qml6-module-qtquick-templates qml6-module-qtquick-layouts \
        fonts-dejavu-core libgl1-mesa-dri dbus procps ca-certificates \
    && rm -rf /var/lib/apt/lists/*
# Optional: only some releases package the Qt 6 build of layer-shell-qt. The app builds without it.
RUN apt-get update && (apt-get install -y --no-install-recommends liblayershellqtinterface-dev \
        || echo 'layer-shell-qt (Qt 6) is not packaged on this release') ; rm -rf /var/lib/apt/lists/*
