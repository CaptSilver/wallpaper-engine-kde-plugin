Name:    wallpaper-engine-kde-plugin-qt6
Version: 1.6.0
Release: 1%{?dist}
Summary: A KDE wallpaper plugin integrating Wallpaper Engine (Plasma 6)

License: GPL-2.0-only
URL:     https://github.com/captsilver/wallpaper-engine-kde-plugin

# Built from a source tarball.  tools/scripts/make-srpm.sh produces it and
# stamps the real Version above -- the value in-tree is only the base, so that
# this spec stays parseable on its own (`rpmspec -q`, `dnf builddep`).
#
# The tarball must carry the recursed submodules: src/backend_scene has seven
# of its own, and the %%files licence rules below read third_party/*/LICENSE
# straight out of the tree.
Source0: %{name}-%{version}.tar.gz

# Optional %%check section (display-free + bus-free unit tests).  Opt in with
# `rpmbuild --with check`; the fast-path build is unchanged.
%bcond_with check

# The gettext catalog name.  po/Messages.sh extracts strings into
# <domain>.pot, translators return po/<lang>/<domain>.po, and ki18n_install
# compiles those into <domain>.mo under %%{_datadir}/locale.
%global l10n_domain plasma_wallpaper_com.github.captsilver.wallpaperEngineKde

# Dependencies are declared as cmake()/pkgconfig() capabilities rather than
# package names.  The three distros this builds for share almost no names for
# the same libraries -- lz4-devel on Fedora is liblz4-devel on openSUSE and
# lib64lz4-devel on Mageia -- but they all generate the same capabilities from
# the .cmake and .pc files they ship.  Capabilities are what let one spec serve
# every chroot without a thicket of %%if branches.
BuildRequires: cmake
BuildRequires: extra-cmake-modules
BuildRequires: clang
BuildRequires: cmake(VulkanHeaders)
BuildRequires: cmake(VulkanLoader)
BuildRequires: cmake(Plasma)
BuildRequires: cmake(PlasmaActivities)
BuildRequires: cmake(KF6CoreAddons)
BuildRequires: cmake(KF6Package)
BuildRequires: cmake(KF6Config)
BuildRequires: cmake(KF6Notifications)
BuildRequires: cmake(KF6Crash)
BuildRequires: cmake(KF6GlobalAccel)
BuildRequires: cmake(KF6XmlGui)
BuildRequires: cmake(KF6I18n)
BuildRequires: cmake(Qt6Core)
BuildRequires: cmake(Qt6DBus)
BuildRequires: cmake(Qt6Network)
BuildRequires: cmake(Qt6Gui)
BuildRequires: cmake(Qt6Quick)
BuildRequires: cmake(Qt6Qml)
BuildRequires: cmake(Qt6WebChannel)
# src/CMakeLists.txt asks for both WebEngine components, and openSUSE splits
# WebEngine into per-module packages, so request each capability separately.
BuildRequires: cmake(Qt6WebEngineCore)
BuildRequires: cmake(Qt6WebEngineQuick)
BuildRequires: pkgconfig(liblz4)
BuildRequires: pkgconfig(mpv)
BuildRequires: pkgconfig(freetype2)
BuildRequires: pkgconfig(fontconfig)
BuildRequires: pkgconfig(libpulse)
# EGL/GL/GBM drive the hardware video-texture decoder.  pkg_check_modules treats
# them as optional, so leaving them undeclared yields a quietly degraded package
# at a zero exit status instead of a build failure.  On openSUSE they arrive
# transitively through mpv.pc, which is not something to depend on.
BuildRequires: pkgconfig(gl)
BuildRequires: pkgconfig(egl)
BuildRequires: pkgconfig(gbm)

%if 0%{?fedora} || 0%{?rhel}
# src/backend_mpv/CMakeLists.txt reads Qt6Gui_PRIVATE_INCLUDE_DIRS.  Fedora splits
# the private headers into their own package, and so does everything rebuilt from
# it -- RHEL 10 and the AlmaLinux / Rocky / CentOS Stream rebuilds, where the
# package sits in CRB rather than the default repos.  openSUSE and Mageia ship the
# private headers inside the ordinary Qt6 devel packages, so asking for a separate
# one there is unresolvable.
BuildRequires: qt6-qtbase-private-devel
%endif

%if %{with check}
BuildRequires: cmake(Qt6Test)
BuildRequires: cmake(Qt6QuickTest)
BuildRequires: nodejs
# The mutation-tooling self-test under tests/scripts reads the test targets out
# of tests/CMakeLists.txt with a python helper.
BuildRequires: python3
%endif

