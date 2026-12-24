#include "WekDiagnostics.hpp"
#include "CachePaths.hpp"
#include "Utils/Logging.h"
#include <KLocalizedString>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMap>
#include <QProcess>
#include <QTemporaryDir>
#include <QTimer>
#include <QLoggingCategory>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QStandardPaths>
#include <algorithm>
#include <cstdlib>

#ifndef WEK_VERSION
#    define WEK_VERSION "unknown"
#endif

namespace wekde
{

Q_LOGGING_CATEGORY(lcWekPause, "wekde.pause")

WekDiagnostics::WekDiagnostics(QObject* parent): QObject(parent) {}

void WekDiagnostics::logPauseTransition(const QString& source, bool playing) {
    qCInfo(lcWekPause) << source << (playing ? "play" : "pause");
}

namespace
{
// Live instances whose switch is on; GUI thread only.
int g_verboseVotes = 0;

void applyVerboseLogging() {
    const bool fromEnv = wallpaper::LogInfoEnabledFromEnv([](const char* name) -> const char* {
        return std::getenv(name);
    });
    wallpaper::SetLogInfoEnabled(g_verboseVotes > 0 || fromEnv);
}
} // namespace

WekDiagnostics::~WekDiagnostics() {
    if (m_verboseVote) {
        --g_verboseVotes;
        applyVerboseLogging();
    }
}

void WekDiagnostics::setVerboseLogging(bool enabled) {
    if (enabled != m_verboseVote) {
        m_verboseVote = enabled;
        g_verboseVotes += enabled ? 1 : -1;
    }
    applyVerboseLogging();
}

bool WekDiagnostics::startBundle() {
    if (m_bundleRunning) return false;
    QDir dir(cache_paths::diagnosticsDir());
    if (! dir.exists()) {
        if (! dir.mkpath(QStringLiteral("."))) {
            // Reported from the event loop so a caller sees the same
            // "true, then one signal" sequence on every path.
            m_bundleRunning   = true;
            const auto reason = i18nc("@info diagnostic error, %1=cache directory",
                                      "Failed to create cache dir: %1",
                                      dir.absolutePath());
            QMetaObject::invokeMethod(
                this,
                [this, reason] {
                    failBundle(reason);
                },
                Qt::QueuedConnection);
            return true;
        }
    }
    const auto ts = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd-HHmmss"));
    m_outPath     = QStringLiteral("%1/diag-%2.tar.gz").arg(dir.absolutePath(), ts);

    m_bundleRunning = true;
    m_stepIndex     = 0;
    m_results.clear();
    m_steps = {
        { QStringLiteral("journal"),
          QStringLiteral("journalctl"),
          { QStringLiteral("--user-unit"),
            QStringLiteral("plasma-plasmashell"),
            QStringLiteral("-n"),
            QStringLiteral("5000"),
            QStringLiteral("--no-pager") },
          3000 },
        { QStringLiteral("lspci"), QStringLiteral("lspci"), { QStringLiteral("-k") }, 1000 },
        { QStringLiteral("lsmod"), QStringLiteral("lsmod"), {}, 1000 },
        { QStringLiteral("vulkan"),
          QStringLiteral("vulkaninfo"),
          { QStringLiteral("--summary") },
          2000 },
    };
    runNextCollectStep();
    return true;
}

void WekDiagnostics::failBundle(const QString& reason) {
    m_lastError = reason;
    m_stagingDir.reset();
    m_bundleRunning = false;
    emit bundleFailed(reason);
}

void WekDiagnostics::runStep(const QString& program, const QStringList& args, int timeoutMs,
                             std::function<void(const ProcResult&)> done) {
    auto* proc  = new QProcess(this);
    auto* timer = new QTimer(proc);
    timer->setSingleShot(true);

    // finished, a failed start and the timeout can each fire; the first one
    // settles the step and the others are ignored.
    auto settled = std::make_shared<bool>(false);
    auto settle  = [proc, timer, settled, done](bool ok, bool abandon) {
        if (*settled) return;
        *settled = true;
        timer->stop();
        ProcResult r;
        r.ok = ok;
        if (ok) {
            r.exitCode = proc->exitCode();
            r.out      = proc->readAllStandardOutput();
            r.err      = proc->readAllStandardError();
        }
        if (abandon) {
            QObject::disconnect(proc, nullptr, nullptr, nullptr);
            QObject::connect(proc, &QProcess::finished, proc, &QObject::deleteLater);
            proc->kill();
        } else {
            proc->deleteLater();
        }
        done(r);
    };

    connect(proc, &QProcess::finished, this, [settle](int, QProcess::ExitStatus status) {
        settle(status == QProcess::NormalExit, false);
    });
    connect(proc, &QProcess::errorOccurred, this, [settle](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart) settle(false, false);
    });
    connect(timer, &QTimer::timeout, this, [settle] {
        settle(false, true);
    });

