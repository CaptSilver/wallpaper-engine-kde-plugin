#pragma once
#include <QByteArray>
#include <QList>
#include <QMap>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <functional>
#include <memory>
#include <optional>

class QTemporaryDir;

namespace wekde
{

// Collects a support-bundle .tar.gz containing journal tail, GPU info,
// plugin env, redacted cfg_*, and the renderer cache manifest.
// User-triggered from the AboutPage "Save diagnostic bundle..." button.
// Output path is $XDG_CACHE_HOME/wallpaper-scene-renderer/diag-
// <timestamp>.tar.gz; the QML side opens a FileDialog to confirm /
// relocate it.
//
// Redaction:
//   - Home path -> <HOME> in every bundle file, applied once when the bundle is
//     assembled, so a new collector cannot forget it.
//   - cfg_* fields with paths (SteamLibraryPath, WallpaperSource,
//     VideoFolderPath) -> <REDACTED>.
//   - Only WEKDE_/QT_/KDE_/XDG_/MESA_/AMD_VULKAN_/NVIDIA_/VK_ env vars
//     are captured.
class WekDiagnostics : public QObject {
    Q_OBJECT
public:
    explicit WekDiagnostics(QObject* parent = nullptr);
    ~WekDiagnostics() override;

    // Starts building a bundle and returns at once; the external tools
    // (journalctl, lspci, lsmod, vulkaninfo, tar) run one at a time as
    // child processes driven by the event loop, so the GUI thread this is
    // called from (plasmashell's, in production) never blocks on them. A tool
    // that overruns its timeout is killed and its section says so.
    // Exactly one of bundleReady / bundleFailed follows, always from the
    // event loop after this returns true; lastError() is populated before
    // bundleFailed. Returns false, emitting nothing, when a bundle is
    // already being built.
    Q_INVOKABLE bool startBundle();

    // Copies a bundle created by startBundle() to the destination the user
    // picked in the save-as dialog. Returns false with lastError()
    // populated; clears lastError() on success.
    Q_INVOKABLE bool exportBundle(const QString& srcPath, const QUrl& dest);

    Q_INVOKABLE QString lastError() const { return m_lastError; }

signals:
    void bundleReady(const QString& path);
    void bundleFailed(const QString& reason);

public:
    // Logs a pause-chain state change to the journal via qCInfo (unlike
    // QML's console.log/warn/error, which never reach journald in this
    // environment — see main.qml's pause-source wiring). One line per
    // source per transition: main.qml's onXChanged handlers only fire when
    // that source's own value actually changes, so this method does not
    // rate-limit on its own. `source` names which of the pause inputs
    // fired (windowModel, powerSource, screensaver, tty, userPause);
    // `playing` is that source's own resulting request, true for play,
    // false for pause.
    Q_INVOKABLE void logPauseTransition(const QString& source, bool playing);

    // Settings-page "Verbose logging" switch: turns the renderer's INFO log
    // lines on or off at runtime. The INFO gate is one flag per process but
    // each screen has its own instance, so the result is an OR across all
    // live instances' switches and the environment (WEKDE_LOG_INFO and
    // friends). An instance's vote is withdrawn when it is destroyed.
    Q_INVOKABLE void setVerboseLogging(bool enabled);

    // Test hooks — exposed for tst_wekdiagnostics; not part of the
    // production QML API.
    QString        collectPluginEnvForTest() { return collectPluginEnv(); }
    QString        collectRedactedCfgForTest() { return collectRedactedCfg(); }
    static QString gpuInfoForTest(const std::optional<QString>& lspciOut,
                                  const std::optional<QString>& lsmodOut) {
        return buildGpuInfo(lspciOut, lsmodOut);
    }
    QString        collectCacheManifestForTest() { return collectCacheManifest(); }
    QString        collectPipelineDiagForTest() { return collectPipelineDiag(); }
    static QString scrubHomePathsForTest(const QString& text, const QString& homePath) {
        return scrubHomePaths(text, homePath);
    }
    static bool writeStagingFileForTest(const QString& path, const QByteArray& bytes,
                                        QString* errorOut) {
        return writeStagingFile(path, bytes, errorOut);
    }

private:
    struct ProcResult {
        bool       ok       = false; // finished in time; false on timeout, crash or no such tool
        int        exitCode = -1;
        QByteArray out;
        QByteArray err;
    };
    struct Step {
        QString     key;
        QString     program;
        QStringList args;
        int         timeoutMs;
    };

    // Runs one child process and calls `done` from the event loop when it
    // finishes, fails to start, or overruns `timeoutMs`. An overrun is killed
    // and abandoned rather than waited on (a destroyed QProcess blocks up to
    // 30 s on a child that will not die); it is reaped whenever it does.
    void runStep(const QString& program, const QStringList& args, int timeoutMs,
                 std::function<void(const ProcResult&)> done);
    void runNextCollectStep();
    void finishCollect();
    void runTar();
    void failBundle(const QString& reason);
    // Assembles gpu-info.txt from lspci/lsmod output; nullopt = the tool
    // was unavailable or timed out.
    static QString buildGpuInfo(const std::optional<QString>& lspciOut,
                                const std::optional<QString>& lsmodOut);
    static QString toolText(const ProcResult& r, const QString& failure, int capBytes = -1);

    QString collectPluginEnv();
    QString collectRedactedCfg();
    QString collectCacheManifest();
    QString collectPluginVersion();
    QString collectPipelineDiag();
    // Replaces the user's home path with <HOME>. Every collector's output
    // goes through this on its way into the bundle.
    static QString scrubHomePaths(const QString& text, const QString& homePath);
    static bool writeStagingFile(const QString& path, const QByteArray& bytes, QString* errorOut);

    QString                        m_lastError;
    bool                           m_bundleRunning = false;
    QString                        m_outPath;
    QList<Step>                    m_steps;
    int                            m_stepIndex = 0;
    QMap<QString, ProcResult>      m_results;
    std::unique_ptr<QTemporaryDir> m_stagingDir;
    bool                           m_verboseVote = false;
};

} // namespace wekde