# rpm derives the library dependencies from the plugin's DT_NEEDED entries, so
# what it cannot see is what gets named here: the Plasma shell that hosts the
# wallpaper, and the QML import modules loaded by name at runtime.
#
# main.qml instantiates WindowModel and PowerSource unconditionally and both wrap
# Plasma5Support.DataSource, so a missing plasma5support means the root item never
# creates and the desktop draws no wallpaper at all.  It reaches the machine
# anyway today, but only because plasma-workspace requires the `plasmashell`
# capability that plasma-desktop happens to provide -- not a chain worth betting
# the whole plugin on.  QtMultimedia is the video-backend fallback (main.xml
# defaults VideoBackend to Mpv), so it stays weak.  WindowModel imports
# org.kde.kwindowsystem (Show Desktop state); openSUSE ships that module in
# kf6-kwindowsystem-imports, which plasma6-workspace does not require.
%if 0%{?suse_version}
Requires: plasma6-workspace
Requires: plasma5support6
Requires: kf6-kwindowsystem-imports
Requires: qt6-webchannel-imports
Recommends: gstreamer-plugins-libav
Recommends: qt6-multimedia-imports
Recommends: qt6-webengine-imports
%else
%if 0%{?mageia}
Requires: plasma-workspace
Requires: plasma5support
Requires: kwindowsystem
Requires: qtwebchannel6
Recommends: gstreamer1.0-libav
Recommends: qtmultimedia6
# The QtWebEngine QML import lives in qtwebengine6.  lib64qt6webenginequick6 is
# only libQt6WebEngineQuick.so.6, and the dependency runs module -> library, so
# naming the library gets you no import.
Recommends: qtwebengine6
%else
Requires: plasma-workspace
Requires: plasma5support
Requires: kf6-kwindowsystem
Requires: mpv-libs
Requires: lz4
Requires: qt6-qtwebchannel
# Not a linkage dependency and not source-visible: dropping it breaks
# rpm-ostree install on Bazzite. Install-time validated, so leave it be.
# No equivalent failure has been seen on openSUSE or Mageia, so it stays
# Fedora-only rather than being copied across on faith.
Requires: glew
Requires: kf6-knotifications
Requires: kf6-kcrash
Requires: kf6-kglobalaccel
Requires: kf6-ki18n
Recommends: gstreamer1-libav
Recommends: qt6-qtmultimedia
Recommends: qt6-qtwebengine
%endif
%endif
Suggests: pipewire-pulseaudio
Suggests: vulkan-tools

%global _enable_debug_package 0
%global debug_package %{nil}

%description
A wallpaper plugin integrating Wallpaper Engine into KDE Plasma 6 wallpaper
settings. This is the RainyPixel fork with native C++ file operations
(no Python dependency), fixed KDE 6.5+ theme reactivity, and Plasma 6 / Qt6
support.

%prep
%autosetup -n %{name}-%{version}

%build
export CC=clang
export CXX=clang++
cmake -B _build \
      -S . \
      -DCMAKE_BUILD_TYPE=Release \
      %{?with_check:-DBUILD_TESTS=ON}
cmake --build _build -- %{?_smp_mflags}

%install
DESTDIR=%{buildroot} cmake --install _build \
      --prefix %{_prefix}

# ki18n_install stages %%{_datadir}/locale on every build, translations or not,
# so the first .po anyone lands would otherwise arrive as a file no %%files
# entry claims, and rpm aborts on unpackaged files.  %%find_lang collects the
# catalogs into a file list %%files reads.  --all-name so a catalog renamed
# upstream is still collected.
#
# While po/ holds nothing but the .pot -- today -- there is nothing to collect:
# find-lang.sh exits 1 and writes an empty list, which rpm rejects just as hard
# ("Empty %%files file"), and it counts comment lines as empty too.  So the
# fallback writes one real entry that claims nothing: the staged locale
# directory is empty, and excluding it is what we mean anyway.
%find_lang %{l10n_domain} --all-name \
    || echo '%%exclude %{_datadir}/locale' > %{l10n_domain}.lang