    proc->start(program, args);
    timer->start(timeoutMs);
}

void WekDiagnostics::runNextCollectStep() {
    if (m_stepIndex >= m_steps.size()) {
        finishCollect();
        return;
    }
    const Step step = m_steps.at(m_stepIndex++);
    runStep(step.program, step.args, step.timeoutMs, [this, key = step.key](const ProcResult& r) {
        m_results.insert(key, r);
        runNextCollectStep();
    });
}

QString WekDiagnostics::toolText(const ProcResult& r, const QString& failure, int capBytes) {
    if (! r.ok) return failure;
    const auto text = QString::fromUtf8(r.out);
    return capBytes >= 0 ? text.left(capBytes) : text;
}

void WekDiagnostics::finishCollect() {
    const auto asOpt = [this](const QString& key) -> std::optional<QString> {
        const auto& r = m_results.value(key);
        if (! r.ok) return std::nullopt;
        return QString::fromUtf8(r.out);
    };

    QMap<QString, QString> collected;
    collected[QStringLiteral("journal.txt")] =
        toolText(m_results.value(QStringLiteral("journal")),
                 QStringLiteral("journalctl timed out or unavailable."));
    collected[QStringLiteral("gpu-info.txt")] =
        buildGpuInfo(asOpt(QStringLiteral("lspci")), asOpt(QStringLiteral("lsmod")));
    collected[QStringLiteral("vulkan-info.txt")] =
        toolText(m_results.value(QStringLiteral("vulkan")),
                 QStringLiteral("vulkaninfo unavailable or timed out."),
                 20000); // 20KB cap
    collected[QStringLiteral("plugin-env.txt")]          = collectPluginEnv();
    collected[QStringLiteral("plugin-cfg-redacted.txt")] = collectRedactedCfg();
    collected[QStringLiteral("cache-manifest.txt")]      = collectCacheManifest();
    collected[QStringLiteral("plugin-version.txt")]      = collectPluginVersion();
    // Opt-in via WEKDE_PIPELINE_DIAG=1; otherwise the file is omitted.
    const auto pipelineDiag = collectPipelineDiag();
    if (! pipelineDiag.isEmpty()) {
        collected[QStringLiteral("pipeline-diag.txt")] = pipelineDiag;
    }
    m_results.clear();

    m_stagingDir = std::make_unique<QTemporaryDir>(
        QStandardPaths::writableLocation(QStandardPaths::TempLocation) +
        QStringLiteral("/wek-diag-XXXXXX"));
    if (! m_stagingDir->isValid()) {
        failBundle(i18nc("@info diagnostic error, %1=temp directory",
                         "Failed to create temp dir: %1",
                         m_stagingDir->errorString()));
        return;
    }

    // The one place every collector's output passes through. Journal lines,
    // cache listings and the "couldn't read X" strings all carry the home
    // path, so scrubbing per collector only ever covered whichever one
    // remembered to.
    const QString home = QDir::homePath();
    for (auto it = collected.cbegin(); it != collected.cend(); ++it) {
        const QString    path  = m_stagingDir->filePath(it.key());
        const QByteArray bytes = scrubHomePaths(it.value(), home).toUtf8();
        QString          writeErr;
        if (! writeStagingFile(path, bytes, &writeErr)) {
            failBundle(i18nc("@info diagnostic error, %1=staging file path, %2=reason",
                             "Failed to write staging file %1: %2",
                             path,
                             writeErr));
            return;
        }
    }
    runTar();
}

bool WekDiagnostics::writeStagingFile(const QString& path, const QByteArray& bytes,
                                      QString* errorOut) {
    QFile staging(path);
    if (! staging.open(QIODevice::WriteOnly)) {
        if (errorOut) *errorOut = staging.errorString();
        return false;
    }
    const qint64 written = staging.write(bytes);
    if (written != bytes.size() || ! staging.flush()) {
        if (errorOut) *errorOut = staging.errorString();
        return false;
    }
    return true;
}

