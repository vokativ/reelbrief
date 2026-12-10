FROM fedora:44
RUN dnf -y install --setopt=install_weak_deps=False gcc-c++ cmake ninja-build make \
        qt6-qtbase-devel qt6-qtbase-private-devel qt6-qtdeclarative-devel qt6-qtmultimedia-devel qt6-qtshadertools-devel \
        qt6-qtwayland qt6-qtwayland-devel layer-shell-qt-devel dejavu-sans-fonts mesa-dri-drivers \
        dbus-daemon procps-ng \
    && dnf clean all