%check
%if %{with check}
# Run only the bus-free, display-free C++ tests in the RPM build chroot.
# Display-dependent suites (qmltestrunner) are labelled DISPLAY_NEEDED in
# tests/CMakeLists.txt; D-Bus-needing suites are labelled DBUS_NEEDED.  Both
# excluded here; the full-environment suite is covered by the local preflight
# gate on the developer side.
ctest --test-dir _build/tests \
      --output-on-failure \
      --label-exclude 'DISPLAY_NEEDED|DBUS_NEEDED'
%endif

%files -f %{l10n_domain}.lang
# The project's LICENSE + every vendored third-party license is installed by
# cmake under ${_datadir}/wek/licenses/.  Listing the directory once via
# %%license captures the project LICENSE (at wek/licenses/LICENSE) AND each
# per-library subdir AND THIRD_PARTY_LICENSES.md.  A previous standalone
# `%%license LICENSE` line tried to also stage the project license at the
# distro-standard /usr/share/licenses/<pkg>/LICENSE path, but cmake doesn't
# install there — rpmbuild then failed to find the file.  The wek/licenses
# tree is the single source of truth.
%license %{_datadir}/wek/licenses
# QML plugin (single payload directory under /usr/lib64).
%dir %{_libdir}/qt6
%dir %{_libdir}/qt6/qml
%dir %{_libdir}/qt6/qml/com
%dir %{_libdir}/qt6/qml/com/github
%dir %{_libdir}/qt6/qml/com/github/captsilver
%{_libdir}/qt6/qml/com/github/captsilver/wallpaperEngineKde/
# Plasma wallpaper package.
%dir %{_datadir}/plasma
%dir %{_datadir}/plasma/wallpapers
%{_datadir}/plasma/wallpapers/com.github.captsilver.wallpaperEngineKde/
# /usr/share/wek itself; everything under it is the licenses tree %%license claims.
%dir %{_datadir}/wek
# D-Bus introspection XML for the WallpaperEngine control surface.
%{_datadir}/dbus-1/interfaces/com.github.captsilver.WallpaperEngine.xml
# KNotification event taxonomy (System Settings -> Notifications -> Wallpaper Engine).
%{_datadir}/knotifications6/wek.notifyrc

%changelog
* Wed Dec 30 2026 packager - 1.6.0-1
- Auto-pause during Feral GameMode or active VR runtimes (vrcompositor,
  wivrn-server, monado-service) via the new PauseOnGameModeOrVr setting
  (enabled by default), and stop pausing on the NoCharge battery state.
- Evict managed scene render targets after 15 s of sustained pause
  (configurable via WEKDE_PAUSE_EVICT_MS) and recreate them on resume so
  fullscreen games and VR reclaim VRAM.
- Reduce VRAM overhead and fix long-session leaks: cap VMA's large-heap
  block size to 32 MiB on 4K HDR scenes; fix HWVideoTextureDecoder
  cross-thread EGL teardown leaks and drmprime-overlay probe errors;
  evict idle QtWebEngine wallpaper profiles after a 60 s ref-counted
  grace window; unload hidden, paused, or static single-frame picker
  AnimatedImage instances and disable detail-pane caching; replace
  TextureNode's OpenGL texture 0 placeholder and scope GlExtra semaphore
  error checks to eliminate GL_INVALID_ENUM spam during scene handoffs.
- Add an MPRIS media player filter setting with detected-player dropdown
  and refresh, and automatically switch when another matching player
  starts playing while the current player is paused or stopped.
- Desktop and settings fixes: forward desktop mouse presses to scenes on
  Plasma 6.8.4; let D-Bus and global-shortcut mute override a wallpaper's
  saved mute; hand the D-Bus control surface to a surviving screen when
  the owner closes; stop Apply from replaying scene-option resets; build
  diagnostic bundles asynchronously; query initial logind Active state on
  startup; deduplicate multi-monitor notifications in WekNotifier; drop
  the unimplemented screen-lock policy option (fall back to Pause).
- Scene renderer and script fixes: replay stacked/trailing effect
  commands with buffer swaps; fix colorBlendMode terminal overwrite
  blending; preserve scene.json effect names; gate reflected_perspective
  on _rt_Reflection readers; map .tex types 10 and 11 to RG16F and R16F;
  fix hit-testing on rotated/sheared layers and CJK fallback glyph
  advance; reload non-growable text pointsize sliders; prevent skipped
  frames or failed external texture/semaphore imports from hanging
  handoffs; define wallpaperRegisterAudioListener in the web page shim;
  pick up late-registered audio buffers; preserve scripted video
  pause/stop and rate=0; run top-level author scripts under the JS
  watchdog; drop unused Qt 5 / pre-6.5 MpvBackend branches for Debian
  Trixie -Werror builds.

