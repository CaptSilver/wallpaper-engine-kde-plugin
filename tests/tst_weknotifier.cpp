#include <QtTest>
#include <QDBusConnection>
#include <QFile>
#include <QList>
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
        WekNotifier::setSendHookForTest({});
        WekNotifier::setClockForTest({});
        WekNotifier::resetDedupStateForTest();
    }

    void cleanup() {
        WekNotifier::setSendHookForTest({});
        WekNotifier::setClockForTest({});
        WekNotifier::resetDedupStateForTest();
    }

    void testWallpaperLoadFailedDoesNotCrash() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
        // The notification daemon may or may not pick up the event in
        // a test environment.  We assert non-crash here; deeper end-to-end
        // is the integration test.
        WekNotifier notifier;
        notifier.wallpaperLoadFailed("12345", "scene.pkg missing");
        QVERIFY(true);
    }

    void testPlaylistAdvancedDoesNotCrash() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
        WekNotifier notifier;
        notifier.playlistAdvanced("12345", "Totoro Spaceship", 3, 30, "Favorites");
        QVERIFY(true);
    }

    void testAssetsMissingDoesNotCrash() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
        WekNotifier notifier;
        notifier.assetsMissing("12345", "scene.pkg / project.json");
        QVERIFY(true);
    }

    void testBackendUnavailableDoesNotCrash() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
        WekNotifier notifier;
        notifier.backendUnavailable("Scene", "plugin lib not found");
        QVERIFY(true);
    }

    void testWallpaperStillPausedDoesNotCrash() {
        if (! QDBusConnection::sessionBus().isConnected())
            QSKIP("no session bus — distrobox without dbus-launch");
        WekNotifier notifier;
        notifier.wallpaperStillPaused();
        QVERIFY(true);
    }

    // Two per-screen WekNotifier instances firing wallpaperStillPaused back to
    // back on restart must collapse into a single notification.
    void testWallpaperStillPausedDedupesAcrossInstances() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.wallpaperStillPaused();
        nowMs += 50;
        screenB.wallpaperStillPaused();

        QCOMPARE(sent.size(), 1);
        QCOMPARE(sent[0].eventId, QStringLiteral("wallpaperStillPaused"));
    }

    // Same workshopId failing on two screens produces one popup; distinct
    // workshopIds on two screens must each produce their own popup so a real
    // secondary-screen failure is never hidden.
    void testWallpaperLoadFailedDedupesSameIdAndKeepsDistinctIds() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.wallpaperLoadFailed(QStringLiteral("11111"), QStringLiteral("scene.pkg missing"));
        nowMs += 100;
        screenB.wallpaperLoadFailed(QStringLiteral("11111"), QStringLiteral("scene.pkg missing"));
        nowMs += 100;
        screenB.wallpaperLoadFailed(QStringLiteral("22222"), QStringLiteral("corrupt archive"));

        QCOMPARE(sent.size(), 2);
        QCOMPARE(sent[0].eventId, QStringLiteral("wallpaperLoadFailed"));
        QCOMPARE(sent[0].dedupKey, QStringLiteral("11111"));
        QCOMPARE(sent[1].dedupKey, QStringLiteral("22222"));
    }

    void testAssetsMissingDedupesSameIdAndKeepsDistinctIds() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.assetsMissing(QStringLiteral("11111"), QStringLiteral("scene.pkg"));
        screenB.assetsMissing(QStringLiteral("11111"), QStringLiteral("scene.pkg"));
        screenB.assetsMissing(QStringLiteral("22222"), QStringLiteral("scene.pkg"));

        QCOMPARE(sent.size(), 2);
        QCOMPARE(sent[0].eventId, QStringLiteral("assetsMissing"));
        QCOMPARE(sent[0].dedupKey, QStringLiteral("11111"));
        QCOMPARE(sent[1].dedupKey, QStringLiteral("22222"));
    }

    void testPlaylistAdvancedDedupesSameIdAndKeepsDistinctIds() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.playlistAdvanced(
            QStringLiteral("11111"), QStringLiteral("One"), 1, 5, QStringLiteral("Favs"));
        screenB.playlistAdvanced(
            QStringLiteral("11111"), QStringLiteral("One"), 1, 5, QStringLiteral("Favs"));
        screenB.playlistAdvanced(
            QStringLiteral("22222"), QStringLiteral("Two"), 2, 5, QStringLiteral("Favs"));

        QCOMPARE(sent.size(), 2);
        QCOMPARE(sent[0].eventId, QStringLiteral("playlistAdvanced"));
        QCOMPARE(sent[0].dedupKey, QStringLiteral("11111"));
        QCOMPARE(sent[1].dedupKey, QStringLiteral("22222"));
    }

    void testBackendUnavailableDedupesSameBackendAndKeepsDistinctBackends() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.backendUnavailable(QStringLiteral("Scene"), QStringLiteral("plugin missing"));
        screenB.backendUnavailable(QStringLiteral("Scene"), QStringLiteral("plugin missing"));
        screenB.backendUnavailable(QStringLiteral("MPV"), QStringLiteral("libmpv missing"));

        QCOMPARE(sent.size(), 2);
        QCOMPARE(sent[0].eventId, QStringLiteral("backendUnavailable"));
        QCOMPARE(sent[0].dedupKey, QStringLiteral("Scene"));
        QCOMPARE(sent[1].dedupKey, QStringLiteral("MPV"));
    }

    void testDistinctEventsWithSameKeyDoNotCollide() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier notifier;
        notifier.assetsMissing(QStringLiteral("11111"), QStringLiteral("scene.pkg"));
        notifier.wallpaperLoadFailed(QStringLiteral("11111"), QStringLiteral("failed"));

        QCOMPARE(sent.size(), 2);
        QCOMPARE(sent[0].eventId, QStringLiteral("assetsMissing"));
        QCOMPARE(sent[1].eventId, QStringLiteral("wallpaperLoadFailed"));
    }

    // Once the dedup window elapses, the same (event, key) must send again,
    // and suppressed calls inside the window must not extend it.
    void testSameEventSendsAgainAfterWindowExpires() {
        QList<WekNotifier::NotificationPayload> sent;
        qint64                                  nowMs = 1000;
        WekNotifier::setClockForTest([&]() {
            return nowMs;
        });
        WekNotifier::setSendHookForTest([&](const WekNotifier::NotificationPayload& p) {
            sent.append(p);
        });

        WekNotifier screenA;
        WekNotifier screenB;
        screenA.wallpaperStillPaused();
        QCOMPARE(sent.size(), 1);

        // Just before the window expires: suppressed, and does not reset the latch.
        nowMs = 1000 + WekNotifier::kDefaultDedupWindowMs - 1;
        screenB.wallpaperStillPaused();
        QCOMPARE(sent.size(), 1);

        // At exact window expiry: sends again and starts a fresh window.
        nowMs = 1000 + WekNotifier::kDefaultDedupWindowMs;
        screenB.wallpaperStillPaused();
        QCOMPARE(sent.size(), 2);

        // Immediately after the second send: suppressed again.
        nowMs += 100;
        screenA.wallpaperStillPaused();
        QCOMPARE(sent.size(), 2);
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
        const QString srcText = QString::fromUtf8(srcFile.readAll());
        QVERIFY2(srcText.contains(QStringLiteral("new KNotification(")),
                 "WekNotifier.cpp no longer constructs KNotification");
        const QStringList sourceIds = extractMatches(
            srcText,
            QRegularExpression(QStringLiteral("dispatch\\(\\s*QStringLiteral\\(\"(\\w+)\"\\)")));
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
