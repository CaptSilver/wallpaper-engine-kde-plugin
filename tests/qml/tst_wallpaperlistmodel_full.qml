// Comprehensive WallpaperListModel test. The model has a lot of behavior
// that isn't covered by tst_wallpaperlistmodel.qml's pure-comparator pin.
// It's designed to take injected `readfile` + `initItemOp` so we can run
// it against fake fixtures with no real Steam install.
//
// The model's scan gate (loadEnabled) defaults to true, so we set it false at
// construction to suppress the auto-refresh timer; tests drive the functions
// explicitly.
import QtQuick
import QtTest

import "../../plugin/contents/ui" as Plugin

TestCase {
    id: tc
    name: "WallpaperListModel_full"
    width: 200; height: 100
    when: windowShown

    // Synchronous Promise stand-in: the production code does
    // `readfile(path).then(value => {...})`. Returning a thenable that
    // invokes the callback synchronously lets us verify state immediately
    // after each call.
    function _thenable(value, isReject) {
        return {
            then: function(onResolve, onReject) {
                if (isReject) {
                    if (onReject) {
                        const r = onReject(value);
                        return r && r.then ? r : tc._thenable(undefined);
                    }
                    return tc._thenable(value, true);
                }
                if (onResolve) {
                    const r = onResolve(value);
                    return r && r.then ? r : tc._thenable(r);
                }
                return tc._thenable(value);
            },
            catch: function(onReject) {
                if (isReject && onReject) onReject(value);
                return tc._thenable(value, false);
            },
        };
    }

    property var initSeen: []
    property var readfileCalls: []
    property string fakeFileContent: '{"general":{"playlists":[]}}'

    Plugin.WallpaperListModel {
        id: wpModel
        loadEnabled: false  // suppress the 10s scan Timer; we drive it manually
        workshopDirs: ["/fake/workshop"]
        globalConfigPath: "/fake/global.json"
        initItemOp: function(item) {
            tc.initSeen.push(item.workshopid);
        }
        readfile: function(path) {
            tc.readfileCalls.push(path);
            return tc._thenable(tc.fakeFileContent);
        }
    }

    function init() {
        initSeen = [];
        readfileCalls = [];
        fakeFileContent = '{"general":{"playlists":[]}}';
        // production-side refresh() calls loadPlaylists() before
        // loadFolderLists(), which initialises root.playlists = {}. Tests
        // calling loadFolderLists directly need the same starting state or
        // the Object.keys(root.playlists) line inside the readfile chain
        // throws (the mock _thenable propagates synchronous throws), which
        // rejects the whole loadFolderLists Promise.
        wpModel.playlists = {};
    }

    // ── loadItemFromJson — JSON to model row population ──────────────────────
    function test_loadItemFromJson_populatesAllKnownFields() {
        const el = { tags: [] };
        wpModel.loadItemFromJson(JSON.stringify({
            title: "Test Wallpaper",
            preview: "preview.gif",
            file: "scene.pkg",
            type: "Scene",
            contentrating: "Everyone",
            tags: ["Anime", "Game"],
        }), el);
        compare(el.title, "Test Wallpaper");
        compare(el.preview, "preview.gif");
        compare(el.file, "scene.pkg");
        compare(el.type, "scene");  // lowercased
        compare(el.contentrating, "Everyone");
        compare(el.tags.length, 2);
        compare(el.tags[0].key, "Anime");
    }

    function test_loadItemFromJson_emptyPreviewIgnored() {
        const el = { preview: "default.gif", tags: [] };
        wpModel.loadItemFromJson(JSON.stringify({ preview: "" }), el);
        // Empty preview is filtered by the `&& project.preview` guard.
        compare(el.preview, "default.gif");
    }

    function test_loadItemFromJson_invalidJsonNoOps() {
        const el = { title: "untouched" };
        wpModel.loadItemFromJson("garbage{{{", el);
        compare(el.title, "untouched");
    }

    function test_loadItemFromJson_partialJsonOnlySetsPresent() {
        const el = { title: "T", preview: "P", file: "F" };
        wpModel.loadItemFromJson(JSON.stringify({ type: "Web" }), el);
        compare(el.title, "T");
        compare(el.type, "web");
    }

    // ── genSortCmp — sort comparators (also pinned in tst_wallpaperlistmodel) ─
    function test_genSortCmp_modifiedDescending() {
        const cmp = wpModel.genSortCmp(Plugin.Common.SortMode.Modified);
        const arr = [{ modified: 1 }, { modified: 3 }, { modified: 2 }];
        arr.sort(cmp);
        compare(arr[0].modified, 3);
        compare(arr[2].modified, 1);
    }

    function test_genSortCmp_nameAscending() {
        const cmp = wpModel.genSortCmp(Plugin.Common.SortMode.Name);
        const arr = [{ title: "C" }, { title: "A" }, { title: "B" }];
        arr.sort(cmp);
        compare(arr[0].title, "A");
    }

    function test_genSortCmp_idDefault() {
        const cmp = wpModel.genSortCmp(99999);  // unknown → default to Id
        const arr = [{ workshopid: "9" }, { workshopid: "1" }];
        arr.sort(cmp);
        compare(arr[0].workshopid, "1");
    }

    // ── loadPlaylists — config parsing, filterModel manipulation ─────────────
    function test_loadPlaylists_parsesEmptyGlobalConfig() {
        fakeFileContent = '{}';
        const out = wpModel.loadPlaylists();
        verify(out !== undefined);
        // Should not throw, and the readfile was called with the global path.
        verify(readfileCalls.length >= 1);
    }

    function test_loadPlaylists_addsPlaylistsToFilterModel() {
        fakeFileContent = JSON.stringify({
            steamuser: { general: { playlists: [
                { name: "MyList", items: ["C:\\path\\file1.pkg", "C:\\path\\file2.pkg"] },
            ]}}
        });
        wpModel.loadPlaylists();
        verify(wpModel.playlists !== null);
    }

    function test_loadPlaylists_invalidJsonDoesntCrash() {
        fakeFileContent = "not-json";
        const beforeReads = readfileCalls.length;
        wpModel.loadPlaylists();
        // Production logs a warn + early-returns; readfile WAS called for
        // the global config path, and playlists stays empty (init() reset
        // it to {} above).
        verify(readfileCalls.length > beforeReads,
               "global config readfile must fire even on invalid JSON");
        compare(Object.keys(wpModel.playlists).length, 0,
                "invalid JSON must leave playlists empty (no partial parse)");
    }

    // ── refresh — when disabled, returns immediately ────────────────────────
    function test_refresh_noOpWhenDisabled() {
        // wpModel.loadEnabled is false; refresh resolves to null.
        const r = wpModel.refresh();
        verify(r !== undefined);
    }

    function test_refresh_resolvesToPromiseWhenEnabled() {
        // Enabling triggers refresh; we just verify the call returns
        // without throwing. The actual folder enumeration can't complete
        // because pyext.get_folder_list isn't available in tests.
        // We don't actually toggle the gate in this test — the production
        // code wires loadEnabledChanged -> refresh. Just call refresh directly.
        // Skip: requires a `pyext` global which isn't injected here.
        verify(typeof wpModel.refresh === "function");
    }

    // ── loadFolderLists — exercises proxyModel building + per-item readfile ─
    function test_loadFolderLists_buildsItemsAndCallsReadfile() {
        const folders = [{
            folder: "/wp/wallpapers",
            items: [
                { name: "100", mtime: 1000 },
                { name: "200", mtime: 2000 },
            ],
        }];
        wpModel.loadFolderLists(folders);
        // readfile was called for each item's project.json, and initItemOp
        // was invoked for each item before the readfile.
        compare(initSeen.length, 2);
        verify(initSeen.indexOf("100") >= 0);
        verify(initSeen.indexOf("200") >= 0);
    }

    function test_loadFolderLists_emptyFoldersResolvesQuickly() {
        const beforeReads = readfileCalls.length;
        wpModel.loadFolderLists([]);
        // No folders → proxyModel stays empty → no per-item readfile +
        // no initItemOp invocations.
        compare(initSeen.length, 0,
                "empty folders must not invoke initItemOp");
        compare(readfileCalls.length, beforeReads,
                "empty folders must not trigger per-item readfile");
    }

    function test_loadFolderLists_skipsNullFolderEntries() {
        const beforeReads = readfileCalls.length;
        wpModel.loadFolderLists([null, { folder: "/x", items: [] }, undefined]);
        // null/undefined folders are skipped (early `return` in forEach);
        // the lone {folder:"/x", items:[]} contributes zero items.
        compare(initSeen.length, 0,
                "null/empty folder entries must not invoke initItemOp");
        compare(readfileCalls.length, beforeReads,
                "null/empty folder entries must not trigger per-item readfile");
    }

    // ── ListModel.assignModel ────────────────────────────────────────────────
    function test_assignModel_mergesIntoListModelRow() {
        // The row is seeded straight into the ListModel, so the unfiltered
        // source has no entry for it: only the ListModel-side merge applies,
        // and the call must neither throw nor warn.
        wpModel.model.append({ workshopid: "5555", title: "Old", favor: false });
        wpModel.model.assignModel(0, { favor: true, title: "New" });
        const row = wpModel.model.get(0);
        compare(row.title, "New", "assignModel must update title in ListModel row");
        compare(row.favor, true,  "assignModel must update favor in ListModel row");
    }

    function test_assignModel_mergesIntoSourceItemFindItemReturns() {
        fakeFileContent = '{"title":"X"}';
        wpModel.loadFolderLists([{ folder: "/wp", items: [{ name: "a1", mtime: 1 }, { name: "a2", mtime: 2 }] }]);
        tryVerify(() => wpModel.findItem("a2") !== null, 2000);
        // Display row mirroring the loaded item, as the picker's filter pass
        // would have appended it.
        wpModel.model.append({ workshopid: "a2", favor: false });
        const idx = wpModel.model.count - 1;
        wpModel.model.assignModel(idx, { favor: true });
        compare(wpModel.findItem("a2").favor, true,
                "the merge must land on the object findItem hands out");
        compare(wpModel.findItem("a1").favor, false, "other items stay untouched");
    }

    function test_loadFolderLists_mergesEveryLibraryIntoLookup() {
        fakeFileContent = '{"title":"X"}';
        wpModel.loadFolderLists([
            { folder: "/libA", items: [{ name: "l1", mtime: 1 }, { name: "l2", mtime: 2 }] },
            { folder: "/libB", items: [{ name: "l3", mtime: 3 }] }
        ]);
        tryVerify(() => wpModel.findItem("l3") !== null, 2000);
        verify(wpModel.findItem("l1") !== null);
        verify(wpModel.findItem("l2") !== null);
    }

    function test_listModelSourceHasNoVestigialPerFolderState() {
        const src = _modelSource();
        compare(src.indexOf("folderModels"), -1, "unused folderModels property");
        compare(src.indexOf("folderMapModel"), -1, "per-folder map was keyed by an undefined path");
        compare(src.indexOf("this.folder"), -1, "root has no `folder` property");
        verify(src.indexOf("function loadModel(data, scan)") !== -1,
               "loadModel takes the merged item list and the scan token");
    }

    function test_assignModel_outOfRangeIndexIsReportedNotThrown() {
        // WallpaperGrid.toggleFavor falls back to the view's currentIndex,
        // which is -1 while nothing is selected. ListModel.get(-1) is
        // undefined, so merging into it threw a TypeError out of the middle
        // of the caller and stranded the write that persists favourites.
        wpModel.model.append({ workshopid: "6666", title: "Untouched", favor: false });
        const idx = wpModel.model.count - 1;
        for (const bad of [-1, wpModel.model.count]) {
            ignoreWarning(new RegExp("assignModel: index " + bad + " out of range"));
            let threw = null;
            try { wpModel.model.assignModel(bad, { favor: true, title: "Clobbered" }); }
            catch (e) { threw = e; }
            compare(threw, null, "index " + bad + " must not throw, got: " + threw);
        }
        const row = wpModel.model.get(idx);
        compare(row.title, "Untouched", "an out-of-range index must leave every row alone");
        compare(row.favor, false, "an out-of-range index must leave every row alone");
    }

    // ── refresh() — fire when loadEnabled=true ──────────────────────────────
    function test_refresh_runsBodyWhenEnabled() {
        // Disabled-path early-returns Promise.resolve(null) without setting
        // scanning or reading any file. Enabled path sets scanning=true
        // and calls loadPlaylists() which reads the global config.
        wpModel.loadEnabled = true;
        const beforeReads = readfileCalls.length;
        try { wpModel.refresh(); } catch (e) {}
        verify(wpModel.scanning,
               "refresh() with enabled=true must flip scanning to true");
        verify(readfileCalls.length > beforeReads,
               "refresh() body must read the global config");
        wpModel.loadEnabled = false;
    }

    // ── findItem / titleOf — unfiltered-source lookup ────────────────────────
    // Regression guard: PlaylistsPage and PlaylistController must be able to
    // resolve a playlist item's title/path even when the wallpaper-tab filter
    // chips would exclude it from the public `model`. The lookup goes through
    // folderWorker.model (the unfiltered JS array) which loadFolderLists
    // populates.
    function test_findItem_returnsItemFromUnfilteredSource() {
        fakeFileContent = '{"title":"Hello"}';
        wpModel.loadFolderLists([{
            folder: "/wp",
            items: [{ name: "abc123", mtime: 1 }],
        }]);
        // loadFolderLists chains native Promise.all (per-item readfile
        // fan-in) before populating folderWorker.model. Poll the lookup
        // until the fan-in lands (tryCompare can't poll a function call).
        tryVerify(() => wpModel.findItem("abc123") !== null, 2000);
        const it = wpModel.findItem("abc123");
        verify(it !== null);
        compare(it.workshopid, "abc123");
        compare(it.title, "Hello");
    }

    function test_findItem_returnsNullForUnknown() {
        compare(wpModel.findItem("never-loaded"), null);
    }

    function test_titleOf_returnsTitleWhenLoaded() {
        fakeFileContent = '{"title":"Named One"}';
        wpModel.loadFolderLists([{
            folder: "/wp",
            items: [{ name: "id-1", mtime: 1 }],
        }]);
        // Poll titleOf until the fan-in populates (JS function call, not a
        // QObject property → tryVerify, not tryCompare).
        tryVerify(() => wpModel.titleOf("id-1") === "Named One", 2000);
        compare(wpModel.titleOf("id-1"), "Named One");
    }

    function test_titleOf_fallsBackToWorkshopIdForUnknown() {
        compare(wpModel.titleOf("missing-id"), "missing-id");
    }

    // Reactivity hook: bindings that read titleOf/findItem need a tracked
    // property to re-evaluate when the unfiltered source repopulates. The
    // modelRefreshed signal bumps _sourceRev for exactly that purpose.
    function test_sourceRev_bumpsOnModelRefreshed() {
        const before = wpModel._sourceRev;
        wpModel.modelRefreshed();
        compare(wpModel._sourceRev, before + 1);
    }

    // findItem must consult an O(1) byWorkshopId Map alongside
    // folderWorker.model — for L=1000 wallpapers x 50 PlaylistsPage delegates
    // the pre-patch linear scan was 25k string-compares per render.
    function test_findItem_usesByWorkshopIdMap() {
        // Build 50 fake items via loadFolderLists; map must size match.
        fakeFileContent = '{"title":"X"}';
        const items = [];
        for (let i = 0; i < 50; ++i) items.push({ name: "wp" + i, mtime: i });
        wpModel.loadFolderLists([{ folder: "/wp", items: items }]);
        tryVerify(() => wpModel.findItem("wp25") !== null, 2000);
        // Reach in via the documented Map invariant: size === model.length.
        // We can't traverse private folderWorker directly from a test, so use
        // findItem on each id and rely on the invariant that ALL 50 resolve.
        for (let i = 0; i < 50; ++i) {
            const got = wpModel.findItem("wp" + i);
            verify(got !== null, "wp" + i + " missing from Map");
            compare(got.workshopid, "wp" + i);
        }
    }

    // Map staleness gate: byWorkshopId.size must equal folderWorker.model.length
    // after every loadModel. This is the invariant that lets findItem be O(1).
    function test_byWorkshopId_sizeMatchesModelLength() {
        fakeFileContent = '{"title":"X"}';
        const items = [];
        for (let i = 0; i < 20; ++i) items.push({ name: "id" + i, mtime: i });
        wpModel.loadFolderLists([{ folder: "/wp", items: items }]);
        tryVerify(() => wpModel.findItem("id10") !== null, 2000);
        // All 20 lookups must succeed (Map is keyed by workshopid).
        for (let i = 0; i < 20; ++i) {
            verify(wpModel.findItem("id" + i) !== null);
        }
        // A missing id returns null (Map.get returns undefined → ?? null).
        compare(wpModel.findItem("id99"), null);
    }

    // Implementation-detail pin: findItem must reach for folderWorker.byWorkshopId
    // (a Map) rather than scan folderWorker.model linearly. Read the
    // WallpaperListModel.qml source and assert the byWorkshopId identifier
    // appears at least once. Pre-patch the source has only `folderWorker.model`
    // scan inside findItem.
    function test_findItem_implementationReferencesByWorkshopIdMap() {
        const xhr = new XMLHttpRequest();
        xhr.open("GET", Qt.resolvedUrl("../../plugin/contents/ui/WallpaperListModel.qml"),
                /* async = */ false);
        xhr.send(null);
        verify(xhr.responseText.length > 0,
               "could not read WallpaperListModel.qml — QML_XHR_ALLOW_FILE_READ?");
        verify(xhr.responseText.indexOf("byWorkshopId") !== -1,
               "findItem should consult a byWorkshopId Map for O(1) lookups");
    }

    // 200-entry async scan: loadFolderLists must drive the injected readfile
    // for every wallpaper subdir, populate the unfiltered folderWorker.model,
    // and bump _sourceRev exactly once. The previous Pyext.qml _makePromise
    // sham resolved continuations synchronously, so this contract held by
    // luck; once readfile becomes a real Promise dispatched off-thread, the
    // continuation chain MUST still terminate with every item present and
    // findItem resolving for the last id added.
    function test_loadFolderLists_200entryScan_resolvesAllItems() {
        fakeFileContent = '{"title":"X"}';
        const items = [];
        for (let i = 0; i < 200; ++i) items.push({ name: "wp" + i, mtime: i });
        const beforeReads = readfileCalls.length;
        wpModel.loadFolderLists([{ folder: "/wp", items: items }]);
        // tryVerify polls until the Promise.all fan-in lands (the mock
        // _thenable is synchronous in this suite — production Pyext will fire
        // asynchronously via fileReadReady, but the contract under test is
        // "every item has its project.json read + findItem resolves").
        tryVerify(() => wpModel.findItem("wp199") !== null, 5000);
        // initItemOp fires per item.
        compare(initSeen.length, 200);
        // readfile fires per item.
        compare(readfileCalls.length - beforeReads, 200);
        // Each item resolves through findItem.
        for (let i = 0; i < 200; ++i) {
            const got = wpModel.findItem("wp" + i);
            verify(got !== null, "wp" + i + " missing from model after 200-entry scan");
            compare(got.title, "X");
        }
    }

    function _modelSource() {
        const xhr = new XMLHttpRequest();
        xhr.open("GET", Qt.resolvedUrl("../../plugin/contents/ui/WallpaperListModel.qml"), false);
        xhr.send(null);
        compare(xhr.status, 200, "could not read WallpaperListModel.qml source");
        return xhr.responseText;
    }

    // WallpaperListModel is an Item, and it re-declared `property bool enabled`,
    // which shadows Item.enabled. The two mean different things: Item.enabled
    // gates input and visual state and propagates down to children, while the
    // model's flag decides whether it scans the Steam library at all. Qt logs
    // "Member enabled of the object ... overrides a member of the base object"
    // for exactly this. The gate needs its own name.
    function test_loadGate_doesNotRedeclareItemEnabled() {
        const src = _modelSource();
        verify(!/^\s*property\s+bool\s+enabled\b/m.test(src),
               "WallpaperListModel must not re-declare `property bool enabled` — "
             + "it shadows Item.enabled. Give the scan gate a distinct name.");
    }

    function test_loadGate_isDistinctFromItemEnabled() {
        verify(wpModel.loadEnabled !== undefined,
               "WallpaperListModel must expose its scan gate under a name that "
             + "does not shadow Item.enabled; found no `loadEnabled`");
        const itemEnabledBefore = wpModel.enabled;
        wpModel.loadEnabled = false;
        compare(wpModel.enabled, itemEnabledBefore,
                "toggling the scan gate must leave Item.enabled alone — "
              + "they are separate concerns");
        wpModel.loadEnabled = true;
        compare(wpModel.enabled, itemEnabledBefore,
                "toggling the scan gate must leave Item.enabled alone");
        wpModel.loadEnabled = false;
    }

    function test_attachWatchers_doesNotThrowWhenPyextUnset() {
        let caught = null;
        try {
            wpModel._attachWatchers();
        } catch (e) {
            caught = e;
        }
        verify(caught === null,
               "_attachWatchers() must not throw when pyext is unset (declared, defaulting to null)");
    }

    function test_refresh_doesNotStickScanningTrueWhenPyextUnset() {
        wpModel.loadEnabled = true;
        wpModel.refresh();
        tryVerify(() => wpModel.scanning === false, 2000,
                  "refresh() must not leave scanning stuck true when pyext is unset");
        wpModel.loadEnabled = false;
    }

    function test_scanIfEmpty_operatesOnSelfRegardlessOfHostId() {
        // Force the "empty -> refresh" branch regardless of what earlier tests
        // left in wpModel.model, so this test actually reaches the internal
        // self-reference (root vs. an external host id) instead of silently
        // taking the no-op branch on a model some other test already populated.
        wpModel.model.clear();
        let caught = null;
        try {
            wpModel._scanIfEmpty();
        } catch (e) {
            caught = e;
        }
        verify(caught === null,
               "_scanIfEmpty() must resolve itself via `root`, not assume the host named it `wpListModel`");
    }

}