* Tue Dec 15 2026 packager - 1.5.4-1
- Particles drawn through the geometry shader, which covers most particles in
  most scenes, show again on Wallpaper Engine installs with the December 2026
  update. 1.5.3 fixed their shaders but left a new fade parameter at zero, which
  made them fully transparent.
- Groups rigged to a puppet's attachment follow its bone, as image layers
  already did. Hair or accessories grouped on a character's head no longer hang
  below it (seen in Workshop scene 3462491575).

* Mon Dec 14 2026 packager - 1.5.3-1
- Particles, generic and billboard layers draw again after Wallpaper Engine's
  2026-12-14 update rewrote its stock shaders. Soft-blended particles fade
  against the scene depth, and volumetric light shaders get their new depth
  texture.
- Text layers are sized like Wallpaper Engine's and grow when a script fills
  them with more text. Keyframed text animations play, and thisLayer.size
  reports the laid-out box. Spaces and zero-width characters a font lacks no
  longer draw a missing-glyph box, and full-width punctuation uses the CJK
  fallback font.
- Image alignment honours the layer's scale and rotation, and child layers keep
  their position.
- A lost GPU device or a failed frame rebuilds the renderer with backoff, and a
  paused scene stays paused. A scene teardown stuck in the GPU driver no longer
  holds up other scenes or plasmashell's exit.
- Scripts: duplicate layer names no longer collide, mid-line ES imports parse,
  getAnimation() controls keyframed effect constants, and script compile errors
  are logged.
- Web wallpapers too large to load inline (over 2 MiB once encoded) load from
  their file.
- A paused video wallpaper redraws after a resize or display-scale change.

* Thu Dec 10 2026 packager - 1.5.1-1
- Web wallpapers load again on Qt 6.8 (Debian 13): QtWebView.qml's versioned
  QtQuick 2.5 import hid Binding.restoreMode, so every web wallpaper failed
  before the web view started.
- Pause: the default mode now pauses behind maximized and fullscreen windows,
  including borderless game windows that cover the screen; pause-mode changes
  apply at once; VT switches pause the renderer; screen-lock state is resynced
  at startup and when the locker restarts; Show Desktop keeps the wallpaper
  playing; a user Pause survives a plasmashell restart.
- D-Bus control and global shortcuts reach the wallpaper on every screen; new
  IsPaused getter; global shortcuts are registered only in plasmashell; optional
  log of which window caused a pause.
- Scene rendering: bloom spread follows the output resolution, HDR bloom's soft
  knee uses the scene's feather setting, and scripted bloom strength and
  threshold take effect; effects bound to user properties or scripts toggle live
  without a reload; keyframed effect constants animate; user-property changes
  reach model and particle shaders.
- Scene rendering fixes for The Gaze of Signalis (texture variants, fullscreen
  layers, screen-blend glows), Ender Gengar's eyes, the night side of
  normal-mapped models drawn at small scale (Real-Time Earth), Game of Life's
  render graph cycle, self-referencing compose layers, toon and normal-map
  shading, Shine and god-ray colours, puppet layers dimmed twice, translucent
  materials writing depth, stale cached effect passes, and models or lights
  authored as hidden still drawing.
- Media and audio: system audio capture is on by default; Now Playing album art
  via $mediaThumbnail; media events reach text and colour scripts and the
  current track is replayed when scripts start; album art no longer vanishes
  after a track change; browser media prefers plasma-browser-integration's
  player; script timers act on the layer that scheduled them; audio no longer
  garbles when the output device reopens at a different rate or channel count.
- Video: hardware decoding picks the right GPU on Intel+NVIDIA laptops; video
  textures pause with the wallpaper; the GL sync object libmpv 0.40-0.41 leaked
  per frame is fixed for video wallpapers and scene video textures (about 2 GiB
  an hour with three video wallpapers on NVIDIA); switching away from a video no
  longer freezes plasmashell; opt-in power-saving setting (mpv fast profile).
- Wallpaper switching: the previous wallpaper stays up until the new one draws
  its first frame, then fades out, keeping its own settings; the old scene is
  torn down off Qt's render thread, so switching no longer stalls plasmashell's
  panels.
- Performance: textures decoded on a worker pool, preprocessed shaders cached,
  render targets created on demand and released when unused, GPU memory freed on
  reload and switch, pipeline layouts no longer pile up, silent scenes release
  the audio output so the audio codec can power down.
