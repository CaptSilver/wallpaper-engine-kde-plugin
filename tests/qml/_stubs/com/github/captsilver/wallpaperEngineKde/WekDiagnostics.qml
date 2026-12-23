// Stub of the C++ WekDiagnostics class for QML test harnesses.
//
// Production: startBundle() collects journal / GPU / Vulkan / redacted cfg /
// cache manifest into a .tar.gz under $XDG_CACHE_HOME in the background and
// later emits bundleReady(path) or bundleFailed(reason); exportBundle()
// then copies that archive to the destination the user picks in the
// save-as dialog. Tests don't have journalctl / vulkaninfo / a real
// cache dir, so the stub settles at once with a deterministic fake
// path (or failure) and records the export call instead of touching the filesystem.
//
// lastError() is a function here because it is a Q_INVOKABLE in
// production — a plain property would let a caller's `lastError()` pass
// against the stub and throw against the real class.
import QtQuick

QtObject {
    property string nextBundlePath: "/tmp/wekde-stub-diag.tar.gz"
    property int    startBundleCallCount: 0

    // true: startBundle() settles at once. false: it stays pending until the
    // test calls settle(), so the busy state of the UI can be observed.
    property bool   settleImmediately: true
    property bool   bundlePending: false

    signal bundleReady(string path)
    signal bundleFailed(string reason)

    // Failure injection: set nextBundlePath to "" for a create failure or
    // exportSucceeds to false for a copy failure; nextLastError is what
    // lastError() then reports.
    property string nextLastError: ""
    property bool   exportSucceeds: true

    property int    exportBundleCallCount: 0
    property string lastExportSrc: ""
    property string lastExportDest: ""

    // Records every logPauseTransition() call so a test can assert which
    // pause source fired and what it decided, without a real journal.
    property var pauseTransitionLog: []

    // Records every setVerboseLogging() call (the real one flips the
    // renderer's INFO log gate) so a test can assert what main.qml passed.
    property var verboseLoggingLog: []

    function setVerboseLogging(enabled) {
        verboseLoggingLog.push(!!enabled);
    }

    function lastError() {
        return nextLastError;
    }

    function logPauseTransition(source, playing) {
        pauseTransitionLog.push({ source: String(source), playing: !!playing });
    }

    function startBundle() {
        ++startBundleCallCount;
        if (bundlePending)
            return false;
        bundlePending = true;
        if (settleImmediately)
            settle();
        return true;
    }

    // Finishes a pending startBundle() with the outcome nextBundlePath selects.
    function settle() {
        if (!bundlePending)
            return;
        bundlePending = false;
        if (nextBundlePath === "")
            bundleFailed(nextLastError);
        else
            bundleReady(nextBundlePath);
    }

    function exportBundle(srcPath, dest) {
        ++exportBundleCallCount;
        lastExportSrc = String(srcPath);
        lastExportDest = String(dest);
        return exportSucceeds;
    }
}
