import QtQuick 2.6
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.5
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.kirigami 2.4 as Kirigami
import com.github.captsilver.wallpaperEngineKde 1.2 as WEKde

import "page"

ColumnLayout {
    id: root
    spacing: 5

    // Устанавливаем тему для всех дочерних элементов
    Kirigami.Theme.colorSet: Kirigami.Theme.Window
    Kirigami.Theme.inherit: false

    // Required by Plasma 6
    property var configDialog
    property var wallpaperConfiguration

    property string cfg_SteamLibraryPath
    property string cfg_WallpaperWorkShopId
    property string cfg_WallpaperSource
    property string cfg_FilterStr
    property int    cfg_SortMode
    property string cfg_VideoFolderPath

    // Playlist state goes through wallpaperConfiguration directly (live)
    // rather than cfg_*. cfg_* writes for these new fields didn't enable
    // the Apply button in our testing — the field is recognized by
    // KConfigPropertyMap (defined in main.xml) but the cfg_ diff tracker
    // doesn't pick up programmatic writes for entries that haven't yet
    // been persisted to appletsrc. Direct wallpaperConfiguration writes
    // are LIVE: the runtime sees them immediately, no Apply needed for
    // activation. Reading uses bracket-notation-friendly bindings so
    // the dialog reflects the current state.
    readonly property string activePlaylistId: wallpaperConfiguration
        ? (wallpaperConfiguration["ActivePlaylistId"] || "") : ""
    readonly property int currentItemIndex: wallpaperConfiguration
        ? (wallpaperConfiguration["CurrentItemIndex"] || 0) : 0

    property alias  cfg_Fps:                 settingPage.cfg_Fps
    property alias  cfg_Volume:              settingPage.cfg_Volume
    property alias  cfg_MpvStats:            settingPage.cfg_MpvStats
    property alias  cfg_MpvPowerSaving:      settingPage.cfg_MpvPowerSaving
    property alias  cfg_VerboseLogging:      settingPage.cfg_VerboseLogging
    property alias  cfg_Speed:               settingPage.cfg_Speed
    property alias  cfg_MuteAudio:           settingPage.cfg_MuteAudio
    property alias  cfg_MouseInput:          settingPage.cfg_MouseInput
    property alias  cfg_AnimatedPreview:     settingPage.cfg_AnimatedPreview
    property alias  cfg_ResumeTime:          settingPage.cfg_ResumeTime
    property alias  cfg_SwitchTimer:         settingPage.cfg_SwitchTimer
    property alias  cfg_RandomizeWallpaper:  settingPage.cfg_RandomizeWallpaper
    property alias  cfg_NoRandomWhilePaused: settingPage.cfg_NoRandomWhilePaused
    property alias  cfg_PauseFilterByScreen: settingPage.cfg_PauseFilterByScreen
    property alias  cfg_PauseDebugLogging:   settingPage.cfg_PauseDebugLogging
    property alias  cfg_PauseOnBatPower:     settingPage.cfg_PauseOnBatPower
    property alias  cfg_PauseBatPercent:     settingPage.cfg_PauseBatPercent
    property alias  cfg_HdrOutput:           settingPage.cfg_HdrOutput
    property alias  cfg_SystemAudioCapture:  settingPage.cfg_SystemAudioCapture
    property alias  cfg_MprisPlayer:         settingPage.cfg_MprisPlayer
    property alias  cfg_BackgroundColor:     settingPage.cfg_BackgroundColor
    // These four have a matching `property alias` on SettingPage already
    // (cbPresentMode.currentIndex, cbScreenSaverPolicy.currentIndex,
    // ckbox_playlistNotify.checked, spin_cacheQuota.value) but were missing
    // the root-level alias down to it, same as the block above -- Plasma's
    // Apply/persist path never reads the page-local copy, so these four
    // controls looked like they worked (the combo boxes/switch/spinbox
    // read and wrote their own alias fine) while silently never saving.
    property alias  cfg_PresentMode:         settingPage.cfg_PresentMode
    property alias  cfg_ScreenSaverPolicy:   settingPage.cfg_ScreenSaverPolicy
    property alias  cfg_PauseOnGameModeOrVr: settingPage.cfg_PauseOnGameModeOrVr
    property alias  cfg_PlaylistNotifyOnAdvance: settingPage.cfg_PlaylistNotifyOnAdvance
    property alias  cfg_CacheQuotaMB:        settingPage.cfg_CacheQuotaMB
    property int    cfg_DisplayMode
    property int    cfg_PauseMode
    property int    cfg_VideoBackend
    // Render resolution and anti-aliasing combo boxes on SettingPage read
    // and write these two unqualified (Common.cbCurrentValue/cbIndexOfValue,
    // same shape as cfg_PauseMode/cfg_DisplayMode/cfg_VideoBackend above) --
    // there was no declaration anywhere for either, so both threw
    // `ReferenceError: cfg_RenderScale/cfg_MsaaMode is not defined` the
    // moment SettingPage loaded. QML's unqualified lookup walks up from
    // SettingPage's own scope to this root, so declaring them here (with no
    // page-local shadow, matching cfg_PauseMode's shape) is enough.
    property int    cfg_RenderScale
    property int    cfg_MsaaMode

    property int    cfg_PerOptChanged: 0

    property string cfg_CustomConf
    // Pure value binding (no self-assign): `customConf` is the decoded form
    // of `cfg_CustomConf` and recomputes whenever the encoded string changes.
    // The previous block-body `property var customConf: { customConf = ... }`
    // form imperatively assigned customConf inside its own evaluator — QML
    // evaluates once, the assign lands, then the binding is dropped — which
    // silently killed reactivity for the cfg_CustomConf dep the binding read.
    // Mirrors main.qml:124's customConf form for parity.
    property var customConf: Common.loadCustomConf(cfg_CustomConf)

    // One-shot capability probes, NOT live bindings. Common.checklib* calls
    // Qt.createQmlObject, and invoking that DURING binding evaluation (i.e.
    // while this file is still loading) re-enters Qt's QML loader on the same
    // thread and can SIGSEGV in QQmlThread::internalCallMethodInThread —
    // main.qml carries the same note on its hasLib property after hitting
    // exactly that in production. The `false` defaults keep every consumer's
    // binding valid during load; Component.onCompleted below assigns the real
    // answers, and the resulting libcheckChanged re-evaluates those bindings.
    property var libcheck: ({ wallpaper: false, qtwebchannel: false })

    Component.onCompleted: {
        libcheck = {
            wallpaper: Common.checklib_wallpaper(root),
            qtwebchannel: Common.checklib_webchannel(root)
        };
    }


    // C++-backed PluginInfo. Eagerly created; the underlying object is a
    // cheap C++ instance (just stores version + cache_path strings — see
    // src/PluginInfo.cpp). plugin_info below routes consumers to this when
    // libcheck.wallpaper is true, or to a stub dict otherwise.
    WEKde.PluginInfo {
        id: nativePluginInfo
    }

    // Exposed as a property so external scopes (e.g. `root.plugin_info`
    // inside child item bindings, or `cfg.plugin_info` from tests) can read
    // it. Conditional routing keeps the original duck-typed shape: when the
    // native lib is unavailable, fall back to a stub dict; otherwise return
    // the C++ object (writes to `.cache_path` propagate to nativePluginInfo).
    readonly property var plugin_info: libcheck.wallpaper
        ? nativePluginInfo
        : ({ version: "-", cache_path: null })

    // FileHelper-based Pyext (no Python/WebSocket dependency). Declared
    // declaratively now — Pyext is in the local qmldir, so no extra import
    // is needed. Lifetime follows the parent Item tree, so the explicit
    // Component.onDestruction destroy() that used to clean up the
    // createQmlObject-created object is no longer required.
    Pyext {
        id: pyextItem
        // Seed readfile roots from the configurator's settings expressions.
        // cfg_SteamLibraryPath is a plain string (not a URL); cfg_VideoFolderPath
        // likewise. plugin_info.cache_path is added when available — it's not
        // load-bearing for any current readFile call site but seeded for
        // symmetry with future plugin dirs.
        seedRoots: {
            var roots = [];
            if (cfg_SteamLibraryPath)
                roots.push(Common.urlNative(cfg_SteamLibraryPath));
            if (typeof cfg_VideoFolderPath !== "undefined" && cfg_VideoFolderPath)
                roots.push(Common.urlNative(cfg_VideoFolderPath));
            if (plugin_info && plugin_info.cache_path)
                roots.push(Common.urlNative(plugin_info.cache_path));
            return roots;
        }
    }

    // Alias exposes the Pyext item as `root.pyext` so external scopes (child
    // item bindings like `VideoPage { pyext: root.pyext }`, plus tests doing
    // `cfg.pyext`) can read it the same way the previous `property var pyext`
    // form allowed. Sibling bindings inside this file can use either form.
    readonly property alias pyext: pyextItem

    function saveConfig() {
        wallpaperPage.saveConfig();
    }

    WallpaperListModel {
        id: wpListModel
        pyext: root.pyext
        workshopDirs: Common.getProjectDirs(cfg_SteamLibraryPath)
        globalConfigPath: Common.getGlobalConfigPath(cfg_SteamLibraryPath)
        filterStr: cfg_FilterStr
        sortMode: cfg_SortMode
        initItemOp: (item) => {
            if(!root.customConf) return;
            item.favor = root.customConf.favor.has(item.workshopid);
        }
        loadEnabled: Boolean(cfg_SteamLibraryPath)
        readfile: pyext.readfile
        // Re-read the manifest whenever the user re-configures the Steam
        // library path. Empty path => empty map => no badges.
        workshopManifest: cfg_SteamLibraryPath
                          ? pyext.read_workshop_manifest(Common.urlNative(cfg_SteamLibraryPath))
                          : ({})
        seenVersions: pyext.all_seen_versions()
    }

    PlaylistController {
        id: playlistController
        wpListModel: wpListModel
        videoListModel: videoPage.videoListModel

        // editorMode=true: this mgr does CRUD + tracks activeId for UI but
        // does NOT tick the wallpaper or arm a timer. The runtime mgr (in
        // main.qml) is the sole owner of the playback cycle. Without this
        // gate, both mgrs would arm independent timers + race to write
        // CurrentItemIndex with different shuffle picks.
        editorMode: true

        activePlaylistIdRead:      root.activePlaylistId
        currentItemIndexRead:      root.currentItemIndex
        randomizeWallpaperRead:    root.cfg_RandomizeWallpaper
        switchTimerRead:           root.cfg_SwitchTimer
        // Runtime watches this for changes (see main.qml). Not relevant
        // here because editorMode gates the watcher off, but kept wired
        // for symmetry / tooling.
        playlistsReloadSeqRead:    root.wallpaperConfiguration
                                       ? (root.wallpaperConfiguration["PlaylistsReloadSeq"] || 0)
                                       : 0

        // ActivePlaylistId / CurrentItemIndex: write directly to
        // wallpaperConfiguration so they propagate live to the runtime
        // instance and don't interfere with cfg_-vs-plasmoid Apply
        // tracking (cfg_ writes for these new fields didn't enable Apply
        // in testing — the cfg_ diff tracker seems to bind only for
        // entries that have been persisted at least once).
        // WallpaperWorkShopId / WallpaperSource: keep going through cfg_*
        // (legacy flow used by manual wallpaper picks; Apply commits).
        setActivePlaylistId: function(id) {
            if (root.wallpaperConfiguration)
                root.wallpaperConfiguration["ActivePlaylistId"] = id;
        }
        setCurrentItemIndex: function(idx) {
            if (root.wallpaperConfiguration)
                root.wallpaperConfiguration["CurrentItemIndex"] = idx;
        }
        // No-op: only the RUNTIME PlaylistController should change the
        // wallpaper. When the dialog's mgr.activate fires its first tick,
        // we used to write cfg_WallpaperSource here — but that silently
        // burned the user's "unsaved-change" budget: cfg_WallpaperSource
        // gets pinned to the cycled wallpaper, so when the user later
        // deactivates and picks a wallpaper that happens to match what's
        // already in cfg_ (or what the dialog snapshotted at open), Apply
        // sees zero diff and stays grayed. The runtime's live write to
        // `wallpaper.configuration.WallpaperSource` is what actually
        // changes the user's wallpaper; the dialog doesn't need to echo it.
        setWallpaperFromItem: function(item) { }
        // Editor side: every CRUD writes to playlists.json + the mgr emits
        // persisted(). The controller calls this to bump the live wcfg
        // counter so the runtime mgr re-reads the file and picks up the
        // user's edits (interval change, items added/removed, mode swap)
        // without a plasmashell restart.
        bumpReloadSeq: function() {
            if (!root.wallpaperConfiguration) return;
            const cur = root.wallpaperConfiguration["PlaylistsReloadSeq"] || 0;
            root.wallpaperConfiguration["PlaylistsReloadSeq"] = cur + 1;
        }
    }

    function saveCustomConf() {
        cfg_CustomConf = Common.prepareCustomConf(this.customConf);
    }


    // Content
    PlasmaComponents.TabBar {
        id: bar
        implicitWidth: font.pixelSize*8 * 5
        PlasmaComponents.TabButton {
            text: i18nc("@title:tab wallpapers list", "Wallpapers")
        }
        PlasmaComponents.TabButton {
            text: i18nc("@title:tab videos list", "Videos")
        }
        PlasmaComponents.TabButton {
            text: i18nc("@title:tab playlists list", "Playlists")
        }
        PlasmaComponents.TabButton {
            text: i18nc("@title:tab settings panel", "Settings")
        }
        PlasmaComponents.TabButton {
            text: i18nc("@title:tab about info", "About")
        }
    }

    StackLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        currentIndex: bar.currentIndex

        WallpaperPage {
            id: wallpaperPage
            playlistManager: playlistController.manager
            cfg_ActivePlaylistId: root.activePlaylistId
            cfg_CurrentItemIndex: root.currentItemIndex
        }

        VideoPage {
            id: videoPage
            cfg_VideoFolderPath: root.cfg_VideoFolderPath
            activeWorkshopId: root.cfg_WallpaperWorkShopId
            cachePath: root.plugin_info ? (root.plugin_info.cache_path || "") : ""
            pyext: root.pyext
            playlistManager: playlistController.manager
            onCfg_VideoFolderPathChanged: root.cfg_VideoFolderPath = videoPage.cfg_VideoFolderPath
            onCommitWallpaper: (item) => {
                root.cfg_WallpaperWorkShopId = item.workshopid;
                root.cfg_WallpaperSource = Common.packWallpaperSource(item);
            }
        }

        PlaylistsPage {
            id: playlistsPage
            manager: playlistController.manager
            wpListModel: wpListModel
            videoListModel: videoPage.videoListModel
            cfg_ActivePlaylistId: root.activePlaylistId
            cfg_CurrentItemIndex: root.currentItemIndex
        }

        SettingPage {
            id: settingPage
        }

        AboutPage {}
    }
}
