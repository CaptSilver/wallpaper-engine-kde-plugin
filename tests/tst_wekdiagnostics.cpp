#include <QtTest>
#include <KLocalizedString>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QSignalSpy>
#include <QElapsedTimer>
#include <QTimer>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUrl>
#include <unistd.h>
#include "../src/WekDiagnostics.hpp"
#include "Utils/Logging.h"
#include "TestGettextLocale.h"
#include "TestSandbox.h"

using namespace wekde;

class TestWekDiagnostics : public QObject {
    Q_OBJECT

private:
    // Builds a bundle through the async API and waits for it to settle.
    // Returns the path, or empty on failure (lastError() says why).
    static QString buildBundle(WekDiagnostics& diag, int timeoutMs = 30000) {
        QSignalSpy ready(&diag, &WekDiagnostics::bundleReady);
        QSignalSpy failed(&diag, &WekDiagnostics::bundleFailed);
        if (! diag.startBundle()) return {};
        (void)QTest::qWaitFor(
            [&] {
                return ! ready.isEmpty() || ! failed.isEmpty();
            },
            timeoutMs);
        return ready.isEmpty() ? QString() : ready.first().first().toString();
    }

    // Writes an executable /bin/sh stub named `name` into `dir`.
    static bool writeFakeTool(const QString& dir, const QString& name, const QByteArray& body) {
        QFile script(dir + '/' + name);
        if (! script.open(QIODevice::WriteOnly)) return false;
        script.write("#!/bin/sh\n" + body);
        script.close();
        return script.setPermissions(script.permissions() | QFile::ExeOwner | QFile::ExeUser);
    }

    // Extracts one file from a bundle; empty string if it cannot be read.
    static QString bundleFile(const QString& bundlePath, const QString& name) {
        QTemporaryDir out;
        if (! out.isValid()) return {};
        QProcess tar;
        tar.start(QStringLiteral("tar"),
                  { QStringLiteral("-xzf"), bundlePath, QStringLiteral("-C"), out.path() });
        if (! tar.waitForFinished(5000)) return {};
        QFile f(out.filePath(name));
        if (! f.open(QIODevice::ReadOnly)) return {};
        return QString::fromUtf8(f.readAll());
    }

    // Reports which line leaked, so a failure names the collector's output
    // instead of just the file.
    static QString firstLineContaining(const QString& text, const QString& needle) {
        const auto lines = text.split('\n');
        for (const auto& line : lines) {
            if (line.contains(needle)) return line.trimmed();
        }
        return QStringLiteral("(not found)");
    }

private slots:
    void initTestCase() {
        // Per-process HOME isolation for parallel Mull invocations.
        wek::test_sandbox::enableIsolated();
    }

