import QtQuick
import QtTest
import Helpers 1.0
import com.github.captsilver.wallpaperEngineKde 1.2

// Wallpaper-to-wallpaper handoff through the REAL main.qml (ScreenRig): the
// backend on screen stays up, still playing and with its own options, until
// the next one reports its first frame; only then does it fade out and go.
// Before this, the old backend faded out at once and a cold scene start
// showed the bare background (and the desktop icons) for seconds, and the
// old wallpaper briefly took the next one's display mode.
TestCase {
    id: tc
    name: "Main_Handoff"
    when: windowShown
    width: 400; height: 300

    Component { id: rigComp; ScreenRig {} }

    function _scenePath(id) {
        return "/tmp/fakelib/steamapps/workshop/content/431960/" + id + "/scene.pkg+scene";
    }
    function _loader(rig) { return rig._find(rig.mainItem, o => typeof o.dropOutgoing === "function"); }
    function _playerOf(backend) { return rig_find(backend, o => typeof o.setAcceptMouse === "function"); }
    function rig_find(node, pred) {
        if (!node) return null;
        if (pred(node)) return node;
        const kids = (node.children || []).concat(node.data || []);
        for (let i = 0; i < kids.length; i++) {
            const hit = rig_find(kids[i], pred);
            if (hit) return hit;
        }
        return null;
    }

    function _mkRigWithScene(id) {
        failOnWarning(/wallpaper is not defined/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0, 0, 1920, 1080) });
        verify(rig !== null);
        tryVerify(() => rig.mainItem !== null, 2000);
        rig.setConfig({
            SteamLibraryPath:    "/tmp/fakelib",
            WallpaperWorkShopId: id,
            WallpaperSource:     _scenePath(id)
        });
        tryVerify(() => _loader(rig) && _loader(rig).item && _playerOf(_loader(rig).item), 2000,
                  "first scene never mounted");
        return rig;
    }

    function _switchTo(rig, id) {
        rig.setConfig({ WallpaperWorkShopId: id, WallpaperSource: _scenePath(id) });
    }

    function test_old_scene_stays_until_new_one_draws() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();
        verify(first.frameShown);

        _switchTo(rig, "222");
        tryVerify(() => loader.item && loader.item !== first, 2000, "no fresh backend for scene->scene");
        const second = loader.item;
        // The new scene has not drawn yet: the old one is still up, on top.
        verify(loader._outgoing === first, "old scene dropped before the new one drew");
        compare(first.opacity, 1);
        verify(first.z > second.z);

        _playerOf(second).firstFrame();
        tryVerify(() => loader._outgoing === null, 2000);
        // Faded out and destroyed after the 250 ms fade.
        tryVerify(() => { try { return first.opacity === undefined || first.opacity === 0; } catch (e) { return true; } },
                  2000, "outgoing scene never faded out");
        rig.destroy();
    }

    function test_outgoing_scene_keeps_its_own_display_mode() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();
        const modeBefore = first.displayMode;

        // The next wallpaper has its own fill mode (e.g. "stretch").
        const nextMode = (modeBefore + 1) % 3;
        rig.fileHelper()._wallpaperConfigReturns = { display_mode: nextMode };
        _switchTo(rig, "222");
        tryVerify(() => loader.item && loader.item !== first, 2000);
        tryVerify(() => rig.background().displayMode === nextMode, 2000);

        compare(first.displayMode, modeBefore, "outgoing scene took the next wallpaper's display mode");
        tryCompare(loader.item, "displayMode", nextMode);
        rig.destroy();
    }

    function test_rapid_switch_keeps_the_scene_that_is_on_screen() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();

        _switchTo(rig, "222");
        tryVerify(() => loader.item && loader.item !== first, 2000);
        const never = loader.item;              // never draws
        _switchTo(rig, "333");
        tryVerify(() => loader.item && loader.item !== never && loader.item !== first, 2000);
        // What the user sees is still the first scene, not a blank gap.
        verify(loader._outgoing === first);
        rig.destroy();
    }

    function test_same_wallpaper_path_change_swaps_in_place() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        rig.setConfig({ WallpaperSource: "/tmp/fakelib/steamapps/workshop/content/431960/111/other.pkg+scene" });
        wait(200);
        verify(loader.item === first, "a path change on the same workshop id must not rebuild");
        rig.destroy();
    }

    // Puts a scene with per-wallpaper `opts` on screen (drawn), then switches
    // to one with no options of its own.  Returns the outgoing backend.
    function _outgoingWithOptions(rig, opts) {
        const loader = _loader(rig);
        const initial = loader.item;
        rig.fileHelper()._wallpaperConfigReturns = opts;
        _switchTo(rig, "222");
        tryVerify(() => loader.item && loader.item !== initial, 2000);
        const shown = loader.item;
        _playerOf(shown).firstFrame();
        tryVerify(() => loader._outgoing === null, 2000);
        rig.fileHelper()._wallpaperConfigReturns = {};
        _switchTo(rig, "333");
        tryVerify(() => loader.item && loader.item !== shown, 2000);
        verify(loader._outgoing === shown);
        return shown;
    }

    function test_outgoing_scene_keeps_its_own_postprocessing() {
        const rig = _mkRigWithScene("111");
        const shown = _outgoingWithOptions(rig, { postprocessing: true });
        compare(rig.background().postProcessing, "");
        compare(_playerOf(shown).postprocessingOverride, "ultra",
                "outgoing scene took the next wallpaper's postprocessing (reloads it)");
        rig.destroy();
    }

    function test_outgoing_scene_keeps_its_own_mute() {
        const rig = _mkRigWithScene("111");
        const shown = _outgoingWithOptions(rig, { mute_audio: true });
        compare(rig.background().mute, false);
        compare(_playerOf(shown).muted, true, "outgoing scene unmuted for the next wallpaper");
        rig.destroy();
    }

    function test_outgoing_scene_keeps_its_own_volume() {
        const rig = _mkRigWithScene("111");
        const shown = _outgoingWithOptions(rig, { volume: 80 });
        verify(rig.background().volume !== 80);
        wait(100);
        compare(_playerOf(shown).volume, 0.8, "outgoing scene took the next wallpaper's volume");
        rig.destroy();
    }

    SignalSpy { id: accentSpy; signalName: "accentColorChanged" }

    function test_accent_colour_waits_for_the_outgoing_layer() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();
        tryVerify(() => loader._outgoing === null, 2000);
        accentSpy.target = rig.ctx;
        accentSpy.clear();

        _switchTo(rig, "222");
        tryVerify(() => loader.item && loader.item !== first, 2000);
        _playerOf(loader.item).firstFrame();
        // The old wallpaper is still fading out on top: sampling now reads it.
        verify(first.opacity > 0, "outgoing layer already gone");
        compare(accentSpy.count, 0, "accent colour announced while the outgoing layer was still showing");
        tryVerify(() => loader._outgoing === null, 2000);
        tryCompare(accentSpy, "count", 1, 2000);
        rig.destroy();
    }

    function test_accent_colour_is_immediate_without_an_outgoing_layer() {
        const rig = _mkRigWithScene("111");
        const player = _playerOf(_loader(rig).item);
        accentSpy.target = rig.ctx;
        accentSpy.clear();
        // The placeholder shown before the first scene is the outgoing layer
        // for this frame, so the announcement waits for its fade.
        player.firstFrame();
        tryCompare(accentSpy, "count", 1, 2000);
        tryVerify(() => _loader(rig)._outgoing === null, 2000);
        // Nothing on top any more: announced at once.
        player.firstFrame();
        compare(accentSpy.count, 2);
        rig.destroy();
    }

    // A stand-in for a backend that winds down asynchronously (mpv): records
    // every prepareDestroy() call under its tag.
    property var prepared: []
    Component {
        id: asyncBackendComp
        Item {
            property string tag: ""
            property bool frameShown: true
            function prepareDestroy() { tc.prepared.push(tag); }
        }
    }
    function _asyncBackend(loader, tag, shown) {
        return asyncBackendComp.createObject(loader, { tag: tag, frameShown: shown });
    }

    function test_destroying_the_loader_prepares_both_backends() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        loader.item = _asyncBackend(loader, "item", true);
        loader._outgoing = _asyncBackend(loader, "outgoing", true);
        tc.prepared = [];
        rig.destroy();
        tryVerify(() => tc.prepared.length === 2, 2000, "teardown destroyed a backend without prepareDestroy");
        verify(tc.prepared.indexOf("item") >= 0 && tc.prepared.indexOf("outgoing") >= 0);
    }

    function test_cutting_a_running_fade_short_prepares_that_backend() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        loader._outgoing = _asyncBackend(loader, "fading", true);
        tc.prepared = [];
        loader.dropOutgoing();
        loader._outgoing = _asyncBackend(loader, "next", true);
        loader.dropOutgoing();
        verify(tc.prepared.indexOf("fading") >= 0, "interrupted fade destroyed its backend unprepared");
        rig.destroy();
    }

    function test_a_backend_that_never_drew_is_prepared_before_it_is_dropped() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        loader.item = _asyncBackend(loader, "undrawn", false);
        tc.prepared = [];
        _switchTo(rig, "222");
        tryVerify(() => tc.prepared.indexOf("undrawn") >= 0, 2000,
                  "undrawn backend destroyed without prepareDestroy");
        rig.destroy();
    }

    function test_replacing_an_outgoing_backend_prepares_it() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        loader._outgoing = _asyncBackend(loader, "stale", true);
        loader.item = _asyncBackend(loader, "shown", true);
        tc.prepared = [];
        _switchTo(rig, "222");
        tryVerify(() => tc.prepared.indexOf("stale") >= 0, 2000,
                  "replaced outgoing backend destroyed without prepareDestroy");
        rig.destroy();
    }

    function test_fade_end_prepares_the_outgoing_backend() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        loader._outgoing = _asyncBackend(loader, "done", true);
        tc.prepared = [];
        loader.dropOutgoing();
        tryVerify(() => tc.prepared.indexOf("done") >= 0, 2000);
        rig.destroy();
    }

    SignalSpy { id: loadedSpy; signalName: "loaded" }

    // A Ready component whose createObject() returns null (for instance, an
    // unset required property) must route through loadInfoShow() rather than
    // leaving backendLoader.item null and silently dropping the previous
    // wallpaper as if the load succeeded.
    function test_null_createObject_loads_infoShow_and_notifies() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();
        tryVerify(() => loader._outgoing === null, 2000);
        try {
            loadedSpy.target = loader;
            loadedSpy.clear();
            rig.notifier().lastEvent = "";
            ignoreWarning(/Required property requiredForTest was not initialized/);

            const badUrl = Qt.resolvedUrl("Helpers/RequiredPropBackend.qml");
            let caught = null;
            try {
                loader.load(badUrl, {});
            } catch (e) {
                caught = e;
            }
            compare(caught, null, "loader.load threw on null createObject: " + caught);
            verify(loader.item !== null,
                   "null createObject must swap in InfoShow instead of leaving loader.item null");
            compare(rig.background().nowBackend, "InfoShow",
                    "null createObject must mount the InfoShow fallback");
            verify(typeof loader.item.info === "string" && loader.item.info.length > 0,
                   "InfoShow fallback must carry a non-empty failure description");
            compare(rig.notifier().lastEvent, "wallpaperLoadFailed",
                    "null createObject must raise wallpaperLoadFailed");
            compare(loadedSpy.count, 1,
                    "loaded() should emit once for the InfoShow fallback, not for null");
            tryVerify(() => loader._outgoing === null, 2000,
                      "outgoing backend did not retire after InfoShow mounted");
        } finally {
            loadedSpy.target = null;
            rig.destroy();
        }
    }

    // In-place path change on the same workshop id writes backendLoader.item.source
    // in applySource(); if backendLoader.item is null, it must guard the write
    // instead of throwing a TypeError.
    function test_applySource_inPlacePathChange_guardsNullLoaderItem() {
        const rig = _mkRigWithScene("111");
        const loader = _loader(rig);
        const first = loader.item;
        _playerOf(first).firstFrame();
        try {
            failOnWarning(/TypeError/);
            loader.item = null;
            first.destroy();
            rig.background().source = "/tmp/fakelib/steamapps/workshop/content/431960/111/other.pkg+scene";
            let caught = null;
            try {
                rig.background().applySource();
            } catch (e) {
                caught = e;
            }
            compare(caught, null, "applySource threw with null backendLoader.item: " + caught);
        } finally {
            rig.destroy();
        }
    }
}
