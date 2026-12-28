import QtQuick
import QtTest
import Helpers 1.0
import "../../plugin/contents/ui" as Plugin

TestCase {
    id: tc
    name: "Main_LockMonitor"
    when: windowShown
    width: 400; height: 300
    Component { id: rigComp; ScreenRig {} }

    function _findLockMonitor(rig) {
        return rig._find(rig.mainItem,
            o => typeof o.active !== "undefined"
              && typeof o.screenSaverActiveChanged !== "undefined");
    }

    function test_lockMonitorActive_pausesViaBackgroundOk() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, { screenGeometry: Qt.rect(0,0,1920,1080) });
        tryVerify(() => rig.background() !== null, 2000);
        const lock = _findLockMonitor(rig);
        verify(lock !== null);
        // Initially: lock inactive -> background.ok = true (no other pause sources).
        compare(rig.background().ok, true);
        // Activate the lock -> background.ok flips false (gated by `!lockMonitor.active`).
        lock.active = true;
        tryVerify(() => rig.background().ok === false, 2000,
                  "background.ok did not drop on lock");
        // Deactivate -> background.ok recovers.
        lock.active = false;
        tryVerify(() => rig.background().ok === true, 2000,
                  "background.ok did not recover on unlock");
        rig.destroy();
    }

    function test_lockMonitorActive_keepRunningPolicyLeavesOkTrue() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, {
            screenGeometry: Qt.rect(0, 0, 1920, 1080),
            initialConfig: { ScreenSaverPolicy: 0 },
        });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const lock = _findLockMonitor(rig);
            verify(lock !== null);
            compare(rig.background().ok, true);
            lock.active = true;
            wait(50);
            compare(rig.background().ok, true,
                    "ScreenSaverPolicy=0 (Keep running) must not pause on lock");
        } finally {
            rig.destroy();
        }
    }

    // Legacy configs saved with the removed policy value 2 (or an invalid -1)
    // must fall back to Pause rather than silently acting like Keep running.
    function test_lockMonitorActive_legacyPolicy2FallsBackToPause() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, {
            screenGeometry: Qt.rect(0, 0, 1920, 1080),
            initialConfig: { ScreenSaverPolicy: 2 },
        });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const lock = _findLockMonitor(rig);
            verify(lock !== null);
            compare(rig.background().ok, true);
            lock.active = true;
            tryVerify(() => rig.background().ok === false, 2000,
                      "stored ScreenSaverPolicy=2 must pause on lock, not keep running");
            lock.active = false;
            tryVerify(() => rig.background().ok === true, 2000,
                      "background.ok did not recover on unlock");
        } finally {
            rig.destroy();
        }
    }

    function test_lockMonitorActive_invalidNegativePolicyFallsBackToPause() {
        failOnWarning(/wallpaper is not defined/);
        failOnWarning(/Unable to assign \[undefined\]/);
        const rig = rigComp.createObject(tc, {
            screenGeometry: Qt.rect(0, 0, 1920, 1080),
            initialConfig: { ScreenSaverPolicy: -1 },
        });
        try {
            tryVerify(() => rig.background() !== null, 2000);
            const lock = _findLockMonitor(rig);
            verify(lock !== null);
            lock.active = true;
            tryVerify(() => rig.background().ok === false, 2000,
                      "invalid ScreenSaverPolicy=-1 must pause on lock");
        } finally {
            rig.destroy();
        }
    }
}
