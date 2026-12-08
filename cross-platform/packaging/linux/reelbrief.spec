Name:           reelbrief
Version:        0.1.0
Release:        1%{?dist}
Summary:        Turn local screen and voice recordings into notes and before/after screenshots

License:        Apache-2.0
URL:            https://github.com/vokativ/reelbrief
Source0:        %{url}/archive/refs/tags/v%{version}/%{name}-%{version}.tar.gz

BuildRequires:  cargo >= 1.88
BuildRequires:  rust >= 1.88
# `%check` runs tests that build and read small videos with ffmpeg / ffprobe
BuildRequires:  /usr/bin/ffmpeg
BuildRequires:  /usr/bin/ffprobe
Requires:       /usr/bin/ffmpeg
Requires:       /usr/bin/ffprobe
Recommends:     scrcpy
Recommends:     android-tools

%description
ReelBrief turns local screen and phone recordings into timestamped feedback
notes, before/after screenshots of what changed, and synced mobile device logs.
Everything runs locally with zero cloud uploads.

%prep
%autosetup -n %{name}-%{version}

%build
cd cross-platform
cargo build --release --locked -p reelbrief-cli

%check
cd cross-platform
cargo test --workspace --locked

%install
install -Dm0755 cross-platform/target/release/reelbrief-cli %{buildroot}%{_bindir}/reelbrief-cli
install -Dm0644 cross-platform/packaging/linux/com.reelbrief.app.desktop \
  %{buildroot}%{_datadir}/applications/com.reelbrief.app.desktop
install -Dm0644 cross-platform/packaging/linux/com.reelbrief.app.metainfo.xml \
  %{buildroot}%{_datadir}/metainfo/com.reelbrief.app.metainfo.xml
install -Dm0644 Resources/AppIcon.png \
  %{buildroot}%{_datadir}/icons/hicolor/256x256/apps/com.reelbrief.app.png

%files
%license LICENSE NOTICE
%doc cross-platform/README.md
%{_bindir}/reelbrief-cli
%{_datadir}/applications/com.reelbrief.app.desktop
%{_datadir}/metainfo/com.reelbrief.app.metainfo.xml
%{_datadir}/icons/hicolor/256x256/apps/com.reelbrief.app.png

%changelog
* Sat Dec 05 2026 Vokativ <maintainers@vokativ.dev> - 0.1.0-1
- Initial cross-platform RPM package for ReelBrief