void WekDiagnostics::runTar() {
    runStep(QStringLiteral("tar"),
            { QStringLiteral("-czf"),
              m_outPath,
              QStringLiteral("-C"),
              m_stagingDir->path(),
              QStringLiteral(".") },
            5000,
            [this](const ProcResult& r) {
                if (! r.ok || r.exitCode != 0) {
                    failBundle(i18nc("@info diagnostic error, %1=tar exit code, %2=stderr",
                                     "tar failed: exitCode=%1, stderr=%2",
                                     r.exitCode,
                                     r.ok ? QString::fromUtf8(r.err)
                                          : QStringLiteral("timed out or could not start")));
                    return;
                }
                m_stagingDir.reset();
                m_lastError.clear();
                m_bundleRunning = false;
                emit bundleReady(m_outPath);
            });
}

bool WekDiagnostics::exportBundle(const QString& srcPath, const QUrl& dest) {
    if (! dest.isLocalFile()) {
        m_lastError = i18nc("@info diagnostic error, %1=destination url",
                            "Destination is not a local file: %1",
                            dest.toString());
        return false;
    }
    const auto destPath = dest.toLocalFile();
    if (! QFile::exists(srcPath)) {
        m_lastError =
            i18nc("@info diagnostic error, %1=bundle path", "Bundle no longer exists: %1", srcPath);
        return false;
    }
    // The picker pre-fills the bundle's own filename, so the user routinely
    // answers "Replace" to the native overwrite prompt — and QFile::copy
    // refuses to clobber an existing file rather than overwriting it.
    if (QFile::exists(destPath) && ! QFile::remove(destPath)) {
        m_lastError = i18nc("@info diagnostic error, %1=destination path",
                            "Could not replace existing file: %1",
                            destPath);
        return false;
    }
    QFile src(srcPath);
    if (! src.copy(destPath)) {
        m_lastError = i18nc("@info diagnostic error, %1=destination path, %2=reason",
                            "Could not write %1: %2",
                            destPath,
                            src.errorString());
        return false;
    }
    m_lastError.clear();
    return true;
}

QString WekDiagnostics::buildGpuInfo(const std::optional<QString>& lspciOut,
                                     const std::optional<QString>& lsmodOut) {
    QStringList out;
    out << QStringLiteral("=== lspci -k (VGA/3D entries) ===");
    if (! lspciOut) {
        out << QStringLiteral("lspci unavailable or timed out.");
    } else {
        QRegularExpression vgaRe(QStringLiteral("^.*(VGA|3D|Display|DRM).*$"),
                                 QRegularExpression::MultilineOption);
        auto               m = vgaRe.globalMatch(*lspciOut);
        while (m.hasNext()) out << m.next().captured(0);
    }

    out << QString() << QStringLiteral("=== lsmod (GPU modules) ===");
    if (! lsmodOut) {
        out << QStringLiteral("lsmod unavailable or timed out.");
    } else {
        QRegularExpression modRe(QStringLiteral("^(nvidia|nouveau|amdgpu|radeon|i915|xe)\\b.*$"),
                                 QRegularExpression::MultilineOption);
        auto               m = modRe.globalMatch(*lsmodOut);
        while (m.hasNext()) out << m.next().captured(0);
    }
    return out.join('\n');
}

QString WekDiagnostics::collectPluginEnv() {
    const QStringList prefixes = {
        QStringLiteral("WEKDE_"),  QStringLiteral("QT_"),   QStringLiteral("KDE_"),
        QStringLiteral("XDG_"),    QStringLiteral("MESA_"), QStringLiteral("AMD_VULKAN_"),
        QStringLiteral("NVIDIA_"), QStringLiteral("VK_"),
    };
    auto        env = QProcessEnvironment::systemEnvironment();
    QStringList wanted;
    for (const auto& key : env.keys()) {
        for (const auto& pfx : prefixes) {
            if (key.startsWith(pfx)) {
                wanted << QStringLiteral("%1=%2").arg(key, env.value(key));
                break;
            }
        }
    }
    wanted.sort();
    return wanted.join('\n');
}

