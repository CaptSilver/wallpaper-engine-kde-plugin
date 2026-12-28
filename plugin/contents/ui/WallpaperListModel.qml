import QtQuick 2.5
import QtQuick.Controls 2.0
import QtQuick.Layouts 1.2

import "js/utils.mjs" as Utils

Item {
    id: root
    property var workshopDirs
    property var globalConfigPath
    property string filterStr: ""
    property int sortMode: Common.SortMode.Id
    property bool loadEnabled: true

    // Steam Workshop manifest: workshopid -> timeupdated (qint64 unix
    // timestamp). Empty {} when Steam library isn't configured or the
    // appworkshop_431960.acf can't be parsed. Updated externally by the
    // wallpaper page on settings change / refresh.
    property var workshopManifest: ({})
    // Mirror of <id>.json's last_seen_version values; an item is "updated"
    // iff workshopManifest[id] > seenVersions[id]. seenVersions is also
    // refreshed externally — recordSeenVersion writes to disk only.
    property var seenVersions: ({})

    property var initItemOp: null
    property var _initItemOp: Boolean(initItemOp) ? initItemOp : function(){ }
    property var readfile: null
    property var _readfile: Boolean(readfile) ? readfile : function(){ return Promise.reject("read file func not available"); }
    property var pyext: null

    signal modelStartSync
    signal modelRefreshed

    readonly property ListModel model: ListModel {
        function assignModel(index, value) {
            // Callers derive the index from a view's currentIndex, which is
            // -1 while nothing is selected. Report it and leave the model
            // alone rather than throwing out of the middle of the caller and
            // stranding whatever it still had to do (persisting favourites,
            // in the one caller that can hit this).
            if(index < 0 || index >= this.count) {
                console.warn("[WEK] assignModel: index", index,
                             "out of range for", this.count, "rows");
                return;
            }
            Object.assign(this.get(index), value);
            // Keep the unfiltered source item in step with the visible row.
            const item = folderWorker.byWorkshopId.get(this.get(index).workshopid);
            if (item) Object.assign(item, value);
        }
    }

    property int countNoFilter: 0

    // True while refresh() is in flight. UI binds the Refresh button +
    // BusyIndicator to this so a cold-start scan of a large Steam library
    // gives feedback that something's happening — matches the parity
    // VideoListModel has with VideoPage Rescan.
    property bool scanning: false

    // Bumped after every refresh / filter pass so callers that look items up
    // through findItem/titleOf re-evaluate their bindings when the unfiltered
    // source repopulates. Without this, a delegate created before the model
    // finished loading keeps showing the workshopid forever.
    property int _sourceRev: 0

    property var playlists: {}

    // Teardown guards. Once the model is destroyed, `root` reads as null
    // inside the closures it left behind, so a guard cannot be written
    // against a root property; every async continuation checks a token
    // object it captured up front instead. _life covers the whole instance,
    // _scan one refresh() (a newer refresh retires the previous token).
    property var _life: ({ alive: true })
    property var _scan: ({ alive: true })
    // Bumped by every refresh() that starts, so a deferred refresh can tell
    // whether another one already ran in the meantime.
    property int _refreshSeq: 0

    Component.onDestruction: {
        _life.alive = false;
        _scan.alive = false;
    }

    // Look up an item by workshopid against the UNFILTERED source. The public
    // `model` ListModel only contains items that pass the active filter, so
    // callers that need to display or play wallpapers stored in a playlist
    // (which is independent of the wallpaper-tab filter chips) must go
    // through this helper — otherwise a filtered-out wallpaper looks like a
    // missing one.
    //
    // Uses folderWorker.byWorkshopId (a JS Map) for O(1) lookup; the previous
    // linear scan paid L (≈1000 wallpapers) × call-count per PlaylistsPage
    // delegate render. Map is kept in sync inside loadModel — that is the
    // ONLY mutation site; any future code that touches folderWorker.model
    // directly must update byWorkshopId too or findItem will go stale.
    function findItem(workshopid) {
        // Touch _sourceRev so bindings re-evaluate when the source reloads.
        void root._sourceRev;
        return folderWorker.byWorkshopId.get(workshopid) ?? null;
    }

    function titleOf(workshopid) {
        const item = findItem(workshopid);
        return (item && item.title) ? item.title : workshopid;
    }

    function loadItemFromJson(text, el) {
        const project = Utils.parseJson(text);
        if(project !== null) {
            if("title" in project)
                el.title = project.title;
            if("preview" in project && project.preview)
                el.preview = project.preview;
            if("file" in project)
                el.file = project.file;
            if("type" in project)
                el.type = project.type.toLowerCase();
            if("contentrating" in project)
                el.contentrating = project.contentrating;
            if("tags" in project) {
                el.tags = project.tags.map(el => Object({key: el}));
            }
        }
        // Compute the "updated since you last loaded it" badge state. Only
        // wallpapers the user has actually loaded before (a recorded
        // last_seen_version > 0) that the Steam manifest has since bumped get
        // the dot. A never-loaded wallpaper has no last_seen_version, so it
        // does NOT badge — otherwise every subscribed-but-never-opened
        // wallpaper (the bulk of a library) would light up. recordSeenVersion
        // on load is what later clears the dot.
        const ts = (workshopManifest && workshopManifest[el.workshopid]) || 0;
        const seen = (seenVersions && seenVersions[el.workshopid]) || 0;
        el.updated = Utils.badgeUpdated(ts, seen);
    }

    function loadPlaylists(scan = root._scan) {
        // reset playlists property
        root.playlists = {};
    
        return root._readfile(Common.urlNative(globalConfigPath)).then(value => {
            if (! scan.alive) return;
            var jsonData = Utils.parseJson(value);
            if (jsonData === null) {
                console.warn("Failed to parse playlists config, skipping playlists");
                return Promise.resolve();
            }

            // refreshing entries in the filter model is not thread safe, so we need to lock it
            var filterModel = Common.filterModel;
            return filterModel.lock.lock().then(() => {
                // The lock is held from here; the .then/.catch below release
                // it on this early exit as well.
                if (! scan.alive) return;
                // remove playlists from the filterModel
                var selectedPlaylists = new Set();
                for(var i =0; i < filterModel.count; i++) {
                    var el = filterModel.get(i);
                    if(el.type == "playlist") {
                        if(el.def) { selectedPlaylists.add(el.key); }
                        filterModel.remove(i);
                        i--;
                    }
                }

                const playlists = jsonData?.steamuser?.general?.playlists || [];
                playlists.forEach(function(el) {
                    // we're going to be using paths to match wallpapers to playlists, but the paths in the config will start with a Windows-style drive letter
                    // so we need to convert them to file:// URLs. In addition it appears that the paths are truncated to 110 chars elsewhere so we will do the same
                    // so that they can match later
                    root.playlists[el.name] = new Set(el.items.map(el => "file://" + el.substring(2).replace(/\/[^\/]*$/, "").substring(0,110))); 
                    // add the playlist to the filter model preserving it's previous selection status
                    filterModel.append({type: "playlist", key: el.name, text: el.name, def: selectedPlaylists.has(el.name) ? 1 : 0});                    
                });
            })
            .then(() => { filterModel.lock.release() })
            .catch(() => { filterModel.lock.release() });
        }).catch(reason => console.error("PlaylistLoadError " + reason.lineNumber + " -- " + reason.type + reason.message));
    }

    function genSortCmp(mode) {
        switch (mode) {
          case Common.SortMode.Modified:
            return function(a, b) {
                return -(a.modified - b.modified);
            }
          case Common.SortMode.Name:
            return function(a, b) {
                return a.title<b.title ? -1 : 1;
            }
          case Common.SortMode.Id:
          default:
            return function(a, b) {
                return a.workshopid<b.workshopid ? -1 : 1;
            };
        }
    }

    Item {
        id: folderWorker

        property var model: []
        // workshopid -> item Map. Rebuilt inside loadModel alongside `model`;
        // lookups via findItem are O(1) instead of linear. Invariant:
        // byWorkshopId.size === model.length after every loadModel.
        property var byWorkshopId: new Map()

        function loadModel(data, scan) {
            this.model = data;
            this.byWorkshopId = new Map(data.map(el => [el.workshopid, el]));
            return filterToList(root.model, root.filterStr, this.model, scan);
        }
        function filterToList(listModel, filterStr, data, token) {
            const filterValues = Common.filterModel.getValueArray(filterStr);
            const filterstr = Common.filterModel.map((el, index) => {
                    return {
                        type: el.type,
                        key: el.key,
                        value: filterValues[index]
                    };
                });
            root.modelStartSync();
            return new Promise((resolve, reject) => {
                const filter = Common.filterModel.genFilter(filterstr);
                const model = listModel;

                // Build filtered+sorted JS array first, then issue ONE bulk
                // model.append(array).  ListModel.append accepts both a single
                // object and an array; the array form does one allocation and
                // emits a single rowsInserted(0, n-1) instead of N per-row
                // emissions — view invalidation cost drops from O(N) to O(1)
                // signal-dispatches per filter/sort.
                //
                // Filtering first (then sorting the smaller subset) is also
                // cheaper than the old sort-then-filter, and as a side-effect
                // leaves the source `data` array (folderWorker.model)
                // un-mutated — findItem/titleOf scan it in load order.
                const filtered = data.filter(filter);
                filtered.sort(genSortCmp(sortMode));

                model.clear();
                if (filtered.length > 0) {
                    model.append(filtered);
                }
                resolve();
            }).then(() => {
                if (token && ! token.alive) return;
                root.countNoFilter = this.model.length;
                root.modelRefreshed();
            });
        }
    }

    function refresh() {
        if(!root.loadEnabled) return Promise.resolve(null);
        const p_list = [];

        root._scan.alive = false;
        const scan = root._scan = { alive: true };
        root._refreshSeq += 1;
        root.scanning = true;
        return loadPlaylists(scan).then(() => {
            if (! scan.alive) return;
            if (! pyext) {
                root.scanning = false;
                return Promise.resolve();
            }
            const triedDirs = [];
            this.workshopDirs.forEach(el => {
                const dirs = (Array.isArray(el) ? el : [el]).map(Common.urlNative);
                if (dirs.length > 0 && dirs[0]) triedDirs.push(dirs[0]);
                p_list.push(pyext.get_folder_list(
                    dirs[0],
                    { only_dir: true, fallbacks: dirs.slice(1) }
                ).catch(reason => {
                    console.error(reason);
                    return null;
                }));
            });
            return new Promise((resolve, reject) => {
                Promise.all(p_list).then(values => {
                    if (! scan.alive) return;
                    // FileHelper::getFolderList returns an empty map ({}) when
                    // neither the primary dir nor any fallback exists. Warn
                    // once only if every configured dir came back missing —
                    // optional entries like myprojects and defaultprojects are
                    // routinely absent on normal installs.
                    const foundAny = values.some(res => Boolean(res && Array.isArray(res.items)));
                    if (! foundAny && triedDirs.length > 0) {
                        console.warn("WallpaperListModel: folder not found; tried:",
                                     triedDirs.join(", "));
                    }
                    return this.loadFolderLists(values, scan);
                }).then(() => {
                    if (scan.alive) root.scanning = false;
                    resolve();
                }).catch(reason => {
                    console.error(reason)
                    if (scan.alive) root.scanning = false;
                    resolve();
                });
            });
        });
    }

    function loadFolderLists(folders, scan = root._scan) {
        const proxyModel = []
        folders.forEach(folder => {
            if(!folder || !folder.items) return Promise.resolve();
            // seems qml's "for" is a function
            const folder_dir = folder.folder;
            folder.items.forEach(el => {
                const v = Object.assign({}, Common.wpitem_template);
                v.workshopid = el.name;
                // use qurl to convert to file://
                v.path = Qt.resolvedUrl(folder_dir + '/' + el.name).toString();
                v.modified = el.mtime;
                root._initItemOp(v);
                proxyModel.push(v);
            });
            //if(proxyModel) console.error(`show the first: ${proxyModel[0].path}`)
        });
        return new Promise((resolve, reject) => {
            const plist = []
            proxyModel.forEach((el) => {
                // as no allSettled, catch any error
                const p = root._readfile(Common.urlNative(Common.getWpModelProjectPath(el))).then(value => {
                        if (! scan.alive) return;
                        el.playlists = [];
                        root.loadItemFromJson(value, el);
                        Object.keys(root.playlists).forEach((key) => {
                            const value = root.playlists[key];
                            if(value.has(el.path)) {       
                                if(!el.playlists.includes(key))
                                    el.playlists.push(Object({key: key}));
                            }
                        });
                    }).catch(reason => console.error(reason));
                plist.push(p);
            });
            Promise.all(plist).then(value => {
                if (! scan.alive) { resolve(); return; }
                folderWorker.loadModel(proxyModel, scan).then(() => resolve());
            }).catch(reason => {
                console.error(reason);
                resolve();
            });
        });

    }
    // Attach a QFileSystemWatcher to each top-level workshop directory so
    // that Steam-subscribe / unsubscribe events refresh the picker without
    // requiring a manual Refresh click. One watcher per library (not per
    // wallpaper subdir) keeps the inotify slot budget under any reasonable
    // /proc/sys/fs/inotify/max_user_watches ceiling.
    // Set once pyext turns out missing/malformed, so _attachWatchers()'s
    // guard below warns only the first time -- workshopDirs/loadEnabled
    // changes call this repeatedly, and every call hits the same gap.
    property bool _pyextMissingWarned: false

    function _attachWatchers() {
        if (! Boolean(pyext) || typeof pyext.unwatch_all_wallpaper_dirs !== "function") {
            if (! root._pyextMissingWarned) {
                root._pyextMissingWarned = true;
                console.warn("WallpaperListModel: pyext missing or lacks watch/unwatch support " +
                              "— directory-change auto-refresh disabled");
            }
            return;
        }
        pyext.unwatch_all_wallpaper_dirs();
        // A model that isn't scanning holds no watchers. config.qml binds
        // workshopDirs to getProjectDirs(cfg_SteamLibraryPath); with no Steam
        // library configured that still yields absolute-looking paths such as
        // "/steamapps/workshop/content/431960", and handing those to the
        // watcher just logs a rejection per path. Release above, attach nothing.
        if (!root.loadEnabled) return;
        this.workshopDirs.forEach(el => {
            const dirs = (Array.isArray(el) ? el : [el]).map(Common.urlNative);
            // Only watch the primary resolved path; fallbacks are handled by
            // get_folder_list per the existing refresh() pattern.
            if (dirs.length > 0 && dirs[0] && dirs[0].length > 0) {
                pyext.watch_wallpaper_dir(dirs[0]);
            }
        });
    }

    // A new library path rescans, and so does the loadEnabled flip and the
    // config path change that come with it. config.qml derives all three from
    // cfg_SteamLibraryPath, and their change handlers run before every binding
    // has settled (loadEnabled's fires ahead of globalConfigPath's), so a
    // synchronous refresh() would read playlists from the old config path.
    // Deferring one turn lets them all land; a refresh() that started in the
    // meantime makes the kick redundant, so the group scans once.
    function _scheduleRescan() {
        const life = root._life;
        const seq = root._refreshSeq;
        Qt.callLater(() => {
            if (life.alive && root.loadEnabled && root._refreshSeq === seq)
                root.refresh();
        });
    }
    onWorkshopDirsChanged: {
        _attachWatchers();
        _scheduleRescan();
    }
    onGlobalConfigPathChanged: _scheduleRescan()
    // Re-evaluate on the gate too: turning it off releases the watchers,
    // turning it back on re-attaches them for the current dirs.
    onLoadEnabledChanged: {
        _attachWatchers();
        _scheduleRescan();
    }

    // Steam's atomic-download writes 2-3 directoryChanged events per subscribe
    // (creates dotfile, renames into place). 500 ms debounce coalesces.
    Connections {
        target: Boolean(pyext) ? pyext : null
        ignoreUnknownSignals: true
        function onWallpaperDirChanged(path) {
            _watchDebounceTimer.restart();
        }
    }
    Timer {
        id: _watchDebounceTimer
        interval: 500
        repeat: false
        onTriggered: {
            if (root.loadEnabled) root.refresh();
        }
    }

    Component.onCompleted: {
        const life = root._life;
        this.modelRefreshed.connect(function() {
            if(! life.alive) return;
            root._sourceRev = root._sourceRev + 1;
        });
        const refilter = function() {
            if(life.alive && root.loadEnabled) {
                return folderWorker.filterToList(root.model, root.filterStr, folderWorker.model, life)
            }
            return Promise.resolve();
        };
        this.filterStrChanged.connect(refilter);
        this.sortModeChanged.connect(refilter);

        let fc = this.readfile;
        this.readfileChanged.connect(function() {
            if(! life.alive || fc === root.readfile) return Promise.resolve();
            return root.refresh().then(() => { fc = root.readfile; });
        });
        // Attach watchers AFTER the initial refresh kicks off; a subdir added
        // mid-scan triggers the watcher which re-refreshes (debounced).
        const r = this.refresh();
        _attachWatchers();
        return r;
    }

    // scan once
    function _scanIfEmpty() {
        if (root.model.count === 0) return root.refresh();
        return Promise.resolve();
    }
    Timer {
        running: true
        interval: 10000
        repeat: false   //run once
        onTriggered: root._scanIfEmpty()
    }

}
