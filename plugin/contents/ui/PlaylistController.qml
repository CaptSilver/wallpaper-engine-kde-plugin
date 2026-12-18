// Bridges PlaylistManager tick events to wallpaper.configuration changes.
// Resolves workshop_id → wallpaper item via the parent's wpListModel /
// videoListModel; calls PlaylistManager.skipCurrent() on miss; serves
// PlaylistManager.requestFilteredPick / requestFilteredPreviousPick by
// sampling the live filtered model.
//
// Owns the migration step: on first run with RandomizeWallpaper=true and
// no ActivePlaylistId set, activates the built-in Filtered Library.
// Subsequent runs are no-ops (PlaylistManager's playlists.json existence
// gate is the one-shot trigger).
import QtQuick
import QtQuick.Window
import com.github.captsilver.wallpaperEngineKde

Item {
    id: root

    // Inputs (set by parent — main.qml or config.qml)
    property var wpListModel:    null   // WallpaperListModel
    property var videoListModel: null   // VideoListModel
    property bool noRandomWhilePaused: false
    property bool desktopOk: true
    // Optional notifier — set by main.qml to fire tray notifications on
    // skip / advance.  null for config.qml (editor mode) where notifications
    // would just spam the user during list editing.
    property var notifier: null
    property bool notifyOnAdvance: false

    // Optional D-Bus bridge — set by main.qml; null in editor / tests.  When
    // set, _applyWorkshopId calls into it to emit a WallpaperChanged D-Bus
    // signal every time the workshop id transitions.  See src/WekControl.*.
    property var dbusControl: null
    // The user-facing pause (D-Bus / global shortcut), owned here because this
    // is the object those routes call into. Write it only through
    // pause()/resume()/togglePause(). main.qml reads it as one term of its
    // render gate, so flipping it actually stops GPU submission; the local
    // _pauseGate below turns it into stopped playlist rotation.
    property bool userPaused: false

    // Reads — parent supplies plain values rather than the config object,
    // because main.qml's `wallpaper.configuration` and config.qml's `root`
    // expose the same fields under different names (ActivePlaylistId vs
    // cfg_ActivePlaylistId). Centralising read/write through the parent
    // lets each context do the right thing without leaking config-shape
    // into the controller.
    property string activePlaylistIdRead: ""
    property int    currentItemIndexRead: 0
    property bool   randomizeWallpaperRead: false
    property int    switchTimerRead: 15
    // Cross-context reload bump: runtime watches this for changes (dialog
    // CRUD bumped it → re-read playlists.json). Editor side ignores its own
    // bumps. Default 0 means "untracked" for callers that don't wire it.
    property int    playlistsReloadSeqRead: 0
    // Persists userPaused across a plasmashell restart — see setUserPaused
    // for the write side and the Component.onCompleted restore step below.
    property bool   userPausedRead: false

    // Writes — parent provides setters. Setters are responsible for
    // routing the value to the correct config field in their scope.
    property var setActivePlaylistId: function(id) { }
    property var setCurrentItemIndex: function(idx) { }
    property var setWallpaperFromItem: function(item) { } // applies WallpaperSource + WallpaperWorkShopId
    // Editor-side callback: invoked after every mgr.persisted() to bump
    // wallpaper.configuration.PlaylistsReloadSeq so the runtime mgr knows
    // to re-read playlists.json. Default no-op for runtime (which never
    // persists from QML — only the dialog's CRUD triggers writes).
    property var bumpReloadSeq: function() { }
    property var setUserPaused: function(v) { }

    // editorMode flips this ctrl's mgr into a UI-only shadow: it still
    // tracks activeId / does CRUD / persists, but never ticks the wallpaper
    // and never arms a timer. The runtime ctrl (editorMode=false) is the
    // sole owner of playback. Default false preserves single-instance
    // behaviour (e.g. for tests that don't split editor vs runtime).
    property bool editorMode: false

    PlaylistManager {
        id: mgr
        editorMode: root.editorMode
        onTick: function(workshopId) { root._applyWorkshopId(workshopId); }
        onRequestFilteredPick: { root._serveFilteredPick(); }
        onRequestFilteredPreviousPick: { root._servePreviousFilteredPick(); }
        onPersistFailed: function(reason) { console.warn("[playlist] persist failed:", reason); }
        onActivationFailed: function(id) {
            console.warn("[playlist] activation failed:", id);
            // Self-heal: if cfg points at the failed id (deleted playlist,
            // hand-edited playlists.json, dead migration leftover), clear it
            // so the next plasmashell launch doesn't keep retrying — and so
            // the dialog UI reflects "no playlist active" instead of a stale
            // selection. Only clear when read matches the failed id; a
            // transient races against a different active playlist must leave
            // the current state alone.
            if (root.activePlaylistIdRead === id)
                root.setActivePlaylistId("");
        }
        onActivePlaylistIdChanged: {
            if (root.activePlaylistIdRead !== mgr.activePlaylistId)
                root.setActivePlaylistId(mgr.activePlaylistId);
        }
        onCurrentItemIndexChanged: {
            if (root.currentItemIndexRead !== mgr.currentItemIndex)
                root.setCurrentItemIndex(mgr.currentItemIndex);
        }
        // Editor mode only: every successful persist() to playlists.json
        // bumps a plasmoid-config counter so the runtime mgr in main.qml
        // re-reads the file (otherwise dialog-side interval/items edits
        // would only take effect after a plasmashell restart).
        onPersisted: {
            if (root.editorMode) root.bumpReloadSeq();
        }
    }

    // Expose mgr for the editor pages
    readonly property alias manager: mgr

    // -- Public export layer ---------------------------------------------
    // Invoked from WekControl (C++) via QMetaObject::invokeMethod after a
    // session-bus method call.  Method names are lowerCamelCase to match
    // QML's metatype lookup; the C++ adapter renames as needed.

    function next() {
        // stepBy, not skipCurrent: the skip path is for items that fail to
        // resolve and spends a budget that switches the playlist off after
        // eight misses.  acceptPick("") on no-items is handled inside
        // _serveFilteredPick.
        mgr.stepBy(1);
    }

    function previous() {
        mgr.stepBy(-1);
    }

    function pause() {
        // Rotation ticks stop via the _pauseGate handler below, which also
        // keeps them stopped if a second pause source (desktop not ok) is
        // already holding them.
        root.userPaused = true;
        root.setUserPaused(root.userPaused);
    }

    function resume() {
        root.userPaused = false;
        root.setUserPaused(root.userPaused);
    }

    function togglePause() {
        if (root.userPaused) root.resume();
        else                 root.pause();
    }

    // Mute state set from the shortcut / D-Bus.  It is a runtime override that
    // main.qml's mute binding prefers over both the global MuteAudio and a
    // wallpaper's own saved mute_audio, which would otherwise win and make
    // these calls inaudible.  It stays until the next mute/unmute/toggle or
    // until the user changes a mute setting in the config dialog (global or
    // per-wallpaper), so a playlist advance does not give a muted user their
    // sound back but the dialog is never dead.  It is not persisted: a
    // plasmashell restart returns to the configured state.
    property var muteOverride: null
    // The mute state actually in effect, so toggleMute inverts what is heard.
    property bool backgroundMute: false

    function mute()   { root.muteOverride = true; }
    function unmute() { root.muteOverride = false; }
    function toggleMute() { root.muteOverride = !root.backgroundMute; }

    function activatePlaylistById(id) {
        root.setActivePlaylistId(id);
    }

    function reload() {
        // Bump the cross-context reload seq + re-read playlists.json on the
        // runtime side.
        root.bumpReloadSeq();
        if (! root.editorMode) mgr.reload();
    }

    // Getters — direct-connection from the C++ adapter.  Return QVariant
    // so Q_RETURN_ARG(QVariant) marshalling works on the C++ side.
    function currentWorkshopId() {
        if (typeof wallpaper !== "undefined")
            return wallpaper.configuration.WallpaperWorkShopId || "";
        return "";
    }

    function currentPlaylistId() {
        return root.activePlaylistIdRead || "";
    }

    function currentItemIndex() {
        return root.currentItemIndexRead;
    }

    function isPaused() {
        return root.userPaused;
    }

    function _resolveItem(workshopId) {
        if (!workshopId) return null;
        // Prefer the unfiltered source via findItem(): the user's filter
        // chips on the Wallpapers tab must not silently drop playlist items
        // from playback. Without this, a playlist of "all artists" with the
        // filter set to "solo only" would skip every group wallpaper.
        if (root.wpListModel && typeof root.wpListModel.findItem === "function") {
            const it = root.wpListModel.findItem(workshopId);
            if (it) return it;
        } else if (root.wpListModel && root.wpListModel.model) {
            // Fallback for fakes/tests that don't implement findItem.
            const m = root.wpListModel.model;
            for (let i = 0; i < m.count; ++i) {
                const it = m.get(i);
                if (it.workshopid === workshopId) return it;
            }
        }
        if (root.videoListModel && root.videoListModel.model) {
            const m = root.videoListModel.model;
            for (let i = 0; i < m.count; ++i) {
                const it = m.get(i);
                if (it.workshopid === workshopId) return it;
            }
        }
        return null;
    }

    // wpListModel loads asynchronously (pyext.readfile + JSON parse per
    // wallpaper). When this controller activates a playlist at startup —
    // either from Component.onCompleted or onActivePlaylistIdReadChanged
    // firing on a freshly-loaded plasmoid config — the model may still be
    // empty. _resolveItem returning null and falling through to skipCurrent
    // would burn the 8-skip budget on a race condition before the model is
    // even ready. Instead, queue the workshopId and retry once
    // modelRefreshed fires.
    property string _pendingWorkshopId: ""

    function _modelsAreEmpty() {
        // For wp, use countNoFilter (the UNFILTERED source size) so a strict
        // filter that happens to exclude every wallpaper isn't mistaken for
        // "model still loading". If the fake/test object doesn't expose
        // countNoFilter, fall back to the filtered-model count.
        const wp = root.wpListModel;
        const wpEmpty = !wp
                     || (typeof wp.countNoFilter === "number"
                            ? wp.countNoFilter === 0
                            : (!wp.model || wp.model.count === 0));
        const vidEmpty = !root.videoListModel || !root.videoListModel.model
                      || root.videoListModel.model.count === 0;
        return wpEmpty && vidEmpty;
    }

    function _applyWorkshopId(workshopId) {
        const item = _resolveItem(workshopId);
        if (!item) {
            if (_modelsAreEmpty()) {
                root._pendingWorkshopId = workshopId;
                return;
            }
            console.warn("[playlist] item", workshopId, "not resolvable; skipping");
            // Surface as a tray notification — actionable for the user
            // (re-subscribe in Steam Workshop or remove from playlist).
            // Per-monitor dedup at the caller: only primary screen fires.
            if (root.notifier && Window.screen?.primary !== false) {
                root.notifier.assetsMissing(workshopId, "scene.pkg / project.json");
            }
            mgr.skipCurrent();
            return;
        }
        root._pendingWorkshopId = "";
        root.setWallpaperFromItem(item);

        // Emit D-Bus WallpaperChanged on every successful advance.  Third-
        // party panel widgets subscribe to this for "now playing" displays.
        if (root.dbusControl) {
            root.dbusControl.emitWallpaperChanged(
                workshopId, root.activePlaylistIdRead || "");
        }

        // Optional advance notification. Off by default — a 30-item playlist
        // on a 5-min cycle would be ~288 popups/day.
        if (root.notifyOnAdvance && root.notifier
            && Window.screen?.primary !== false) {
            const playlistName = mgr.activePlaylistId === Common.filteredLibraryId
                ? "Filtered Library" : (mgr.activePlaylistId || "");
            const title = item.title || workshopId;
            const total = (root.wpListModel && root.wpListModel.model)
                ? root.wpListModel.model.count : 0;
            root.notifier.playlistAdvanced(
                workshopId, title,
                (root.currentItemIndexRead || 0) + 1,
                total, playlistName);
        }
    }

    Connections {
        target: root.wpListModel
        ignoreUnknownSignals: true
        function onModelRefreshed() {
            if (root._pendingWorkshopId)
                root._applyWorkshopId(root._pendingWorkshopId);
        }
    }

    // Symmetric: a runtime playlist may target a Videos-tab item ("video:hash"
    // workshopid).  Without this, the wpListModel-only refresh hook would
    // resolve nothing once that model loads + the pending id stays queued.
    Connections {
        target: root.videoListModel
        ignoreUnknownSignals: true
        function onModelRefreshed() {
            if (root._pendingWorkshopId)
                root._applyWorkshopId(root._pendingWorkshopId);
        }
    }

    // Last index served by _serveFilteredPick(), forwarded as `cur` to
    // mgr.pickShuffle on the next pick. -1 sentinel = "no prior pick this
    // session"; pickShuffle's `pick == cur` re-pick branch is trivially
    // unreachable for cur == -1 and any non-negative pick. Reset whenever
    // the active playlist deactivates or changes, so a re-enter of
    // __filtered_library__ after a different playlist doesn't carry stale
    // state across activations of (possibly different) filter sets.
    property int _lastFilteredPickIdx: -1

    // Workshop ids served for the Filtered Library, oldest first, so the
    // Previous shortcut has something to go back to — the library has no
    // stored item order of its own, only a random walk over the live
    // filtered model.  Bounded: a session that runs for weeks must not grow
    // this without limit, and nobody back-steps 32 wallpapers.
    readonly property int _filteredHistoryMax: 32
    property var _filteredHistory: []

    function _pushFilteredHistory(workshopId) {
        const h = root._filteredHistory;
        h.push(workshopId);
        while (h.length > root._filteredHistoryMax) h.shift();
        root._filteredHistory = h; // reassign so the change is notified
    }

    function _filteredIndexOf(workshopId) {
        const m = (root.wpListModel && root.wpListModel.model)
                ? root.wpListModel.model : null;
        if (!m) return -1;
        for (let i = 0; i < m.count; ++i)
            if (m.get(i).workshopid === workshopId) return i;
        return -1;
    }

    function _serveFilteredPick() {
        if (!root.wpListModel || !root.wpListModel.model) {
            mgr.acceptPick("");
            return;
        }
        const m = root.wpListModel.model;
        if (m.count === 0) { mgr.acceptPick(""); return; }

        // Defer to C++ pickShuffle: implements the no-immediate-repeat guard
        // used by user-curated shuffle playlists. -1 on first pick is treated
        // as "any index in range" (size <= 1 short-circuits to 0).
        const idx = mgr.pickShuffle(root._lastFilteredPickIdx, m.count);
        const safeIdx = Math.max(0, Math.min(idx, m.count - 1));
        root._lastFilteredPickIdx = safeIdx;
        const wid = m.get(safeIdx).workshopid;
        root._pushFilteredHistory(wid);
        mgr.acceptPick(wid);
    }

    function _servePreviousFilteredPick() {
        const h = root._filteredHistory;
        // Nothing was served before the current wallpaper (fresh session, or
        // the history ran out): serve a new pick rather than leaving the
        // shortcut dead.
        if (h.length < 2) { root._serveFilteredPick(); return; }
        h.pop(); // drop what is on screen now
        const wid = h[h.length - 1];
        root._filteredHistory = h;
        // Keep the no-immediate-repeat guard in step with what we re-served,
        // so the next forward pick doesn't hand back the same wallpaper.
        root._lastFilteredPickIdx = root._filteredIndexOf(wid);
        mgr.acceptPick(wid);
    }

    // Pause hook. Rotation runs only when neither the user nor (optionally)
    // the desktop state is holding a pause; without the userPaused term a
    // later desktop-ok flip would silently restart cycling under a user pause.
    property bool _pauseGate: !root.userPaused
                              && !(root.noRandomWhilePaused && !root.desktopOk)
    on_PauseGateChanged: {
        if (_pauseGate) mgr.resumeTicks();
        else            mgr.pauseTicks();
    }

    Component.onCompleted: {
        // Migration: RandomizeWallpaper=on AND no ActivePlaylistId yet → activate
        // the Filtered Library.
        if (root.randomizeWallpaperRead && !root.activePlaylistIdRead) {
            mgr.setFilteredLibraryIntervalMin(root.switchTimerRead || 15);
            mgr.activate(Common.filteredLibraryId);
        } else if (root.activePlaylistIdRead && root.activePlaylistIdRead !== mgr.activePlaylistId) {
            // Re-activate previously-active playlist on plasmashell startup.
            // The condition mirrors onActivePlaylistIdReadChanged's own
            // early-return: activePlaylistIdRead is a static declarative
            // binding, so its initial evaluation already fired that handler
            // (and already called mgr.activate()) before this runs — doing
            // it again here would activate the same playlist twice.
            if (root.activePlaylistIdRead === Common.filteredLibraryId)
                mgr.setFilteredLibraryIntervalMin(root.switchTimerRead || 15);
            mgr.activate(root.activePlaylistIdRead);
        }
        // Restore a user pause across a plasmashell restart — see setUserPaused
        // for the write side. Runs after the migration/re-activate above, not
        // before: pause() only actually stops the manager's timer through
        // _pauseGate → mgr.pauseTicks(), and pauseTicks() is a no-op unless
        // the timer is already armed. Seeding userPaused first would call
        // pauseTicks() before any playlist had been activated (a harmless
        // no-op), then activate() would arm the timer right after with
        // nothing left to catch it — rotation would keep ticking behind a
        // supposedly-paused wallpaper. Assigning here (not binding) matches
        // activePlaylistIdRead's restore above; later pause()/resume() calls
        // are plain writes from then on.
        if (root.userPausedRead) {
            root.userPaused = true;
            if (root.notifier && Window.screen?.primary !== false)
                root.notifier.wallpaperStillPaused();
        }
    }

    // Live propagation: when the parent's activePlaylistIdRead changes (e.g.
    // because the config dialog wrote cfg_ActivePlaylistId and plasmoid
    // config sync'd it through to wallpaper.configuration), drive the
    // underlying manager to match. Without this, hitting "Activate" in the
    // config dialog updates plasmoid config but the runtime controller's
    // manager stays inactive — wallpapers don't cycle.
    onActivePlaylistIdReadChanged: {
        if (root.activePlaylistIdRead === mgr.activePlaylistId) return;
        // Reset Filtered Library shuffle memory whenever the active playlist
        // changes — a re-enter of __filtered_library__ after a different
        // playlist must not carry a stale prior index against a possibly-
        // different model.
        root._lastFilteredPickIdx = -1;
        root._filteredHistory = [];
        if (root.activePlaylistIdRead === "") {
            mgr.deactivate();
        } else {
            if (root.activePlaylistIdRead === Common.filteredLibraryId)
                mgr.setFilteredLibraryIntervalMin(root.switchTimerRead || 15);
            mgr.activate(root.activePlaylistIdRead);
        }
    }

    // Re-arm Filtered Library when SwitchTimer or RandomizeWallpaper change.
    onSwitchTimerReadChanged: {
        if (mgr.activePlaylistId === Common.filteredLibraryId)
            mgr.setFilteredLibraryIntervalMin(root.switchTimerRead || 15);
    }
    onRandomizeWallpaperReadChanged: {
        if (root.randomizeWallpaperRead) {
            if (!mgr.activePlaylistId) {
                mgr.setFilteredLibraryIntervalMin(root.switchTimerRead || 15);
                mgr.activate(Common.filteredLibraryId);
            }
        } else if (mgr.activePlaylistId === Common.filteredLibraryId) {
            mgr.deactivate();
        }
    }

    // Runtime-side reload trigger: the dialog mgr persists user edits to
    // disk AND bumps cfg_PlaylistsReloadSeq. The runtime sees the bump and
    // re-reads playlists.json — picking up new intervals, items, modes,
    // names — without a plasmashell restart. Editor side ignores (its mgr
    // is already in sync with what it just wrote).
    onPlaylistsReloadSeqReadChanged: {
        if (root.editorMode) return;
        mgr.reload();
    }
}
