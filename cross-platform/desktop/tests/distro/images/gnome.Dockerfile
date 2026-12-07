# GNOME: Fedora's gnome-shell/mutter, run headless with `gnome-shell --headless --virtual-monitor`.
FROM reelbrief-distro/fedora
RUN dnf -y install --setopt=install_weak_deps=False gnome-shell mutter wayland-utils python3-gobject \
        gnome-session gnome-shell-extension-appindicator grim ImageMagick glib2 gsettings-desktop-schemas adwaita-icon-theme \
    && dnf clean all
