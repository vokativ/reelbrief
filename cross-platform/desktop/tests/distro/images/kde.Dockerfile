# KDE: Arch's Plasma packages (the newest KWin we can get), run headless with `kwin_wayland --virtual`.
FROM reelbrief-distro/arch
RUN pacman -Syu --noconfirm --needed kwin wayland-utils python-gobject spectacle grim imagemagick \
    && pacman -Scc --noconfirm
