// The user-facing pause (D-Bus / global shortcut, routed through
// PlaylistController) has to stop the renderer, not just playlist rotation:
// it is a term in main.qml's background.ok gate, alongside the window,
// power and lock conditions.
import QtQuick
import QtTest
import Helpers 1.0

TestCase {
    id: tc
    name: "Main_UserPause"
    when: windowShown
    width: 400; height: 300
    Component { id: rigComp; ScreenRig {} }

    function _findLockMonitor(rig) {
        return rig._find(rig.mainItem,
            o => typeof o.active !== "undefined"
              && typeof o.screenSaverActiveChanged !== "undefined");
    }

    // Stands in for the loaded backend so play/pause dispatch is observable.
    Component {
        id: fakeBackendComp
        QtObject {
            property int playCount:  0
            property int pauseCount: 0
            function play()  { playCount  += 1; }
            function pause() { pauseCount += 1; }
        }
    }

    function _rig() {
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0,0,1920,1080) });
        tryVerify(() => rig.background() !== null, 2000);
        tryVerify(() => rig.playlistController() !== null, 2000);
        return rig;
    }

    function test_pauseClosesRenderGate() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        compare(rig.background().ok, true, "gate should start open");
        ctrl.pause();
        tryVerify(() => rig.background().ok === false, 2000,
                  "user pause did not close the render gate");
        ctrl.resume();
        tryVerify(() => rig.background().ok === true, 2000,
                  "resume did not reopen the render gate");
        rig.destroy();
    }

    function test_togglePauseFlipsRenderGate() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        ctrl.togglePause();
        tryVerify(() => rig.background().ok === false, 2000,
                  "toggle into pause did not close the render gate");
        ctrl.togglePause();
        tryVerify(() => rig.background().ok === true, 2000,
                  "toggle out of pause did not reopen the render gate");
        rig.destroy();
    }

    // Resuming from a user pause must not start drawing while another pause
    // source (here the screen locker) still holds the gate shut.
    function test_resumeKeepsGateShutWhileLockActive() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        const lock = _findLockMonitor(rig);
        verify(lock !== null);
        ctrl.pause();
        lock.active = true;
        tryVerify(() => rig.background().ok === false, 2000);
        ctrl.resume();
        // Give any pending binding re-evaluation a chance to land before
        // asserting the gate stayed shut.
        wait(50);
        compare(rig.background().ok, false,
                "resume reopened the gate while the locker was still active");
        // Now the mirror case: user pause outlives the locker.
        ctrl.pause();
        lock.active = false;
        wait(50);
        compare(rig.background().ok, false,
                "gate reopened on unlock while the user pause still stood");
        ctrl.resume();
        tryVerify(() => rig.background().ok === true, 2000,
                  "gate did not reopen once both pause sources cleared");
        rig.destroy();
    }

    // The VT-switch / suspend monitor has to actually reach the renderer,
    // and coming back must re-consult the whole gate rather than blindly
    // resuming: a user pause outlives the switch.
    function test_vtSwitchPausesAndHonoursUserPause() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        const loader = rig._find(rig.mainItem, o => typeof o.loadInfoShow === "function");
        verify(loader !== null);
        const tty = rig._find(rig.mainItem, o => typeof o.ttySwitch !== "undefined");
        verify(tty !== null);
        const fake = fakeBackendComp.createObject(tc);
        loader.item = fake;

        tty.ttySwitch(true);
        compare(fake.pauseCount, 1, "leaving for another VT did not pause the renderer");
        tty.ttySwitch(false);
        compare(fake.playCount, 1, "switching back did not resume the renderer");

        ctrl.pause();
        const playsBefore = fake.playCount;
        tty.ttySwitch(true);
        tty.ttySwitch(false);
        compare(fake.playCount, playsBefore,
                "switching back resumed the renderer through a user pause");

        loader.item = null;
        fake.destroy();
        rig.destroy();
    }

    // A user pause still stops playlist rotation, and a later desktop-state
    // change must not silently resume it while the user pause stands.
    function test_userPauseHoldsPlaylistRotation() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        const mgr = ctrl.manager;
        const pausedAt = mgr.pauseTicksCount;
        ctrl.pause();
        verify(mgr.pauseTicksCount > pausedAt, "user pause did not stop rotation ticks");
        const resumedAt = mgr.resumeTicksCount;
        // Any desktop-side gate movement while user-paused must leave ticks stopped.
        ctrl.noRandomWhilePaused = true;
        ctrl.desktopOk = false;
        ctrl.desktopOk = true;
        compare(mgr.resumeTicksCount, resumedAt,
                "rotation restarted while the user pause was still in effect");
        rig.destroy();
    }

    function test_userPauseRestoresFromConfigOnStartup() {
        const rig = rigComp.createObject(tc, {
            screenGeometry: Qt.rect(0, 0, 1920, 1080),
            initialConfig:  { UserPaused: true },
        });
        tryVerify(() => rig.background() !== null, 2000);
        compare(rig.background().ok, false,
                "a wallpaper paused before a plasmashell restart came back running");
        compare(rig.notifier().lastEvent, "wallpaperStillPaused",
                "restoring a persisted pause did not notify the user");
        rig.destroy();
    }

    // A saved per-wallpaper mute_audio used to win over the shortcut / D-Bus
    // mute, which only wrote the global default.
    function test_muteOverrideBeatsPerWallpaperOption() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        rig.background().curOpt = { mute_audio: false };
        compare(rig.background().mute, false);
        ctrl.mute();
        compare(rig.background().mute, true,
                "mute did not beat the wallpaper's own mute_audio");
        ctrl.toggleMute();
        compare(rig.background().mute, false, "toggle did not invert the audible state");
        rig.destroy();
    }

    // A muted user must not get sound back when the playlist advances: the
    // wallpaper id changes and the new wallpaper's options are read.
    function test_muteOverrideSurvivesWallpaperChange() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        tryVerify(() => rig.fileHelper() !== null, 2000);
        rig.background().curOpt = { mute_audio: false };
        ctrl.mute();
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: false, volume: 50 };
        rig.setConfig({ WallpaperWorkShopId: "987654" });
        tryVerify(() => rig.background().curOpt.volume === 50, 2000,
                  "options were not re-read for the new wallpaper");
        compare(ctrl.muteOverride, true, "override was cleared by the wallpaper change");
        compare(rig.background().mute, true, "mute was lost when the options reloaded");
        rig.destroy();
    }

    // A per-wallpaper edit that leaves mute_audio alone (volume here) must
    // not retire the override.
    function test_otherPerWallpaperEditKeepsMuteOverride() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        tryVerify(() => rig.fileHelper() !== null, 2000);
        rig.background().curOpt = { mute_audio: false };
        ctrl.mute();
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: false, volume: 50 };
        rig.setConfig({ PerOptChanged: 1 });
        tryVerify(() => rig.background().curOpt.volume === 50, 2000);
        compare(ctrl.muteOverride, true);
        compare(rig.background().mute, true);
        rig.destroy();
    }

    // The global Mute Audio setting has no say over a wallpaper that saved its
    // own mute_audio, so ticking it must not drop the shortcut mute there.
    function test_globalMuteChangeKeepsOverrideWhenWallpaperSavedMute() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        rig.background().curOpt = { mute_audio: false };
        ctrl.mute();
        rig.setConfig({ MuteAudio: true });
        compare(ctrl.muteOverride, true, "override was cleared by an ineffective global edit");
        compare(rig.background().mute, true, "wallpaper became audible after global mute was ticked");
        rig.destroy();
    }

    // After a shortcut mute, flipping the global Mute Audio setting must be
    // audible again.
    function test_globalMuteChangeClearsOverride() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        ctrl.mute();
        compare(rig.background().mute, true);
        rig.setConfig({ MuteAudio: true });
        rig.setConfig({ MuteAudio: false });
        tryVerify(() => rig.background().mute === false, 2000,
                  "global mute change was ignored after a shortcut mute");
        rig.destroy();
    }

    // Same for the per-wallpaper mute switch.
    function test_perWallpaperMuteChangeClearsOverride() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        tryVerify(() => rig.fileHelper() !== null, 2000);
        rig.background().curOpt = { mute_audio: true };
        ctrl.unmute();
        compare(rig.background().mute, false);
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: false };
        rig.setConfig({ PerOptChanged: 1 });
        tryVerify(() => ctrl.muteOverride === null, 2000,
                  "per-wallpaper mute change did not retire the override");
        compare(rig.background().mute, false);
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: true };
        rig.setConfig({ PerOptChanged: 2 });
        tryVerify(() => rig.background().mute === true, 2000,
                  "per-wallpaper mute switch is dead after a shortcut mute");
        rig.destroy();
    }

    // Picking another wallpaper and editing its volume in one apply reloads
    // options with curOpt still belonging to the old wallpaper.  Its mute_audio
    // differing from the new one's is not a mute edit, so the override stays.
    function test_wallpaperChangeWithPerOptEditKeepsMuteOverride() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        tryVerify(() => rig.fileHelper() !== null, 2000);
        rig.background().curOpt = { mute_audio: false };
        ctrl.mute();
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: true, volume: 50 };
        rig.setConfig({ WallpaperWorkShopId: "987654", PerOptChanged: 1 });
        tryVerify(() => rig.background().curOpt.volume === 50, 2000);
        compare(ctrl.muteOverride, true,
                "a wallpaper change was mistaken for a mute edit");
        rig.destroy();
    }

    // readOptions records which wallpaper curOpt was read for.  Without that,
    // the first mute edit after a wallpaper switch would compare against the
    // previous wallpaper's id, be taken for a wallpaper change, and leave the
    // dialog's mute switch dead while an override is active.
    function test_muteEditAfterWallpaperSwitchClearsOverride() {
        const rig = _rig();
        const ctrl = rig.playlistController();
        tryVerify(() => rig.fileHelper() !== null, 2000);
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: false, volume: 50 };
        rig.setConfig({ WallpaperWorkShopId: "987654" });
        tryVerify(() => rig.background().curOpt.volume === 50, 2000,
                  "options were not re-read for the new wallpaper");
        ctrl.mute();
        rig.fileHelper()._wallpaperConfigReturns = { mute_audio: true, volume: 50 };
        rig.setConfig({ PerOptChanged: 1 });
        tryVerify(() => ctrl.muteOverride === null, 2000,
                  "mute edit on the new wallpaper was not recognised");
        rig.destroy();
    }
}
