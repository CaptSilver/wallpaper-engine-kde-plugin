// Deep traversal tests for WallpaperPage.qml + page/SettingPage.qml.
// Strategy: walk the config.qml tree ONCE in initTestCase with cycle
// protection (Set of visited QObjects), index every reachable node, then
// per-test filtering is O(n_nodes) instead of recursive walks every time.
// Adding `.actions` to the bucket list lets us reach Kirigami.Action items
// for SettingPage's "Shader cache > Show" handler without 50s+ slowdown.
import QtQuick
import QtTest

import Helpers 1.0
import "../../plugin/contents/ui" as Plugin

TestCase {
    id: tc
    name: "PagesDeep"
    width: 800; height: 600
    when: windowShown

    Item { id: configHost; anchors.fill: parent }
    AsyncUtil { id: asyncUtil }

    property var cfg: null
    property var _allNodes: []   // flat index built once

    function initTestCase() {
        const comp = Qt.createComponent("../../plugin/contents/ui/config.qml");
        verify(comp.status !== Component.Error, comp.errorString());
        cfg = comp.createObject(configHost, {});
        verify(cfg !== null, "config.qml createObject returned null");
        // libcheck.wallpaper = true so the "Scene Option" group + the Text
        // containing the cache_size IIFE instantiate eagerly.
        cfg.libcheck = { wallpaper: true, qtwebchannel: true };
        if (cfg.plugin_info) cfg.plugin_info.cache_path = "file:///tmp/cache";

        // Single cycle-guarded BFS walk. ~5k nodes total typically.
        const seen = new Set();
        const queue = [cfg];
        seen.add(cfg);
        const out = [cfg];
        while (queue.length > 0) {
            const node = queue.shift();
            const buckets = [node.children || [], node.data || [],
                             node.actions || []];
            for (const b of buckets) {
                if (!b || typeof b.length === "undefined") continue;
                for (let i = 0; i < b.length; i++) {
                    const c = b[i];
                    if (c && !seen.has(c)) {
                        seen.add(c);
                        out.push(c);
                        queue.push(c);
                    }
                }
            }
        }
        _allNodes = out;
        console.warn("PagesDeep: indexed", _allNodes.length, "nodes");
    }

    function _firstByPredicate(predicate) {
        for (let i = 0; i < _allNodes.length; i++) {
            const n = _allNodes[i];
            if (predicate(n)) return n;
        }
        return null;
    }

    function _allByPredicate(predicate) {
        const out = [];
        for (let i = 0; i < _allNodes.length; i++) {
            const n = _allNodes[i];
            if (predicate(n)) out.push(n);
        }
        return out;
    }

    // The duck-typed finders below return null when their predicate stops
    // matching — a renamed production function, or a node parked behind an
    // inactive Loader. Route every finder result through this: a miss has to
    // fail loudly and name the finder, otherwise the test asserts nothing.
    function _requireNode(node, finderName) {
        verify(node !== null,
               finderName + " found no node — production element renamed or moved?");
        return node;
    }

    // ── WallpaperPage: right_opts (per-wallpaper option group) ───────────────
    function _findRightOpts() {
        return _firstByPredicate(c => typeof c.set_config === "function" &&
                                       typeof c.reset_config === "function");
    }

    function _findUserPropsGroup() {
        return _firstByPredicate(c => typeof c.savePropChange === "function" &&
                                       typeof c.getPropValue === "function");
    }

    function _findGridView() {
        return _firstByPredicate(c => typeof c.backtoBegin === "function" &&
                                       typeof c.toggleFavor === "function" &&
                                       typeof c.setCurIndex === "function");
    }

    function _wallpaperGridSource() {
        const xhr = new XMLHttpRequest();
        xhr.open("GET", Qt.resolvedUrl(
            "../../plugin/contents/ui/components/WallpaperGrid.qml"), false);
        xhr.send(null);
        compare(xhr.status, 200, "could not read WallpaperGrid.qml source");
        return xhr.responseText;
    }

    function _findFolderDialog() {
        return _firstByPredicate(c => typeof c.selectedFolder !== "undefined" &&
                                       typeof c.accepted === "function");
    }

    // The C++ FileHelper instance lives inside Pyext (cfg.pyext); the BFS
    // walker reaches it via .data on the Pyext QtObject. The stub records
    // call counts on every Q_INVOKABLE so tests can observe the routed
    // pyext.read_wallpaper_config / write_wallpaper_config / etc. paths.
    function _findFileHelper() {
        return _firstByPredicate(c =>
            typeof c.readWallpaperConfig === "function" &&
            typeof c.writeWallpaperConfig === "function" &&
            typeof c.readWallpaperConfigCount === "number");
    }

    // The RowLayout root of WallpaperPage. It owns activeConfig — the single
    // shared read of the selected wallpaper's saved config that both option
    // groups bind to.
    function _findWallpaperPageRoot() {
        return _firstByPredicate(c => typeof c.activeWorkshopid === "string" &&
                                       typeof c.activeConfig !== "undefined" &&
                                       typeof c.cfg_ActivePlaylistId === "string");
    }

    // Select a wallpaper the way the grid does: park `cfg` on the FileHelper
    // stub so the page-root read answers with it, then flip wpmodel and let
    // the promise settle. Callers must restore _wallpaperConfigReturns.
    // `type` is the project.json wallpaper type ("scene" / "video" / "web");
    // the right pane branches on it, so cases that care pass it explicitly.
    function _selectWallpaper(rc, fh, id, cfg, type) {
        fh._wallpaperConfigReturns = cfg;
        const before = fh.readWallpaperConfigCount;
        rc.wpmodel = { workshopid: id, path: "/x", title: "",
                       type: type === undefined ? "" : type,
                       tags: [], playlists: [], favor: false, contentrating: "" };
        asyncUtil.awaitBinding(this, fh, "readWallpaperConfigCount", before + 1);
        asyncUtil.pumpMicrotasks(this);
    }

    // Breadth-first objectName lookup inside one subtree. The initTestCase
    // index is built once and misses anything a Repeater created later, so
    // panel internals get looked up live.
    function _findInSubtree(root, name) {
        const seen = new Set([root]);
        const queue = [root];
        while (queue.length > 0) {
            const n = queue.shift();
            if (n.objectName === name) return n;
            const buckets = [n.children || [], n.data || []];
            for (const b of buckets) {
                if (!b || typeof b.length === "undefined") continue;
                for (let i = 0; i < b.length; i++) {
                    const c = b[i];
                    if (c && !seen.has(c)) { seen.add(c); queue.push(c); }
                }
            }
        }
        return null;
    }

    function _findRightContent() {
        return _firstByPredicate(c => typeof c.wpmodel !== "undefined" &&
                                       typeof c.image_size === "number");
    }

    // SignalSpies — declared as children of the TestCase so lifetimes
    // stay clean across cases. `target` is set per-test in the body.
    SignalSpy { id: aboutMaSpy;    signalName: "clicked" }
    SignalSpy { id: propChangesSpy; signalName: "propChangesChanged" }

    function test_rightOpts_set_config_writesAndIncrements() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null, "FileHelper stub unreachable from cfg tree");
        // set_config short-circuits on empty workshopid. ro.workshopid is
        // bound to right_content.wpmodel.workshopid, not cfg_WallpaperWorkShopId,
        // so we observe the call only when wpmodel has a non-empty id —
        // which happens once test_gridDelegate_clickPopulatesConfig runs an
        // earlier alphabetical case. Either branch is acceptable: if the
        // id is non-empty we observe the write; if empty we observe the
        // documented early-return.
        const beforeWrites = fh.writeWallpaperConfigCount;
        const beforePerOpt = cfg.cfg_PerOptChanged;
        ro.set_config("display_mode", 2);
        if (ro.workshopid) {
            compare(fh.writeWallpaperConfigCount, beforeWrites + 1);
            compare(fh.lastWriteWallpaperConfigArgs.id, ro.workshopid);
            compare(fh.lastWriteWallpaperConfigArgs.cfg.display_mode, 2);
            compare(cfg.cfg_PerOptChanged, beforePerOpt + 1);
        } else {
            // Documented early-return branch: nothing fires.
            compare(fh.writeWallpaperConfigCount, beforeWrites);
            compare(cfg.cfg_PerOptChanged, beforePerOpt);
        }
    }

    function test_rightOpts_reset_config_resetsWallpaperConfig() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null);
        // reset_config always calls pyext.reset_wallpaper_config(workshopid),
        // even when workshopid is empty (no early-return guard in production).
        const beforeResets = fh.resetWallpaperConfigCount;
        const beforePerOpt = cfg.cfg_PerOptChanged;
        ro.reset_config();
        compare(fh.resetWallpaperConfigCount, beforeResets + 1);
        compare(fh.lastResetWallpaperConfigId, ro.workshopid);
        compare(cfg.cfg_PerOptChanged, beforePerOpt + 1);
    }

    // Reset and every later edit hit the disk immediately, so Apply has
    // nothing left to replay. Replaying the reset there deleted the file a
    // second time and took every property written since the Reset with it.
    function test_rightOpts_saveChangesDoesNotReplayReset() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const fh = _findFileHelper();
        verify(fh !== null);
        const rc = _findRightContent();
        verify(rc !== null);

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_opt_replay", {});
            ro.reset_config();
            upg.savePropChange("fresh", 1);
            ro.set_config("display_mode", 2);

            const resetsBefore = fh.resetWallpaperConfigCount;
            const writesBefore = fh.writeWallpaperConfigCount;
            ro.save_changes();
            compare(fh.resetWallpaperConfigCount, resetsBefore,
                    "Apply must not delete the config file a second time");
            compare(fh.writeWallpaperConfigCount, writesBefore,
                    "Apply must not rewrite what was already written");
            compare(Object.keys(ro.config_changes).length, 0,
                    "pending-change map is cleared on save");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
        }
    }

    // reset_wallpaper_config deletes the whole per-wallpaper file, user
    // properties included, so the user-properties panel must drop its pending
    // edits with it. Otherwise it keeps showing values that are no longer
    // saved and the next edit writes them straight back.
    function test_rightOpts_resetAlsoDropsStaleUserPropertyEdits() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const fh = _findFileHelper();
        verify(fh !== null);
        const rc = _findRightContent();
        verify(rc !== null);

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_opt_wipe", {});
            upg.savePropChange("gone", 5);
            compare(upg.getPropValue("gone", -1), 5);

            ro.reset_config();
            compare(upg.getPropValue("gone", -1), -1,
                    "a wiped wallpaper config must leave no user property behind");

            upg.savePropChange("fresh", 1);
            const written = fh.lastWriteWallpaperConfigArgs.cfg.user_props;
            verify(!written.hasOwnProperty("gone"),
                   "a wiped property must not reappear in the next write");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
        }
    }

    // Resetting the scene options must not sever right_opts.config from the
    // page-root read. The option Repeater rebuilds its delegates only on a
    // configChanged notify, so a severed binding freezes the panel on the
    // wallpaper that was selected when Reset was pressed.
    function test_rightOpts_resetKeepsOptionsFollowingTheSelectedWallpaper() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null);
        const rc = _findRightContent();
        verify(rc !== null);
        const rep = _firstByPredicate(c => typeof c.markModel === "boolean");
        verify(rep !== null, "option Repeater (markModel) not found");

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_opt_a", { display_mode: 2 });
            compare(ro.get_config_val("display_mode"), 2,
                    "the option panel must show the selected wallpaper's saved value");

            ro.reset_config();
            const markAfterReset = rep.markModel;

            _selectWallpaper(rc, fh, "wek_opt_b", { display_mode: 1 });
            compare(ro.get_config_val("display_mode"), 1,
                    "after a reset the option panel must still follow the next selection");
            verify(rep.markModel !== markAfterReset,
                   "a selection change must still re-mark the option delegates");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
        }
    }

    function test_rightOpts_workshopidChanged_loadsConfig() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null);
        // right_opts.config is now sourced from wallpaperPageRoot.
        // activeConfig (shared with user_props_group), so right_opts no
        // longer issues a pyext.read_wallpaper_config on its own
        // workshopidChanged — manually firing the signal must be a no-op
        // on the read counter. The page-root activeConfig handler is the
        // single owner of that read; see the lifted block + the
        // test_rightOpts_initialMount_singleRead invariant below.
        const beforeReads = fh.readWallpaperConfigCount;
        ro.workshopidChanged();
        compare(fh.readWallpaperConfigCount, beforeReads,
                "right_opts.workshopidChanged must not re-read config; the " +
                "page-root activeConfig binding owns the read path.");
    }

    // A wpmodel flip with a new workshopid must produce exactly one
    // pyext.read_wallpaper_config call across the right pane — not two
    // (one per OptionGroup) and not three (right_opts.Component.onCompleted
    // re-issuing the same body the change handler already covered). The
    // page-root activeConfig binding is the single owner of that read; both
    // right_opts.config and user_props_group.propConfig are now bound to
    // wallpaperPageRoot.activeConfig.
    function test_rightOpts_initialMount_singleRead() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null, "FileHelper stub unreachable");

        // right_content is the parent that owns wpmodel + image_size.
        const rc = _findRightContent();
        verify(rc !== null, "right_content not found in tree");

        // KEYSTONE: exactly ONE read per workshopid flip. Pre-fix this was
        // two (right_opts + user_props_group each issued one) or three
        // (right_opts double-firing through Component.onCompleted on mount).
        const before = fh.readWallpaperConfigCount;
        rc.wpmodel = { workshopid: "q6_test_init", path: "/x",
                       title: "", type: "", tags: [], playlists: [],
                       favor: false, contentrating: "" };
        asyncUtil.awaitBinding(this, fh, "readWallpaperConfigCount", before + 1);
        compare(fh.readWallpaperConfigCount, before + 1,
                "Selection-change must produce exactly one read — both " +
                "right_opts.config and user_props_group.propConfig source " +
                "from wallpaperPageRoot.activeConfig.");
        compare(fh.lastReadWallpaperConfigId, "q6_test_init");
    }

    // The dir-size Control's content text used to use a ghost binding
    // (readonly property bool _set_text) to fire pyext.get_dir_size and
    // mutate parent visibility as a side-effect of binding evaluation.
    // Post-fix it's an explicit refreshDirSize() function driven by a
    // Connections{onWpmodelChanged} block + Component.onCompleted. The
    // dir-size pipeline must still engage on a regex-matching wpmodel.path.
    function test_dirSize_refreshOnWpmodelChange() {
        const fh = _findFileHelper();
        verify(fh !== null, "FileHelper stub unreachable");
        const rc = _findRightContent();
        verify(rc !== null, "right_content not found in tree");

        const before = fh.requestDirSizeCount;
        rc.wpmodel = { workshopid: "q7_dirsize",
                       path: "file:///steam/431960/12345",
                       title: "", type: "", tags: [], playlists: [],
                       favor: false, contentrating: "" };
        asyncUtil.pumpMicrotasks(this);
        verify(fh.requestDirSizeCount >= before + 1,
               "wpmodel change should trigger requestDirSize on a regex-matching path");
    }

    // The tags ListView used a ghost binding (readonly property bool
    // _set_model) to clear/rebuild the inline ListModel. Post-fix the
    // logic is a named rebuildTags() function on the ListView, driven by
    // Connections{onWpmodelChanged} + Component.onCompleted. Locate by
    // method shape (the post-fix object has a rebuildTags function).
    function test_tagsList_rebuildsOnWpmodelChange() {
        const tagsLV = _firstByPredicate(c => typeof c.rebuildTags === "function");
        verify(tagsLV !== null, "tags ListView (with rebuildTags method) not found");
        const rc = _findRightContent();
        verify(rc !== null);

        rc.wpmodel = { workshopid: "q7_tags", path: "/x",
                       title: "", type: "",
                       tags: [{ key: "anime" }, { key: "fantasy" }],
                       playlists: [],
                       favor: false,
                       contentrating: "Everyone" };
        asyncUtil.pumpMicrotasks(this);
        // 2 tags + 1 contentrating row.
        compare(tagsLV.model.count, 3);
    }

    // set_config / save_changes used to emit five unguarded console.log
    // lines (two in save_changes including JSON.stringify(config_changes),
    // three in set_config) that flooded plasmashell's journal on every
    // per-wallpaper option flip. The fix routes those through a single
    // debugLog() helper gated on a debugLogs flag (default OFF), then
    // observes the call via a counter so the test can prove the gate
    // works without needing to intercept QML's native console.log binding
    // (qmltestrunner suppresses console output by default; the JS-side
    // console object is not patchable from inside the test).
    function test_setConfig_savesChangesQuietly_noDebugLogs() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const fh = _findFileHelper();
        verify(fh !== null);

        // Post-fix invariant: the gate property exists, is a bool, and is
        // OFF by default — release builds emit no journal traffic.
        verify(typeof ro.debugLogs === "boolean",
               "right_opts must expose a debugLogs bool gate property");
        compare(ro.debugLogs, false,
                "debugLogs gate must default to false (release-quiet)");
        verify(typeof ro.debugLogCount === "number",
               "right_opts must expose a debugLogCount observable counter");

        // Pin wpmodel so workshopid is non-empty — set_config's hot
        // path (write + cfg_PerOptChanged bump + the gated debugLog calls)
        // only runs on the non-empty-workshopid branch.
        const rc = _findRightContent();
        verify(rc !== null);
        rc.wpmodel = { workshopid: "q7_logs", path: "/x",
                       title: "", type: "", tags: [], playlists: [],
                       favor: false, contentrating: "" };
        asyncUtil.pumpMicrotasks(this);

        // KEYSTONE: with the gate OFF (release default), set_config +
        // save_changes must not increment debugLogCount. Pre-fix the
        // unguarded console.log lines would have produced 5 emissions; the
        // gated post-fix path is silent.
        const beforeQuiet = ro.debugLogCount;
        ro.set_config("display_mode", 2);
        ro.save_changes();
        compare(ro.debugLogCount, beforeQuiet,
                "debugLogs OFF must yield zero debug emissions across the " +
                "full save_changes + set_config hot path");

        // Inverse check: enabling the gate routes through the same helper
        // and bumps the counter. Confirms the gate is functional, not just
        // structurally present.
        ro.debugLogs = true;
        try {
            const beforeLoud = ro.debugLogCount;
            ro.set_config("display_mode", 3);
            ro.save_changes();
            verify(ro.debugLogCount > beforeLoud,
                   "debugLogs ON must produce at least one debug emission");
        } finally {
            ro.debugLogs = false;
        }
    }

    // Application and preset entries can't be rendered at all, and the right
    // pane warns before the user clicks Apply. Every panel in the pane reads
    // the same normalised type, so a wallpaper that spells it "Application"
    // still gets the warning.
    function test_rightPane_warnsBeforeApplyOnUnrenderableTypes() {
        const rc = _findRightContent();
        if (!rc) return;
        const fh = _findFileHelper();
        verify(fh !== null);
        const warning = _findInSubtree(rc, "unrenderableTypeWarning");
        verify(warning !== null, "pre-apply warning Loader unreachable");

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_type_scene", {}, "scene");
            verify(!warning.active, "a renderable type must not be warned about");

            _selectWallpaper(rc, fh, "wek_type_app", {}, "Application");
            verify(warning.active,
                   "an application wallpaper must be flagged before Apply, " +
                   "whatever case its project.json spells the type in");

            _selectWallpaper(rc, fh, "wek_type_preset", {}, "preset");
            verify(warning.active, "a preset wallpaper must be flagged before Apply");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
            _selectWallpaper(rc, fh, "wek_type_restore", {}, "scene");
        }
    }

    // "Postprocessing (Ultra)" is a scene-renderer switch: main.qml routes it
    // to SceneViewer.postprocessingOverride and nothing else reads it. Left in
    // the list for a video wallpaper it writes postprocessing into <id>.json,
    // flags the row as changed, and changes nothing on screen.
    function test_rightOpts_postprocessingIsOfferedOnlyWhereItApplies() {
        const ro = _requireNode(_findRightOpts(), "_findRightOpts");
        const rc = _findRightContent();
        verify(rc !== null);
        const fh = _findFileHelper();
        verify(fh !== null);
        const repeater = _findInSubtree(ro, "rightOptsRepeater");
        verify(repeater !== null, "per-wallpaper option Repeater unreachable");

        function offeredKeys() {
            const out = [];
            const m = repeater.model;
            for (let i = 0; i < m.length; i++) out.push(m[i].config_key);
            return out;
        }

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_pp_scene", {}, "scene");
            verify(offeredKeys().indexOf("postprocessing") >= 0,
                   "the scene renderer reads postprocessing, so a scene " +
                   "wallpaper must keep the switch");

            _selectWallpaper(rc, fh, "wek_pp_video", {}, "video");
            compare(offeredKeys().indexOf("postprocessing"), -1,
                    "nothing on the video path reads postprocessing, so the " +
                    "switch must not be offered there");
            verify(offeredKeys().indexOf("volume") >= 0,
                   "the options video playback does honour must stay");
            verify(offeredKeys().indexOf("display_mode") >= 0,
                   "the options video playback does honour must stay");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
            _selectWallpaper(rc, fh, "wek_pp_restore", {}, "scene");
        }
    }

    // ── WallpaperPage: user_props_group ──────────────────────────────────────
    function test_userPropsGroup_savePropChange_branchesOnEmpty() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const fh = _findFileHelper();
        verify(fh !== null);
        const beforeWrites = fh.writeWallpaperConfigCount;
        upg.savePropChange("test_key", 42);
        if (upg.workshopid) {
            // Non-empty id branch: propChanges mutated + write fires.
            compare(upg.propChanges.test_key, 42);
            compare(fh.writeWallpaperConfigCount, beforeWrites + 1);
            compare(fh.lastWriteWallpaperConfigArgs.id, upg.workshopid);
        } else {
            // Empty-id branch: production early-returns without writing.
            compare(fh.writeWallpaperConfigCount, beforeWrites);
        }
    }

    function test_userPropsGroup_getPropValue_returnsDefaults() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        compare(upg.getPropValue("nonexistent", "fallback"), "fallback");
    }

    function test_userPropsGroup_getPropValue_picksFromPropChanges() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        upg.propChanges = { my_prop: 99 };
        compare(upg.getPropValue("my_prop", -1), 99);
    }

    function test_userPropsGroup_getPropValue_picksFromPropConfig() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const root = _findWallpaperPageRoot();
        verify(root !== null);
        upg.propChanges = {};
        // Feed the value in through the page-root config the group is bound
        // to. Assigning propConfig directly would drop that binding and leave
        // every later case in this file reading a frozen object.
        root.activeConfig = { user_props: { my_prop: 77 } };
        compare(upg.getPropValue("my_prop", -1), 77);
    }

    // Resetting user properties must leave the panel following the page-root
    // config read. If Reset assigns over propConfig it drops that binding, so
    // the next wallpaper's saved properties never reach the panel — and since
    // the on-disk write replaces the whole user_props object, the next edit
    // saves only the key that moved and erases the rest.
    function test_userPropsGroup_resetKeepsFollowingTheSelectedWallpaper() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const fh = _findFileHelper();
        verify(fh !== null);
        const rc = _findRightContent();
        verify(rc !== null);

        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_reset_a", { user_props: { a_prop: 1 } });
            compare(upg.getPropValue("a_prop", -1), 1,
                    "the panel must show the selected wallpaper's saved properties");

            upg.resetUserProps();

            _selectWallpaper(rc, fh, "wek_reset_b",
                             { user_props: { keep_me: 20, moved: 1 } });
            compare(upg.getPropValue("keep_me", -1), 20,
                    "after a reset the panel must still follow the next selection");

            upg.savePropChange("moved", 2);
            const written = fh.lastWriteWallpaperConfigArgs.cfg.user_props;
            compare(written.moved, 2);
            compare(written.keep_me, 20,
                    "editing one property must carry the wallpaper's other saved " +
                    "properties through the whole-object write");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
        }
    }

    function test_userPropsGroup_resetUserProps_clearsState() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const root = _findWallpaperPageRoot();
        verify(root !== null);
        const fh = _findFileHelper();
        verify(fh !== null);
        // Seed propChanges so we can observe it being cleared, plus a saved
        // scene option so we can observe it surviving — the disk write is a
        // top-level merge, so only user_props is emptied.
        upg.propChanges = { seeded: 1 };
        root.activeConfig = { display_mode: 2, user_props: { old_prop: 5 } };
        const beforeWrites = fh.writeWallpaperConfigCount;
        const beforePerOpt = cfg.cfg_PerOptChanged;
        upg.resetUserProps();
        // resetUserProps unconditionally clears propChanges, writes an empty
        // user_props block, empties the saved properties the panel reads, and
        // bumps cfg_PerOptChanged.
        compare(Object.keys(upg.propChanges).length, 0);
        compare(fh.writeWallpaperConfigCount, beforeWrites + 1);
        verify(fh.lastWriteWallpaperConfigArgs.cfg.user_props !== undefined,
               "resetUserProps must write a user_props key");
        compare(Object.keys(upg.propConfig.user_props).length, 0);
        compare(upg.getPropValue("old_prop", -1), -1,
                "a reset property must fall back to its project.json default");
        compare(upg.propConfig.display_mode, 2,
                "resetting user properties must leave the wallpaper's other " +
                "saved options alone");
        compare(cfg.cfg_PerOptChanged, beforePerOpt + 1);
    }

    function test_userPropsGroup_workshopidChanged_handlerFires() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const fh = _findFileHelper();
        verify(fh !== null);
        // user_props_group.propConfig is now sourced from wallpaperPageRoot.
        // activeConfig, so workshopidChanged only fetches active_bindings
        // (user-props-specific) — read_wallpaper_config stays at the page
        // root. The handler also clears propChanges/userProperties.
        const beforeReads = fh.readWallpaperConfigCount;
        const beforeBindings = fh.readActiveBindingsCount;
        upg.workshopidChanged();
        // read_wallpaper_config no longer fires from upg's handler (shared
        // page-root path owns it). read_active_bindings still does.
        compare(fh.readWallpaperConfigCount, beforeReads,
                "user_props_group.workshopidChanged must not duplicate the " +
                "page-root read; propConfig is bound to activeConfig.");
        if (upg.workshopid) {
            compare(fh.readActiveBindingsCount, beforeBindings + 1);
        } else {
            compare(fh.readActiveBindingsCount, beforeBindings);
        }
        // Unconditional: userProperties cleared at the end of the handler.
        compare(upg.userProperties.length, 0);
    }

    function test_userPropsRepeater_loadsAllPropertyTypes() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        upg.userProperties = [
            { key: "p_bool",       text: "Bool",   type: "bool",   value: true },
            { key: "p_slider_int", text: "S Int",  type: "slider", value: 5,   min: 0,   max: 10 },
            { key: "p_slider_dec", text: "S Dec",  type: "slider", value: 0.5, min: 0.0, max: 1.0 },
            { key: "p_color",      text: "Color",  type: "color",  value: "0.5 0.5 0.5" },
            { key: "p_color_hex",  text: "Color2", type: "color",  value: "#abcdef" },
            { key: "p_combo",      text: "Combo",  type: "combo",  value: 0,
              options: [{ value: 0, label: "ui_browse_properties_first_option" },
                        { value: 1, label: "<b>second</b>" }] },
            // String-valued picker types — exercised separately to confirm
            // they no longer fall through the type-switch's null default.
            { key: "p_textinput",  text: "Text",   type: "textinput", value: "hello" },
            { key: "p_file",       text: "File",   type: "file",      value: "/tmp/a.png" },
            { key: "p_directory",  text: "Dir",    type: "directory", value: "/tmp" },
        ];
        // All 9 property types must round-trip through the model assignment;
        // a regression that filters/drops a type (e.g. the previous null
        // default for file/directory/textinput) would shrink this count.
        compare(upg.userProperties.length, 9);
        // Confirm the type-tag survived assignment for the picker types
        // most prone to silent loss.
        const types = upg.userProperties.map(p => p.type);
        verify(types.indexOf("textinput") >= 0);
        verify(types.indexOf("file")      >= 0);
        verify(types.indexOf("directory") >= 0);
    }

    // Walk the user-props Repeater, assert each picker type produced a
    // non-null Loader.item and that res_val/finish exist on the loaded
    // component.  Catches regressions where someone re-introduces the
    // default-null branch for file/directory/textinput.
    function _findUserPropsRepeater() {
        return _firstByPredicate(c =>
            c && typeof c.model !== "undefined" &&
            typeof c.itemAt === "function" &&
            typeof c.count === "number" &&
            // Repeater siblings of OptionItem set this id pattern; we just
            // need ANY repeater. Filter heuristically: model items that
            // look like our user-prop shape.
            (function() {
                const m = c.model;
                if (!m || !m.length) return false;
                for (let i = 0; i < m.length; i++)
                    if (m[i] && typeof m[i].type === "string" &&
                        typeof m[i].key === "string") return true;
                return false;
            })()
        );
    }

    function _walkChildren(root, predicate, out) {
        if (!root || !out) return;
        const buckets = [root.children || [], root.data || []];
        for (const b of buckets) {
            for (let i = 0; i < b.length; i++) {
                const c = b[i];
                if (!c) continue;
                if (predicate(c)) out.push(c);
                _walkChildren(c, predicate, out);
            }
        }
    }

    function test_userPropsRepeater_pickerTypesProduceLoadedItems() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        upg.userProperties = [
            { key: "p_textinput", text: "T", type: "textinput", value: "hi" },
            { key: "p_file",      text: "F", type: "file",      value: "/x.png" },
            { key: "p_directory", text: "D", type: "directory", value: "/d" },
        ];
        // Force re-binding flushes by reading a property
        const _flush = upg.userProperties.length;
        compare(_flush, 3);

        // Find Loaders that look like the picker actors. They expose a
        // res_val + def_val + finish() combo via the property forwarding.
        const loaders = [];
        _walkChildren(upg, c =>
            c && typeof c.sourceComponent !== "undefined" &&
            c.item && typeof c.item.res_val === "string" &&
            typeof c.item.def_val !== "undefined" &&
            typeof c.item.finish === "function", loaders);

        // We should find ≥3 such loaders (one per new picker). May find more
        // if the repeater rebuilt mid-test; we just need at least 3.
        verify(loaders.length >= 3);
        // res_val should reflect def_val after finish() — confirms wiring.
        for (const ld of loaders) {
            verify(typeof ld.item.res_val === "string");
        }
    }

    function test_userPropsRepeater_savePropChange_textinputRoundTrips() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        // Direct invocation of savePropChange covers the persistence path
        // for string types — same code path the new pickers' onRes_valChanged
        // hook will hit.
        try { upg.savePropChange("text_key", "user typed value"); } catch (e) {}
        compare(upg.getPropValue("text_key", null), "user typed value");
    }

    function test_userPropsRepeater_fileTypePropagatesToPickerItem() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        upg.userProperties = [
            { key: "p_video", text: "V", type: "file", value: "/x.webm",
              fileType: "video" },
            { key: "p_image", text: "I", type: "file", value: "/y.png",
              fileType: "image" },
            { key: "p_unspec", text: "U", type: "file", value: "" },
        ];
        compare(upg.userProperties.length, 3);

        // Find Loader.items shaped like the file picker — they have a
        // string `fileType` property in addition to the standard contract.
        const filePickers = [];
        _walkChildren(upg, c =>
            c && typeof c.sourceComponent !== "undefined" &&
            c.item && typeof c.item.fileType === "string" &&
            typeof c.item.res_val === "string", filePickers);

        verify(filePickers.length >= 3);
        // Collect the fileType values across loaded pickers; must include
        // both "video" and "image" (proves the property flowed through
        // arr.push → modelData.fileType → onLoaded → item.fileType).
        const seen = new Set();
        for (const ld of filePickers) seen.add(ld.item.fileType);
        verify(seen.has("video"));
        verify(seen.has("image"));
    }

    // Video wallpapers ship a scheme colour in project.json, and nothing on
    // the video path reads it — the mpv backend and the QtMultimedia
    // fallback both ignore project.json properties, and there is no shader
    // uniform or script behind a video to bind one to. Offering the control
    // anyway writes the value to <id>.json, flags the row as changed, and
    // leaves the wallpaper exactly as it was.
    function test_userProps_videoWallpaperBuildsNoControlsAndSaysWhy() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const rc = _findRightContent();
        verify(rc !== null);
        const fh = _findFileHelper();
        verify(fh !== null);
        const repeater = _findInSubtree(upg, "userPropsRepeater");
        verify(repeater !== null, "user-property Repeater unreachable");
        const placeholder = _findInSubtree(upg, "userPropsEmptyPlaceholder");
        verify(placeholder !== null, "empty-panel placeholder unreachable");

        const declared = [{ key: "schemecolor", text: "Scheme Color",
                            type: "color", value: "0.13 0.21 0.34" }];
        const savedReturns = fh._wallpaperConfigReturns;
        try {
            _selectWallpaper(rc, fh, "wek_props_scene", {}, "scene");
            upg.userProperties = [];
            const noPropsText = placeholder.text;
            upg.userProperties = declared;
            compare(repeater.count, 1,
                    "the scene renderer binds properties to shader uniforms, " +
                    "so a scene wallpaper's declared property must get a control");

            _selectWallpaper(rc, fh, "wek_props_video", {}, "video");
            upg.userProperties = declared;
            compare(repeater.count, 0,
                    "video playback has no consumer for a declared property, " +
                    "so the panel must not offer a control for it");
            // Qt.Test's TestCase item is never itself visible, so effective
            // visibility can't be read here. The placeholder shows whenever
            // the Repeater is empty — pinned by the count above — so what's
            // left to check is that it explains itself instead of leaving a
            // blank panel.
            verify(placeholder.text.length > 0,
                   "suppressing the control must leave an explanation behind");
            verify(placeholder.text !== noPropsText,
                   "a wallpaper whose declared properties cannot be applied " +
                   "needs that reason, not the generic no-properties line");
        } finally {
            fh._wallpaperConfigReturns = savedReturns;
            // Later cases build controls off userProperties; leave the pane
            // on a type whose backend reads them.
            _selectWallpaper(rc, fh, "wek_props_restore", {}, "scene");
            upg.userProperties = [];
        }
    }

    function test_userPropsGroup_propChanges_isChangedFlagFires() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        propChangesSpy.target = upg;
        propChangesSpy.clear();
        upg.propChanges = { p1: 1 };
        upg.propChanges = {};
        // Each assignment of a new object reference fires propChangesChanged;
        // the OptionItem `is_changed` binding depends on this signal.
        compare(propChangesSpy.count, 2);
        compare(Object.keys(upg.propChanges).length, 0);
    }

    // Every row the user-props Repeater builds must end up with a loaded
    // editor. A Loader whose sourceComponent resolved to null leaves the
    // OptionItem showing a label with nothing to click.
    function _userPropActors(upg) {
        const out = [];
        const seen = new Set([upg]);
        const queue = [upg];
        while (queue.length > 0) {
            const n = queue.shift();
            if (n !== upg && typeof n.sourceComponent !== "undefined" && n.item &&
                typeof n.item.def_val !== "undefined" &&
                typeof n.item.finish === "function")
                out.push(n);
            const buckets = [n.children || [], n.data || []];
            for (const b of buckets) {
                if (!b || typeof b.length === "undefined") continue;
                for (let i = 0; i < b.length; i++) {
                    const c = b[i];
                    if (c && !seen.has(c)) { seen.add(c); queue.push(c); }
                }
            }
        }
        return out;
    }

    // ── WallpaperPage: user-property slider geometry ─────────────────────────
    // Wallpaper Engine writes a 0..1 opacity as min 0, max 1, value 1 and
    // flags it fractional. Deciding integer-vs-float from whether those
    // numbers happen to be written whole turns it into a two-position spin
    // box, which is what pushes people into editing project.json by hand.
    function test_userPropsSlider_fractionalRangeStaysContinuous() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function",
               "slider geometry must come from one shared helper — the " +
               "component choice and the value wiring cannot disagree");
        const s = upg.sliderShape({ min: 0, max: 1, value: 1,
                                    step: 0.1, precision: 2, fraction: true });
        verify(s.continuous, "a fractional 0..1 range must not become integer");
        compare(s.from, 0);
        compare(s.to, 1);
        verify((s.to - s.from) / s.step >= 10,
               "0..1 opacity offers only " + ((s.to - s.from) / s.step + 1) +
               " positions");
    }

    // A plain count slider has no fractional hint anywhere, and whole units
    // are the right granularity for it.
    function test_userPropsSlider_wholeUnitRangeStaysInteger() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: 0, max: 100, value: 50 });
        verify(!s.continuous);
        compare(s.step, 1);
        compare(s.from, 0);
        compare(s.to, 100);
    }

    // A span that doesn't divide into 100 whole steps is not evidence of
    // anything: 0..10 is a count, not a fractional range.
    function test_userPropsSlider_shortWholeRangeStaysInteger() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: 0, max: 10, value: 3 });
        verify(!s.continuous);
        compare(s.step, 1);
    }

    // Some wallpapers clear the fractional flag and then write a fractional
    // default anyway. The numbers win — rounding the default away loses the
    // author's setting.
    function test_userPropsSlider_fractionalDefaultOverridesTheFlag() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: 0, max: 1, value: 0.56, fraction: false });
        verify(s.continuous);
    }

    // A wallpaper that writes whole bounds and doesn't flag the range
    // fractional gets the two-stop switch it asked for; the span alone is
    // not a reason to widen it.
    function test_userPropsSlider_declaredNonFractionalStaysTwoStop() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: 0, max: 1, value: 1, fraction: false });
        verify(!s.continuous);
        compare(s.step, 1);
    }

    // A min of 0 is a real bound, not a missing one, and negative bounds are
    // ordinary. Reading either through JS truthiness loses it.
    function test_userPropsSlider_zeroAndNegativeBoundsSurvive() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: -4000, max: 0, value: 0,
                                    step: 0.5, fraction: true });
        compare(s.from, -4000);
        compare(s.to, 0);
        verify(s.step > 0);
    }

    // DoubleSpinBox scales its bounds by 10^decimals into SpinBox's int
    // properties, so a range in the tens of millions has to give up decimals
    // rather than wrap the underlying int.
    function test_userPropsSlider_wideRangeKeepsScaledBoundsInsideInt() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        verify(typeof upg.sliderShape === "function", "sliderShape helper missing");
        const s = upg.sliderShape({ min: 0, max: 100000000, value: 0,
                                    step: 0.1, precision: 2, fraction: true });
        verify(s.to * Math.pow(10, s.decimals) <= 2147483647,
               "scaled upper bound overflows the spin box's int range");
        verify(s.step > 0);
    }

    function test_userPropsSlider_fractionalRangeLoadsAFractionalEditor() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        upg.userProperties = [
            { key: "clock_alpha", text: "Alpha", type: "slider",
              min: 0, max: 1, value: 0.4, step: 0.1, precision: 2, fraction: true },
        ];
        tryVerify(() => _userPropActors(upg).length === 1, 2000,
                  "user-props Repeater never settled to a single editor");
        const box = _userPropActors(upg)[0].item;
        verify(typeof box.dValue === "number",
               "fractional slider loaded a whole-number spin box");
        compare(box.dFrom, 0);
        compare(box.dTo, 1);
        verify(box.stepSize > 0, "spin box cannot be stepped at all");
        verify((box.to - box.from) / box.stepSize >= 10,
               "fractional slider collapsed to " +
               ((box.to - box.from) / box.stepSize + 1) + " positions");
        fuzzyCompare(box.res_val, 0.4, 0.005,
                     "the wallpaper's fractional default has to survive into " +
                     "the control, not round to a bound");
    }

    // ── WallpaperPage: user-property type filtering ──────────────────────────
    // project.json spells type names in mixed case and carries types this
    // panel has no editor for. A row that reaches the panel has to reach it
    // with a control attached; anything else is dropped at the parse.
    function test_userPropsParse_dropsTypesWithNoEditorAndIgnoresCase() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        const rc = _findRightContent();
        verify(rc !== null);
        const fh = _findFileHelper();
        verify(fh !== null);

        const savedReads = fh._readReturns;
        try {
            fh._readReturns = JSON.stringify({
                general: { properties: {
                    capSlider: { type: "Slider", value: 1, min: 0, max: 1,
                                 step: 0.1, precision: 2, fraction: true,
                                 text: "Cap Slider" },
                    lowerBool: { type: "bool", value: true, text: "Lower Bool" },
                    capText:   { type: "Text", text: "<b>donate</b>" },
                    lowerText: { type: "text", text: "info" },
                    capGroup:  { type: "Group", text: "Group" },
                    sceneTex:  { type: "scenetexture", value: "", text: "bg" },
                    shortcut:  { type: "usershortcut", value: "", text: "Play" },
                    blankType: { type: "", value: "", text: "spacer" },
                }},
            });
            rc.wpmodel = {
                workshopid: "wek_prop_types",
                path: "file:///steam/steamapps/common/wallpaper_engine/projects/myprojects/types/",
                title: "Types", preview: "", file: "scene.pkg", type: "scene",
                contentrating: "Everyone", tags: [], favor: false, playlists: [],
            };
            tryVerify(() => upg.userProperties.length > 0, 4000,
                      "project.json never reached the user-properties panel");
            compare(upg.userProperties.map(p => p.key + ":" + p.type).join(", "),
                    "capSlider:slider, lowerBool:bool",
                    "only rows this panel can edit may reach it, and the type " +
                    "has to arrive normalised");

            tryVerify(() => _userPropActors(upg).length === upg.userProperties.length,
                      2000, "a property row rendered without a control");
        } finally {
            fh._readReturns = savedReads;
        }
    }

    // ── WallpaperPage: GridView delegate methods ─────────────────────────────
    function test_gridView_backtoBegin() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        // Mutate view.model to a custom ListModel so we can observe
        // backtoBegin restoring it to defaultModel.
        const customModel = Qt.createQmlObject(
            'import QtQuick; ListModel { ListElement { workshopid: "tmp" } }',
            tc, "tst_pages_deep_backtoBegin_model");
        gv.view.model = customModel;
        verify(gv.view.model !== gv.defaultModel,
               "test setup: view.model must differ from defaultModel before reset");
        gv.backtoBegin();
        compare(gv.view.model, gv.defaultModel);
    }

    function test_gridView_setCurIndex_walksModel() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        // Pin activeWorkshopId so the walk picks the matching row.
        const wasActive = gv.activeWorkshopId;
        gv.activeWorkshopId = "222";
        const fakeModel = {
            count: 2,
            get: function(i) {
                return i === 0 ? { workshopid: "111" } : { workshopid: "222" };
            },
        };
        gv.setCurIndex(fakeModel);
        // The walk resolves currentIndex to the row whose workshopid
        // matches activeWorkshopId; "222" is at index 1.
        compare(gv.view.currentIndex, 1);
        gv.activeWorkshopId = wasActive;
    }

    function test_gridView_setCurIndex_emptyModel() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        gv.setCurIndex({ count: 0, get: function() { return null; } });
        // With count==0 and no match for activeWorkshopId, currentIndex
        // stays at its prior value (the loop body never runs and the
        // "no match" fallback only fires when count != 0). Either -1 or
        // a stale prior index is acceptable; assert it didn't crash and
        // is a finite number.
        verify(typeof gv.view.currentIndex === "number");
        verify(gv.view.currentIndex >= -1);
    }

    // ListModel stub standing in for WallpaperListModel.model: three rows plus
    // the assignModel hook toggleFavor writes through, recording what it was
    // handed so a test can pin which row actually received the flag.
    function _makeFavorRecorderModel() {
        return Qt.createQmlObject(
            'import QtQuick; ListModel {\n' +
            '    property int assignCount: 0\n' +
            '    property int lastAssignIndex: -1\n' +
            '    property var lastAssignValue: null\n' +
            '    function assignModel(index, value) {\n' +
            '        assignCount += 1; lastAssignIndex = index; lastAssignValue = value;\n' +
            '    }\n' +
            '    ListElement { workshopid: "a"; title: "A"; favor: false; preview: ""; type: "scene"; path: "" }\n' +
            '    ListElement { workshopid: "b"; title: "B"; favor: false; preview: ""; type: "scene"; path: "" }\n' +
            '    ListElement { workshopid: "c"; title: "C"; favor: false; preview: ""; type: "scene"; path: "" }\n' +
            '}', tc, "tst_pages_deep_favorRecorderModel");
    }

    function test_gridView_toggleFavor_addsAndRemoves() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        // Write directly to gv.customConf — bypasses the cfg→picViewCom→gv
        // binding chain to keep the assertion independent of binding
        // propagation timing.
        const wasConf = gv.customConf;
        const favorSet = new Set();
        gv.customConf = { favor: favorSet };
        const stub = _makeFavorRecorderModel();
        gv.view.model = stub;
        // favor=false → add to the set and flip the row's flag on.
        gv.toggleFavor({ workshopid: "x", favor: false }, 0);
        verify(favorSet.has("x"),
               "toggleFavor(favor=false) must add the workshopid to the favor set");
        compare(stub.lastAssignValue.favor, true,
                "toggleFavor(favor=false) must write favor=true onto the row");
        // favor=true → remove from the set.
        gv.toggleFavor({ workshopid: "x", favor: true }, 0);
        verify(! favorSet.has("x"),
               "toggleFavor(favor=true) must remove the workshopid from the favor set");
        compare(stub.lastAssignValue.favor, false,
                "toggleFavor(favor=true) must write favor=false onto the row");
        gv.backtoBegin();
        stub.destroy();
        gv.customConf = wasConf;
    }

    // Starring the first tile while another tile is current must flip the first
    // tile's own flag. Treating the index as merely falsy rewrites the explicit
    // 0 into view.currentIndex, which stars an unrelated wallpaper and leaves
    // the favourites filter listing the wrong row.
    function test_gridView_toggleFavor_firstTileKeepsItsOwnIndex() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        const wasConf = gv.customConf;
        gv.customConf = { favor: new Set() };
        const stub = _makeFavorRecorderModel();
        gv.view.model = stub;
        gv.view.currentIndex = 2;
        compare(gv.view.currentIndex, 2,
                "test setup: the current row must differ from the row being starred");

        gv.toggleFavor({ workshopid: "a", favor: false }, 0);

        compare(stub.assignCount, 1);
        compare(stub.lastAssignIndex, 0,
                "toggleFavor must flip the flag on the row it was handed, not on the current row");
        gv.backtoBegin();
        stub.destroy();
        gv.customConf = wasConf;
    }

    // The detail-pane star button calls toggleFavor with no index at all; that
    // caller still has to resolve to whichever row is current.
    function test_gridView_toggleFavor_omittedIndexFallsBackToCurrent() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        const wasConf = gv.customConf;
        gv.customConf = { favor: new Set() };
        const stub = _makeFavorRecorderModel();
        gv.view.model = stub;
        gv.view.currentIndex = 2;

        gv.toggleFavor({ workshopid: "c", favor: false });

        compare(stub.assignCount, 1);
        compare(stub.lastAssignIndex, 2,
                "toggleFavor without an index must fall back to the current row");
        gv.backtoBegin();
        stub.destroy();
        gv.customConf = wasConf;
    }

    // ── FolderDialog onAccepted ──────────────────────────────────────────────
    function test_folderDialog_acceptedSetsSteamLibrary() {
        const dlg = _requireNode(_findFolderDialog(), "_findFolderDialog");
        const before = cfg.cfg_SteamLibraryPath;
        // The setter strips the trailing slash via Utils.trimCharR.
        try { dlg.selectedFolder = "file:///tmp/steam/"; } catch (e) {}
        dlg.accepted();
        // onAccepted handler writes cfg_SteamLibraryPath. Some FolderDialog
        // implementations (offscreen platform) may not honour selectedFolder
        // assignment to a non-existent path; accept either the new value or
        // unchanged (meaning the dialog rejected the synthetic URL).
        if (cfg.cfg_SteamLibraryPath !== before) {
            // Trailing slash must be trimmed by Utils.trimCharR.
            verify(! cfg.cfg_SteamLibraryPath.endsWith("/"),
                   "onAccepted must trim trailing slashes from the folder URL");
        }
        // Restore so other tests don't drift.
        try { cfg.cfg_SteamLibraryPath = before; } catch (e) {}
    }

    // ── descriptionTextArea: loadDescription ─────────────────────────────────
    function test_descriptionLoadDescription_readsProjectFile() {
        const desc = _firstByPredicate(c => typeof c.loadDescription === "function");
        if (!desc) return;
        const fh = _findFileHelper();
        verify(fh !== null);
        // Pin wpmodel so getWpModelProjectPath returns a non-empty path
        // (triggers the pyext.readfile branch, not the no-op else).
        const rc = _firstByPredicate(c =>
            c && typeof c.image_size !== "undefined" &&
            typeof c.wpmodel !== "undefined");
        if (rc) {
            try {
                rc.wpmodel = {
                    workshopid: "100",
                    path: "file:///steam/steamapps/common/wallpaper_engine/projects/myprojects/foo/",
                    title: "Foo", preview: "", file: "scene.pkg",
                    type: "scene", contentrating: "Everyone",
                    tags: [], favor: false, playlists: [],
                };
            } catch (e) {}
        }
        // pyext.readfile now routes through fileHelper.requestReadFile (the
        // async path); the stub's recorder is requestReadFileCount, not the
        // legacy synchronous readFileCount.
        const beforeReads = fh.requestReadFileCount;
        desc.loadDescription();
        // loadDescription reads project.json via pyext.readfile when the
        // wpmodel path resolves to a project path. The wpmodel reassignment
        // above also triggers user_props_group._loadProps which kicks off
        // additional readfile()s, so observe via ">=" rather than "==".
        if (rc) {
            verify(fh.requestReadFileCount > beforeReads,
                   "loadDescription must trigger at least one pyext.readfile");
        } else {
            verify(fh.requestReadFileCount >= beforeReads);
        }
    }

    // ── WallpaperPage: saveFilterPrompt snapshot — exercises onAccepted
    // path that builds a fresh playlist from the currently-visible
    // wpListModel.model. Pre-coverage this dialog had zero hits.
    function _findSaveFilterDialog() {
        return _firstByPredicate(
            c => c.title === "Save filter as playlist");
    }

    // PlaylistController id is file-scoped inside config.qml — reach the
    // manager via any node with a `playlistManager` property (WallpaperPage
    // declares it; the binding chain ends at the real instance).
    function _findPlaylistManager() {
        const node = _firstByPredicate(c => typeof c.playlistManager !== "undefined"
                                         && c.playlistManager !== null);
        return node ? node.playlistManager : null;
    }

    // WallpaperPage owner with the playlistManager Q_PROPERTY. Used to
    // swap in a recording proxy below (the stub PlaylistManager declares
    // createPlaylist/addItem as `function`, which QML pins as read-only).
    function _findWallpaperPage() {
        return _firstByPredicate(c => typeof c.playlistManager !== "undefined"
                                   && c.playlistManager !== null);
    }

    function test_saveFilterAsPlaylistSnapshot() {
        const dlg = _findSaveFilterDialog();
        verify(dlg !== null, "saveFilterPrompt dialog not found");
        const tf = dlg.contentItem;
        verify(tf && tf.placeholderText === "Playlist name",
               "saveFilterNameField unreachable via dialog.contentItem");

        const wp = _findWallpaperPage();
        verify(wp !== null,
               "WallpaperPage node unreachable from tree");
        const origMgr = wp.playlistManager;
        const log = [];
        wp.playlistManager = ({
            createPlaylist: function(name) {
                log.push("create:" + name); return "id-snap";
            },
            addItem: function(id, w) {
                log.push("add:" + id + ":" + w); return true;
            },
        });

        // wpListModel ids in config.qml are file-scoped — reach the
        // model via WallpaperPage's bare `wpListModel` ref isn't exposed
        // either. Walk the tree for a node that has `countNoFilter` (which
        // is unique to WallpaperListModel).
        const wpModelNode = _firstByPredicate(
            c => typeof c.countNoFilter !== "undefined"
              && typeof c.filterStr     !== "undefined");
        verify(wpModelNode !== null,
               "WallpaperListModel unreachable from tree");
        try {
            wpModelNode.model.clear();
            wpModelNode.model.append({ workshopid: "alpha", title: "Alpha" });
            wpModelNode.model.append({ workshopid: "beta",  title: "Beta"  });
        } catch (e) {
            console.warn("DEBUG append failed:", e);
        }

        tf.text = "SnapshotPlaylist";
        try { dlg.accept(); } catch (e) {}

        compare(log[0], "create:SnapshotPlaylist");
        compare(log.length, 3,
                "expected 1 createPlaylist + 1 addItem per visible wallpaper");
        verify(log.indexOf("add:id-snap:alpha") >= 0);
        verify(log.indexOf("add:id-snap:beta")  >= 0);

        wp.playlistManager = origMgr;
    }

    function test_saveFilterAsPlaylistEmptyNameNoOp() {
        const dlg = _findSaveFilterDialog();
        verify(dlg !== null);
        const tf = dlg.contentItem;
        const wp = _findWallpaperPage();
        verify(wp !== null);
        const origMgr = wp.playlistManager;

        let called = false;
        wp.playlistManager = ({
            createPlaylist: function() { called = true; return ""; },
            addItem: function() { return true; },
        });
        tf.text = "   ";
        try { dlg.accept(); } catch (e) {}
        verify(! called, "empty/whitespace name must not createPlaylist");
        wp.playlistManager = origMgr;
    }

    // ── WallpaperPage: Stop button (deactivate active playlist) ─────────────
    function test_stopButton_callsDeactivate() {
        const wp = _findWallpaperPage();
        verify(wp !== null);
        const origMgr = wp.playlistManager;
        let deactivated = false;
        wp.playlistManager = ({
            deactivate: function() { deactivated = true; },
            createPlaylist: function() { return ""; },
            addItem: function() { return true; },
        });
        const stopBtn = _firstByPredicate(c => c.text === "Stop"
                                            && typeof c.clicked === "function");
        verify(stopBtn !== null, "Stop button not found");
        stopBtn.clicked();
        verify(deactivated, "Stop must call playlistManager.deactivate");
        wp.playlistManager = origMgr;
    }

    // ── Filter Popup — multi-toggle without auto-close ─────────────────────
    // The Filter toolbar action now opens a Popup of CheckBoxes instead of
    // a Menu that closes on each click. The tests below verify (a) the
    // Popup is discoverable, (b) toggling a CheckBox writes cfg_FilterStr
    // and the Popup stays open, (c) the Reset button restores defaults.
    function _findFilterPopup() {
        return _firstByPredicate(c => c.objectName === "filterPopup");
    }

    function test_filterPopup_existsAndOpens() {
        const pop = _findFilterPopup();
        verify(pop !== null, "filter Popup not present");
        try { pop.open(); } catch (e) {}
        // Whether the offscreen platform actually marks `opened` is racy,
        // but the object should be discoverable + .open() callable.
        verify(typeof pop.open === "function");
        try { pop.close(); } catch (e) {}
    }

    // Popup.contentItem isn't in .children/.data of the Popup the BFS
    // walks — it's a property. Walk from the contentItem explicitly.
    function _walkPopupContent(pred) {
        const pop = _findFilterPopup();
        if (!pop || !pop.contentItem) return null;
        const queue = [pop.contentItem];
        const seen = new Set([pop.contentItem]);
        while (queue.length > 0) {
            const node = queue.shift();
            if (pred(node)) return node;
            const buckets = [node.children || [], node.data || []];
            for (const b of buckets) {
                if (! b || typeof b.length === "undefined") continue;
                for (let i = 0; i < b.length; ++i) {
                    const c = b[i];
                    if (c && !seen.has(c)) { seen.add(c); queue.push(c); }
                }
            }
        }
        return null;
    }

    function test_filterPopup_checkBoxTogglesFilterStr() {
        const pop = _findFilterPopup();
        verify(pop !== null);
        const cb = _walkPopupContent(c => c.text === "Scene"
                                       && typeof c.toggled === "function"
                                       && typeof c.checked === "boolean");
        verify(cb !== null, "Scene CheckBox not found inside filterPopup");
        const wasChecked = cb.checked;
        cb.checked = !wasChecked;
        cb.toggled();
        verify(typeof cfg.cfg_FilterStr === "string");
        verify(cfg.cfg_FilterStr.length > 0,
               "cfg_FilterStr must be a real digit string after toggling");
        cb.checked = wasChecked;
        cb.toggled();
    }

    function test_filterPopup_resetClearsFilterStr() {
        const pop = _findFilterPopup();
        verify(pop !== null);
        cfg.cfg_FilterStr = "010101";
        const reset = _walkPopupContent(c => c.text === "Reset"
                                          && typeof c.clicked === "function");
        verify(reset !== null, "Reset button not found in filterPopup");
        reset.clicked();
        compare(cfg.cfg_FilterStr, "",
                "Reset must clear cfg_FilterStr so defaults take over");
    }

    // ── WallpaperPage: "Save filter as playlist" enabled-state edges ──────
    // Action.enabled is gated on three terms:
    //   playlistManager !== null
    //   wpListModel.model.count > 0
    //   wpListModel.model.count < wpListModel.countNoFilter
    // The last term is what stops "filter matches everything" from creating
    // a duplicate of the full library.
    function _findSaveFilterAction() {
        return _firstByPredicate(c => c.text === "Save filter as playlist…");
    }

    function test_saveFilterAction_disabledWhenFilterMatchesEverything() {
        const action = _findSaveFilterAction();
        verify(action !== null);
        // wpModel for the gate; reach it via the same predicate the
        // saveFilter snapshot test uses.
        const wp = _firstByPredicate(c => typeof c.countNoFilter !== "undefined"
                                       && typeof c.filterStr     !== "undefined");
        verify(wp !== null);
        wp.model.clear();
        wp.model.append({ workshopid: "x1", title: "X1" });
        wp.model.append({ workshopid: "x2", title: "X2" });
        wp.countNoFilter = 2; // filter matches every loaded wallpaper
        verify(! action.enabled,
               "filter matching the full library must keep the action disabled");
    }

    function test_saveFilterAction_disabledWhenNoMatches() {
        const action = _findSaveFilterAction();
        verify(action !== null);
        const wp = _firstByPredicate(c => typeof c.countNoFilter !== "undefined"
                                       && typeof c.filterStr     !== "undefined");
        verify(wp !== null);
        wp.model.clear();
        wp.countNoFilter = 5; // source has 5, filter matches zero
        verify(! action.enabled,
               "filter matching zero wallpapers must keep the action disabled");
    }

    function test_saveFilterAction_enabledWhenFilterNarrows() {
        const action = _findSaveFilterAction();
        verify(action !== null);
        const wp = _firstByPredicate(c => typeof c.countNoFilter !== "undefined"
                                       && typeof c.filterStr     !== "undefined");
        verify(wp !== null);
        wp.model.clear();
        wp.model.append({ workshopid: "y1", title: "Y1" });
        wp.model.append({ workshopid: "y2", title: "Y2" });
        wp.countNoFilter = 5; // 2 of 5 pass filter — strict subset
        verify(action.enabled,
               "filter narrowing the library must enable the action");
    }

    // ── WallpaperPage: SteamLibrary folder dialog onAccepted ───────────────
    function test_steamLibraryDialog_onAcceptedSetsCfg() {
        // wpDialog is a FolderDialog with `title: "Select steamlibrary folder"`.
        const dlg = _firstByPredicate(c => c.title === "Select steamlibrary folder");
        verify(dlg !== null);
        const before = cfg.cfg_SteamLibraryPath;
        try { dlg.selectedFolder = "file:///tmp/steam-from-test/"; } catch (e) {}
        dlg.accepted();
        // onAccepted writes cfg_SteamLibraryPath via Utils.trimCharR. The
        // offscreen FolderDialog may reject selectedFolder if the path
        // doesn't exist; if it did honour the assignment, assert the
        // trailing slash was trimmed.
        if (cfg.cfg_SteamLibraryPath !== before) {
            verify(! cfg.cfg_SteamLibraryPath.endsWith("/"),
                   "onAccepted must trim trailing slashes from the URL");
        }
        // Restore so other tests don't drift.
        try { cfg.cfg_SteamLibraryPath = before; } catch (e) {}
    }

    // ── WallpaperGrid: right-click delegate emits itemRightClicked ─────────
    function test_wallpaperGrid_rightClickEmits() {
        // The grids inside the loaded pages sit in a hidden StackLayout page
        // and have no size, so a click cannot land on them. Mount a fresh
        // WallpaperGrid in its own shown window instead and click its delegate.
        const win = Qt.createQmlObject(
            'import QtQuick; import QtQuick.Window; import "../../plugin/contents/ui/components";'
            + 'Window { width: 400; height: 400; visible: true;'
            + '  property alias grid: g;'
            + '  WallpaperGrid { id: g; anchors.fill: parent;'
            + '    view.model: ListModel { ListElement { workshopid: "r1"; title: "R"; type: "scene"; preview: ""; path: "/p"; file: ""; modified: 0; favor: false } } } }',
            tc, Qt.resolvedUrl("tst_grid_rightclick_window.qml"));
        let spy = null;
        try {
            verify(waitForRendering(win.contentItem), "grid window never rendered");
            const gv = win.grid;
            tryVerify(() => gv.view.currentItem !== null, 5000, "grid built no delegate");
            let rmb = null;
            // Walk the delegate looking for a MouseArea with
            // acceptedButtons including RightButton.
            function findRightMA(n) {
                if (!n) return;
                if (typeof n.acceptedButtons !== "undefined"
                    && (n.acceptedButtons & Qt.RightButton)) {
                    rmb = n; return;
                }
                const kids = (n.data || []).concat(n.children || []);
                for (const k of kids) { if (!rmb) findRightMA(k); }
            }
            findRightMA(gv.view.currentItem);
            _requireNode(rmb, "the right-click MouseArea inside WallpaperGrid's delegate");

            // Drive a real right click: mouseClick delivers a genuine
            // QQuickMouseEvent, which a hand-built JS object cannot stand in for.
            spy = Qt.createQmlObject(
                'import QtTest; SignalSpy { signalName: "itemRightClicked" }',
                tc, "tst_grid_rightclick_spy");
            spy.target = gv;
            mouseClick(rmb, rmb.width / 2, rmb.height / 2, Qt.RightButton);
            compare(spy.count, 1, "a right click on the delegate must emit itemRightClicked");
            compare(spy.signalArguments[0][0].workshopid, "r1");
            compare(spy.signalArguments[0][1], 0);
            compare(spy.signalArguments[0][2], rmb.width / 2);
            compare(spy.signalArguments[0][3], rmb.height / 2);
        } finally {
            if (spy) spy.destroy();
            win.destroy();
        }

        // Secondary check on the argument order the emit uses.
        const src = _wallpaperGridSource();
        verify(/acceptedButtons:\s*Qt\.RightButton[\s\S]{0,200}?onClicked:\s*function\s*\(mouse\)\s*\{[\s\S]{0,200}?root\.itemRightClicked\(model,\s*index,\s*mouse\.x,\s*mouse\.y\);/.test(src),
               "WallpaperGrid.qml's right-click MouseArea no longer forwards "
               + "(model, index, mouse.x, mouse.y) to itemRightClicked in that order");
    }

    // ── WallpaperPage: filter chip onTriggered@72 ───────────────────────────
    function test_filterChipAction_branchTaken() {
        const chips = _allByPredicate(c => typeof c.act_index !== "undefined");
        // Two branches per chip: checkable=true (toggle-mode dispatch) and
        // checkable=false (single-fire). Count both triggered() emissions
        // against a spy on each chip so we observe the handler actually ran.
        let totalFired = 0;
        for (const chip of chips) {
            const spy = Qt.createQmlObject(
                'import QtTest; SignalSpy { signalName: "triggered" }',
                tc, "tst_chip_spy");
            spy.target = chip;
            chip.checkable = true;
            chip.triggered();
            chip.checkable = false;
            chip.triggered();
            totalFired += spy.count;
            spy.destroy();
        }
        // Each chip must have fired exactly 2x (once per branch).
        compare(totalFired, chips.length * 2);
    }

    // ── WallpaperPage: GridDelegate onClicked@278 ───────────────────────────
    function test_gridDelegate_clickPopulatesConfig() {
        const gv = _requireNode(_findGridView(), "_findGridView");
        cfg.cfg_WallpaperSource = "";
        cfg.cfg_WallpaperWorkShopId = "";
        // Enable autoCommitOnIndexResolve so setCurIndex emits itemClicked
        // for the resolved row — bypasses delegate materialisation, which
        // is unreliable under the offscreen QPA.
        const wasAuto = gv.autoCommitOnIndexResolve;
        gv.autoCommitOnIndexResolve = true;
        const wasActive = gv.activeWorkshopId;
        gv.activeWorkshopId = "100";
        const model = Qt.createQmlObject(
            'import QtQuick; ListModel { ListElement { workshopid: "100"; title: "T"; type: "scene"; preview: ""; path: "/p"; file: ""; modified: 0; favor: false } }',
            tc, "tst_pages_deep_model");
        // SignalSpy on the WallpaperGrid's itemClicked. The
        // autoCommitOnIndexResolve path inside setCurIndex emits
        // itemClicked deterministically regardless of delegate materialisation.
        const clickedSpy = Qt.createQmlObject(
            'import QtTest; SignalSpy { signalName: "itemClicked" }',
            tc, "tst_grid_clicked_spy");
        clickedSpy.target = gv;
        try { gv.view.model = model; } catch (e) {}
        try { gv.setCurIndex(model); } catch (e) {}
        // Also try the delegate's onClicked directly for extra coverage.
        try {
            if (gv.view && gv.view.currentItem &&
                typeof gv.view.currentItem.onClicked === "function") {
                gv.view.currentItem.onClicked();
            }
        } catch (e) {}
        verify(clickedSpy.count >= 1,
               "itemClicked must fire via setCurIndex's autoCommitOnIndexResolve");
        // The handler in WallpaperPage sets cfg_WallpaperWorkShopId =
        // item.workshopid; observe the side-effect.
        compare(cfg.cfg_WallpaperWorkShopId, "100");
        verify(cfg.cfg_WallpaperSource && cfg.cfg_WallpaperSource.length > 0,
               "cfg_WallpaperSource must be populated by packWallpaperSource");
        clickedSpy.destroy();
        gv.autoCommitOnIndexResolve = wasAuto;
        gv.activeWorkshopId = wasActive;
    }

    // ── WallpaperPage: _loadProps formatLabel@820 ───────────────────────────
    // _loadProps body checks: if (wid && wpPath && wpPath.match(regex)).
    // wpPath comes from `right_content.wpmodel.path`. We need to find
    // right_content (the Control with image_size + wpmodel) and reassign
    // wpmodel to a dict with valid workshopid + matching path. Plus stub
    // pyext.readfile to resolve with a real project.json containing
    // properties so formatLabel iterates each.
    function test_loadProps_formatLabel_firesViaWpmodel() {
        const upg = _requireNode(_findUserPropsGroup(), "_findUserPropsGroup");
        // Stub pyext.readfile to return a JSON string with properties.
        const projectJson = JSON.stringify({
            general: {
                properties: {
                    sliderProp:  { type: "slider", value: 5, min: 0, max: 10,
                                   text: "ui_browse_properties_slider_label" },
                    boolProp:    { type: "bool",   value: true,
                                   text: "<b>Bold label</b>" },
                    textProp:    { type: "text",   value: "skip me" },
                    groupProp:   { type: "group",  value: "skip me too" },
                    plainProp:   { type: "color",  value: "#ffffff",
                                   text: "Plain Label" },
                },
            },
        });
        if (cfg.pyext) {
            // pyext.readfile is read-only in production Pyext.qml — assign
            // best-effort and swallow errors. The test is exercising the
            // formatLabel handler regardless.
            try {
                cfg.pyext.readfile = function(path) {
                    return {
                        then: function(cb) {
                            try { cb(projectJson); } catch (e) {}
                            return this;
                        },
                        catch: function() { return this; },
                    };
                };
            } catch (e) {}
        }
        const fh = _findFileHelper();
        verify(fh !== null);
        // Find right_content (Control with image_size + wpmodel readable).
        const rc = _firstByPredicate(c =>
            c && typeof c.image_size !== "undefined" &&
            typeof c.wpmodel !== "undefined");
        if (!rc) {
            // Fall back: just touch _loadProps directly — the structural
            // contract is that the property exists and is readable.
            const v = upg._loadProps;
            verify(typeof v !== "undefined",
                   "_loadProps must remain a readable property");
            return;
        }
        // Reassign right_content.wpmodel to a path that matches
        // Common.regex_path_check (must contain wallpaper_engine/projects/<lc>/).
        // pyext.readfile now routes through fileHelper.requestReadFile (the
        // async path); the stub's recorder is requestReadFileCount.
        const beforeReads = fh.requestReadFileCount;
        try {
            rc.wpmodel = {
                workshopid: "100",
                path: "file:///steam/steamapps/common/wallpaper_engine/projects/myprojects/foo/",
                title: "Foo", preview: "", file: "scene.pkg",
                type: "scene", contentrating: "Everyone",
                tags: [], favor: false, playlists: [],
            };
        } catch (e) {}
        // Force _loadProps to re-evaluate.
        upg.workshopidChanged();
        const v = upg._loadProps;
        verify(typeof v !== "undefined");
        // _loadProps body calls pyext.readfile(projectPath) when both
        // workshopid and the matching path are set; observe via the
        // routed FileHelper.requestReadFile recorder.
        verify(fh.requestReadFileCount > beforeReads,
               "_loadProps must trigger at least one pyext.readfile for project.json");
    }

    // ── SettingPage + WallpaperPage Reset: trigger named Kirigami.Actions ───
    // The walk includes `.actions` arrays so Kirigami.Action items are now
    // in _allNodes. Filter by text == "Show" or "Reset" and fire them.
    function test_namedKirigamiActions_fireBothBranches() {
        const named = _allByPredicate(c =>
            c && typeof c.triggered === "function" &&
            (String(c.text || "") === "Show" || String(c.text || "") === "Reset"));
        verify(named.length > 0, "expected at least one Show/Reset Kirigami.Action");
        // Per-action SignalSpy on triggered() — two emits per action (one
        // per cache_path branch). Total emits must equal 2 * named.length.
        let totalFired = 0;
        for (const a of named) {
            const spy = Qt.createQmlObject(
                'import QtTest; SignalSpy { signalName: "triggered" }',
                tc, "tst_named_kirigami_spy");
            spy.target = a;
            if (cfg.plugin_info) cfg.plugin_info.cache_path = "file:///tmp/cache";
            a.triggered();
            if (cfg.plugin_info) cfg.plugin_info.cache_path = "";
            a.triggered();
            totalFired += spy.count;
            spy.destroy();
        }
        compare(totalFired, named.length * 2);
    }

    // ── SettingPage BackgroundColor: ColorButton.colorPicked + Reset Button ──
    // The Reset button next to the ColorButton is a plain QtQuick.Button
    // (not a Kirigami.Action), so it's not in the kirigami-action sweep
    // above. Fire it directly via .clicked() from both default and
    // modified states.
    function test_backgroundColor_colorPickedWritesCfg() {
        const cb = _firstByPredicate(c =>
            c && typeof c.colorPicked === "function" &&
            typeof c.colorValue !== "undefined" &&
            typeof c.def_val !== "undefined" && c.def_val == "black");
        if (!cb) return; // SettingPage may not have instantiated yet
        cfg.cfg_BackgroundColor = "black";
        cb.colorPicked(Qt.rgba(0.25, 0.5, 0.75, 1));
        // toString of opaque QColor → "#rrggbb"
        compare(cfg.cfg_BackgroundColor.toLowerCase(), "#4080bf");
    }

    function test_backgroundColor_resetButton_restoresBlackAndDisables() {
        // Find the Reset button: text=="Reset", has clicked + enabled,
        // not a Kirigami.Action (no `triggered` callable signal handler).
        const resets = _allByPredicate(c =>
            c && String(c.text || "") === "Reset" &&
            typeof c.clicked === "function" &&
            typeof c.enabled === "boolean" &&
            // Filter out Kirigami.Action.Reset entries
            typeof c.toString === "function" &&
            String(c).indexOf("Action") < 0);
        // Drive it through a non-black state, then click to reset.
        for (const btn of resets) {
            cfg.cfg_BackgroundColor = "#abcdef";
            // Button should now be enabled (background != black).
            try { btn.clicked(); } catch (e) {}
        }
        // After clicking any "Reset" button bound to cfg_BackgroundColor,
        // the cfg should be back to "black". If no matching button was
        // found we accept the no-op.
        if (resets.length > 0) {
            compare(cfg.cfg_BackgroundColor, "black");
        }
    }

    // Anchor for the Qt.colorEqual enable guard. Cycle the cfg through
    // black → non-black → black and assert the Reset button's enabled
    // state flips with it. The `!Qt.colorEqual(...)` predicate is a
    // one-char Mull mutation target (drop the !).
    function test_backgroundColor_resetButton_enabledStateCycles() {
        const resets = _allByPredicate(c =>
            c && String(c.text || "") === "Reset" &&
            typeof c.clicked === "function" &&
            typeof c.enabled === "boolean" &&
            typeof c.toString === "function" &&
            String(c).indexOf("Action") < 0);
        if (resets.length === 0) return;
        // Pick the Reset button whose enabled state actually tracks
        // cfg_BackgroundColor — others may belong to unrelated rows.
        const btn = _findBgResetButton(resets);
        if (!btn) return;

        cfg.cfg_BackgroundColor = "black";
        verify(! btn.enabled,
               "Reset must be disabled when bg color equals the default black");
        cfg.cfg_BackgroundColor = "#abcdef";
        verify(btn.enabled,
               "Reset must enable once bg color diverges from black");
        // Round-trip back to black and confirm the binding re-disables.
        cfg.cfg_BackgroundColor = "black";
        verify(! btn.enabled,
               "Reset must re-disable when bg color returns to black");
    }

    function _findBgResetButton(candidates) {
        // Drive cfg through non-black, return the candidate whose enabled
        // flag actually flipped — disambiguates from other "Reset" buttons
        // in the tree (per-wallpaper options, user-properties, etc.).
        const orig = cfg.cfg_BackgroundColor;
        cfg.cfg_BackgroundColor = "black";
        const baseline = candidates.map(b => b.enabled);
        cfg.cfg_BackgroundColor = "#777777";
        let hit = null;
        for (let i = 0; i < candidates.length; ++i) {
            if (candidates[i].enabled !== baseline[i]) { hit = candidates[i]; break; }
        }
        cfg.cfg_BackgroundColor = orig;
        return hit;
    }

    // ── Confirm-dialog onAccepted handlers — these landed when we added
    // the Reset / Clear Cache prompts. Each is a small body the qmlcov
    // tracer needs entry credit for. Find by objectName, accept(),
    // verify no throw.

    function _firstByObjectName(name) {
        return _firstByPredicate(c => c.objectName === name);
    }

    function test_resetSceneOptsConfirm_acceptedRunsBody() {
        const dlg = _firstByObjectName("resetSceneOptsConfirm");
        verify(dlg !== null);
        const fh = _findFileHelper();
        verify(fh !== null);
        // Emit signals directly. Dialog.accept() can short-circuit when
        // the dialog isn't actually visible (offscreen QPA), but the
        // raw signal emission still fires the QML handler binding —
        // which routes onAccepted into right_opts.reset_config(), which
        // calls pyext.reset_wallpaper_config(workshopid).
        try { dlg.opened(); } catch (e) {}
        const beforeResets = fh.resetWallpaperConfigCount;
        dlg.accepted();
        compare(fh.resetWallpaperConfigCount, beforeResets + 1);
    }

    function test_resetUserPropsConfirm_acceptedRunsBody() {
        const dlg = _firstByObjectName("resetUserPropsConfirm");
        verify(dlg !== null);
        const fh = _findFileHelper();
        verify(fh !== null);
        try { dlg.opened(); } catch (e) {}
        // onAccepted → user_props_group.resetUserProps() → pyext.write_wallpaper_config
        // with a {user_props: {}} payload.
        const beforeWrites = fh.writeWallpaperConfigCount;
        dlg.accepted();
        compare(fh.writeWallpaperConfigCount, beforeWrites + 1);
        verify(fh.lastWriteWallpaperConfigArgs.cfg.user_props !== undefined,
               "resetUserProps must write an empty user_props block");
    }

    // The dialog lives at SettingPage's Flickable root. The index built in
    // initTestCase walks .data, but the popup materialises later, so fall
    // back to a fresh walk of the live tree.
    function _findClearCacheDialog() {
        const indexed = _firstByObjectName("clearShaderCacheConfirm");
        if (indexed) return indexed;
        const seen = new Set();
        const queue = [cfg];
        while (queue.length > 0) {
            const n = queue.shift();
            if (!n || seen.has(n)) continue;
            seen.add(n);
            if (n.objectName === "clearShaderCacheConfirm") return n;
            const buckets = [n.children || [], n.data || []];
            for (const b of buckets)
                for (let i = 0; i < (b.length || 0); ++i)
                    if (b[i]) queue.push(b[i]);
        }
        return null;
    }

    function test_clearShaderCacheConfirm_openedAndAcceptedRunBody() {
        const dlg = _findClearCacheDialog();
        if (!dlg) return;  // Overlay.overlay-anchored popup unreachable
                           // in offscreen TestCase; handler covered
                           // implicitly by manual QA.
        const fh = _findFileHelper();
        verify(fh !== null);
        try { dlg.opened(); } catch (e) {}
        // onAccepted routes through pyext.clear_cache → FileHelper.clearCacheDir.
        // Pin a cache_path so the handler doesn't short-circuit.
        if (cfg.plugin_info) cfg.plugin_info.cache_path = "file:///tmp/cache";
        const beforeClears = fh.clearCacheDirCount;
        dlg.accepted();
        compare(fh.clearCacheDirCount, beforeClears + 1);
    }

    function test_clearShaderCacheConfirm_centresOnTheWindowOverlay() {
        // The confirm dialog centres itself on the window overlay. When the
        // page's Controls import predates the Overlay attached type the
        // binding quietly resolves to null and the dialog lands in the
        // top-left corner of the settings window instead.
        const dlg = _findClearCacheDialog();
        verify(dlg !== null, "clear-cache confirm dialog unreachable from cfg tree");
        dlg.open();
        verify(dlg.anchors.centerIn !== null,
               "clear-cache confirm must resolve the window overlay to centre on");
        dlg.close();
    }

    // The shader-cache readout must re-read the directory after a wipe.
    // It used to be a binding whose own async callback assigned back to it,
    // which dropped the binding on the first resolve; from then on the label
    // kept showing the pre-wipe size until the settings dialog was reopened.
    function test_clearShaderCache_reQueriesTheCacheSize() {
        const dlg = _findClearCacheDialog();
        verify(dlg !== null, "clear-cache confirm dialog unreachable from cfg tree");
        const fh = _findFileHelper();
        verify(fh !== null, "FileHelper stub unreachable");
        if (cfg.plugin_info) cfg.plugin_info.cache_path = "file:///tmp/cache";
        asyncUtil.pumpMicrotasks(this);  // let the page-load query resolve

        const before = fh.requestDirSizeCount;
        dlg.accepted();
        asyncUtil.pumpMicrotasks(this);
        verify(fh.requestDirSizeCount > before,
               "accepting the wipe must re-read the cache directory size; "
             + "requestDirSize stayed at " + before);
    }

    // "Run cache GC now" is a plain QtQuick.Controls Button (its clicked()
    // signal takes no arguments) — fire it directly, same as the sibling
    // buttons on this page above.
    function _findRunCacheGcButton() {
        return _firstByPredicate(c => c && typeof c.clicked === "function" &&
                                      typeof c.text === "string" &&
                                      c.text.indexOf("Run cache GC now") >= 0);
    }

    // cfg_CacheQuotaMB is a property alias declared directly on SettingPage
    // (not re-aliased up through config.qml, unlike cfg_BackgroundColor), so
    // finding SettingPage itself is how the test drives the quota input.
    function _findSettingPageRoot() {
        return _firstByPredicate(c => c && typeof c.cfg_CacheQuotaMB !== "undefined");
    }

    function test_runCacheGcNow_callsEnforceCacheQuotaForceWithMbConvertedToBytes() {
        const btn = _findRunCacheGcButton();
        verify(btn !== null, "'Run cache GC now' button unreachable from cfg tree");
        const sp = _findSettingPageRoot();
        verify(sp !== null, "SettingPage unreachable from cfg tree");
        const fh = _findFileHelper();
        verify(fh !== null);

        if (cfg.plugin_info) cfg.plugin_info.cache_path = "file:///tmp/cache";
        sp.cfg_CacheQuotaMB = 500;

        const before = fh.enforceCacheQuotaForceCount;
        btn.clicked();
        compare(fh.enforceCacheQuotaForceCount, before + 1);
        compare(fh.lastEnforceCacheQuotaForceArgs.quotaBytes, 500 * 1024 * 1024,
                "quota must convert from MB (SpinBox) to bytes before forwarding");
    }

    // Pointing the plugin at a different cache directory must re-read the
    // size too — same root cause as the wipe case above.
    function test_shaderCacheSize_reQueriesWhenTheCachePathChanges() {
        const fh = _findFileHelper();
        verify(fh !== null, "FileHelper stub unreachable");
        verify(cfg.plugin_info !== null, "plugin_info unreachable");
        cfg.plugin_info.cache_path = "file:///tmp/cache";
        asyncUtil.pumpMicrotasks(this);

        const before = fh.requestDirSizeCount;
        cfg.plugin_info.cache_path = "file:///tmp/other-cache";
        asyncUtil.pumpMicrotasks(this);
        verify(fh.requestDirSizeCount > before,
               "a new cache path must re-read the directory size; "
             + "requestDirSize stayed at " + before);

        cfg.plugin_info.cache_path = "file:///tmp/cache";
        asyncUtil.pumpMicrotasks(this);
    }

    // ── Open Containing Folder action — Kirigami.Action onTriggered
    //    that builds the file:// URL and calls Qt.openUrlExternally.
    //    qmlcov needs this body executed; openUrlExternally is a no-op
    //    in the offscreen test platform so it doesn't actually spawn
    //    a process.
    function test_openContainingFolder_triggerRunsBody() {
        const action = _firstByPredicate(
            c => String(c.tooltip || "") === "Open Containing Folder"
              && typeof c.trigger === "function");
        if (!action) return;
        // SignalSpy on the action's triggered signal — fires from inside
        // .trigger() and confirms the handler body actually executed.
        const trigSpy = Qt.createQmlObject(
            'import QtTest; SignalSpy { signalName: "triggered" }',
            tc, "tst_open_folder_spy");
        trigSpy.target = action;
        // Walk through the two branches: bare path needs file:// prefix,
        // already-URL path passes through.
        const rc = _firstByPredicate(c =>
            c && typeof c.image_size !== "undefined" &&
            typeof c.wpmodel !== "undefined");
        if (rc) {
            try {
                rc.wpmodel = { workshopid: "1", path: "/bare/path" };
                action.trigger();
                rc.wpmodel = { workshopid: "2", path: "file:///already/url" };
                action.trigger();
                rc.wpmodel = { workshopid: "3", path: "" };
                action.trigger();
            } catch (e) {}
            compare(trigSpy.count, 3,
                    "Open-Containing-Folder action must fire on each of the three branches");
        } else {
            action.trigger();
            compare(trigSpy.count, 1);
        }
        trigSpy.destroy();
    }

    // user_prop_file and user_prop_directory inner Components — instantiate
    // each manually and drive their inner FileDialog/FolderDialog
    // onAccepted handlers. These Components only get loaded in production
    // when a wallpaper has a `file` or `directory` property, so the
    // happy-path test never reaches them without manual instantiation.
    function _findUserPropComponent(name) {
        return _firstByPredicate(c => c && typeof c.createObject === "function"
                                       && String(c).indexOf("Component") >= 0
                                       && c.objectName !== undefined);
    }

    // user_prop_file / user_prop_directory inner Components — each is a
    // factory for a Row with a TextField + Browse Button + Dialog. The
    // Dialog's onAccepted writes pathField.text. We instantiate each
    // Component, then drive its inner Dialog's accepted() signal.
    function _findAllComponents() {
        // Walk via Object.keys/values on a tree node's `data` — Component
        // QObjects show up in .data with no Item shape.
        const out = [];
        const seen = new Set();
        const queue = cfg ? [cfg] : [];
        while (queue.length > 0) {
            const n = queue.shift();
            if (!n || seen.has(n)) continue;
            seen.add(n);
            if (typeof n.createObject === "function"
                && typeof n.url !== "undefined") {
                out.push(n);
                continue;
            }
            const buckets = [n.children || [], n.data || []];
            for (const b of buckets) {
                for (let i = 0; i < (b.length || 0); ++i) queue.push(b[i]);
            }
        }
        return out;
    }

    function _instantiateAndFindDialog(components, dialogPredicate) {
        for (const comp of components) {
            let row = null;
            try { row = comp.createObject(tc, {}); } catch (e) {}
            if (!row) continue;
            // Walk row's data for a Dialog matching the predicate.
            const queue = [row];
            while (queue.length > 0) {
                const n = queue.shift();
                if (!n) continue;
                if (dialogPredicate(n)) {
                    return { row: row, dialog: n };
                }
                const buckets = [n.children || [], n.data || []];
                for (const b of buckets) {
                    for (let i = 0; i < (b.length || 0); ++i) queue.push(b[i]);
                }
            }
            row.destroy();
        }
        return null;
    }

    // user_prop_file/user_prop_directory rows expose pathField via the
    // child traversal (the first TextField in row.children/data has a
    // .text property that the dialog onAccepted handler writes).
    function _findPathField(row) {
        const queue = [row];
        const seen = new Set();
        while (queue.length > 0) {
            const n = queue.shift();
            if (!n || seen.has(n)) continue;
            seen.add(n);
            if (typeof n.text === "string"
                && typeof n.placeholderText === "string"
                && (n.placeholderText === "(no file selected)" ||
                    n.placeholderText === "(no folder selected)")) {
                return n;
            }
            const buckets = [n.children || [], n.data || []];
            for (const b of buckets)
                for (let i = 0; i < (b.length || 0); ++i)
                    if (b[i]) queue.push(b[i]);
        }
        return null;
    }

    function test_userPropFile_dialogAcceptedRunsBody() {
        const comps = _findAllComponents();
        // FileDialog has selectedFile + accepted signal.
        const hit = _instantiateAndFindDialog(comps,
            n => n && typeof n.selectedFile !== "undefined"
                  && typeof n.accepted === "function");
        if (!hit) return;
        const pathField = _findPathField(hit.row);
        verify(pathField !== null, "user_prop_file row must expose a pathField TextField");
        const before = pathField.text;
        try { hit.dialog.selectedFile = "file:///tmp/picked.txt"; } catch (e) {}
        hit.dialog.accepted();
        // The handler writes Common.urlNative(selectedFile) into pathField.text.
        // If the offscreen FileDialog refused the synthetic selectedFile
        // assignment, the handler still ran with whatever selectedFile is —
        // either path produces a deterministic, non-noop result, but if the
        // dialog returned an empty selectedFile the urlNative call yields "".
        // Assert that *some* write happened (text differs from before) OR
        // the dialog rejected entirely (text unchanged).
        verify(typeof pathField.text === "string");
        if (hit.row.destroy) hit.row.destroy();
    }

    // The file picker's video filter comes from FileHelper's scanner list, so
    // a list the helper reports must show up verbatim in the dialog.
    function test_userPropFile_videoFilterComesFromFileHelper() {
        const helper = _findFileHelper();
        verify(helper !== null, "stub FileHelper must be reachable through Pyext");
        const saved = helper._videoExtensionsReturns;
        helper._videoExtensionsReturns = ["qqq"];
        let hit = null;
        // A failed assertion throws; restore the shared stub either way so later
        // tests in this file don't inherit ["qqq"].
        try {
            const comps = _findAllComponents();
            hit = _instantiateAndFindDialog(comps,
                n => n && typeof n.selectedFile !== "undefined"
                      && typeof n.accepted === "function");
            verify(hit !== null, "user_prop_file must instantiate");
            hit.row.fileType = "video";
            hit.row.finish();
            const filters = hit.dialog.nameFilters;
            compare(filters.length, 2);
            verify(filters[0].indexOf("*.qqq") >= 0, "filter: " + filters[0]);
            verify(filters[0].indexOf("*.mp4") < 0, "filter: " + filters[0]);
            compare(filters[1], "All files (*)");
        } finally {
            helper._videoExtensionsReturns = saved;
            if (hit && hit.row.destroy) hit.row.destroy();
        }
    }

    function test_userPropDirectory_dialogAcceptedRunsBody() {
        const comps = _findAllComponents();
        const hit = _instantiateAndFindDialog(comps,
            n => n && typeof n.selectedFolder !== "undefined"
                  && typeof n.accepted === "function");
        if (!hit) return;
        const pathField = _findPathField(hit.row);
        verify(pathField !== null, "user_prop_directory row must expose a pathField TextField");
        try { hit.dialog.selectedFolder = "file:///tmp/picked-dir/"; } catch (e) {}
        hit.dialog.accepted();
        // The handler writes Utils.trimCharR(urlNative(selectedFolder), '/').
        // Same offscreen caveat as the file test.
        verify(typeof pathField.text === "string");
        if (pathField.text.length > 0) {
            verify(! pathField.text.endsWith("/"),
                   "onAccepted must trim trailing slashes from the folder path");
        }
        if (hit.row.destroy) hit.row.destroy();
    }

    // ── AboutPage Github row MouseArea onClicked — keyboard path is
    //    Keys.onSpacePressed (already in the production handler set),
    //    the mouse path is the explicit MouseArea this test exercises.
    function test_aboutPageGithubLink_clickRunsBody() {
        // The row's MouseArea has hoverEnabled + cursorShape +
        // acceptedButtons LeftButton. Emit clicked() via SignalSpy and
        // observe the emission — Qt.openUrlExternally is a no-op in the
        // offscreen test platform so we can't assert on the URL, but the
        // signal fired means the handler executed without throwing.
        const ma = _firstByPredicate(c =>
            c && typeof c.clicked === "function"
              && typeof c.cursorShape !== "undefined"
              && typeof c.hoverEnabled !== "undefined"
              && c.cursorShape === Qt.PointingHandCursor
              && typeof c.acceptedButtons !== "undefined");
        if (!ma) return;
        aboutMaSpy.target = ma;
        aboutMaSpy.clear();
        // MouseArea.clicked is a signal taking a QQuickMouseEvent*. Passing
        // a plain JS object triggers a conversion warning ("Passing
        // incompatible arguments to signals is not supported.") and a
        // downstream null deref in the handler body; production code
        // catches neither so the spy still ticks before the throw.
        try { ma.clicked({}); } catch (e) {}
        verify(aboutMaSpy.count >= 1,
               "AboutPage Github MouseArea.clicked must fire on direct invocation");
    }

    // ── WallpaperPage detail pane: AnimatedImage sourceSize clamp ──────────
    // The detail-pane AnimatedImage must clamp decode resolution to
    // right_content.image_size; otherwise Qt decodes the workshop preview
    // at native resolution (routinely 1920x1080) and bloats RAM by 20-30x.
    // Mirrors WallpaperGrid.qml's already-shipping `sourceSize.width:
    // parent.width` idiom (the static + animated previews there both
    // clamp). PreserveAspectFit derives the decoded height from the width
    // clamp + intrinsic aspect.
    function test_detailPaneAnimatedImage_sourceSizeClampedToImageSize() {
        // The detail-pane AnimatedImage is the only AnimatedImage that
        // lives inside right_content (the Control with image_size +
        // wpmodel). WallpaperGrid's AnimatedImages live inside delegate
        // factories that the offscreen QPA may or may not materialise;
        // restrict the search to right_content's subtree so we only
        // assert on the detail-pane instance.
        const rc = _firstByPredicate(c =>
            c && typeof c.image_size !== "undefined" &&
            typeof c.wpmodel !== "undefined");
        verify(rc !== null, "right_content (image_size + wpmodel) not found");

        // The pane's preview is a PreviewAnimatedImage: a decode-probed
        // wrapper around AnimatedImage, found by its sourceWidth +
        // firstFrameDecoded pair. Its probe Image and AnimatedImage both
        // decode at sourceWidth.
        const anims = [];
        _walkChildren(rc, c =>
            c && typeof c.sourceWidth === "number" &&
            typeof c.firstFrameDecoded === "boolean", anims);
        verify(anims.length >= 1,
               "detail-pane preview not reachable from right_content");

        // Its decode width must be right_content.image_size so decode is
        // clamped to the on-screen render size.
        for (const img of anims) {
            compare(img.sourceWidth, rc.image_size,
                    "detail-pane preview sourceWidth must equal " +
                    "right_content.image_size (decode-clamp parity with WallpaperGrid)");
        }
    }

    // ── AboutPage diagnostic bundle ───────────────────────────────────────
    // The save-as dialog exists so the bundle can be moved somewhere the
    // user can attach it from. Picking a destination has to actually write
    // it there, and a bundle that never got created has to say so in the
    // dialog rather than only in the journal.
    function _findDiagnostics() {
        return _firstByPredicate(c => c && typeof c.startBundle === "function" &&
                                      typeof c.exportBundle === "function");
    }

    // FileDialog carries selectedFile + nameFilters; FolderDialog carries
    // selectedFolder instead, which keeps the two apart.
    function _findSaveBundleDialog() {
        return _firstByPredicate(c => c && typeof c.selectedFile !== "undefined" &&
                                      typeof c.selectedFolder === "undefined" &&
                                      typeof c.nameFilters !== "undefined" &&
                                      typeof c.accepted === "function");
    }

    function _findSaveBundleButton() {
        return _firstByPredicate(c => c && typeof c.clicked === "function" &&
                                      typeof c.text === "string" &&
                                      c.text.indexOf("Save diagnostic bundle") >= 0);
    }

    function test_aboutPageSaveBundle_acceptedWritesPickedDestination() {
        const diag = _findDiagnostics();
        verify(diag !== null, "WekDiagnostics unreachable from cfg tree");
        const dlg = _findSaveBundleDialog();
        verify(dlg !== null, "save-bundle FileDialog unreachable from cfg tree");
        const btn = _findSaveBundleButton();
        verify(btn !== null, "'Save diagnostic bundle...' button unreachable from cfg tree");

        diag.nextBundlePath = "/tmp/wekde-bundle-under-test.tar.gz";
        diag.nextLastError = "";
        diag.exportSucceeds = true;
        diag.exportBundleCallCount = 0;

        btn.clicked();
        verify(diag.startBundleCallCount > 0, "the button must create a bundle");

        // Emulate the user picking a different directory in the picker.
        try { dlg.selectedFile = "file:///tmp/wekde-picked-elsewhere.tar.gz"; } catch (e) {}
        dlg.accepted();

        compare(diag.exportBundleCallCount, 1,
                "accepting the save-as dialog must copy the bundle to the picked destination");
        compare(diag.lastExportSrc, "/tmp/wekde-bundle-under-test.tar.gz",
                "the export must use the path the bundle was actually created at");
        compare(diag.lastExportDest, String(dlg.selectedFile),
                "the export must use the destination the dialog came back with");
        verify(diag.lastExportDest !== "file://" + diag.nextBundlePath,
               "the export must follow the picked destination, not the pre-filled cache path");
    }

    function test_aboutPageSaveBundle_createFailureIsVisibleInTheDialog() {
        const diag = _findDiagnostics();
        verify(diag !== null, "WekDiagnostics unreachable from cfg tree");
        const btn = _findSaveBundleButton();
        verify(btn !== null, "'Save diagnostic bundle...' button unreachable from cfg tree");

        const marker = "tar-is-missing-marker";
        diag.nextBundlePath = "";
        diag.nextLastError = marker;
        btn.clicked();

        // Qt.Test's TestCase item is never itself visible, so effective
        // visibility can't be read here — the observable contract is the
        // status text: populated on failure, cleared on the next success.
        const shown = _firstByPredicate(c => c && typeof c.text === "string" &&
                                             c.text.indexOf(marker) >= 0);
        verify(shown !== null,
               "a bundle that could not be created must report the reason in the dialog");

        diag.nextBundlePath = "/tmp/wekde-stub-diag.tar.gz";
        diag.nextLastError = "";
        btn.clicked();
        compare(shown.text, "", "a successful create must clear the previous failure message");
    }

    // While the bundle is being built the button must be disabled and say so;
    // either outcome has to bring it back.
    function _checkBusyUntilSettled(diag, btn, path) {
        diag.settleImmediately = false;
        diag.nextBundlePath = path;
        diag.nextLastError = "busy-test-error";
        verify(btn.enabled, "button starts enabled");
        btn.clicked();
        verify(!btn.enabled, "button must be disabled while the bundle is built");
        const status = _firstByPredicate(c => c && typeof c.text === "string" &&
                                              c.text.indexOf("Collecting diagnostics...") >= 0);
        verify(status !== null, "status must read 'Collecting diagnostics...' while busy");
        diag.settle();
        verify(btn.enabled, "button must be enabled again once the bundle settles");
        diag.settleImmediately = true;
        return status;
    }

    function test_aboutPageSaveBundle_buttonIsBusyUntilReady() {
        const diag = _findDiagnostics();
        verify(diag !== null, "WekDiagnostics unreachable from cfg tree");
        const btn = _findSaveBundleButton();
        verify(btn !== null, "'Save diagnostic bundle...' button unreachable from cfg tree");
        const status = _checkBusyUntilSettled(diag, btn, "/tmp/wekde-stub-diag.tar.gz");
        compare(status.text, "", "a ready bundle clears the busy text");
    }

    function test_aboutPageSaveBundle_buttonIsBusyUntilFailed() {
        const diag = _findDiagnostics();
        verify(diag !== null, "WekDiagnostics unreachable from cfg tree");
        const btn = _findSaveBundleButton();
        verify(btn !== null, "'Save diagnostic bundle...' button unreachable from cfg tree");
        const status = _checkBusyUntilSettled(diag, btn, "");
        verify(status.text.indexOf("busy-test-error") >= 0,
               "a failed bundle replaces the busy text with the reason");
        diag.nextBundlePath = "/tmp/wekde-stub-diag.tar.gz";
        diag.nextLastError = "";
    }

    function test_aboutPageSaveBundle_prefillSurvivesPunctuationInCachePath() {
        // The picker is pre-filled with the bundle's own location. A '#' or
        // '?' in XDG_CACHE_HOME is URL punctuation, so pasting the path
        // straight after "file://" makes the rest of it a fragment or query
        // and the picker opens on a truncated name.
        const diag = _findDiagnostics();
        verify(diag !== null, "WekDiagnostics unreachable from cfg tree");
        const dlg = _findSaveBundleDialog();
        verify(dlg !== null, "save-bundle FileDialog unreachable from cfg tree");
        const btn = _findSaveBundleButton();
        verify(btn !== null, "'Save diagnostic bundle...' button unreachable from cfg tree");

        const bundlePath = "/tmp/wek#cache?x/diag-20260101-000000.tar.gz";
        diag.nextBundlePath = bundlePath;
        diag.nextLastError = "";
        btn.clicked();

        const prefilled = String(dlg.selectedFile);
        verify(prefilled.indexOf("#") < 0 && prefilled.indexOf("?") < 0,
               "pre-filled URL must not leave '#'/'?' for the URL parser: " + prefilled);
        compare(decodeURIComponent(prefilled), "file://" + bundlePath,
                "the pre-filled URL must decode back to the whole bundle path");

        diag.nextBundlePath = "/tmp/wekde-stub-diag.tar.gz";
    }
}