    void testBundleContainsExpectedFiles() {
        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));
        QVERIFY(QFile::exists(bundlePath));

        // Crack the tar.gz; verify expected files inside.
        QProcess tar;
        tar.start(QStringLiteral("tar"), { QStringLiteral("-tzf"), bundlePath });
        QVERIFY(tar.waitForFinished(2000));
        const auto contents =
            QString::fromUtf8(tar.readAllStandardOutput()).split('\n', Qt::SkipEmptyParts);

        const QStringList expected = {
            QStringLiteral("./journal.txt"),
            QStringLiteral("./gpu-info.txt"),
            QStringLiteral("./vulkan-info.txt"),
            QStringLiteral("./plugin-env.txt"),
            QStringLiteral("./plugin-cfg-redacted.txt"),
            QStringLiteral("./cache-manifest.txt"),
            QStringLiteral("./plugin-version.txt"),
        };
        for (const auto& f : expected) {
            QVERIFY2(contents.contains(f), qPrintable(QStringLiteral("bundle missing: ") + f));
        }

        QFile::remove(bundlePath);
    }

    // The env dump captures the whitelisted prefixes and nothing else. Its
    // values go in raw — the home path is taken out once on the way into the
    // bundle, which testBundleRedactsHomePathInEveryMember covers.
    void testEnvDumpCapturesOnlyWhitelistedVars() {
        qputenv("WEKDE_TEST_PATH", QFile::encodeName(QDir::homePath() + QStringLiteral("/secret")));
        qputenv("WEKTEST_UNRELATED", "nosy");
        WekDiagnostics diag;
        const auto     envDump = diag.collectPluginEnvForTest();
        qunsetenv("WEKDE_TEST_PATH");
        qunsetenv("WEKTEST_UNRELATED");
        QVERIFY2(envDump.contains(QStringLiteral("WEKDE_TEST_PATH=")), qPrintable(envDump));
        QVERIFY2(! envDump.contains(QStringLiteral("WEKTEST_UNRELATED")),
                 "captured an env var outside the whitelisted prefixes");
    }

    // The About page tells the user their home path is redacted before the
    // archive is written, so every member has to be clean — not just the
    // environment dump. Plant the home path in three different collector
    // sources and read the whole archive back out.
    void testBundleRedactsHomePathInEveryMember() {
        const auto home = QDir::homePath();
        QVERIFY(! home.isEmpty());

        qputenv("WEKDE_TEST_PATH", QFile::encodeName(home + QStringLiteral("/secret")));

        // A cfg key outside the redact-by-name list: the key-name pass leaves
        // its value alone, so the home path in it survives to the bundle.
        const auto cfgPath =
            QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) +
            QStringLiteral("/plasma-org.kde.plasma.desktop-appletsrc");
        QDir().mkpath(QFileInfo(cfgPath).absolutePath());
        {
            QFile f(cfgPath);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(QStringLiteral("[Containments][1][Wallpaper]"
                                   "[com.github.captsilver.wallpaperEngineKde]\n"
                                   "WallpaperFilePath=%1/ws/scene.pkg\n")
                        .arg(home)
                        .toUtf8());
        }

        // The renderer's pipeline dump goes in verbatim.
        const auto pipelineDir =
            QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) +
            QStringLiteral("/wallpaper-scene-renderer");
        QVERIFY(QDir().mkpath(pipelineDir));
        {
            QFile f(pipelineDir + QStringLiteral("/pipeline-diag.txt"));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(QStringLiteral("last scene: %1/ws/scene.pkg\n").arg(home).toUtf8());
        }
        qputenv("WEKDE_PIPELINE_DIAG", "1");

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        qunsetenv("WEKDE_PIPELINE_DIAG");
        qunsetenv("WEKDE_TEST_PATH");
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));

        QTemporaryDir extracted;
        QVERIFY(extracted.isValid());
        QProcess tar;
        tar.start(QStringLiteral("tar"),
                  { QStringLiteral("-xzf"), bundlePath, QStringLiteral("-C"), extracted.path() });
        QVERIFY(tar.waitForFinished(5000));
        QCOMPARE(tar.exitCode(), 0);

        const auto members =
            QDir(extracted.path()).entryInfoList(QDir::Files | QDir::NoDotAndDotDot, QDir::Name);
        QVERIFY(! members.isEmpty());
        QStringList leaks;
        for (const auto& fi : members) {
            QFile f(fi.absoluteFilePath());
            QVERIFY(f.open(QIODevice::ReadOnly));
            const auto text = QString::fromUtf8(f.readAll());
            if (text.contains(home)) {
                leaks << QStringLiteral("%1: %2").arg(fi.fileName(),
                                                      firstLineContaining(text, home));
            }
        }
        QVERIFY2(
            leaks.isEmpty(),
            qPrintable(QStringLiteral("bundle members ship the home path:\n") + leaks.join('\n')));

        QFile envDump(extracted.filePath(QStringLiteral("plugin-env.txt")));
        QVERIFY(envDump.open(QIODevice::ReadOnly));
        QVERIFY(QString::fromUtf8(envDump.readAll())
                    .contains(QStringLiteral("WEKDE_TEST_PATH=<HOME>/secret")));

        QFile::remove(bundlePath);
    }

    // /home is a symlink to /var/home on ostree systems, so the same
    // directory is spelled two ways: $HOME carries one prefix while paths
    // logged by other processes carry the other. Both have to redact,
    // whichever way round $HOME happens to be.
    void testScrubRedactsBothOstreeHomeSpellings() {
        const auto line     = QStringLiteral("baseUrl=file://%1/.local/share/Steam/scene.pkg");
        const auto plain    = QStringLiteral("/home/alice");
        const auto varHome  = QStringLiteral("/var/home/alice");
        const auto expected = QStringLiteral("baseUrl=file://<HOME>/.local/share/Steam/scene.pkg");

        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(line.arg(plain), plain), expected);
        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(line.arg(varHome), plain), expected);
        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(line.arg(plain), varHome), expected);
        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(line.arg(varHome), varHome), expected);
    }

    // An empty or root home must not redact every path in the bundle.
    void testScrubIgnoresEmptyAndRootHome() {
        const auto text = QStringLiteral("/usr/share/wallpapers/scene.pkg");
        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(text, QString()), text);
        QCOMPARE(WekDiagnostics::scrubHomePathsForTest(text, QStringLiteral("/")), text);
    }

    void testRedactsCfgPathFields() {
        // Write a fixture KConfig with cfg paths in the captsilver block.
        const auto cfgPath =
            QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) +
            QStringLiteral("/plasma-org.kde.plasma.desktop-appletsrc");
        QDir().mkpath(QFileInfo(cfgPath).absolutePath());
        {
            QFile f(cfgPath);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(R"([Containments][1][Wallpaper][com.github.captsilver.wallpaperEngineKde]
SteamLibraryPath=/home/user/Steam
WallpaperSource=file:///home/user/.steam/foo
VideoFolderPath=/home/user/Videos
WallpaperWorkShopId=1234567
)");
        }

        WekDiagnostics diag;
        const auto     cfgDump = diag.collectRedactedCfgForTest();
        QVERIFY2(cfgDump.contains(QStringLiteral("SteamLibraryPath=<REDACTED>")),
                 qPrintable("missing SteamLibraryPath redaction:\n" + cfgDump));
        QVERIFY(cfgDump.contains(QStringLiteral("WallpaperSource=<REDACTED>")));
        QVERIFY(cfgDump.contains(QStringLiteral("VideoFolderPath=<REDACTED>")));
        // Non-redacted keys should still be present (only the path keys
        // are scrubbed; non-path keys are kept verbatim for debugging).
        QVERIFY(cfgDump.contains(QStringLiteral("WallpaperWorkShopId=1234567")));
        // The raw paths should NOT leak.
        QVERIFY2(! cfgDump.contains(QStringLiteral("/home/user/Steam")), "Steam path leaked");
    }

    void testSaveBundleReportsCacheDirCreateFailure() {
        // GenericCacheLocation resolves to $HOME/.qttest/cache under
        // setTestModeEnabled(true) (see wek::test_sandbox::enableIsolated()) --
        // XDG_CACHE_HOME is not consulted in test mode, so the collision has
        // to land on that exact path, not on XDG_CACHE_HOME.
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());
        const auto qttestDir = isolatedHome.path() + QStringLiteral("/.qttest");
        QVERIFY(QDir().mkpath(qttestDir));
        {
            QFile blocker(qttestDir + QStringLiteral("/cache"));
            QVERIFY(blocker.open(QIODevice::WriteOnly));
            blocker.write("not a directory");
        }

        const auto savedHome = qgetenv("HOME");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);

        qputenv("HOME", savedHome);

        QVERIFY2(bundlePath.isEmpty(), "the bundle must fail when its cache dir cannot be created");
        QVERIFY2(! diag.lastError().isEmpty(), "a failed bundle must leave a reason behind");
        QVERIFY2(diag.lastError().contains(QStringLiteral("cache dir")),
                 qPrintable(diag.lastError()));
    }

    void testLastErrorRoutesThroughTranslationDomain() {
        // Proves the i18nc() call inside WekDiagnostics.cpp actually resolves
        // through TRANSLATION_DOMAIN to a real catalog, not just that it
        // compiles -- same shape as tst_wekshortcuts.cpp's
        // wrappedLabels_respectTranslationDomain. "xx" only exists for this
        // fixture; no real system ships an "xx" catalog to collide with it.
        const QString moPath = QStringLiteral(
            WEK_DIAG_TEST_I18N_LOCALE_DIR
            "/xx/LC_MESSAGES/plasma_wallpaper_com.github.captsilver.wallpaperEngineKde.mo");
        QVERIFY2(QFileInfo::exists(moPath),
                 qPrintable(QStringLiteral("fixture .mo missing at ") + moPath +
                            QStringLiteral(" -- msgfmt build step failed")));

        wek::test_i18n::ScopedGettextLocale gettextLocale;
        QVERIFY2(gettextLocale.ok(),
                 qPrintable(QStringLiteral("no real locale available for LC_MESSAGES (tried \"") +
                            QString::fromLocal8Bit(gettextLocale.appliedLocale()) +
                            QStringLiteral("\") -- gettext refuses to translate anything while "
                                           "LC_MESSAGES is the C locale, so this test can't tell "
                                           "a real regression from a locale-less environment")));

        KLocalizedString::addDomainLocaleDir(
            QByteArrayLiteral("plasma_wallpaper_com.github.captsilver.wallpaperEngineKde"),
            QStringLiteral(WEK_DIAG_TEST_I18N_LOCALE_DIR));
        KLocalizedString::setLanguages({ QStringLiteral("xx") });

        // Same forced-failure setup as testSaveBundleReportsCacheDirCreateFailure:
        // a regular file sitting where the cache dir needs to be created
        // blocks mkpath(), driving m_lastError's "Failed to create cache
        // dir: %1" path.
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());
        const auto qttestDir = isolatedHome.path() + QStringLiteral("/.qttest");
        QVERIFY(QDir().mkpath(qttestDir));
        {
            QFile blocker(qttestDir + QStringLiteral("/cache"));
            QVERIFY(blocker.open(QIODevice::WriteOnly));
            blocker.write("not a directory");
        }

        const auto savedHome = qgetenv("HOME");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);

        qputenv("HOME", savedHome);
        KLocalizedString::clearLanguages();

        QVERIFY2(bundlePath.isEmpty(), "the bundle must fail when its cache dir cannot be created");
        QVERIFY2(diag.lastError().contains(QStringLiteral("MARKER-TRANSLATED-CACHEDIR")),
                 qPrintable(diag.lastError()));
    }

    void testSaveBundleReportsTarFailure() {
        // Every fallible QVERIFY here has to run before HOME/PATH are
        // mutated -- QVERIFY expands to a bare `return;` on failure
        // (QTEST_THROW_ON_FAIL isn't defined anywhere under tests/), which
        // would otherwise leave HOME/PATH pointed at a temp dir that's about
        // to be destroyed for every later test in this binary run.
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        {
            QFile script(fakeBin.filePath(QStringLiteral("tar")));
            QVERIFY(script.open(QIODevice::WriteOnly));
            script.write("#!/bin/sh\necho fake tar failure >&2\nexit 1\n");
            QVERIFY2(script.setPermissions(script.permissions() | QFile::ExeOwner | QFile::ExeUser),
                     "the fake tar stub must be executable for PATH lookup to find it");
        }

        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit() + ':' + savedPath);

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);

        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);

        QVERIFY2(bundlePath.isEmpty(), "the bundle must fail when tar fails");
        QVERIFY2(diag.lastError().contains(QStringLiteral("tar failed")),
                 qPrintable(diag.lastError()));
    }

    // The manifest used to walk QStandardPaths::CacheLocation +
    // "/wallpaper-scene-renderer" — which is where the bundle code wrote its
    // tarballs, and is not where either renderer cache lives. Every shipped
    // bug report's "cache manifest" therefore described the previous bug
    // report. Two properties: it must see the real scene cache, and it must
    // never see the bundle directory.
    void testCacheManifestListsRendererCacheNotBundleDir() {
        const auto generic = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation);
        QVERIFY(! generic.isEmpty());
        QVERIFY(QDir().mkpath(generic + QStringLiteral("/wescene-renderer")));
        {
            QFile f(generic + QStringLiteral("/wescene-renderer/scene.spvs"));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("spv");
        }

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));
        const auto manifest = diag.collectCacheManifestForTest();
        QVERIFY2(manifest.contains(QStringLiteral("scene.spvs")), qPrintable(manifest));
        QVERIFY2(! manifest.contains(QStringLiteral("diag-")),
                 qPrintable(QStringLiteral("manifest lists the bundle dir: ") + manifest));
        QFile::remove(bundlePath);
    }

    // The pipeline diagnostic dump is written by the renderer next to its
    // pipeline cache — $XDG_CACHE_HOME/wallpaper-scene-renderer — not under
    // the host application's CacheLocation.
    void testPipelineDiagReadsRendererPipelineCacheDir() {
        const auto generic = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation);
        QVERIFY(QDir().mkpath(generic + QStringLiteral("/wallpaper-scene-renderer")));
        {
            QFile f(generic + QStringLiteral("/wallpaper-scene-renderer/pipeline-diag.txt"));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("PIPELINE-DIAG-MARKER");
        }
        qputenv("WEKDE_PIPELINE_DIAG", "1");
        WekDiagnostics diag;
        const auto     dump = diag.collectPipelineDiagForTest();
        qunsetenv("WEKDE_PIPELINE_DIAG");
        QVERIFY2(dump.contains(QStringLiteral("PIPELINE-DIAG-MARKER")), qPrintable(dump));
    }

    // The save-as picker hands back a QUrl; the bundle only reaches the
    // user if that destination is actually written.
    void testExportBundleWritesThePickedDestination() {
        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));

        QTemporaryDir dest;
        QVERIFY(dest.isValid());
        const auto destPath = dest.filePath(QStringLiteral("picked.tar.gz"));

        QVERIFY2(diag.exportBundle(bundlePath, QUrl::fromLocalFile(destPath)),
                 qPrintable(QStringLiteral("exportBundle failed: ") + diag.lastError()));
        QVERIFY(QFile::exists(destPath));
        QCOMPARE(QFileInfo(destPath).size(), QFileInfo(bundlePath).size());
        QVERIFY(diag.lastError().isEmpty());

        QFile::remove(bundlePath);
    }

    // The picker pre-fills the bundle's own name, so answering "Replace" to
    // the native overwrite prompt is the common case. QFile::copy refuses to
    // clobber, so the destination has to be removed first.
    void testExportBundleOverwritesAnExistingDestination() {
        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));

        QTemporaryDir dest;
        QVERIFY(dest.isValid());
        const auto destPath = dest.filePath(QStringLiteral("picked.tar.gz"));
        {
            QFile stale(destPath);
            QVERIFY(stale.open(QIODevice::WriteOnly));
            stale.write("stale");
        }

        QVERIFY2(diag.exportBundle(bundlePath, QUrl::fromLocalFile(destPath)),
                 qPrintable(QStringLiteral("exportBundle failed: ") + diag.lastError()));
        QCOMPARE(QFileInfo(destPath).size(), QFileInfo(bundlePath).size());

        QFile::remove(bundlePath);
    }

    void testExportBundleReportsUnwritableDestination() {
        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));

        // Parent directory does not exist, so the copy cannot succeed for
        // any uid — no root-vs-user divergence in the box.
        const QUrl bad =
            QUrl::fromLocalFile(QStringLiteral("/nonexistent-wek-export-dir/picked.tar.gz"));
        QVERIFY(! diag.exportBundle(bundlePath, bad));
        QVERIFY2(! diag.lastError().isEmpty(), "a failed export must leave a reason behind");

        QFile::remove(bundlePath);
    }

    void testExportBundleRejectsNonLocalDestination() {
        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);
        QVERIFY2(! bundlePath.isEmpty(),
                 qPrintable(QStringLiteral("bundle failed: ") + diag.lastError()));

        QVERIFY(
            ! diag.exportBundle(bundlePath, QUrl(QStringLiteral("sftp://host/tmp/picked.tar.gz"))));
        QVERIFY(! diag.lastError().isEmpty());

        QFile::remove(bundlePath);
    }

    void testExportBundleReportsMissingSource() {
        WekDiagnostics diag;
        QTemporaryDir  dest;
        QVERIFY(dest.isValid());
        QVERIFY(
            ! diag.exportBundle(QStringLiteral("/nonexistent-wek-bundle.tar.gz"),
                                QUrl::fromLocalFile(dest.filePath(QStringLiteral("p.tar.gz")))));
        QVERIFY(! diag.lastError().isEmpty());
    }

    void testGpuInfoKeepsOnlyGpuLinesUnderBothHeaders() {
        const auto gpu = WekDiagnostics::gpuInfoForTest(
            QStringLiteral("00:00.0 Host bridge: Foo\n"
                           "03:00.0 VGA compatible controller: Bar\n"
                           "\tKernel driver in use: amdgpu\n"),
            QStringLiteral("Module Size Used by\namdgpu 100 1\nsnd_hda 5 0\n"));
        QVERIFY2(gpu.contains(QStringLiteral("=== lspci -k")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("=== lsmod (GPU modules) ===")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("VGA compatible controller: Bar")), qPrintable(gpu));
        QVERIFY2(! gpu.contains(QStringLiteral("Host bridge")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("amdgpu 100 1")), qPrintable(gpu));
        QVERIFY2(! gpu.contains(QStringLiteral("snd_hda")), qPrintable(gpu));
    }

    // A missing or hung lspci/lsmod used to leave an empty section that read
    // like "no GPU"; it has to say the tool did not answer.
    void testGpuInfoSaysWhenAToolDidNotAnswer() {
        const auto gpu = WekDiagnostics::gpuInfoForTest(std::nullopt, std::nullopt);
        QVERIFY2(gpu.contains(QStringLiteral("=== lspci -k")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("=== lsmod (GPU modules) ===")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("lspci unavailable or timed out.")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("lsmod unavailable or timed out.")), qPrintable(gpu));
    }

    // The point of the async API: startBundle() returns before any tool has
    // run, and the event loop keeps turning while the tools work. A tool that
    // takes two seconds must not show up as a two-second stall.
    void testStartBundleDoesNotBlockTheEventLoop() {
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        QVERIFY(
            writeFakeTool(fakeBin.path(), QStringLiteral("journalctl"), "sleep 1\necho slow\n"));
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit() + ':' + savedPath);

        WekDiagnostics diag;
        QSignalSpy     ready(&diag, &WekDiagnostics::bundleReady);
        QSignalSpy     failed(&diag, &WekDiagnostics::bundleFailed);
        int            ticks = 0;
        QTimer         ticker;
        QObject::connect(&ticker, &QTimer::timeout, [&ticks] {
            ++ticks;
        });
        ticker.start(20);

        QElapsedTimer started;
        started.start();
        const bool accepted     = diag.startBundle();
        const auto startReturns = started.elapsed();
        const bool settled      = ready.wait(30000);
        const auto path         = settled ? ready.first().first().toString() : QString();

        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);

        QVERIFY(accepted);
        QVERIFY2(startReturns < 500, qPrintable(QString::number(startReturns) + " ms"));
        QVERIFY2(settled, qPrintable(diag.lastError()));
        QVERIFY2(ticks >= 20, qPrintable(QStringLiteral("only %1 ticks in ~1 s").arg(ticks)));
        QVERIFY(failed.isEmpty());
        QVERIFY(QFile::exists(path));
        QFile::remove(path);
    }

    // A tool that never answers is killed at its timeout: the bundle is
    // still produced, says which tool gave up, and the whole thing is not
    // held up past that timeout (a destroyed QProcess would wait 30 s). The
    // child must be dead while the object is still alive, and no QProcess
    // may be left behind once the step objects are reaped.
    void testHungToolIsKilledAndNoted() {
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        QTemporaryDir pidDir;
        QVERIFY(pidDir.isValid());
        const QString pidFile = pidDir.filePath(QStringLiteral("vulkaninfo.pid"));
        QVERIFY(writeFakeTool(fakeBin.path(),
                              QStringLiteral("vulkaninfo"),
                              "echo $$ > '" + pidFile.toLocal8Bit() + "'\nexec sleep 60\n"));
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit() + ':' + savedPath);

        QElapsedTimer started;
        started.start();
        QString path;
        qint64  elapsed     = 0;
        qint64  destroyedAt = 0;
        bool    childGone = false, noProcessesLeft = false;
        {
            WekDiagnostics diag;
            path    = buildBundle(diag);
            elapsed = started.elapsed();

            QFile pf(pidFile);
            QVERIFY(pf.open(QIODevice::ReadOnly));
            const auto pid = pf.readAll().trimmed();
            QVERIFY(! pid.isEmpty());
            // Killed by the timeout path, not by ~QProcess when diag dies.
            childGone = QTest::qWaitFor(
                [&] {
                    return ! QFileInfo::exists(QStringLiteral("/proc/") + QString::fromLatin1(pid));
                },
                2000);
            noProcessesLeft = QTest::qWaitFor(
                [&] {
                    QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
                    return diag.findChildren<QProcess*>().isEmpty();
                },
                2000);
        }
        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);
        destroyedAt = started.elapsed();

        QVERIFY(! path.isEmpty());
        // vulkaninfo's timeout is 2 s; the other tools add well under a second.
        QVERIFY2(elapsed < 4500, qPrintable(QString::number(elapsed) + " ms"));
        QVERIFY2(childGone, "the hung tool kept running after its timeout");
        QVERIFY2(noProcessesLeft, "finished steps must not leave QProcess objects behind");
        QVERIFY2(destroyedAt - elapsed < 3000, "destroying the object blocked on the hung tool");

        QVERIFY(bundleFile(path, QStringLiteral("vulkan-info.txt"))
                    .contains(QStringLiteral("timed out")));
        QFile::remove(path);
    }

    // Tools that are not installed must be reported as soon as the start
    // fails, not after their timeouts, and each section must say so.
    void testMissingToolsSettleAtOnceAndAreNoted() {
        const auto tarPath  = QStandardPaths::findExecutable(QStringLiteral("tar"));
        const auto gzipPath = QStandardPaths::findExecutable(QStringLiteral("gzip"));
        if (tarPath.isEmpty()) QSKIP("no tar on this machine");
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        QVERIFY(QFile::link(tarPath, fakeBin.filePath(QStringLiteral("tar"))));
        // tar execs gzip for -z.
        if (! gzipPath.isEmpty())
            QVERIFY(QFile::link(gzipPath, fakeBin.filePath(QStringLiteral("gzip"))));
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit());

        QElapsedTimer started;
        started.start();
        WekDiagnostics diag;
        const auto     path    = buildBundle(diag);
        const auto     elapsed = started.elapsed();

        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);

        QVERIFY2(! path.isEmpty(), qPrintable(diag.lastError()));
        QVERIFY2(elapsed < 1000, qPrintable(QString::number(elapsed) + " ms"));
        const auto journal = bundleFile(path, QStringLiteral("journal.txt"));
        const auto gpu     = bundleFile(path, QStringLiteral("gpu-info.txt"));
        const auto vulkan  = bundleFile(path, QStringLiteral("vulkan-info.txt"));
        QFile::remove(path);
        QVERIFY2(journal.contains(QStringLiteral("unavailable")), qPrintable(journal));
        QVERIFY2(gpu.contains(QStringLiteral("lspci unavailable")), qPrintable(gpu));
        QVERIFY2(gpu.contains(QStringLiteral("lsmod unavailable")), qPrintable(gpu));
        QVERIFY2(vulkan.contains(QStringLiteral("unavailable")), qPrintable(vulkan));
    }

    // vulkaninfo output is capped so one chatty driver cannot bloat the bundle.
    void testVulkanInfoIsCapped() {
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        QVERIFY(writeFakeTool(fakeBin.path(),
                              QStringLiteral("vulkaninfo"),
                              "head -c 30000 /dev/zero | tr '\\0' x\n"));
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit() + ':' + savedPath);

        WekDiagnostics diag;
        const auto     path = buildBundle(diag);

        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);

        QVERIFY2(! path.isEmpty(), qPrintable(diag.lastError()));
        const auto vulkan = bundleFile(path, QStringLiteral("vulkan-info.txt"));
        QFile::remove(path);
        QCOMPARE(vulkan.size(), 20000);
    }

    // An unusable temp directory has to be named in the failure.
    void testTempDirFailureNamesTheCause() {
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());
        const auto savedHome = qgetenv("HOME");
        const auto savedTmp  = qgetenv("TMPDIR");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("TMPDIR", (isolatedHome.path() + QStringLiteral("/no/such/dir")).toLocal8Bit());

        WekDiagnostics diag;
        QSignalSpy     failed(&diag, &WekDiagnostics::bundleFailed);
        QVERIFY(diag.startBundle());
        const bool settled = failed.wait(30000);

        qputenv("HOME", savedHome);
        if (savedTmp.isNull())
            qunsetenv("TMPDIR");
        else
            qputenv("TMPDIR", savedTmp);

        QVERIFY(settled);
        const auto reason = failed.first().first().toString();
        QVERIFY2(reason.contains(QStringLiteral("temp dir")), qPrintable(reason));
        QVERIFY2(! reason.trimmed().endsWith(QLatin1Char(':')), qPrintable(reason));
    }

    // A failure found before any tool runs is still reported from the event
    // loop, after startBundle() has returned true.
    void testEarlyFailureIsDeferredUntilStartReturns() {
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());
        // Test mode puts the cache under $HOME/.qttest/cache; a file there
        // makes the directory impossible to create.
        QVERIFY(QDir().mkpath(isolatedHome.filePath(QStringLiteral(".qttest"))));
        QFile blocker(isolatedHome.filePath(QStringLiteral(".qttest/cache")));
        QVERIFY(blocker.open(QIODevice::WriteOnly));
        blocker.close();
        const auto savedHome = qgetenv("HOME");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());

        WekDiagnostics diag;
        QSignalSpy     failed(&diag, &WekDiagnostics::bundleFailed);
        const bool     accepted = diag.startBundle();
        const bool     syncEmit = ! failed.isEmpty();
        const bool     refused  = ! diag.startBundle();
        const bool     settled  = failed.wait(30000);

        qputenv("HOME", savedHome);

        QVERIFY(accepted);
        QVERIFY2(! syncEmit, "bundleFailed fired before startBundle() returned");
        QVERIFY2(refused, "a failing bundle still counts as running until it reports");
        QVERIFY(settled);
    }

    // A second click while a bundle is being built must not start a second
    // run over the same state.
    void testStartBundleRefusesReentrantStart() {
        WekDiagnostics diag;
        QSignalSpy     ready(&diag, &WekDiagnostics::bundleReady);
        QSignalSpy     failed(&diag, &WekDiagnostics::bundleFailed);
        QVERIFY(diag.startBundle());
        QVERIFY(! diag.startBundle());
        QVERIFY(ready.wait(30000) || ! failed.isEmpty());
        QCOMPARE(ready.size() + failed.size(), 1);
        if (! ready.isEmpty()) QFile::remove(ready.first().first().toString());
        // Settled, so a new bundle may start again.
        QVERIFY(diag.startBundle());
        QVERIFY(ready.wait(30000) || ! failed.isEmpty());
        if (ready.size() > 1) QFile::remove(ready.last().first().toString());
    }

    // tar failing has to surface through bundleFailed, with lastError set
    // before the signal fires.
    void testTarFailureEmitsBundleFailedWithReason() {
        QTemporaryDir fakeBin;
        QVERIFY(fakeBin.isValid());
        QVERIFY(writeFakeTool(
            fakeBin.path(), QStringLiteral("tar"), "echo fake tar failure >&2\nexit 1\n"));
        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());

        const auto savedHome = qgetenv("HOME");
        const auto savedPath = qgetenv("PATH");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("PATH", fakeBin.path().toLocal8Bit() + ':' + savedPath);

        WekDiagnostics diag;
        QSignalSpy     ready(&diag, &WekDiagnostics::bundleReady);
        QSignalSpy     failed(&diag, &WekDiagnostics::bundleFailed);
        QString        errorAtSignal;
        QObject::connect(&diag, &WekDiagnostics::bundleFailed, [&] {
            errorAtSignal = diag.lastError();
        });
        const bool started = diag.startBundle();
        const bool settled = failed.wait(30000);

        qputenv("PATH", savedPath);
        qputenv("HOME", savedHome);

        QVERIFY(started);
        QVERIFY(settled);
        QVERIFY(ready.isEmpty());
        QVERIFY2(failed.first().first().toString().contains(QStringLiteral("fake tar failure")),
                 qPrintable(failed.first().first().toString()));
        QCOMPARE(errorAtSignal, failed.first().first().toString());
    }

    // QML's console.log/warn/error never reach journald in this
    // environment, so main.qml routes pause-source transitions through
    // this method instead. Pins that it actually lands a qCInfo line
    // naming the source and the play/pause decision, on the "wekde.pause"
    // category so it can be picked out of a journal grep.
    void testLogPauseTransition_playingEmitsInfoLineWithSourceAndPlay() {
        WekDiagnostics diag;
        QTest::ignoreMessage(QtInfoMsg, QRegularExpression("windowModel.*play"));
        diag.logPauseTransition(QStringLiteral("windowModel"), /*playing=*/true);
    }

    void testLogPauseTransition_pausedEmitsInfoLineWithSourceAndPause() {
        WekDiagnostics diag;
        QTest::ignoreMessage(QtInfoMsg, QRegularExpression("screensaver.*pause"));
        diag.logPauseTransition(QStringLiteral("screensaver"), /*playing=*/false);
    }

    // Any WEKDE_ switch can turn INFO on (the renderer's list grows with its
    // diagnostics), so clear them all rather than naming a few.
    static void clearWekdeEnv() {
        QList<QByteArray> names;
        for (char** e = environ; *e != nullptr; ++e) {
            const QByteArray entry(*e);
            if (entry.startsWith("WEKDE_")) names << entry.left(entry.indexOf('='));
        }
        for (const auto& name : names) qunsetenv(name.constData());
    }

    // The settings switch drives the renderer's INFO gate.  Turning it off
    // must hand control back to the environment, not force INFO off under
    // someone who started plasmashell with WEKDE_LOG_INFO=1.
    void testSetVerboseLogging_followsTheSwitchWithoutEnv() {
        clearWekdeEnv();
        WekDiagnostics diag;
        diag.setVerboseLogging(true);
        QVERIFY(wallpaper::LogInfoEnabled());
        diag.setVerboseLogging(false);
        QVERIFY(! wallpaper::LogInfoEnabled());
    }

    void testSetVerboseLogging_offKeepsInfoThatTheEnvironmentTurnedOn() {
        clearWekdeEnv();
        qputenv("WEKDE_LOG_INFO", "1");
        WekDiagnostics diag;
        diag.setVerboseLogging(false);
        QVERIFY(wallpaper::LogInfoEnabled());
        qunsetenv("WEKDE_LOG_INFO");
        diag.setVerboseLogging(false);
        QVERIFY(! wallpaper::LogInfoEnabled());
    }

    // Every screen has its own WekDiagnostics but the INFO gate is one flag
    // per process, so the switch is an OR across live instances.
    void testSetVerboseLogging_isAnOrAcrossInstances() {
        clearWekdeEnv();
        auto* a = new WekDiagnostics;
        auto  b = std::make_unique<WekDiagnostics>();
        a->setVerboseLogging(true);
        b->setVerboseLogging(false);
        QVERIFY(wallpaper::LogInfoEnabled());
        delete a;
        QVERIFY(! wallpaper::LogInfoEnabled());

        b->setVerboseLogging(true);
        {
            WekDiagnostics neverVoted;
            neverVoted.setVerboseLogging(false);
        }
        QVERIFY(wallpaper::LogInfoEnabled());
        b->setVerboseLogging(false);
        QVERIFY(! wallpaper::LogInfoEnabled());
    }

    void testSetVerboseLogging_destroyingTheOnlyVoterTurnsInfoOff() {
        clearWekdeEnv();
        {
            WekDiagnostics a;
            a.setVerboseLogging(true);
            QVERIFY(wallpaper::LogInfoEnabled());
        }
        QVERIFY(! wallpaper::LogInfoEnabled());
    }

    // QTemporaryDir uses a random 0700 directory so pre-planted predictable
    // symlinks under TMPDIR can never be reused or truncate a victim file,
    // and no wek-diag-* staging dir remains after a successful bundle.
    void testStagingDirIgnoresPlantedSymlinksAndCleansUp() {
        QTemporaryDir scratchTmp;
        QVERIFY(scratchTmp.isValid());
        const QString    victimPath = scratchTmp.filePath(QStringLiteral("victim.txt"));
        const QByteArray victimData("KEEP-INTACT-12345");
        {
            QFile v(victimPath);
            QVERIFY(v.open(QIODevice::WriteOnly));
            v.write(victimData);
        }
        const QDateTime now = QDateTime::currentDateTime();
        for (int s = 0; s <= 5; ++s) {
            const QString planted = scratchTmp.filePath(
                QStringLiteral("wek-diag-") + now.addSecs(s).toString(QStringLiteral("HHmmss")));
            QVERIFY(QDir().mkpath(planted));
            QFile::setPermissions(
                planted,
                QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner |
                    QFileDevice::ReadGroup | QFileDevice::WriteGroup | QFileDevice::ExeGroup |
                    QFileDevice::ReadOther | QFileDevice::WriteOther | QFileDevice::ExeOther);
            QVERIFY(QFile::link(victimPath, planted + QStringLiteral("/journal.txt")));
        }

        QTemporaryDir isolatedHome;
        QVERIFY(isolatedHome.isValid());
        const auto savedHome = qgetenv("HOME");
        const auto savedTmp  = qgetenv("TMPDIR");
        qputenv("HOME", isolatedHome.path().toLocal8Bit());
        qputenv("TMPDIR", scratchTmp.path().toLocal8Bit());

        WekDiagnostics diag;
        const auto     bundlePath = buildBundle(diag);

        qputenv("HOME", savedHome);
        if (savedTmp.isNull())
            qunsetenv("TMPDIR");
        else
            qputenv("TMPDIR", savedTmp);

        QVERIFY2(! bundlePath.isEmpty(), qPrintable(diag.lastError()));
        QFile v(victimPath);
        QVERIFY(v.open(QIODevice::ReadOnly));
        QCOMPARE(v.readAll(), victimData);
        // Only the 6 pre-planted wek-diag-HHMMSS dirs may exist; no random
        // QTemporaryDir staging directory should survive finishCollect/runTar.
        const auto leftovers =
            QDir(scratchTmp.path()).entryList({ QStringLiteral("wek-diag-*") }, QDir::Dirs);
        QCOMPARE(leftovers.size(), 6);
        QFile::remove(bundlePath);
    }

    // Short/failed staging writes must fail the bundle with lastError set
    // instead of silently packing truncated files.
    void testWriteStagingFileRejectsShortOrUnwritableFile() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QString err;
        // A directory path cannot be opened/written as a staging file.
        QVERIFY(! WekDiagnostics::writeStagingFileForTest(dir.path(), QByteArray("abc"), &err));
        QVERIFY(! err.isEmpty());
        const QString good = dir.filePath(QStringLiteral("ok.txt"));
        err.clear();
        QVERIFY(WekDiagnostics::writeStagingFileForTest(good, QByteArray("hello"), &err));
        QVERIFY(err.isEmpty());
        QFile f(good);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), QByteArray("hello"));
        if (QFile::exists(QStringLiteral("/dev/full"))) {
            err.clear();
            QVERIFY(! WekDiagnostics::writeStagingFileForTest(
                QStringLiteral("/dev/full"), QByteArray("hello"), &err));
            QVERIFY(! err.isEmpty());
        }
    }
};

QTEST_GUILESS_MAIN(TestWekDiagnostics)
#include "tst_wekdiagnostics.moc"