QString WekDiagnostics::collectRedactedCfg() {
    const auto cfgPath = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) +
                         QStringLiteral("/plasma-org.kde.plasma.desktop-appletsrc");
    QFile      f(cfgPath);
    if (! f.open(QIODevice::ReadOnly)) {
        return QStringLiteral("Plasma config not readable at %1").arg(cfgPath);
    }
    const auto        contents = QString::fromUtf8(f.readAll());
    const QStringList lines    = contents.split('\n');

    QStringList       wanted;
    bool              inBlock    = false;
    const QStringList redactKeys = {
        QStringLiteral("SteamLibraryPath"),
        QStringLiteral("WallpaperSource"),
        QStringLiteral("VideoFolderPath"),
    };
    for (const auto& line : lines) {
        if (line.contains(QStringLiteral("captsilver.wallpaperEngineKde]"))) {
            inBlock = true;
            wanted << line;
            continue;
        }
        if (line.startsWith('[') && inBlock) inBlock = false;
        if (! inBlock) continue;

        auto redacted = line;
        for (const auto& key : redactKeys) {
            QRegularExpression re(QStringLiteral("^(%1=).*").arg(key));
            redacted.replace(re, QStringLiteral("\\1<REDACTED>"));
        }
        wanted << redacted;
    }
    return wanted.join('\n');
}

QString WekDiagnostics::collectCacheManifest() {
    const auto cacheRoot = cache_paths::rendererCacheDir();
    QDir       d(cacheRoot);
    if (! d.exists()) return QStringLiteral("No renderer cache directory at %1").arg(cacheRoot);

    QStringList lines;
    const auto  entries = d.entryInfoList(QDir::Files | QDir::NoDotAndDotDot, QDir::Name);
    for (const auto& fi : entries) {
        lines << QStringLiteral("%1\t%2 bytes\t%3")
                     .arg(fi.fileName())
                     .arg(fi.size())
                     .arg(fi.lastModified().toString(Qt::ISODate));
    }
    return lines.join('\n');
}

QString WekDiagnostics::collectPluginVersion() {
    return QStringLiteral("plugin: %1\n").arg(QStringLiteral(WEK_VERSION));
    // Submodule HEAD: deferred — would require a configure_file generated
    // header with the submodule SHA baked in.
}

QString WekDiagnostics::collectPipelineDiag() {
    // Opt-in via WEKDE_PIPELINE_DIAG=1.  Picks up the renderer's last
    // pipeline diagnostic dump if the user reproduced the issue with the
    // env var set; otherwise omitted from the bundle.
    if (qEnvironmentVariable("WEKDE_PIPELINE_DIAG").trimmed() != QLatin1String("1")) return {};
    const auto cacheRoot = cache_paths::pipelineCacheDir() + QStringLiteral("/pipeline-diag.txt");
    QFile      f(cacheRoot);
    if (! f.open(QIODevice::ReadOnly))
        return QStringLiteral("WEKDE_PIPELINE_DIAG=1 set but no pipeline-diag.txt at %1")
            .arg(cacheRoot);
    return QString::fromUtf8(f.readAll()).left(200000); // 200KB cap
}

QString WekDiagnostics::scrubHomePaths(const QString& text, const QString& homePath) {
    const QString home = QDir::cleanPath(homePath);
    if (home.isEmpty() || home == QLatin1String("/")) return text;

    QStringList spellings;
    const auto  add = [&spellings](const QString& p) {
        if (p.isEmpty() || p == QLatin1String("/")) return;
        if (! spellings.contains(p)) spellings << p;
    };
    add(home);
    // A symlinked home is written down under whichever prefix the process
    // doing the logging held. ostree systems are the common case: the real
    // home is /var/home/<user> and /home is a symlink to it, so $HOME and the
    // paths in the journal routinely disagree about which one they say.
    add(QFileInfo(home).canonicalFilePath());
    const QString kHome    = QStringLiteral("/home/");
    const QString kVarHome = QStringLiteral("/var/home/");
    for (const QString& p : QStringList(spellings)) {
        if (p.startsWith(kVarHome))
            add(kHome + p.mid(kVarHome.size()));
        else if (p.startsWith(kHome))
            add(kVarHome + p.mid(kHome.size()));
    }
    // Longest first: /home/u is a substring of /var/home/u, so replacing the
    // short spelling first leaves "/var<HOME>" behind.
    std::sort(spellings.begin(), spellings.end(), [](const QString& a, const QString& b) {
        return a.size() > b.size();
    });

    QString out = text;
    for (const QString& p : spellings) out.replace(p, QStringLiteral("<HOME>"));
    return out;
}

} // namespace wekde
