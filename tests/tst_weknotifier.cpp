#include <QtTest>
#include <QDBusConnection>
#include <QFile>
#include <QRegularExpression>
#include <QSet>
#include <QStringList>
#include "../src/WekNotifier.hpp"

using namespace wekde;

namespace
{
QStringList extractMatches(const QString& text, const QRegularExpression& re) {
    QSet<QString> ids;
    auto          it = re.globalMatch(text);
    while (it.hasNext()) ids.insert(it.next().captured(1));
    QStringList sorted = ids.values();
    sorted.sort();
    return sorted;
}
} // namespace

class TestWekNotifier : public QObject {
    Q_OBJECT

private slots:
    void init() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
    }

    void testWallpaperLoadFailedDoesNotCrash() {
        // The notification daemon may or may not pick up the event in
        // a test environment.  We assert non-crash here; deeper end-to-end
        // is the integration test.
        WekNotifier notifier;
        notifier.wallpaperLoadFailed("12345", "scene.pkg missing");
        QVERIFY(true);
    }

    void testPlaylistAdvancedDoesNotCrash() {
        WekNotifier notifier;
        notifier.playlistAdvanced("12345", "Totoro Spaceship", 3, 30, "Favorites");
        QVERIFY(true);
    }

    void testAssetsMissingDoesNotCrash() {
        WekNotifier notifier;
        notifier.assetsMissing("12345", "scene.pkg / project.json");
        QVERIFY(true);
    }

    void testBackendUnavailableDoesNotCrash() {
        WekNotifier notifier;
        notifier.backendUnavailable("Scene", "plugin lib not found");
        QVERIFY(true);
    }

    void testWallpaperStillPausedDoesNotCrash() {
        WekNotifier notifier;
        notifier.wallpaperStillPaused();
        QVERIFY(true);
    }

    // Verify WekNotifier.cpp's KNotification event ids match the [Event/<id>]
    // groups in data/<component>.notifyrc as equal sets.
    void testEventIdsMatchNotifyrc() {
        const QString component = QString::fromUtf8(WekNotifier::componentNameLiteral());
        QCOMPARE(component, QStringLiteral("wek"));
        const QString notifyrcPath =
            QStringLiteral(WEK_SOURCE_DIR "/data/") + component + QStringLiteral(".notifyrc");
        QVERIFY2(QFile::exists(notifyrcPath), qPrintable(notifyrcPath));

        QFile srcFile(QStringLiteral(WEK_SOURCE_DIR "/src/WekNotifier.cpp"));
        QVERIFY2(
            srcFile.open(QIODevice::ReadOnly),
            qPrintable(QStringLiteral("Failed to open WekNotifier.cpp at ") + srcFile.fileName()));
        const QStringList sourceIds =
            extractMatches(QString::fromUtf8(srcFile.readAll()),
                           QRegularExpression(QStringLiteral(
                               "new KNotification\\(QStringLiteral\\(\"(\\w+)\"\\)\\)")));
        QVERIFY2(! sourceIds.isEmpty(), "source event-id regex matched nothing");

        QFile rcFile(notifyrcPath);
        QVERIFY2(rcFile.open(QIODevice::ReadOnly),
                 qPrintable(QStringLiteral("Failed to open notifyrc at ") + rcFile.fileName()));
        const QStringList notifyrcIds =
            extractMatches(QString::fromUtf8(rcFile.readAll()),
                           QRegularExpression(QStringLiteral(R"(^\[Event/(\w+)\])"),
                                              QRegularExpression::MultilineOption));
        QVERIFY2(! notifyrcIds.isEmpty(), "notifyrc event-id regex matched nothing");

        QCOMPARE(sourceIds, notifyrcIds);
    }

    // Verify playlistAdvanced defaults to Action=None (no popup) so a
    // 30-item playlist on a 5-min cycle doesn't spam the tray. The other
    // four events default to Action=Popup because they're actionable notices.
    void testPlaylistAdvancedDefaultsToNoPopup() {
        QFile f(QStringLiteral(WEK_SOURCE_DIR "/data/wek.notifyrc"));
        QVERIFY(f.open(QIODevice::ReadOnly));
        const auto contents = QString::fromUtf8(f.readAll());
        const int  idx      = contents.indexOf(QStringLiteral("[Event/playlistAdvanced]"));
        QVERIFY(idx >= 0);
        // The next "Action=" line after the [Event/playlistAdvanced] group
        // header should be Action=None.
        const auto tail = contents.mid(idx);
        const auto nextActionLine =
            tail.section(QStringLiteral("Action="), 1, 1).section('\n', 0, 0);
        QCOMPARE(nextActionLine.trimmed(), QStringLiteral("None"));
    }
};

QTEST_GUILESS_MAIN(TestWekNotifier)
#include "tst_weknotifier.moc"
