import QtQuick 2.0
import com.github.captsilver.wallpaperEngineKde 1.2

import "js/utils.mjs" as Utils

// FileHelper wrapper with Promise-like API for backwards compatibility
Item {
    id: root

    // Always ready (no Python startup delay)
    readonly property bool ok: true
    readonly property string log: ""
    readonly property string version: "native"

    // Forwarded from FileHelper::wallpaperDirChanged. The QML-side
    // WallpaperListModel attaches a Connection + 500 ms debounce Timer and
    // calls refresh() on each settle.
    signal wallpaperDirChanged(string path)

    // Internal C++ FileHelper instance
    FileHelper {
        id: fileHelper
    }

    // QML-supplied allowlist for fileHelper.readFile. Each entry is a
    // native filesystem path (file:// stripped on the C++ side, but
    // pre-stripped via Common.urlNative by all upstream callers anyway).
    // Empty array => permissive back-compat (first-run, no settings).
    // The instantiating QML (main.qml / config.qml) reassigns on every
    // settings change that should widen or narrow the surface (e.g.
    // SteamLibraryPath or VideoFolderPath edits).
    property var seedRoots: []

    onSeedRootsChanged: {
        fileHelper.clearReadRoots();
        for (var i = 0; i < seedRoots.length; i++) {
            var r = seedRoots[i];
            if (r && r.length > 0) fileHelper.addReadRoot(r);
        }
    }

    // Promise-like wrapper for synchronous calls. Utils.syncThenable, not a
    // function of this object: a Promise can adopt the value after this Pyext
    // is destroyed (see utils.mjs).
    function _makePromise(value) {
        return Utils.syncThenable(value);
    }

    function qwebChannelSource() {
        return fileHelper.qwebChannelSource();
    }

    function patchedHtml(path) {
        return fileHelper.patchedHtml(path);
    }

    function htmlFitsDataUrl(html) {
        return fileHelper.fitsDataUrl(html);
    }

    function pageShimSource() {
        return fileHelper.pageShimSource();
    }

    function readfile(path) {
        // Async: fileHelper.requestReadFile dispatches to the per-instance
        // QThreadPool and resolves via onFileReadReady. Coalescing: multiple
        // concurrent callers for the same path share one C++ request through
        // root._readWaiters.
        return new Promise((resolve, reject) => {
            if (! root._readWaiters[path])
                root._readWaiters[path] = [];
            root._readWaiters[path].push({ resolve: resolve, reject: reject });
            fileHelper.requestReadFile(path);
        });
    }

    function get_dir_size(path, depth) {
        if (depth === undefined) depth = 3;
        // Async: requestDirSize runs the walk off the GUI thread and resolves via
        // onDirSizeReady, so a multi-GB cache tree never blocks the compositor.
        return new Promise((resolve) => {
            if (! root._dirSizeWaiters[path])
                root._dirSizeWaiters[path] = [];
            root._dirSizeWaiters[path].push(resolve);
            fileHelper.requestDirSize(path, depth);
        });
    }

    function get_folder_list(path, opt) {
        if (opt === undefined) opt = {};
        const result = fileHelper.getFolderList(path, opt);
        return _makePromise(result);
    }

    function read_wallpaper_config(id) {
        const config = fileHelper.readWallpaperConfig(id);
        return _makePromise(config);
    }

    function write_wallpaper_config(id, changed) {
        fileHelper.writeWallpaperConfig(id, changed);
        return _makePromise(null);
    }

    function reset_wallpaper_config(id) {
        fileHelper.resetWallpaperConfig(id);
        return _makePromise(null);
    }

    function read_active_bindings(id) {
        const bindings = fileHelper.readActiveBindings(id);
        return _makePromise(bindings);
    }

    function video_extensions() {
        return fileHelper.videoExtensions();
    }

    function scan_video_folder(path) {
        const list = fileHelper.scanVideoFolder(path);
        return _makePromise(list);
    }

    function clear_cache(path) {
        const ok = fileHelper.clearCacheDir(path);
        return _makePromise(ok);
    }

    function watch_wallpaper_dir(path)    { fileHelper.watchWallpaperDir(path); }
    function unwatch_all_wallpaper_dirs() { fileHelper.unwatchAllWallpaperDirs(); }

    // Cache GC + quota helpers. These three are SYNCHRONOUS on the C++ side —
    // a full recursive stat walk of the cache tree on the calling thread. Fine
    // from the settings dialog, not from the wallpaper item: use
    // request_cache_gc there.
    function prune_orphan_thumbnails(cacheRoot, installedDirs, videoDirs) {
        return fileHelper.pruneOrphanThumbnails(cacheRoot, installedDirs || [], videoDirs || []);
    }
    function enforce_cache_quota(roots, quotaBytes) {
        return fileHelper.enforceCacheQuota(roots || [], quotaBytes);
    }
    function enforce_cache_quota_force(roots, quotaBytes) {
        return fileHelper.enforceCacheQuotaForce(roots || [], quotaBytes);
    }
    // Orphan prune + quota eviction in one pass, dispatched onto FileHelper's
    // thread pool. Fire-and-forget; results arrive on helper.cacheGcFinished.
    function request_cache_gc(cacheRoot, installedDirs, videoDirs, quotaBytes) {
        fileHelper.requestCacheGc(cacheRoot, installedDirs || [], videoDirs || [], quotaBytes);
    }
    // <cacheRoot>/video-thumbs, as the C++ side computes it.
    function video_thumb_dir(cacheRoot) {
        return fileHelper.videoThumbDir(cacheRoot);
    }
    // Steam Workshop manifest helpers. Synchronous reads; the .acf
    // is ~tens of KB for a few hundred items.
    function read_workshop_manifest(steamLibraryPath) {
        return fileHelper.readWorkshopManifest(steamLibraryPath);
    }
    function all_seen_versions() {
        return fileHelper.allSeenVersions();
    }
    function record_seen_version(id, timeUpdated) {
        fileHelper.recordSeenVersion(id, timeUpdated);
    }
    // Fills in the seen version of wallpapers configured before anything was
    // ever recorded, so they don't all read as updated. One-shot on the C++
    // side; calling it again is a no-op.
    function seed_last_seen_versions(steamLibraryPath) {
        fileHelper.seedLastSeenVersions(steamLibraryPath);
    }

    // Expose the underlying FileHelper so QML can bind to its
    // Q_PROPERTY values (e.g. lastGcBytesFreed for the SettingPage readout).
    // Read-only — callers should still go through this wrapper for the
    // promise-shaped API.
    readonly property alias helper: fileHelper

    // Pending thumbnail requests keyed by videoPath. Each entry is an array of
    // {resolve, reject, outPath} callbacks waiting on the next thumbnailReady
    // signal matching that videoPath.
    property var _thumbWaiters: ({})
    // Pending getDirSize requests keyed by absolute path. Each entry is an array
    // of resolve callbacks waiting on the next dirSizeReady for that path.
    property var _dirSizeWaiters: ({})
    // Pending readfile requests keyed by path. Each entry is an array of
    // {resolve, reject} callbacks. Multiple concurrent callers for the same
    // path coalesce onto ONE C++ requestReadFile.
    property var _readWaiters: ({})

    function generate_thumbnail(videoPath, outPath, atSeconds) {
        return new Promise((resolve, reject) => {
            if (! root._thumbWaiters[videoPath])
                root._thumbWaiters[videoPath] = [];
            root._thumbWaiters[videoPath].push({ resolve: resolve, reject: reject, outPath: outPath });
            fileHelper.generateThumbnail(videoPath, outPath, atSeconds);
        });
    }

    Connections {
        target: fileHelper
        function onThumbnailReady(videoPath, outPath, ok) {
            const waiters = root._thumbWaiters[videoPath] || [];
            delete root._thumbWaiters[videoPath];
            for (let i = 0; i < waiters.length; i++) {
                const w = waiters[i];
                if (ok) w.resolve(outPath);
                else w.reject(new Error("thumbnail generation failed: " + videoPath));
            }
        }
        function onDirSizeReady(path, bytes) {
            const waiters = root._dirSizeWaiters[path] || [];
            delete root._dirSizeWaiters[path];
            for (let i = 0; i < waiters.length; i++) waiters[i](bytes);
        }
        function onFileReadReady(path, contents, ok) {
            const waiters = root._readWaiters[path] || [];
            delete root._readWaiters[path];
            for (let i = 0; i < waiters.length; i++) {
                const w = waiters[i];
                if (ok) w.resolve(contents);
                else    w.reject(new Error("readFile failed: " + path));
            }
        }
        function onWallpaperDirChanged(path) {
            root.wallpaperDirChanged(path);
        }
    }
}