- Stability: Qt 6.11 and 6.12 crashes on the settings page (animated previews,
  pending promises, moc), plugin unloaded while its threads ran, Bluetooth
  headset or default-sink change crash (#42), audio crash and hang on scene
  teardown, a few-second GPU stall no longer rebuilds the renderer, no crash
  without a Vulkan loader, Vulkan to GL frame hand-off synchronized.
- Settings: the properties panel hides rows whose condition is false, drops
  Wallpaper Engine's U+3164 indent filler and greys out properties the wallpaper
  never reads; Verbose logging switch; notification and shortcut strings
  translatable; file:// paths accepted; stale compiled QML purged after
  upgrades.
- Logging: renderer info lines are off unless WEKDE_LOG_INFO=1 is set, and log
  lines no longer interleave between threads.
- Packaging: the KWindowSystem QML module is now a runtime dependency; license
  manifests attribute the vendored qwebchannel.js.

* Sat Sep 19 2026 packager - 1.5-1
- Scene rendering: 32-bit model indices, model-parented layer placement, puppet
  rest poses and solid-layer colors, card winding, normal transforms, equirect
  skybox pass, compose-layer camera, text effect chains, CJK text measurement
- Anti-aliasing and render-resolution settings; MSAA tiered from output size and
  pass count; exact frame pacing at the display's refresh rate
- Web wallpapers: one WebEngine profile per wallpaper shared across views,
  web-to-web switching rebuilds the backend, push* properties writable, file://
  subresources allowed, bridge setters routed through a QML-only controller
- Video: failed mpv render contexts are reported; libmpv shutdown no longer
  blocks the render thread; hardware decoding gated on EGL, GL and GBM
- Playlists: manual navigation, merged concurrent edits, star the clicked tile
- Pause now stops the renderer; VT-switch handling revived; the diagnostics
  bundle scrubs the home path and is written where the user picks
- Stability: TextureNode redraw use-after-free, texture budget counting retained
  bytes with a runtime override, stale compiled-QML cache purged, hostile-input
  and worker-lifetime hardening, decoder leaks and load abort
- Fonts resolved through fontconfig; translations packaged
- Packaging: self-contained SRPM for Fedora, openSUSE Tumbleweed and Mageia from
  one spec; CI builds the .deb (Ubuntu LTS, Debian stable), .rpm and Arch
  package and attaches them to releases; catsout shim package and config
  migration removed

* Sat Jul 11 2026 packager - 1.4-1
- Wallpaper playlists: editor with ordered and shuffle playback, per-monitor scope
- Many scene-rendering fixes: puppet rigs/attachments, scripted clocks and text,
  animation-layer blending, scene-lighting flicker, long-runtime pixelation
- Volumetric fog lighting for scene wallpapers
- Web wallpapers: sandbox file:// access, gate feature permissions, cap HTTP cache
- Pause the renderer on screen lock / screensaver activation
- Stability: plasmashell crash + data-race fixes (texture-cache UAF, shader-compile
  and audio-capture races, malformed-model guards)
- Lower CPU/memory and faster wallpaper load across the renderer
- Packaging: Arch PKGBUILD + complete Debian build; translatable UI + accessibility

* Fri May 01 2026 packager - 1.3-1
- Plugin URI renamed: com.github.catsout.wallpaperEngineKde
  -> com.github.captsilver.wallpaperEngineKde
- Transitional shim package preserves existing user selectors during upgrade
- Auto-fallback: in-plugin first-load detection silently runs migration script
- New: tools/scripts/migrate-from-catsout.sh + /usr/bin/wek-migrate-from-catsout
- Existing per-desktop wallpaper settings migrated transparently (one-time)

* Wed Apr 22 2026 packager - 1.2-1
- Version bump to 1.2

* Sun Mar 29 2026 packager - 1.1-1
- Planar reflection, MSAA, HDR, geometry shaders, blur effects
- SceneScript: scene property control, timers, device detection, cursor events
- System audio capture, audio decoder fix
- Default compiler switched to Clang, 589 unit tests
- MDL/PKG v0023 support, text layer fixes

* Sat Mar 07 2026 packager - 1.0.1-1
- Update to version 1.0.1

* Sat Feb 28 2026 packager - 0-1
- Add kf6-kcoreaddons-devel and kf6-kpackage-devel to BuildRequires
- Port to RainyPixel fork: drop python3-websockets and Qt5 dep,
  update URL, modernise cmake, remove tarball/setup dependency
