
Name:           oculus-panel-sound
Version:        27.0
Release:        %autorelease -b 13
Summary:        Sound indicator for the panel
License:        GPL-2.0-or-later AND GPL-3.0-or-later AND LGPL-2.0-or-later AND LGPL-2.1-or-later
URL:            https://github.com/oculus-desktop/oculus-panel-sound
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  meson
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  sassc
BuildRequires:  git
BuildRequires:  pkgconfig(gio-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-9)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(gtk4-wayland)
BuildRequires:  pkgconfig(libcanberra)
BuildRequires:  pkgconfig(libnotify)
BuildRequires:  pkgconfig(libpulse)
BuildRequires:  pkgconfig(libpulse-mainloop-glib)
BuildRequires:  pkgconfig(orbylispanel)
BuildRequires:  dbus-daemon
BuildRequires:  xorg-x11-server-Xvfb

%description
The panel indicator that sets the volume, chooses devices and controls what is
playing.

It originated at elementary OS (https://github.com/elementary/panel-sound) and
is now maintained by Oculus Desktop.

%prep
%autosetup

%build
%meson 
%meson_build

%install
%meson_install
%find_lang com.oculusdesktop.panel.sound

%check
# as the repositories' CI runs them: a virtual X display, no accessibility bus, software rendering
export LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GDK_BACKEND=x11
export XDG_RUNTIME_DIR="$(mktemp -d)"
# the tests that decode images need glycin's sandbox, which a build root cannot start
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- meson test -C %{_vpath_builddir} --print-errorlogs --timeout-multiplier 3 \
    $(meson test -C %{_vpath_builddir} --list | grep -vE ':players$')

%files -f com.oculusdesktop.panel.sound.lang
%license COPYING
%{_libdir}/orbylispanel/
%{_datadir}/glib-2.0/schemas/io.elementary.desktop.wingpanel.sound.gschema.xml
%{_metainfodir}/com.oculusdesktop.wingpanel.sound.metainfo.xml

%changelog
%autochangelog
