import QtQuick
import com.github.captsilver.wallpaperEngineKde
import QtQuick.Window
import org.kde.plasma.plasmoid
import org.kde.kirigami as Kirigami

WallpaperItem {
Rectangle {
    id: background
    anchors.fill: parent
    // Per-wallpaper Background Color override: the per-wallpaper value
    // (background_color in <id>.json) falling back to the global
    // cfg_BackgroundColor.  In Keep-Aspect-Ratio mode backend/Scene.qml
    // sizes the renderer to the wallpaper's native aspect so this color
    // shows through the letterbox bars instead of the renderer's own.
    color: background.backgroundColor
    
    property string steamlibrary: Qt.resolvedUrl(wallpaper.configuration.SteamLibraryPath).toString()
    property string source: Qt.resolvedUrl(wallpaper.configuration.WallpaperSource).toString()

    property string filterStr: wallpaper.configuration.FilterStr

    property int    videoBackend: wallpaper.configuration.VideoBackend
    property int    switchTimer: wallpaper.configuration.SwitchTimer
    property int    fps: wallpaper.configuration.Fps
    // Swapchain present-mode policy (0=Auto / 1=Fifo / 2=FifoRelaxed / 3=Mailbox / 4=Immediate).
    // Pumped to backend/Scene.qml -> SceneViewer.presentMode -> SceneWallpaper.
    property int    presentMode: wallpaper.configuration.PresentMode
    property bool   randomizeWallpaper: wallpaper.configuration.RandomizeWallpaper
    property bool   noRandomWhilePaused: wallpaper.configuration.NoRandomWhilePaused
    property bool   mouseInput: wallpaper.configuration.MouseInput
    property bool   animatedPreview: wallpaper.configuration.AnimatedPreview
    property bool   mpvStats: wallpaper.configuration.MpvStats
    property bool   mpvPowerSaving: wallpaper.configuration.MpvPowerSaving
    property bool   verboseLogging: wallpaper.configuration.VerboseLogging

    property string videoFolderPath: wallpaper.configuration.VideoFolderPath
    property int    cacheQuotaMB: wallpaper.configuration.CacheQuotaMB

    property bool   pauseOnBatPower: wallpaper.configuration.PauseOnBatPower
    property int    pauseBatPercent: wallpaper.configuration.PauseBatPercent
    property bool   hdrOutput: wallpaper.configuration.HdrOutput
    // 0 = automatic (the renderer tiers it by output size, pass count and how
    // many screens are drawing), 1 = off, 2 or 4 = pinned by the user.
    property int    msaaMode: wallpaper.configuration.MsaaMode
    // Fraction of the display resolution the wallpaper is rendered at, with Qt
    // upscaling the result.  Nearly all of a scene's cost is per-pixel and
    // per-pass, so 50% is roughly a quarter of the GPU work.  The Vulkan
    // target size is fixed when the backend item is built, hence the reload
    // below rather than a live binding.
    property real   renderScale: wallpaper.configuration.RenderScale / 100.0
    property string postProcessing: get_opt_value('postprocessing', false) ? "ultra" : ""
    property bool   systemAudioCapture: wallpaper.configuration.SystemAudioCapture

    // Honour the desktop's "Reduce animations" accessibility pref. The
    // `hasOwnProperty` guard keeps the binding silent on Plasma 6.0/6.1
    // where `hasReducedAnimations` may not exist yet (KF6 floor is 6.0;
    // the property shipped later). Read once at construction; Kirigami
    // emits no setting-change signal so a static read is fine.
    readonly property bool reducedMotion: Kirigami.Settings.hasOwnProperty('hasReducedAnimations')
                                          ? Kirigami.Settings.hasReducedAnimations
                                          : false

    
    property var curOpt: ({})
    // Workshop id curOpt was read for.  The mute-edit check below compares
    // like with like only when this matches the id being reloaded.
    property string curOptId: ""
    // workshopid is a pure value binding; the async per-wallpaper config read
    // lives in the onWorkshopidChanged handler below. Mixing the read into
    // the binding body made re-evaluation re-fire the read invisibly and the
    // dependency tracker only saw WallpaperWorkShopId — the side effect was
    // opaque to the next maintainer. Splitting it makes the data flow
    // explicit: re-eval ⇒ value change ⇒ handler ⇒ async read ⇒ curOpt.
    property string workshopid: wallpaper.configuration.WallpaperWorkShopId
    // Deferred: switching sets WallpaperWorkShopId before WallpaperSource, and
    // read_wallpaper_config resolves synchronously (Pyext's _makePromise), so
    // an immediate read handed the NEW wallpaper's display mode / speed /
    // user props to the backend still on screen, which then stretched or
    // cropped until the handoff finished.  By the time this runs, applySource
    // has frozen that backend as the outgoing layer (freezeOptions).
    onWorkshopidChanged: Qt.callLater(background.readOptions)
    function readOptions(wid) {
        const id = wid === undefined ? workshopid : wid;
        pyext.read_wallpaper_config(id)
            .then((res) => { curOpt = res; curOptId = id; });
    }
    function get_opt_value(key, def) {
        if(curOpt.hasOwnProperty(key))
            return curOpt[key];
        return def;
    }

    property int    displayMode: get_opt_value('display_mode', wallpaper.configuration.DisplayMode)
    property string backgroundColor: get_opt_value('background_color', wallpaper.configuration.BackgroundColor)
    property bool   mute: playlistController.muteOverride !== null
                          ? playlistController.muteOverride
                          : get_opt_value('mute_audio', wallpaper.configuration.MuteAudio)
    property int    volume: get_opt_value('volume', wallpaper.configuration.Volume)
    property real   speed: get_opt_value('speed', wallpaper.configuration.Speed)
    // User properties for scene wallpapers (JSON string format)
    property string userPropsJson: curOpt['user_props'] ? JSON.stringify(curOpt['user_props']) : ""

    property int    perOptChanged: wallpaper.configuration.PerOptChanged
    onPerOptChangedChanged: {
        const id = workshopid;
        pyext.read_wallpaper_config(id).then((res) => {
            // A per-wallpaper mute edit in the settings dialog is the user
            // choosing a mute state, so it retires the shortcut / D-Bus
            // override.  Other per-wallpaper edits leave it alone.  When the
            // wallpaper changed in the same apply, curOpt still belongs to
            // the old one and a differing mute_audio is not an edit.
            if (this.curOptId === id && res.mute_audio !== this.curOpt.mute_audio)
                playlistController.muteOverride = null;
            this.curOpt = res;
            this.curOptId = id;
        });
    }

    // Flipping the global Mute Audio setting also retires the override, but
    // only where the global value governs.  A wallpaper with its own saved
    // mute_audio ignores it, so clearing there would just drop the user's mute.
    property bool configMute: wallpaper.configuration.MuteAudio
    onConfigMuteChanged: {
        if (!curOpt.hasOwnProperty('mute_audio'))
            playlistController.muteOverride = null;
    }

    // auto pause
    // ScreenSaverPolicy: 0 = Keep running (renderer keeps drawing behind the
    // lock surface), 1 = Pause (default; renderer drops GPU draw to ~zero
    // until unlock). The lockMonitor.active gate only flips background.ok
    // when Policy=1, so Policy=0 leaves the chain unaffected.
    // playlistController.userPaused is the user-facing pause (D-Bus Pause /
    // Toggle, global shortcut). It sits in the same gate as the automatic
    // sources so resuming from it can't start drawing while a fullscreen
    // window, battery saving or the locker still wants the renderer idle.
    property bool   ok: !playlistController.userPaused
                       && !windowModel.reqPause && !powerSource.reqPause
                       && !(lockMonitor.active
                            && wallpaper.configuration.ScreenSaverPolicy === 1)

    // detect TTY switch and pause wallpaper(s)
    TTYSwitchMonitor {
        id: ttyMonitor
        // Pause/resume the active backend on VT switch or sleep.  The wallpaper
        // is backendLoader.item, which can be null mid-load, so guard it.  The
        // handler must be a value assignment: a `function onTtySwitch(sleep)`
        // declared in an object body is just a method — QML only auto-connects
        // that form inside a Connections element, so this ran as dead code.
        // Waking goes through autoPause() rather than a bare play() so every
        // other pause source (user pause, fullscreen window, battery, locker)
        // still gets a veto on the way back.
        onTtySwitch: function(sleep) {
            if (sleep) {
                console.log("Preparing for sleep (possibly a VT switch)");
                diagnostics.logPauseTransition("tty", false);
                if (backendLoader.item) backendLoader.item.pause();
            } else {
                console.log("Waking up (VT switch back)");
                diagnostics.logPauseTransition("tty", true);
                background.autoPause();
            }
        }
    }

    // Detect screen-lock / screensaver activation and pause renderer
    // (joins TTY switch / battery / window-focus pauses via the
    // background.ok boolean chain above). The monitor exposes
    // Q_PROPERTY bool active; the chain consumes it directly without a
    // parallel pause/play branch — the existing okChanged -> autoPause
    // wiring (further down in this file) handles the dispatch.
    ScreenSaverMonitor {
        id: lockMonitor
        onActiveChanged: diagnostics.logPauseTransition("screensaver", !lockMonitor.active)
    }

    property string nowBackend: ""
    // The workshop id the currently mounted backend was built for. Lets
    // applySource() tell a wallpaper swap from a same-wallpaper source edit.
    property string backendWorkshopId: ""

    property var mouseHooker
    // Declarative MouseGrabber factory for doHookMouse. Using a Component (vs
    // Qt.createQmlObject with an inline source string) lets qmlcachegen
    // precompile the body and surfaces typos at parse time. The MouseGrabber
    // type is imported at file top (line 2).
    Component {
        id: mouseHookerComponent
        MouseGrabber {
            z: -1
            anchors.fill: parent
        }
    }
    // hasLib is a one-shot capability probe, NOT a live binding.  Common.
    // checklib_wallpaper calls Qt.createQmlObject(import …; QtObject{},
    // background) — invoking that DURING binding evaluation (i.e. during
    // QML load) recursively re-enters Qt's QML loader on the same thread,
    // races with the outer load's QQmlThread dispatch, and SIGSEGVs in
    // QQmlThread::internalCallMethodInThread (production crash on
    // particle wallpapers, plasma 6.6.4 + Qt 6.10.3).  Defaulting to
    // false + assigning in Component.onCompleted below moves the probe
    // OUT of the load critical section.  hasLib is only read imperatively
    // (timers + functions, see lines 255 / 518 / 617 / 627) — no consumer
    // needs it as a binding.
    property bool hasLib: false

    property var customConf: Common.loadCustomConf(wallpaper.configuration.CustomConf)

    property string wallpaperPath
    property string wallpaperType

    property bool _accentPending: false
    function emitAccentColor() {
        _accentPending = false;
        if (wallpaper.hasOwnProperty('accentColor'))
            wallpaper.accentColorChanged();
    }

    signal sig_backendFirstFrame(string backname)
    // Declarative handler form on purpose: a `function onSig_backendFirstFrame()`
    // in a plain object body is only a method — QML auto-connects the `on…:`
    // binding, not a same-named function declaration (that shortcut exists only
    // inside Connections).
    onSig_backendFirstFrame: (backname) => {
        console.log(`backend ${backname} first frame`);
        // Plasma samples the wallpaper when this fires; with an outgoing layer
        // still on top it would read the old one, so wait for it to go.
        if (backendLoader._outgoing || outgoingFade.running)
            _accentPending = true;
        else
            emitAccentColor();
        // Record the manifest timestamp we loaded so the "Updated" badge
        // clears for this wallpaper. workshopManifest may be empty (Steam
        // library not configured, malformed .acf); a 0 there is not a version
        // we can be newer than, and last_seen_version 0 already reads as
        // "never loaded" downstream, so writing it would only cost a disk hit.
        const wid = background.workshopid;
        if (wid && wpListModel.workshopManifest) {
            const ts = wpListModel.workshopManifest[wid] || 0;
            if (ts > 0) pyext.record_seen_version(wid, ts);
        }
    }

    Component.onDestruction: {
        if(mouseHooker) {
            mouseHooker.destroy();
        }
    }

    function applySource() {
        // Options for the new wallpaper are read in readCurrentOptions(), once
        // the old backend (if any) has been frozen as the outgoing layer.
        const wid = wallpaper.configuration.WallpaperWorkShopId;

        const { path, type } = Common.unpackWallpaperSource(source);
        const path_changed = background.wallpaperPath !== path;
        const type_changed = background.wallpaperType !== type;
        const is_infobackend = background.nowBackend === "InfoShow";

        // A web wallpaper whose workshop id changed still needs a fresh
        // QtWebView, even though the WebEngineProfile itself is now looked
        // up by name (WebProfileRegistry) rather than owned by the view:
        // the bridge, its userProperties, and the page's own JS state are
        // all per-view, and reassigning `source` on the reused view would
        // carry the OLD wallpaper's state into the new one instead of
        // starting clean.
        const web_wid_changed = type === "web" && background.backendWorkshopId !== wid;

        if(type_changed) wallpaperType = type;
        if(path_changed) wallpaperPath = path;

        // A different wallpaper always gets a fresh backend item, even of the
        // same type, so it goes through the backendLoader handoff: the old one
        // stays on screen until the new one draws, then fades out.  Swapping
        // `source` on the live item gave a hard cut (and, for a cold scene, a
        // few seconds of bare background) on scene->scene and video->video.
        // A path change on the same workshop id (e.g. another page of the
        // same web wallpaper) still swaps in place; folder videos carry no
        // id, so for them any path change is a new wallpaper.
        const other_wallpaper = path_changed && (!wid || background.backendWorkshopId !== wid);
        if(type_changed || is_infobackend || !source || web_wid_changed || other_wallpaper) {
            loadBackend();
        } else {
            if(path_changed) backendLoader.item.source = path;
            readCurrentOptions();
        }
        backendWorkshopId = wid;

        sourceCallback();
    }

    // When both WallpaperWorkShopId and WallpaperSource change simultaneously,
    // QML may evaluate source first, so workshopid/curOpt could be stale; read
    // the configuration value directly.
    function readCurrentOptions() {
        const wid = wallpaper.configuration.WallpaperWorkShopId;
        if (wid) readOptions(wid);
    }

    onVerboseLoggingChanged: diagnostics.setVerboseLogging(verboseLogging)

    onMouseInputChanged: {
        if(this.mouseInput) {
            hookTimer.start();
        }
        else if(this.mouseHooker) {
            this.mouseHooker.target = null;
            this.mouseHooker.destroy();   // bug: was `.destroy;` — bare
                                          // identifier reference, no call,
                                          // so the hidden grabber Item
                                          // leaked every time Mouse Input
                                          // was toggled off mid-session.
            this.mouseHooker = null;
        }
    }

    Timer {
        id: hookTimer
        running: true
        repeat: false
        interval: 2000
        property int tryTimes: 0
        onTriggered: {
            tryTimes++;
            if(tryTimes >= 10 || !background.hasLib || !background.mouseInput) return;
            if(background.mouseHooker) return;
            background.hookMouse();
        }
        Component.onCompleted: {
            background.hookMouse.connect(background.hookMouseSlot);
        }
    }
    signal hookMouse
    function hookMouseSlot() {
        if(!background.doHookMouse()) {
            hookTimer.start();
        } else {
            hookTimer.tryTimes = 0;
        }
    }
    function doHookMouse() {
        if(background.Window) {
            let hookParent = null;
            // Plasma 5: MouseEventListener → QQuickGridView
//            const screenArea = Common.findItem(Window.contentItem, "MouseEventListener");
//            if(screenArea !== null) {
//                hookParent = Common.findItem(screenArea, "QQuickGridView");
//            }
            // Plasma 6: AppletsLayout (desktop widget/icon area)
            if(hookParent === null) {
                hookParent = Common.findItem(Window.contentItem, "AppletsLayout");
            }
            // Plasma 6 fallback: FolderViewDropArea
            if(hookParent === null) {
                hookParent = Common.findItem(Window.contentItem, "FolderViewDropArea");
            }
            if(hookParent === null) {
                if(hookTimer.tryTimes >= 9) {
                    const tree = Common.genItemListStr(Window.contentItem, "  ", function(item) {
                        return item.toString();
                    });
                    console.warn("[WEK] MouseHook: failed to find hook target. Item tree:\n" + tree);
                }
                return false;
            }
            console.warn("[WEK] MouseHook: found target " + hookParent);
            if(background.mouseHooker) background.mouseHooker.destroy();
            background.mouseHooker = mouseHookerComponent.createObject(hookParent);
            return true;
       }
       return false;
    }

    WindowModel {
        id: windowModel
        screenGeometry: wallpaper.parent.screenGeometry
        filterByScreen: wallpaper.configuration.PauseFilterByScreen
        modePlay: wallpaper.configuration.PauseMode
        resumeTime: wallpaper.configuration.ResumeTime
        // Off by default (console.error never reaches journald here); flip
        // via the settings page's "Log window-pause diagnostics" switch to
        // dump which window satisfied the PauseMode predicate.
        logging: wallpaper.configuration.PauseDebugLogging
        onReqPauseChanged: diagnostics.logPauseTransition("windowModel", !windowModel.reqPause)
    }

    PowerSource {
        id: powerSource
        readonly property bool reqPause:
            (background.pauseOnBatPower && (st_battery_state === 'NoCharge' || st_battery_state === 'Discharging')) ||
            (background.pauseBatPercent !== 0 && st_battery_has && st_battery_percent < background.pauseBatPercent)
        onReqPauseChanged: diagnostics.logPauseTransition("powerSource", !powerSource.reqPause)
    }

    // The wallpaper item needs its own PluginInfo: config.qml declares one for
    // the settings dialog, but that is a different QML scope entirely, so the
    // startup cache pass here had nothing to resolve `plugin_info` against.
    PluginInfo { id: pluginInfo }
    readonly property var plugin_info: pluginInfo

    Pyext {
        id: pyext
        // Seed every settings-driven readfile root. Re-binds whenever any
        // input expression changes (steamlibrary derivation, video folder)
        // — fileHelper.onSeedRootsChanged clears + re-adds.
        seedRoots: {
            var roots = [];
            if (background.steamlibrary)
                roots.push(Common.urlNative(background.steamlibrary));
            if (background.videoFolderPath)
                roots.push(Common.urlNative(background.videoFolderPath));
            return roots;
        }
    }
    // Runtime Videos-tab model.  Editor (config.qml) shares the dialog's
    // VideoListModel; the runtime side has no dialog so it owns its own.
    // Without this, a Videos-tab item in an active playlist resolves null
    // at runtime + the playlist auto-deactivates after 8 consecutive
    // skipCurrent() ticks.  We don't set cachePath — the thumbnail-gen
    // branch is dialog-only.
    VideoListModel {
        id: runtimeVideoListModel
        folderPath: background.videoFolderPath
        pyext: pyext
    }
    WallpaperListModel {
        id: wpListModel
        pyext: pyext
        // Load the model whenever any playlist is active OR the legacy
        // randomize toggle is on. Without this, custom playlists with
        // ActivePlaylistId set but RandomizeWallpaper=false leave the
        // model unloaded, so PlaylistController can't resolve workshop
        // IDs and the cycle bails after 8 consecutive skips.
        loadEnabled: background.randomizeWallpaper
              || (wallpaper.configuration.ActivePlaylistId !== "")
        workshopDirs: Common.getProjectDirs(background.steamlibrary)
        globalConfigPath: Common.getGlobalConfigPath(background.steamlibrary)
        filterStr: background.filterStr
        // Manifest + seen-versions powering the "Updated" badge. Populated
        // once in Component.onCompleted below — evaluated bindings on these
        // two functions caused a feedback loop where each re-evaluation
        // produced a fresh map object, flipping the model's identity and
        // re-triggering downstream bindings. record_seen_version after
        // first-frame mutates the on-disk store but NOT the in-memory
        // workshopManifest/seenVersions properties — the badge clearing
        // only matters once the user re-opens the picker, which
        // re-instantiates the model via the editor.
        workshopManifest: ({})
        seenVersions:     ({})
        Component.onCompleted: {
            if (background.steamlibrary) {
                workshopManifest = pyext.read_workshop_manifest(
                                       Common.urlNative(background.steamlibrary));
            }
            seenVersions = pyext.all_seen_versions();
        }
        initItemOp: (item) => {
            if(!background.customConf) return;
            item.favor = background.customConf.favor.has(item.workshopid);
        }
        readfile: pyext.readfile

        function changeWallpaper(index) {
            if(this.model.count === 0) return;
            const model = this.model.get(index);
            wallpaper.configuration.WallpaperWorkShopId = model.workshopid;
            wallpaper.configuration.WallpaperSource = Common.packWallpaperSource(model);
        }
    }
    // Notification + diagnostics helpers. Per-monitor dedup is handled at
    // the QML caller side via `Window.screen?.primary !== false`; without
    // the guard a multi-monitor user would see 1+N popups for the same
    // failure (the wallpaper plasmoid is per-screen).
    WekNotifier   { id: notifier }
    WekDiagnostics { id: diagnostics }

    // Headless control surface — D-Bus session bus.  One of these per
    // screen, all in the one plasmashell process: the first to export
    // /WallpaperEngine owns the surface and answers for every screen, the
    // rest log and go silent.  See src/WekControl.{hpp,cpp} for the C++
    // side.  setPlaylistController binds the route once both elements are
    // constructed.
    WekControl {
        id: dbusControl
        Component.onCompleted: dbusControl.setPlaylistController(playlistController)
    }

    PlaylistController {
        id: playlistController
        wpListModel: wpListModel
        videoListModel: runtimeVideoListModel
        noRandomWhilePaused: background.noRandomWhilePaused
        desktopOk: background.ok
        notifier: notifier
        notifyOnAdvance: wallpaper.configuration.PlaylistNotifyOnAdvance
        dbusControl: dbusControl
        backgroundMute: background.mute

        // Runtime mgr owns the playback cycle. (editorMode defaults to false.)
        activePlaylistIdRead:      wallpaper.configuration.ActivePlaylistId
        currentItemIndexRead:      wallpaper.configuration.CurrentItemIndex
        randomizeWallpaperRead:    wallpaper.configuration.RandomizeWallpaper
        switchTimerRead:           wallpaper.configuration.SwitchTimer
        // Bumped by the dialog after every playlist CRUD. PlaylistController
        // watches this and calls mgr.reload() so dialog-side edits propagate
        // to the runtime mgr without a plasmashell restart.
        playlistsReloadSeqRead:    wallpaper.configuration.PlaylistsReloadSeq
        userPausedRead:            wallpaper.configuration.UserPaused
        onUserPausedChanged: diagnostics.logPauseTransition("userPause", !playlistController.userPaused)

        // Writes happen here so `wallpaper.configuration` is in lexical scope —
        // QML can resolve Q_PROPERTY assignments correctly.
        setActivePlaylistId: function(id) {
            wallpaper.configuration.ActivePlaylistId = id;
        }
        setCurrentItemIndex: function(idx) {
            wallpaper.configuration.CurrentItemIndex = idx;
        }
        setWallpaperFromItem: function(item) {
            wallpaper.configuration.WallpaperWorkShopId = item.workshopid;
            wallpaper.configuration.WallpaperSource = Common.packWallpaperSource(item);
        }
        setUserPaused: function(v) {
            wallpaper.configuration.UserPaused = v;
        }
    }

    // lauch pause time to avoid freezing
    Timer {
        id: lauchPauseTimer
        running: false
        repeat: false
        interval: 300
        onTriggered: {
            if (backendLoader.item) backendLoader.item.pause();
            playTimer.start();
        }
    }
    Timer{
        id: playTimer
        running: false
        repeat: false
        interval: 5000
        onTriggered: { background.autoPause(); }
    }
    // lauch pause end

    // As always autoplay for refresh lastframe, sourceChange need autoPause
    // need a time for delay, which is needed for refresh
    function sourceCallback() {
        sourcePauseTimer.start();   
    }
    Timer {
        id: sourcePauseTimer
        running: false
        repeat: false
        interval: 200
        onTriggered: background.autoPause();
    }
    // Loading affordance — until the backend Item is mounted the user
    // sees only `BackgroundColor` (default solid black). For the 2-10s
    // cold-start window that's a black void with no signal. Fade in a
    // small label only when the wait crosses 600ms so fast loads don't
    // flash a hint that immediately disappears. Hidden once the backend
    // is loaded OR when the InfoShow first-run hint is showing.
    Timer {
        id: loadingHintDelay
        interval: 600
        running: !backendLoader.item && background.source && background.nowBackend !== "InfoShow"
        repeat: false
    }
    Text {
        anchors.centerIn: parent
        visible: !backendLoader.item
              && !loadingHintDelay.running
              && background.source
              && background.nowBackend !== "InfoShow"
        text: "Loading wallpaper…"
        color: "#cccccc"
        font.pixelSize: 18
        opacity: 0.0
        Behavior on opacity { NumberAnimation { duration: background.reducedMotion ? 0 : 250 } }
        onVisibleChanged: opacity = visible ? 0.7 : 0.0
        Component.onCompleted: opacity = visible ? 0.7 : 0.0
    }

    // main
    Item {
        id: backendLoader
        anchors.fill: parent
        property var item: null

        // Handoff between backends: the backend already on screen stays
        // (still playing, stacked above) until the new one reports its first
        // frame (frameShown), then fades out over 250 ms.  A cold scene start
        // can take seconds; fading the old one out right away showed the bare
        // background colour and the desktop icons for all of that.  The fade
        // is an instant cut when the desktop has "Reduce animations" enabled.
        property var _outgoing: null

        signal loaded

        Timer {
            id: handoffTimeout
            // Backends run their own load watchdog and swap in InfoShow on
            // failure; this only guarantees the old layer never lingers.
            interval: 25000
            onTriggered: backendLoader.dropOutgoing()
        }
        NumberAnimation {
            id: outgoingFade
            property: "opacity"
            to: 0
            duration: background.reducedMotion ? 0 : 250
            onFinished: {
                // Invisible now.  A backend that can wind down asynchronously
                // (mpv) gets a moment to do so before its render-thread
                // teardown, instead of stalling the scenegraph.
                if (target) backendLoader.retire(target);
                target = null;
                if (background._accentPending) background.emitAccentColor();
            }
        }

        Component.onCompleted: {
            if(background.hasLib) {
                this.loaded.connect(this.changeMouseTarget);
                background.mouseHookerChanged.connect(this.changeMouseTarget);
            }
        }
        Component.onDestruction: {
            if(this.item) this.retire(this.item);
            if(this._outgoing) this.retire(this._outgoing);
        }
        // Every destroy of a backend goes through here.  One that can wind
        // down asynchronously (mpv) is told to first, so its render-thread
        // teardown does not stall the scenegraph; it then gets a moment
        // before the destroy.
        function retire(backend) {
            if (typeof backend.prepareDestroy === "function") {
                backend.prepareDestroy();
                backend.destroy(400);
            } else {
                backend.destroy();
            }
        }
        // Fade the outgoing backend out and destroy it.
        function dropOutgoing() {
            handoffTimeout.stop();
            const old = this._outgoing;
            this._outgoing = null;
            if (!old) return;
            if (outgoingFade.running) {
                outgoingFade.stop();
                if (outgoingFade.target) this.retire(outgoingFade.target);
            }
            outgoingFade.target = old;
            outgoingFade.start();
        }
        function load(url, properties) {
            const com = Qt.createComponent(url);
            if(com.status === Component.Ready) {
                const prev = this.item;
                this.item = null;
                if (prev) {
                    if (prev.frameShown === false) {
                        // Never reached the screen (rapid switching): nothing
                        // to keep; whatever is on screen stays the outgoing.
                        this.retire(prev);
                    } else {
                        if (this._outgoing) this.retire(this._outgoing);
                        // Keeps playing until the new one is on screen.
                        this._outgoing = prev;
                        // background.* now follows the next wallpaper; pin
                        // what this one shows (fill mode, speed, user props).
                        if (typeof prev.freezeOptions === "function")
                            prev.freezeOptions();
                    }
                }
                if (this._outgoing) this._outgoing.z = 1;
                let created = null;
                try {
                    created = com.createObject(this, properties);
                } catch(e) {
                    this.loadInfoShow(e);
                    return;
                }
                this.item = created;
                if (created) {
                    created.z = 0;
                    if (created.frameShown === false) {
                        created.frameShownChanged.connect(function() {
                            if (backendLoader.item === created) backendLoader.dropOutgoing();
                        });
                        if (this._outgoing) handoffTimeout.restart();
                    } else {
                        // No frameShown (or already shown): cut over now.
                        this.dropOutgoing();
                    }
                } else {
                    this.dropOutgoing();
                }
                this.loaded();
            } else if(com.status == Component.Error) {
                this.loadInfoShow(com.errorString());
            }
        }
        function loadInfoShow(info) {
            // Per-monitor dedup — only the primary screen fires notifications.
            // On multi-monitor the wallpaper plasmoid is per-screen; without
            // dedup the user sees 1+N popups for the same failure. `!== false`
            // (not `=== true`) lets undefined fall through as truthy → fire-
            // by-default on Plasma versions that don't expose primary.
            if (Window.screen?.primary !== false) {
                notifier.wallpaperLoadFailed(background.workshopid || "", info);
            }
            this.load("backend/InfoShow.qml", {
                wid: background.workshopid,
                type: background.wallpaperType,
                info: info
            });
            // The four-button recovery pane emits pickAnotherRequested when
            // the user clicks "Pick another wallpaper". We don't have a
            // direct opener for the Plasma wallpaper-config dialog from
            // here (it's owned by Plasma's containment menu), so fall back
            // to a clear log line — the dialog is one right-click away.
            // The Item is destroyed on the next backend swap, which tears
            // the connection down with it.
            if (this.item && typeof this.item.pickAnotherRequested !== "undefined") {
                this.item.pickAnotherRequested.connect(function() {
                    console.log("[WEK] Pick another wallpaper requested — "
                        + "right-click the desktop → Configure Desktop and "
                        + "Wallpaper… → Wallpapers tab.");
                });
            }
        }
        function changeMouseTarget() {
           if(backendLoader.item && background.mouseHooker) {
                let re = backendLoader.item.getMouseTarget();
                if(!re)
                    re = null;
                background.mouseHooker.target = re;
           }
        }
    }

    function loadBackend() {
        let qmlsource = "";
        let properties = {};

    
        // check source — differentiate first-run (no Steam library picked
        // yet) from broken config (had a wallpaper, now invalid). First-
        // run users need a call-to-action, not a "config may be broken"
        // scare line.
        if(!background.source) {
            if (!wallpaper.configuration.SteamLibraryPath) {
                backendLoader.loadInfoShow(
                    i18nc("@info:status recovery copy first-run missing steam library",
                          "Open the wallpaper settings (right-click the desktop → "
                          + "Configure Desktop and Wallpaper… → Wallpapers tab → "
                          + "Library) to pick your Steam library folder, then "
                          + "choose a Wallpaper Engine wallpaper."));
            } else {
                backendLoader.loadInfoShow(
                    i18nc("@info:status recovery copy no wallpaper selected",
                          "No wallpaper selected. Open the wallpaper settings "
                          + "and pick one from the Wallpapers or Videos tab."));
            }
            return;
        }
        // choose backend
        switch (background.wallpaperType) {
            case 'video':
                if(background.videoBackend == Common.VideoBackend.Mpv && background.hasLib)
                    qmlsource = "backend/Mpv.qml";
                else qmlsource = "backend/QtMultimedia.qml";
                properties = {};
                break;
            case 'web':
                qmlsource = "backend/QtWebView.qml";
                // workshopId is read straight from the configuration, not
                // background.workshopid: when WallpaperWorkShopId and
                // WallpaperSource change in the same tick, workshopid's
                // binding may not have re-evaluated yet by the time this
                // object is constructed (applySource() reads the
                // configuration directly for the same reason). A stale id
                // here would hand the new view the OLD wallpaper's profile.
                // QtWebView.qml has no default binding for workshopId at
                // all (not even to background.workshopid), so this is the
                // only way it's ever set -- which also means it's frozen
                // for that view's whole life. That's a feature, not just a
                // side effect: the outgoing backend from a web-to-web swap
                // stays alive until the new one draws and has faded out (see
                // backendLoader's handoff), and without a fixed id it would keep
                // tracking background.workshopid and follow it straight to
                // the NEW wallpaper's profile during that window, instead
                // of quietly finishing its own teardown.
                properties = {readfile: pyext.readfile, qwebChannelJs: pyext.qwebChannelSource(), patchedHtml: pyext.patchedHtml, htmlFitsDataUrl: pyext.htmlFitsDataUrl, pageShimJs: pyext.pageShimSource(), pyext: pyext, workshopId: wallpaper.configuration.WallpaperWorkShopId};
                break;
            case 'scene':
                if(background.hasLib) {
                    qmlsource = "backend/Scene.qml";
                    properties = {"assets": Common.getAssetsPath(steamlibrary)};
                } else {
                    backendLoader.loadInfoShow(i18nc("@info:status recovery copy scene plugin lib missing",
                        "Plugin lib not found. To support scene, please compile and install it."));
                    return;
                }
                break;
            default:
                if (background.wallpaperType === "application") {
                    backendLoader.loadInfoShow(
                        i18nc("@info:status recovery copy application wallpaper unsupported",
                              "Application wallpapers ship a native Windows .exe "
                              + "host and cannot be rendered by this Linux plugin. "
                              + "Pick a Scene, Web, or Video wallpaper instead."));
                } else if (background.wallpaperType === "preset") {
                    backendLoader.loadInfoShow(
                        i18nc("@info:status recovery copy preset wallpaper not standalone",
                              "Preset wallpapers are configuration overlays on "
                              + "another workshop entry; they are not standalone. "
                              + "Open the Workshop page (button below) for the "
                              + "source wallpaper."));
                } else {
                    backendLoader.loadInfoShow(
                        i18nc("@info:status recovery copy unsupported wallpaper type, %1=type",
                              "Wallpaper type '%1' is not supported (recognized types: scene, web, video).",
                              background.wallpaperType));
                }
                return;
        }
        // Don't pass source as a constructor property — set it after load.
        // This ensures QML bindings (e.g. userProperties) are evaluated first,
        // so the C++ backend receives USER_PROPS before SOURCE/LOAD_SCENE.
        // Demoted from console.error — a successful backend load shouldn't
        // present as an error in journalctl filtering.
        console.log("load backend: "+qmlsource);
        backendLoader.load(qmlsource, properties);
        // Options (display mode, user props, speed) for the new wallpaper go
        // in after load() froze the outgoing backend, and before the source,
        // so the C++ backend still receives USER_PROPS before SOURCE/LOAD_SCENE.
        readCurrentOptions();
        backendLoader.item.source = background.wallpaperPath;
        sourceCallback();
    }
   
    function autoPause() {
        if (! backendLoader.item) return;
        if (background.ok) backendLoader.item.play();
        else backendLoader.item.pause();
    }

    // Cache GC pass — best-effort, dispatched onto a worker thread inside
    // FileHelper. A populated shader cache is hundreds of directories, and
    // this runs on plasmashell's GUI thread.
    //   1. Orphan-GC over the video-thumbs cache: drop entries whose source
    //      .mp4 no longer resolves under the installed-wallpaper or
    //      video-folder roots. Sidecars (.meta) anchor each thumbnail to its
    //      source so we can do this safely; entries without a sidecar
    //      (pre-feature cache) are kept.
    //   2. LRU eviction across the renderer cache to keep the on-disk
    //      footprint under cfg_CacheQuotaMB (default 500 MB). Throttled
    //      inside FileHelper to one pass per minute so frequent wallpaper
    //      switches don't churn the disk.
    function runCacheGc() {
        if (!plugin_info || !plugin_info.cache_path) return;
        const cacheRoot = Common.urlNative(plugin_info.cache_path);
        // getProjectDirs is deliberately ragged — element 0 is the
        // case-variant workshop group WallpaperListModel falls back through.
        // Passed to a QStringList as-is, QML comma-joins that nested array
        // into one bogus path and the workshop roots never arrive, so flatten
        // here at the boundary rather than changing the shared helper.
        // concat, not flat: QML's V4 engine has no Array.prototype.flat.
        const installed = Common.getProjectDirs(background.steamlibrary)
                                .reduce((acc, el) => acc.concat(el), []);
        const videoDirs = background.videoFolderPath
                        ? [Common.urlNative(background.videoFolderPath)]
                        : [];
        pyext.request_cache_gc(cacheRoot, installed, videoDirs,
                               (background.cacheQuotaMB || 0) * 1024 * 1024);
    }

    Component.onCompleted: {
        diagnostics.setVerboseLogging(verboseLogging);

        // hasLib capability probe — see the property declaration above for
        // why this lives here instead of as a binding.
        hasLib = Common.checklib_wallpaper(background);

        // Seed last_seen_version for the configured wallpapers from the Steam
        // manifest. An unrecorded wallpaper reads as version 0 — older than any
        // manifest timestamp — so without this the Updated badge would light up
        // on the whole library. One-shot, guarded inside FileHelper; an empty
        // steamlibrary just marks it done.
        pyext.seed_last_seen_versions(Common.urlNative(background.steamlibrary));

        runCacheGc();

        // load first backend
        applySource();

        // background signal connect
        background.videoBackendChanged.connect(loadBackend);
        // The render target size is decided when the backend item is created,
        // so changing the scale has to rebuild it.
        background.renderScaleChanged.connect(loadBackend);
        background.okChanged.connect(autoPause);
        background.sourceChanged.connect(applySource);

        lauchPauseTimer.start();
    }
}
}
