// Instantiating config.qml fires the entire KCM page tree:
// config → WallpaperPage + SettingPage + AboutPage. All of those files'
// Component.onCompleted handlers + property bindings + signal handlers
// run during instantiation, giving us coverage on the whole UI surface.
import QtQuick
import QtTest

import "../../plugin/contents/ui" as Plugin

TestCase {
    id: testCase
    name: "Config"
    width: 800; height: 600
    when: windowShown

    // config.qml is lowercase so it can't be referenced as a type via
    // directory import. Load programmatically.
    property var cfg: null
    property var loadError: ""

    Item { id: configHost; anchors.fill: parent }

    function initTestCase() {
        const comp = Qt.createComponent("../../plugin/contents/ui/config.qml");
        if (comp.status === Component.Error) {
            loadError = comp.errorString();
            return;
        }
        cfg = comp.createObject(configHost, {});
        if (!cfg) loadError = "createObject returned null";
    }

    function test_componentInstantiates() {
        if (loadError) console.warn("config load error:", loadError);
        verify(cfg !== null);
        verify(cfg.libcheck !== undefined);
    }

    function test_libcheck_isResolvedObject() {
        // libcheck is { wallpaper: bool, qtwebchannel: bool }
        compare(typeof cfg.libcheck.wallpaper,    "boolean");
        compare(typeof cfg.libcheck.qtwebchannel, "boolean");
    }

    function test_pluginInfo_resolvesEvenWithoutNativePlugin() {
        verify(cfg.plugin_info !== null);
        // Either the stub PluginInfo or the no-lib fallback.
        compare(typeof cfg.plugin_info.version, "string");
        // The stub must not carry the old hardcoded literal — guards against
        // accidental reintroduction of the stale value in stub or production code.
        verify(cfg.plugin_info.version !== "0.6.0",
               "plugin_info.version must not be the stale '0.6.0' sentinel");
    }

    function test_pyext_isCreated() {
        verify(cfg.pyext !== null);
        verify(cfg.pyext.ok);
    }

    function test_config_pyext_is_local_Pyext_type() {
        verify(cfg.pyext !== null);
        // Pyext exposes a readfile(path) function (Pyext.qml). The declarative
        // `Pyext { id: pyext }` resolves to the local-qmldir-registered type;
        // this assertion pins the type contract regardless of how the object
        // is instantiated (createQmlObject template or declarative child).
        compare(typeof cfg.pyext.readfile, "function");
    }

    function test_config_plugin_info_when_libcheck_wallpaper() {
        // The declarative WEKde.PluginInfo { id: nativePluginInfo } resolves
        // to the C++-registered PluginInfo from the captsilver namespace,
        // which exposes a `version` string + `cache_path` url. Verify both.
        verify(cfg.plugin_info !== null);
        compare(typeof cfg.plugin_info.version, "string");
        // cache_path is assignable through plugin_info post-fix (writes
        // through to nativePluginInfo.cache_path on the C++ object).
        cfg.plugin_info.cache_path = "file:///tmp/cache";
        compare(String(cfg.plugin_info.cache_path), "file:///tmp/cache");
    }

    // ── Q9: pyext + plugin_info are declarative children, not Qt.createQmlObject ──
    // When pyext / plugin_info are declared as `Pyext { id: pyext }` /
    // `WEKde.PluginInfo { id: nativePluginInfo }` inside the root scope, they
    // become entries in cfg.data (declarative child items live there in QML).
    // The Qt.createQmlObject(`...`, this) form, by contrast, parents the new
    // object to `this` (cfg) via QObject::setParent() but does NOT add it to
    // the visual-item children/data list — it's only reachable via the JS
    // property. This test fails against the createQmlObject form and passes
    // only when the objects are instantiated declaratively.
    function test_config_pyext_and_plugin_info_are_declarative_tree_children() {
        verify(cfg.pyext !== null);
        verify(cfg.plugin_info !== null);

        let pyextInData = false;
        let pluginInfoInData = false;
        const data = cfg.data || [];
        for (let i = 0; i < data.length; i++) {
            if (data[i] === cfg.pyext)       pyextInData = true;
            if (data[i] === cfg.plugin_info) pluginInfoInData = true;
        }
        verify(pyextInData,
               "cfg.pyext must be a declarative tree child (in cfg.data), "
               + "not a Qt.createQmlObject-parented JS-only reference");
        verify(pluginInfoInData,
               "cfg.plugin_info must point to a declarative tree child "
               + "(in cfg.data), not a Qt.createQmlObject-parented JS-only reference");
    }

    function test_customConf_loadedFromCfgString() {
        // cfg_CustomConf default is "" → loadCustomConf → empty conf with
        // .favor as empty Set.
        verify(cfg.customConf !== null);
        verify(cfg.customConf.favor instanceof Set);
        compare(cfg.customConf.favor.size, 0);
    }

    function test_saveCustomConf_roundTripsThroughCfgCustomConf() {
        cfg.customConf = { favor: new Set(["111", "222"]) };
        cfg.saveCustomConf();
        verify(cfg.cfg_CustomConf.length > 0);
        // Verify that re-decoding produces the same set.
        const back = Plugin.Common.loadCustomConf(cfg.cfg_CustomConf);
        compare(back.favor.size, 2);
        verify(back.favor.has("111"));
    }

    // cfg_CustomConf is a live dependency of customConf: changing the encoded
    // config string at runtime (e.g., favor toggle persisted, KConfig reload)
    // must recompute customConf so dependent consumers (WallpaperListModel's
    // initItemOp at config.qml:142-145 reads customConf.favor) see fresh
    // state. A property binding that self-assigns inside its own evaluator
    // (`property var customConf: { customConf = load(cfg_CustomConf); }`)
    // evaluates ONCE — the assignment lands and QML drops the binding — so
    // the reactivity authored for cfg_CustomConf silently dies. This case
    // pins the live-recompute contract.
    function test_customConf_recomputesOnCfgCustomConfChange() {
        verify(cfg !== null);
        // Encode a starter conf with one favored workshop id.
        const v1 = Plugin.Common.prepareCustomConf({ favor: new Set(["111"]) });
        cfg.cfg_CustomConf = v1;
        tryCompare(cfg.customConf.favor, "size", 1, 1000);
        verify(cfg.customConf.favor.has("111"));

        // Mutate cfg_CustomConf with a different favored set. Pre-fix (binding
        // self-assigns) customConf is frozen at the first eval — favor.size
        // stays 1, has("222") is false. Post-fix (Component.onCompleted +
        // onCfg_CustomConfChanged) customConf recomputes to the new set.
        const v2 = Plugin.Common.prepareCustomConf({ favor: new Set(["222", "333"]) });
        cfg.cfg_CustomConf = v2;
        tryCompare(cfg.customConf.favor, "size", 2, 1000);
        verify(cfg.customConf.favor.has("222"));
        verify(cfg.customConf.favor.has("333"));
        verify(!cfg.customConf.favor.has("111"));
    }

    function test_saveConfig_delegatesToWallpaperPage() {
        // Structural check + best-effort call. saveConfig may legitimately
        // fail without a Steam dir set; either path is acceptable. The
        // useful assertion is that the function exists on the config root.
        verify(typeof cfg.saveConfig === "function");
        try { cfg.saveConfig(); } catch (e) {}
    }

    // Walks cfg's declarative child tree for the SettingPage instance --
    // the one object besides cfg itself that carries cfg_HdrOutput, used
    // here as a cheap "this is SettingPage" fingerprint since ids are
    // file-local in QML and cfg.data doesn't expose SettingPage by name.
    function _findSettingPageByKnownProp(parent, propName) {
        const all = [...(parent.children || []), ...(parent.data || [])];
        for (const c of all) {
            if (c && typeof c[propName] !== "undefined"
                  && typeof c.cfg_HdrOutput !== "undefined") return c;
            const found = _findSettingPageByKnownProp(c, propName);
            if (found) return found;
        }
        return null;
    }

    // ── BackgroundColor wiring ───────────────────────────────────────────────
    // cfg_BackgroundColor is aliased from config.qml down to SettingPage,
    // so writes on either side should mirror through. The setting drives
    // the Rectangle backdrop in main.qml that shows as letterbox bars when
    // a wallpaper's aspect doesn't match the screen.
    function test_cfgBackgroundColor_defaultsToBlackString() {
        verify(cfg !== null);
        compare(cfg.cfg_BackgroundColor, "black");
    }

    function test_cfgBackgroundColor_writePropagatesToSettingPage() {
        verify(cfg !== null);
        // Find the SettingPage child; it owns the actual property.
        const sp = _findSettingPageByKnownProp(cfg, "cfg_BackgroundColor");
        verify(sp !== null);
        cfg.cfg_BackgroundColor = "#112233";
        compare(sp.cfg_BackgroundColor, "#112233");
        // Write from the page side should also mirror back via the alias.
        sp.cfg_BackgroundColor = "#445566";
        compare(cfg.cfg_BackgroundColor, "#445566");
    }

    // ── cfg_PresentMode: alias round-trips through SettingPage's cbPresentMode ─
    // SettingPage declares `property alias cfg_PresentMode: cbPresentMode.currentIndex`
    // so the ComboBox selection writes through to the KConfig-backed
    // wallpaper.configuration.PresentMode at the plasmoid layer.  Locks the
    // 0..4 policy range and the two-way binding (programmatic write -> currentIndex
    // and currentIndex -> alias).
    function test_cfgPresentMode_roundTripsThroughSettingPage() {
        verify(cfg !== null);
        const sp = _findSettingPageByKnownProp(cfg, "cfg_PresentMode");
        verify(sp !== null);
        // Default is Auto (0) per main.xml.
        compare(sp.cfg_PresentMode, 0);
        // Flip to MAILBOX (3) — currentIndex maps directly to policy because
        // the ComboBox model is indexed in PresentModePolicy enum order.
        sp.cfg_PresentMode = 3;
        compare(sp.cfg_PresentMode, 3);
        // Round-trip back to Auto.
        sp.cfg_PresentMode = 0;
        compare(sp.cfg_PresentMode, 0);
    }

    // ── cfg_PauseDebugLogging: alias round-trips through SettingPage's switch ─
    // Mirrors cfg_PresentMode's test: config.qml's root alias has to reach
    // SettingPage's own cfg_PauseDebugLogging (backed by
    // ckbox_pauseDebugLogging.checked), or the switch on the settings page
    // toggles a property nobody persists — main.qml's
    // `WindowModel { logging: wallpaper.configuration.PauseDebugLogging }`
    // would then never see anything but the kcfg default.
    function test_cfgPauseDebugLogging_roundTripsThroughSettingPage() {
        verify(cfg !== null);
        const sp = _findSettingPageByKnownProp(cfg, "cfg_PauseDebugLogging");
        verify(sp !== null);
        // Default is off per main.xml.
        compare(sp.cfg_PauseDebugLogging, false);
        cfg.cfg_PauseDebugLogging = true;
        compare(sp.cfg_PauseDebugLogging, true);
        // Write from the page side should also mirror back via the alias.
        sp.cfg_PauseDebugLogging = false;
        compare(cfg.cfg_PauseDebugLogging, false);
    }

    function _configQmlSource() {
        const xhr = new XMLHttpRequest();
        xhr.open("GET", Qt.resolvedUrl("../../plugin/contents/ui/config.qml"), false);
        xhr.send(null);
        compare(xhr.status, 200, "could not read config.qml source");
        return xhr.responseText;
    }

    // Common.checklib* call Qt.createQmlObject. Running that during binding
    // evaluation re-enters Qt's QML loader on the loading thread and can
    // SIGSEGV in QQmlThread::internalCallMethodInThread — main.qml hit exactly
    // that in production and fixed it by making `hasLib` a plain default it
    // assigns in Component.onCompleted. config.qml's libcheck is the same kind
    // of capability probe and needs the same shape.
    function test_libcheck_probeDeferredOutOfBindingEvaluation() {
        const src = _configQmlSource();
        const at = src.indexOf("property var libcheck");
        verify(at >= 0, "config.qml must declare a libcheck property");
        const rest = src.slice(at);
        const end = rest.indexOf("\n\n");
        const decl = end > 0 ? rest.slice(0, end) : rest.slice(0, 400);
        verify(!/Common\.checklib/.test(decl),
               "libcheck's declaration must not call Common.checklib* — that runs "
             + "Qt.createQmlObject during binding evaluation. Defer the probe to "
             + "Component.onCompleted. Found:\n" + decl);
        verify(/libcheck\s*=\s*\(?\{/.test(src),
               "expected a deferred `libcheck = { ... }` assignment in config.qml");
    }

    // ── cfg_PresentMode / cfg_ScreenSaverPolicy: root alias reaches SettingPage ─
    // Both already had a page-local `property alias cfg_X: someCombo.currentIndex`
    // on SettingPage, so reading/writing them FROM SettingPage always worked --
    // that's what test_cfgPresentMode_roundTripsThroughSettingPage above checks.
    // What was missing is the root alias in config.qml itself, the one Plasma's
    // Apply/persist path actually reads. These write through `cfg.cfg_X` (the
    // root, like Plasma does) and confirm it reaches the page's copy.
    function test_cfgPresentMode_rootWritePropagatesToSettingPage() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_PresentMode !== "undefined",
               "config.qml must declare a root-level cfg_PresentMode alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_PresentMode");
        verify(sp !== null);
        cfg.cfg_PresentMode = 3;
        compare(sp.cfg_PresentMode, 3);
        cfg.cfg_PresentMode = 0;
        compare(sp.cfg_PresentMode, 0);
    }

    function test_cfgScreenSaverPolicy_rootWritePropagatesToSettingPage() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_ScreenSaverPolicy !== "undefined",
               "config.qml must declare a root-level cfg_ScreenSaverPolicy alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_ScreenSaverPolicy");
        verify(sp !== null);
        cfg.cfg_ScreenSaverPolicy = 1;
        compare(sp.cfg_ScreenSaverPolicy, 1);
        cfg.cfg_ScreenSaverPolicy = 0;
        compare(sp.cfg_ScreenSaverPolicy, 0);
    }

    function test_cfgCacheQuotaMB_rootWritePropagatesToSettingPage() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_CacheQuotaMB !== "undefined",
               "config.qml must declare a root-level cfg_CacheQuotaMB alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_CacheQuotaMB");
        verify(sp !== null);
        cfg.cfg_CacheQuotaMB = 250;
        compare(sp.cfg_CacheQuotaMB, 250);
        cfg.cfg_CacheQuotaMB = 500;
        compare(sp.cfg_CacheQuotaMB, 500);
    }

    function test_cfgPlaylistNotifyOnAdvance_rootWritePropagatesToSettingPage() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_PlaylistNotifyOnAdvance !== "undefined",
               "config.qml must declare a root-level cfg_PlaylistNotifyOnAdvance alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_PlaylistNotifyOnAdvance");
        verify(sp !== null);
        cfg.cfg_PlaylistNotifyOnAdvance = true;
        compare(sp.cfg_PlaylistNotifyOnAdvance, true);
        cfg.cfg_PlaylistNotifyOnAdvance = false;
        compare(sp.cfg_PlaylistNotifyOnAdvance, false);
    }

    function test_cfgPauseOnGameModeOrVr_rootAliasRoundTripsThroughSettingPage() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_PauseOnGameModeOrVr !== "undefined",
               "config.qml must declare a root-level cfg_PauseOnGameModeOrVr alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_PauseOnGameModeOrVr");
        verify(sp !== null, "SettingPage must expose cfg_PauseOnGameModeOrVr");
        const orig = cfg.cfg_PauseOnGameModeOrVr;
        try {
            cfg.cfg_PauseOnGameModeOrVr = true;
            compare(sp.cfg_PauseOnGameModeOrVr, true);
            sp.cfg_PauseOnGameModeOrVr = false;
            compare(cfg.cfg_PauseOnGameModeOrVr, false);
            cfg.cfg_PauseOnGameModeOrVr = true;
            compare(sp.cfg_PauseOnGameModeOrVr, true);
        } finally {
            cfg.cfg_PauseOnGameModeOrVr = orig;
        }
    }

    // ── cfg_RenderScale / cfg_MsaaMode: no declaration anywhere before the fix ─
    // Unlike cfg_PresentMode/cfg_ScreenSaverPolicy, SettingPage never declared
    // these locally either -- its render-resolution and anti-aliasing combo
    // boxes read/write the bare identifier, which threw
    // `ReferenceError: cfg_RenderScale/cfg_MsaaMode is not defined` the moment
    // SettingPage's Component.onCompleted ran. Existence (not just a
    // successful round trip once it exists) is the actual regression this
    // guards -- reading an undeclared QML property from outside quietly
    // returns undefined rather than throwing, which is why the ReferenceError
    // only ever showed up in the journal, not as a test failure, before this
    // assertion existed.
    function test_cfgRenderScale_declaredAtRootAndWritable() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_RenderScale !== "undefined",
               "config.qml must declare a root-level cfg_RenderScale property -- "
             + "SettingPage's render-resolution combo box reads/writes this "
             + "identifier unqualified and throws a ReferenceError without it");
        cfg.cfg_RenderScale = 50;
        compare(cfg.cfg_RenderScale, 50);
    }

    function test_cfgMsaaMode_declaredAtRootAndWritable() {
        verify(cfg !== null);
        verify(typeof cfg.cfg_MsaaMode !== "undefined",
               "config.qml must declare a root-level cfg_MsaaMode property -- "
             + "SettingPage's anti-aliasing combo box reads/writes this "
             + "identifier unqualified and throws a ReferenceError without it");
        cfg.cfg_MsaaMode = 2;
        compare(cfg.cfg_MsaaMode, 2);
    }

    function _findScreenSaverCombo(root) {
        const seen = new Set();
        function walk(node) {
            if (!node || seen.has(node)) return null;
            seen.add(node);
            if (node.model && typeof node.model.length === "number"
                && node.model.length > 0
                && node.model[0] && node.model[0].value === 0
                && typeof node.model[0].text === "string"
                && node.model[0].text.indexOf("Keep running") !== -1) {
                return node;
            }
            const next = [];
            if (node.contentItem) next.push(node.contentItem);
            if (node.children) {
                for (let i = 0; i < node.children.length; ++i) next.push(node.children[i]);
            }
            if (node.data) {
                for (let i = 0; i < node.data.length; ++i) next.push(node.data[i]);
            }
            for (const c of next) {
                const hit = walk(c);
                if (hit) return hit;
            }
            return null;
        }
        return walk(root);
    }

    function test_screenSaverPolicyCombo_onlyOffersImplementedPolicies() {
        verify(cfg !== null);
        const cb = _findScreenSaverCombo(cfg);
        verify(cb !== null, "ScreenSaverPolicy ComboBox not found in SettingPage");
        const values = [];
        for (let i = 0; i < cb.model.length; ++i)
            values.push(cb.model[i].value);
        compare(values, [0, 1],
                "ScreenSaverPolicy combo must only list implemented policies (0=Keep running, 1=Pause)");
    }

    function test_screenSaverPolicy_legacyValueNormalizesToPauseOnLoad() {
        const comp = Qt.createComponent("../../plugin/contents/ui/config.qml");
        compare(comp.status, Component.Ready, comp.errorString());

        // Stored value 2 (removed placeholder) must normalize to Pause (1)
        // rather than selecting an invalid index or writing -1 into config.
        const cfg2 = comp.createObject(configHost, { cfg_ScreenSaverPolicy: 2 });
        verify(cfg2 !== null);
        try {
            const cb2 = _findScreenSaverCombo(cfg2);
            verify(cb2 !== null);
            compare(cfg2.cfg_ScreenSaverPolicy, 1,
                    "legacy ScreenSaverPolicy=2 must normalize to 1 (Pause)");
            compare(cb2.currentIndex, 1,
                    "combo must display the Pause entry for legacy value 2");
        } finally {
            cfg2.destroy();
        }

        // Stored -1 (from an out-of-range lookup) must also normalize to Pause.
        const cfgNeg = comp.createObject(configHost, { cfg_ScreenSaverPolicy: -1 });
        verify(cfgNeg !== null);
        try {
            const cbNeg = _findScreenSaverCombo(cfgNeg);
            verify(cbNeg !== null);
            compare(cfgNeg.cfg_ScreenSaverPolicy, 1,
                    "invalid ScreenSaverPolicy=-1 must normalize to 1 (Pause)");
            compare(cbNeg.currentIndex, 1,
                    "combo must display the Pause entry for invalid value -1");
        } finally {
            cfgNeg.destroy();
        }

        // Valid stored 0 (Keep running) must stay 0; writing a legacy 2 later
        // must normalize back to Pause (1), and activating index 0 must write 0.
        const cfg0 = comp.createObject(configHost, { cfg_ScreenSaverPolicy: 0 });
        verify(cfg0 !== null);
        try {
            const cb0 = _findScreenSaverCombo(cfg0);
            verify(cb0 !== null);
            compare(cfg0.cfg_ScreenSaverPolicy, 0,
                    "valid ScreenSaverPolicy=0 must remain 0 (Keep running)");
            compare(cb0.currentIndex, 0,
                    "combo must display Keep running for value 0");
            cfg0.cfg_ScreenSaverPolicy = 2;
            compare(cfg0.cfg_ScreenSaverPolicy, 1,
                    "post-load assignment of legacy value 2 must normalize to 1 (Pause)");
            compare(cb0.currentIndex, 1,
                    "combo must switch to Pause after normalizing value 2");
            cb0.currentIndex = 0;
            cb0.activated(0);
            compare(cfg0.cfg_ScreenSaverPolicy, 0,
                    "selecting Keep running in the combo must write 0 to cfg_ScreenSaverPolicy");
        } finally {
            cfg0.destroy();
        }
    }

    function test_mprisPlayer_rootAliasAndControlsRoundTrip() {
        verify(typeof cfg.cfg_MprisPlayer === "string",
               "config.qml must declare root-level cfg_MprisPlayer alias");
        const sp = _findSettingPageByKnownProp(cfg, "cfg_MprisPlayer");
        verify(sp !== null, "SettingPage must expose cfg_MprisPlayer");

        const orig = cfg.cfg_MprisPlayer;
        try {
            compare(cfg.cfg_MprisPlayer, "");
            compare(sp.cfg_MprisPlayer, "");

            // Find the MprisMonitor probe, TextField, ComboBox, Clear and Refresh controls.
            function findByObjectName(root, targetName) {
                if (!root) return null;
                if (root.objectName === targetName) return root;
                const buckets = [root.children || [], root.data || [], root.resources || []];
                for (const b of buckets) {
                    for (let i = 0; i < b.length; i++) {
                        const hit = findByObjectName(b[i], targetName);
                        if (hit) return hit;
                    }
                }
                return null;
            }
            const probe   = findByObjectName(sp, "mprisPlayerProbe");
            const input   = findByObjectName(sp, "mprisPlayerInput");
            const combo   = findByObjectName(sp, "mprisPlayerCombo");
            const clear   = findByObjectName(sp, "mprisPlayerClear");
            const refresh = findByObjectName(sp, "mprisPlayerRefresh");
            verify(probe !== null, "SettingPage must instantiate mprisPlayerProbe");
            verify(input !== null, "SettingPage must provide mprisPlayerInput TextField");
            verify(combo !== null, "SettingPage must provide mprisPlayerCombo ComboBox");
            verify(clear !== null, "SettingPage must provide mprisPlayerClear Button");
            verify(refresh !== null, "SettingPage must provide mprisPlayerRefresh Button");

            // Initial load must probe running players once without engaging playback tracking.
            verify(probe.refreshAvailablePlayersCount >= 1);
            compare(probe.engageCount, 0);

            // Typing into the TextField updates root cfg_MprisPlayer.
            input.text = "  spotify  ";
            input.textEdited();
            compare(cfg.cfg_MprisPlayer, "spotify");
            compare(sp.cfg_MprisPlayer, "spotify");

            // Populating detected players updates the ComboBox and picking one sets cfg_MprisPlayer.
            probe.availablePlayers = ["plasma-browser-integration", "spotify", "vlc"];
            const vlcIdx = combo.model.findIndex(item => item.value === "vlc");
            verify(vlcIdx > 0, "detected player 'vlc' must appear in mprisPlayerCombo");
            combo.currentIndex = vlcIdx;
            combo.activated(vlcIdx);
            compare(cfg.cfg_MprisPlayer, "vlc");
            compare(input.text, "vlc");

            // Clicking Refresh triggers another async probe.
            const beforeRefresh = probe.refreshAvailablePlayersCount;
            refresh.clicked();
            compare(probe.refreshAvailablePlayersCount, beforeRefresh + 1);

            // Clicking Clear resets to Automatic ("").
            clear.clicked();
            compare(cfg.cfg_MprisPlayer, "");
            compare(input.text, "");
            compare(combo.currentIndex, 0);
        } finally {
            cfg.cfg_MprisPlayer = orig;
        }
    }

    function test_iconSizesPropertyRemoved() {
        compare(cfg.iconSizes, undefined,
            "config.qml's dead PlasmaCore.Units probe (iconSizes) should be deleted, "
            + "not merely unused");
    }

    function test_config_qml_hasNoPlasmaCoreImport() {
        const src = _configQmlSource();
        verify(src.indexOf("org.kde.plasma.core") === -1,
            "config.qml still imports org.kde.plasma.core — the dead Plasma-5.18 "
            + "compat probe (or its import) was not fully removed");
    }

}
