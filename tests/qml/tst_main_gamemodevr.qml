import QtQuick
import QtTest
import Helpers 1.0

TestCase {
    id: tc
    name: "Main_GameModeVr"
    when: windowShown
    width: 400; height: 300
    Component { id: rigComp; ScreenRig {} }

    function _findGameModeVrMonitor(rig) {
        return rig._find(rig.mainItem,
            o => typeof o.gameModeActive !== "undefined"
              && typeof o.vrActive !== "undefined"
              && typeof o.active !== "undefined");
    }

    function _lastPauseLogFor(diag, source) {
        const log = diag.pauseTransitionLog;
        for (let i = log.length - 1; i >= 0; i--)
            if (log[i].source === source) return log[i];
        return null;
    }

    function test_monitorEnabled_tracksPauseOnGameModeOrVrConfig() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0, 0, 1920, 1080) });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const mon = _findGameModeVrMonitor(rig);
            verify(mon !== null, "main.qml must instantiate GameModeVrMonitor");
            compare(mon.enabled, true,
                    "PauseOnGameModeOrVr defaults to true, so monitor.enabled must start true");

            rig.setConfig({ PauseOnGameModeOrVr: false });
            tryCompare(mon, "enabled", false, 2000);

            rig.setConfig({ PauseOnGameModeOrVr: true });
            tryCompare(mon, "enabled", true, 2000);
        } finally {
            rig.destroy();
        }
    }

    function test_gameModeActive_pausesResumesAndLogsTransition() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0, 0, 1920, 1080) });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const mon = _findGameModeVrMonitor(rig);
            const diag = rig.diagnostics();
            verify(mon !== null, "main.qml must instantiate GameModeVrMonitor");
            verify(diag !== null);
            compare(rig.background().ok, true);

            mon.gameModeActive = true;
            tryVerify(() => rig.background().ok === false, 2000,
                      "background.ok did not drop when GameMode activated");
            const pauseEntry = _lastPauseLogFor(diag, "gameModeVr");
            verify(pauseEntry !== null, "expected gameModeVr pause log entry");
            compare(pauseEntry.playing, false);

            mon.gameModeActive = false;
            tryVerify(() => rig.background().ok === true, 2000,
                      "background.ok did not recover when GameMode ended");
            const playEntry = _lastPauseLogFor(diag, "gameModeVr");
            verify(playEntry !== null);
            compare(playEntry.playing, true);
        } finally {
            rig.destroy();
        }
    }

    function test_vrActive_pausesAndResumesViaBackgroundOk() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0, 0, 1920, 1080) });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const mon = _findGameModeVrMonitor(rig);
            verify(mon !== null);
            compare(rig.background().ok, true);

            mon.vrActive = true;
            tryVerify(() => rig.background().ok === false, 2000,
                      "background.ok did not drop when VR activated");

            mon.vrActive = false;
            tryVerify(() => rig.background().ok === true, 2000,
                      "background.ok did not recover when VR ended");
        } finally {
            rig.destroy();
        }
    }

    function test_gameModeAndVrOverlap_staysPausedUntilBothClear() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0, 0, 1920, 1080) });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const mon = _findGameModeVrMonitor(rig);
            verify(mon !== null);

            mon.gameModeActive = true;
            tryVerify(() => rig.background().ok === false, 2000);
            mon.vrActive = true;
            compare(rig.background().ok, false);

            mon.gameModeActive = false;
            wait(50);
            compare(rig.background().ok, false,
                    "background.ok must remain false while VR is still active");

            mon.vrActive = false;
            tryVerify(() => rig.background().ok === true, 2000,
                      "background.ok must recover once both GameMode and VR clear");
        } finally {
            rig.destroy();
        }
    }

    function test_disabledConfig_leavesBackgroundOkTrue() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, {
            screenGeometry: Qt.rect(0, 0, 1920, 1080),
            initialConfig: { PauseOnGameModeOrVr: false },
        });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const mon = _findGameModeVrMonitor(rig);
            verify(mon !== null);
            compare(mon.enabled, false);
            compare(rig.background().ok, true);

            mon.active = true;
            wait(50);
            compare(rig.background().ok, true,
                    "PauseOnGameModeOrVr=false must not pause background.ok even if monitor reports active");
        } finally {
            rig.destroy();
        }
    }
}
