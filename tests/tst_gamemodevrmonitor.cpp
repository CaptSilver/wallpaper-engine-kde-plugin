// Unit tests for wekde::GameModeVrMonitor — Feral GameMode D-Bus signal
// handling, VR runtime /proc comm scanning, timer lifecycle under `enabled`,
// and logical-OR aggregation of `gameModeActive || vrActive`.
//
// All unit tests inject a disconnected QDBusConnection and a synthetic
// VrScanner / QTemporaryDir so they never touch real host D-Bus or host /proc.
// The private-bus D-Bus integration cases only execute when CTest runs this
// binary under `dbus-run-session` with WEK_TEST_PRIVATE_DBUS=1.

#include "GameModeVrMonitor.hpp"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusVariant>
#include <QDBusVirtualObject>
#include <QDir>
#include <QFile>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest/QtTest>
#include <atomic>
#include <limits>
#include <unistd.h>

using wekde::GameModeVrMonitor;

namespace
{

QDBusConnection disconnectedBus() {
    QDBusConnection bus(QStringLiteral("wek-test-gamemodevr-disconnected"));
    return bus;
}

bool writeProcComm(const QString& procRoot, const QString& entryName, const QByteArray& content) {
    QDir root(procRoot);
    if (! root.mkpath(entryName)) return false;
    QFile f(root.filePath(entryName + QStringLiteral("/comm")));
    if (! f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
    return f.write(content) == content.size();
}

} // namespace

class TestGameModeVrMonitor : public QObject {
    Q_OBJECT

private slots:
    void initialState_isDisabledAndInactive();
    void parseClientCount_extractsSignedAndUnsignedIntegers();
    void parseClientCount_unwrapsQDBusVariant();
    void parseClientCount_rejectsInvalidAndNonIntegerTypes();
    void isVrRuntimeComm_matchesKnownCompositors();
    void isVrRuntimeComm_rejectsLaunchersIdleAndSubstrings();
    void scanProcForVrRuntime_missingOrEmptyDirReturnsFalse();
    void scanProcForVrRuntime_ignoresNonNumericDirsAndUnrelatedProcesses();
    void scanProcForVrRuntime_detectsEachKnownVrRuntime();
    void scanProcForVrRuntime_ignoresSymlinkComm();
    void handlePropertiesChanged_clientCountTransitionsAndDedupes();
    void handleGameRegistered_activatesAndDedupes();
    void handleGameUnregistered_doesNotFalselyUnpauseMultiClient();
    void handleGameModeServiceUnregistered_resetsActiveSoCrashedDaemonNeverSticks();
    void handleClientCountQueried_appliesFreshAndIgnoresStale();
    void pmfConnect_signaturesCompileWithMatchingSlots();
    void vrPolling_disabledDoesNotPollTimerOrScan();
    void vrPolling_enablingRunsImmediateScanAndPollsPeriodically();
    void vrPolling_disablingStopsTimerAndClearsActiveState();
    void setEnabled_sameValueIsIdempotent();
    void setVrPollIntervalMs_clampsInvalidValuesAndUpdatesActiveTimer();
    void vrPolling_nullScannerDegradesGracefully();
    void gameModeAndVr_combineWithOrSemantics();
    void properties_reflectStateThroughMetaObject();
    void vrPolling_withTempProcDir_detectsCreationAndRemoval();
    void privateBus_initialQueryPropertiesChangedAndServiceCrash();
};

void TestGameModeVrMonitor::initialState_isDisabledAndInactive() {
    GameModeVrMonitor mon(disconnectedBus(), [] {
        return false;
    });
    QCOMPARE(mon.isEnabled(), false);
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(mon.isVrActive(), false);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(mon.vrPollIntervalMs(), GameModeVrMonitor::kDefaultVrPollIntervalMs);
}

void TestGameModeVrMonitor::parseClientCount_extractsSignedAndUnsignedIntegers() {
    auto zero = GameModeVrMonitor::parseClientCount(QVariant(0));
    QVERIFY(zero.has_value());
    QCOMPARE(*zero, 0);

    auto one = GameModeVrMonitor::parseClientCount(QVariant(1));
    QVERIFY(one.has_value());
    QCOMPARE(*one, 1);

    auto neg = GameModeVrMonitor::parseClientCount(QVariant(-1));
    QVERIFY(neg.has_value());
    QCOMPARE(*neg, -1);

    auto u32 = GameModeVrMonitor::parseClientCount(QVariant::fromValue<quint32>(3));
    QVERIFY(u32.has_value());
    QCOMPARE(*u32, 3);

    auto i64 = GameModeVrMonitor::parseClientCount(QVariant::fromValue<qint64>(5));
    QVERIFY(i64.has_value());
    QCOMPARE(*i64, 5);

    auto u64 = GameModeVrMonitor::parseClientCount(QVariant::fromValue<quint64>(4));
    QVERIFY(u64.has_value());
    QCOMPARE(*u64, 4);

    // Overflowing quint64 beyond qint64::max must be rejected rather than wrapping negative.
    auto huge = GameModeVrMonitor::parseClientCount(
        QVariant::fromValue<quint64>(std::numeric_limits<quint64>::max()));
    QVERIFY(! huge.has_value());
}

void TestGameModeVrMonitor::parseClientCount_unwrapsQDBusVariant() {
    auto wrapped = GameModeVrMonitor::parseClientCount(QVariant::fromValue(QDBusVariant(2)));
    QVERIFY(wrapped.has_value());
    QCOMPARE(*wrapped, 2);

    auto wrappedZero = GameModeVrMonitor::parseClientCount(QVariant::fromValue(QDBusVariant(0)));
    QVERIFY(wrappedZero.has_value());
    QCOMPARE(*wrappedZero, 0);
}

void TestGameModeVrMonitor::parseClientCount_rejectsInvalidAndNonIntegerTypes() {
    QVERIFY(! GameModeVrMonitor::parseClientCount(QVariant()).has_value());
    // Qt treats bool as convertible to int — parser must explicitly reject bool.
    QVERIFY(! GameModeVrMonitor::parseClientCount(QVariant(true)).has_value());
    QVERIFY(! GameModeVrMonitor::parseClientCount(QVariant(false)).has_value());
    QVERIFY(
        ! GameModeVrMonitor::parseClientCount(QVariant::fromValue(QDBusVariant(true))).has_value());
    QVERIFY(! GameModeVrMonitor::parseClientCount(QVariant(QStringLiteral("1"))).has_value());
    QVERIFY(! GameModeVrMonitor::parseClientCount(QVariant(1.5)).has_value());
}

void TestGameModeVrMonitor::isVrRuntimeComm_matchesKnownCompositors() {
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("vrcompositor"), true);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("wivrn-server"), true);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("monado-service"), true);
}

void TestGameModeVrMonitor::isVrRuntimeComm_rejectsLaunchersIdleAndSubstrings() {
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm(""), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("steam"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("steamwebhelper"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("alvr_dashboard"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("vrcompositor-wrapper"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("my-vrcompositor"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("wivrn-server2"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("monado-serv"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("VRCOMPOSITOR"), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("vrcompositor "), false);
    QCOMPARE(GameModeVrMonitor::isVrRuntimeComm("vrcompositor\n"), false);
}

void TestGameModeVrMonitor::scanProcForVrRuntime_missingOrEmptyDirReturnsFalse() {
    QCOMPARE(
        GameModeVrMonitor::scanProcForVrRuntime(QStringLiteral("/nonexistent-wek-proc-dir-999999")),
        false);

    QTemporaryDir empty;
    QVERIFY(empty.isValid());
    QCOMPARE(GameModeVrMonitor::scanProcForVrRuntime(empty.path()), false);
}

void TestGameModeVrMonitor::scanProcForVrRuntime_ignoresNonNumericDirsAndUnrelatedProcesses() {
    QTemporaryDir proc;
    QVERIFY(proc.isValid());

    // Non-numeric entries must be ignored even if they contain a VR comm string.
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("self"), "vrcompositor\n"));
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("123abc"), "wivrn-server\n"));
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("vrcompositor"), "monado-service\n"));

    // Regular numeric PIDs running non-VR or launcher processes must not match.
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("100"), "plasmashell\n"));
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("200"), "steam\n"));
    QVERIFY(writeProcComm(proc.path(), QStringLiteral("300"), "alvr_dashboard\n"));

    // Numeric PID directory missing a comm file (e.g. race with exiting process).
    QVERIFY(QDir(proc.path()).mkpath(QStringLiteral("400")));

    QCOMPARE(GameModeVrMonitor::scanProcForVrRuntime(proc.path()), false);
}

void TestGameModeVrMonitor::scanProcForVrRuntime_detectsEachKnownVrRuntime() {
    const QList<QByteArray> cases = {
        "vrcompositor\n",   "wivrn-server\n", "monado-service\n",
        "vrcompositor",     // no trailing newline
        "wivrn-server\r\n", // CRLF
    };
    for (const QByteArray& comm : cases) {
        QTemporaryDir proc;
        QVERIFY(proc.isValid());
        QVERIFY(writeProcComm(proc.path(), QStringLiteral("100"), "plasmashell\n"));
        QVERIFY(writeProcComm(proc.path(), QStringLiteral("4321"), comm));
        QCOMPARE(GameModeVrMonitor::scanProcForVrRuntime(proc.path()), true);
    }
}

void TestGameModeVrMonitor::scanProcForVrRuntime_ignoresSymlinkComm() {
    QTemporaryDir proc;
    QVERIFY(proc.isValid());

    const QString targetPath = proc.filePath(QStringLiteral("target_comm"));
    {
        QFile target(targetPath);
        QVERIFY(target.open(QIODevice::WriteOnly));
        QCOMPARE(target.write("vrcompositor\n"), 13);
    }
    QVERIFY(QDir(proc.path()).mkpath(QStringLiteral("777")));
    const QByteArray targetUtf8 = targetPath.toUtf8();
    const QByteArray linkUtf8   = proc.filePath(QStringLiteral("777/comm")).toUtf8();
    QCOMPARE(::symlink(targetUtf8.constData(), linkUtf8.constData()), 0);

    QCOMPARE(GameModeVrMonitor::scanProcForVrRuntime(proc.path()), false);
}

void TestGameModeVrMonitor::handlePropertiesChanged_clientCountTransitionsAndDedupes() {
    GameModeVrMonitor mon(disconnectedBus(), [] {
        return false;
    });
    QSignalSpy        gmSpy(&mon, &GameModeVrMonitor::gameModeActiveChanged);
    QSignalSpy        activeSpy(&mon, &GameModeVrMonitor::activeChanged);

    // Wrong interface -> ignored.
    mon.handlePropertiesChanged(
        QStringLiteral("org.freedesktop.Other"), { { QStringLiteral("ClientCount"), 2 } }, {});
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(gmSpy.count(), 0);
    QCOMPARE(activeSpy.count(), 0);

    // Right interface, unrelated property -> ignored.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("OtherProp"), 1 } },
                                {});
    QCOMPARE(gmSpy.count(), 0);

    // Right interface, non-integer ClientCount -> ignored.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), true } },
                                {});
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), QStringLiteral("1") } },
                                {});
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(gmSpy.count(), 0);

    // First game registers: ClientCount 0 -> 1.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), true);
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(gmSpy.at(0).at(0).toBool(), true);
    QCOMPARE(activeSpy.count(), 1);
    QCOMPARE(activeSpy.at(0).at(0).toBool(), true);

    // Second game registers (ClientCount 1 -> 2) and one exits (2 -> 1): stays active, no extra
    // emits.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 2 } },
                                {});
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), true);
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);

    // Last game exits: ClientCount 1 -> 0.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 0 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(gmSpy.count(), 2);
    QCOMPARE(gmSpy.at(1).at(0).toBool(), false);
    QCOMPARE(activeSpy.count(), 2);
    QCOMPARE(activeSpy.at(1).at(0).toBool(), false);

    // Defensive negative ClientCount while already false -> no emit.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), -1 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(gmSpy.count(), 2);
}

void TestGameModeVrMonitor::handleGameRegistered_activatesAndDedupes() {
    GameModeVrMonitor mon(disconnectedBus(), [] {
        return false;
    });
    QSignalSpy        gmSpy(&mon, &GameModeVrMonitor::gameModeActiveChanged);
    QSignalSpy        activeSpy(&mon, &GameModeVrMonitor::activeChanged);

    mon.handleGameRegistered(
        1234, QDBusObjectPath(QStringLiteral("/com/feralinteractive/GameMode/Games/1234")));
    QCOMPARE(mon.isGameModeActive(), true);
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);

    // Follow-up PropertiesChanged(ClientCount=1) or second GameRegistered must be absorbed.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    mon.handleGameRegistered(
        5678, QDBusObjectPath(QStringLiteral("/com/feralinteractive/GameMode/Games/5678")));
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);
}

void TestGameModeVrMonitor::handleGameUnregistered_doesNotFalselyUnpauseMultiClient() {
    GameModeVrMonitor mon(disconnectedBus(), [] {
        return false;
    });
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 2 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), true);

    // One client unregistering while another may still be active must not
    // blindly drop gameModeActive before ClientCount drops to 0.
    mon.handleGameUnregistered(
        1234, QDBusObjectPath(QStringLiteral("/com/feralinteractive/GameMode/Games/1234")));
    QCOMPARE(mon.isGameModeActive(), true);
}

void TestGameModeVrMonitor::
    handleGameModeServiceUnregistered_resetsActiveSoCrashedDaemonNeverSticks() {
    GameModeVrMonitor mon(disconnectedBus(), [] {
        return false;
    });
    QSignalSpy        gmSpy(&mon, &GameModeVrMonitor::gameModeActiveChanged);
    QSignalSpy        activeSpy(&mon, &GameModeVrMonitor::activeChanged);

    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), true);

    // gamemoded crashes or exits without sending ClientCount=0.
    mon.handleGameModeServiceUnregistered(QStringLiteral("com.feralinteractive.GameMode"));
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(gmSpy.count(), 2);
    QCOMPARE(gmSpy.at(1).at(0).toBool(), false);
    QCOMPARE(activeSpy.count(), 2);
    QCOMPARE(activeSpy.at(1).at(0).toBool(), false);

    // Repeated unregistration while already inactive is idempotent.
    mon.handleGameModeServiceUnregistered(QStringLiteral("com.feralinteractive.GameMode"));
    QCOMPARE(gmSpy.count(), 2);
}

void TestGameModeVrMonitor::handleClientCountQueried_appliesFreshAndIgnoresStale() {
    // Fresh query with matching epoch updates state.
    {
        GameModeVrMonitor mon(disconnectedBus(), [] {
            return false;
        });
        const quint64     epoch = mon.currentGameModeEpoch();
        mon.handleClientCountQueried(1, epoch);
        QCOMPARE(mon.isGameModeActive(), true);
    }

    // Stale query reply arriving after a live PropertiesChanged must be discarded.
    {
        GameModeVrMonitor mon(disconnectedBus(), [] {
            return false;
        });
        const quint64     staleEpoch = mon.currentGameModeEpoch();
        mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                    { { QStringLiteral("ClientCount"), 1 } },
                                    {});
        QCOMPARE(mon.isGameModeActive(), true);
        mon.handleClientCountQueried(0, staleEpoch);
        QCOMPARE(mon.isGameModeActive(), true);
    }

    // Stale query reply arriving after serviceUnregistered must not re-pause.
    {
        GameModeVrMonitor mon(disconnectedBus(), [] {
            return false;
        });
        mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                    { { QStringLiteral("ClientCount"), 1 } },
                                    {});
        const quint64 staleEpoch = mon.currentGameModeEpoch();
        mon.handleGameModeServiceUnregistered(QStringLiteral("com.feralinteractive.GameMode"));
        QCOMPARE(mon.isGameModeActive(), false);
        mon.handleClientCountQueried(1, staleEpoch);
        QCOMPARE(mon.isGameModeActive(), false);
    }
}

void TestGameModeVrMonitor::pmfConnect_signaturesCompileWithMatchingSlots() {
    // Compile-time pins for the three SLOT(...) strings passed to
    // QDBusConnection::connect in GameModeVrMonitor.cpp.
    using PropsSlot =
        void (GameModeVrMonitor::*)(const QString&, const QVariantMap&, const QStringList&);
    using GameSlot = void (GameModeVrMonitor::*)(int, const QDBusObjectPath&);

    PropsSlot pProps = &GameModeVrMonitor::handlePropertiesChanged;
    GameSlot  pReg   = &GameModeVrMonitor::handleGameRegistered;
    GameSlot  pUnreg = &GameModeVrMonitor::handleGameUnregistered;
    QVERIFY(pProps != nullptr);
    QVERIFY(pReg != nullptr);
    QVERIFY(pUnreg != nullptr);
}

void TestGameModeVrMonitor::vrPolling_disabledDoesNotPollTimerOrScan() {
    std::atomic<int>  scans { 0 };
    GameModeVrMonitor mon(
        disconnectedBus(),
        [&scans] {
            ++scans;
            return true;
        },
        /*vrPollIntervalMs=*/20);

    QCOMPARE(mon.isEnabled(), false);
    QTest::qWait(80);
    QCOMPARE(scans.load(), 0);
    QCOMPARE(mon.isVrActive(), false);
    QCOMPARE(mon.isActive(), false);
}

void TestGameModeVrMonitor::vrPolling_enablingRunsImmediateScanAndPollsPeriodically() {
    std::atomic<bool> vrRunning { false };
    std::atomic<int>  scans { 0 };
    GameModeVrMonitor mon(
        disconnectedBus(),
        [&vrRunning, &scans] {
            ++scans;
            return vrRunning.load();
        },
        /*vrPollIntervalMs=*/25);

    QSignalSpy vrSpy(&mon, &GameModeVrMonitor::vrActiveChanged);
    QSignalSpy activeSpy(&mon, &GameModeVrMonitor::activeChanged);
    QSignalSpy enabledSpy(&mon, &GameModeVrMonitor::enabledChanged);

    mon.setEnabled(true);
    QCOMPARE(mon.isEnabled(), true);
    QCOMPARE(enabledSpy.count(), 1);
    QCOMPARE(enabledSpy.at(0).at(0).toBool(), true);
    // Immediate initial scan ran synchronously on enable.
    QCOMPARE(scans.load(), 1);
    QCOMPARE(mon.isVrActive(), false);

    // VR starts: polling timer picks it up.
    vrRunning.store(true);
    QTRY_COMPARE_WITH_TIMEOUT(mon.isVrActive(), true, 1000);
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(vrSpy.count(), 1);
    QCOMPARE(vrSpy.at(0).at(0).toBool(), true);
    QCOMPARE(activeSpy.count(), 1);
    QCOMPARE(activeSpy.at(0).at(0).toBool(), true);

    // Staying active across multiple polls must not emit duplicate signals.
    const int scansAfterOn = scans.load();
    QTRY_VERIFY_WITH_TIMEOUT(scans.load() >= scansAfterOn + 2, 1000);
    QCOMPARE(vrSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);

    // VR stops: polling timer clears vrActive.
    vrRunning.store(false);
    QTRY_COMPARE_WITH_TIMEOUT(mon.isVrActive(), false, 1000);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(vrSpy.count(), 2);
    QCOMPARE(vrSpy.at(1).at(0).toBool(), false);
    QCOMPARE(activeSpy.count(), 2);
    QCOMPARE(activeSpy.at(1).at(0).toBool(), false);
}

void TestGameModeVrMonitor::vrPolling_disablingStopsTimerAndClearsActiveState() {
    std::atomic<int>  scans { 0 };
    GameModeVrMonitor mon(
        disconnectedBus(),
        [&scans] {
            ++scans;
            return true;
        },
        /*vrPollIntervalMs=*/20);

    mon.setEnabled(true);
    QCOMPARE(mon.isVrActive(), true);
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), true);
    QCOMPARE(mon.isActive(), true);

    QSignalSpy gmSpy(&mon, &GameModeVrMonitor::gameModeActiveChanged);
    QSignalSpy vrSpy(&mon, &GameModeVrMonitor::vrActiveChanged);
    QSignalSpy activeSpy(&mon, &GameModeVrMonitor::activeChanged);
    QSignalSpy enabledSpy(&mon, &GameModeVrMonitor::enabledChanged);

    mon.setEnabled(false);
    QCOMPARE(mon.isEnabled(), false);
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(mon.isVrActive(), false);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(enabledSpy.count(), 1);
    QCOMPARE(enabledSpy.at(0).at(0).toBool(), false);
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(gmSpy.at(0).at(0).toBool(), false);
    QCOMPARE(vrSpy.count(), 1);
    QCOMPARE(vrSpy.at(0).at(0).toBool(), false);
    // Both sources cleared together -> activeChanged emits exactly once.
    QCOMPARE(activeSpy.count(), 1);
    QCOMPARE(activeSpy.at(0).at(0).toBool(), false);

    // Timer must be completely stopped — zero additional scans while disabled.
    const int scansAfterDisable = scans.load();
    QTest::qWait(80);
    QCOMPARE(scans.load(), scansAfterDisable);
}

void TestGameModeVrMonitor::setEnabled_sameValueIsIdempotent() {
    GameModeVrMonitor mon(
        disconnectedBus(),
        [] {
            return false;
        },
        /*vrPollIntervalMs=*/50);
    QSignalSpy enabledSpy(&mon, &GameModeVrMonitor::enabledChanged);

    mon.setEnabled(false);
    QCOMPARE(enabledSpy.count(), 0);

    mon.setEnabled(true);
    mon.setEnabled(true);
    QCOMPARE(enabledSpy.count(), 1);
}

void TestGameModeVrMonitor::setVrPollIntervalMs_clampsInvalidValuesAndUpdatesActiveTimer() {
    GameModeVrMonitor mon(
        disconnectedBus(),
        [] {
            return false;
        },
        /*vrPollIntervalMs=*/100);
    mon.setVrPollIntervalMs(0);
    QVERIFY(mon.vrPollIntervalMs() >= 1);
    mon.setVrPollIntervalMs(-500);
    QVERIFY(mon.vrPollIntervalMs() >= 1);
    mon.setVrPollIntervalMs(250);
    QCOMPARE(mon.vrPollIntervalMs(), 250);
}

void TestGameModeVrMonitor::vrPolling_nullScannerDegradesGracefully() {
    GameModeVrMonitor mon(disconnectedBus(), GameModeVrMonitor::VrScanner {}, 25);
    mon.setEnabled(true);
    mon.pollVrNow();
    QCOMPARE(mon.isVrActive(), false);
    QCOMPARE(mon.isActive(), false);
}

void TestGameModeVrMonitor::gameModeAndVr_combineWithOrSemantics() {
    bool              vrRunning = false;
    GameModeVrMonitor mon(
        disconnectedBus(),
        [&vrRunning] {
            return vrRunning;
        },
        60000);
    QSignalSpy gmSpy(&mon, &GameModeVrMonitor::gameModeActiveChanged);
    QSignalSpy vrSpy(&mon, &GameModeVrMonitor::vrActiveChanged);
    QSignalSpy activeSpy(&mon, &GameModeVrMonitor::activeChanged);

    // 1. GameMode activates -> active=true.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(gmSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);

    // 2. VR also activates -> active stays true, no extra activeChanged.
    vrRunning = true;
    mon.pollVrNow();
    QCOMPARE(mon.isVrActive(), true);
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(vrSpy.count(), 1);
    QCOMPARE(activeSpy.count(), 1);

    // 3. GameMode ends while VR is still active -> active stays true.
    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 0 } },
                                {});
    QCOMPARE(mon.isGameModeActive(), false);
    QCOMPARE(mon.isVrActive(), true);
    QCOMPARE(mon.isActive(), true);
    QCOMPARE(gmSpy.count(), 2);
    QCOMPARE(activeSpy.count(), 1);

    // 4. VR ends -> active drops to false.
    vrRunning = false;
    mon.pollVrNow();
    QCOMPARE(mon.isVrActive(), false);
    QCOMPARE(mon.isActive(), false);
    QCOMPARE(vrSpy.count(), 2);
    QCOMPARE(activeSpy.count(), 2);
    QCOMPARE(activeSpy.at(1).at(0).toBool(), false);
}

void TestGameModeVrMonitor::properties_reflectStateThroughMetaObject() {
    bool              vrRunning = false;
    GameModeVrMonitor mon(
        disconnectedBus(),
        [&vrRunning] {
            return vrRunning;
        },
        60000);

    QCOMPARE(mon.property("enabled").toBool(), false);
    QCOMPARE(mon.property("gameModeActive").toBool(), false);
    QCOMPARE(mon.property("vrActive").toBool(), false);
    QCOMPARE(mon.property("active").toBool(), false);

    QVERIFY(mon.setProperty("enabled", true));
    QCOMPARE(mon.property("enabled").toBool(), true);

    vrRunning = true;
    mon.pollVrNow();
    QCOMPARE(mon.property("vrActive").toBool(), true);
    QCOMPARE(mon.property("active").toBool(), true);

    mon.handlePropertiesChanged(QStringLiteral("com.feralinteractive.GameMode"),
                                { { QStringLiteral("ClientCount"), 1 } },
                                {});
    QCOMPARE(mon.property("gameModeActive").toBool(), true);

    QVERIFY(mon.setProperty("enabled", false));
    QCOMPARE(mon.property("enabled").toBool(), false);
    QCOMPARE(mon.property("gameModeActive").toBool(), false);
    QCOMPARE(mon.property("vrActive").toBool(), false);
    QCOMPARE(mon.property("active").toBool(), false);
}

void TestGameModeVrMonitor::vrPolling_withTempProcDir_detectsCreationAndRemoval() {
    QTemporaryDir proc;
    QVERIFY(proc.isValid());
    const QString procPath = proc.path();

    GameModeVrMonitor mon(
        disconnectedBus(),
        [procPath] {
            return GameModeVrMonitor::scanProcForVrRuntime(procPath);
        },
        /*vrPollIntervalMs=*/25);

    mon.setEnabled(true);
    QCOMPARE(mon.isVrActive(), false);

    // VR process starts.
    QVERIFY(writeProcComm(procPath, QStringLiteral("4242"), "wivrn-server\n"));
    QTRY_COMPARE_WITH_TIMEOUT(mon.isVrActive(), true, 1000);
    QCOMPARE(mon.isActive(), true);

    // VR process exits.
    QVERIFY(QFile::remove(proc.filePath(QStringLiteral("4242/comm"))));
    QTRY_COMPARE_WITH_TIMEOUT(mon.isVrActive(), false, 1000);
    QCOMPARE(mon.isActive(), false);
}

// ===========================================================================
// Private-bus D-Bus integration driver — FakeGameModeService
// ===========================================================================
//
// Runs ONLY when WEK_TEST_PRIVATE_DBUS=1 (set by CTest when wrapping this
// binary in `dbus-run-session`) so it can never touch a real desktop session
// bus or live gamemoded instance.
namespace
{

class FakeGameModeService : public QDBusVirtualObject {
public:
    explicit FakeGameModeService(qint32 initialCount): m_clientCount(initialCount) {}

    void setClientCount(qint32 count) { m_clientCount = count; }

    QString introspect(const QString& /*path*/) const override {
        return QStringLiteral("<interface name=\"org.freedesktop.DBus.Properties\">"
                              "  <method name=\"Get\">"
                              "    <arg direction=\"in\" name=\"interface\" type=\"s\"/>"
                              "    <arg direction=\"in\" name=\"property\" type=\"s\"/>"
                              "    <arg direction=\"out\" name=\"value\" type=\"v\"/>"
                              "  </method>"
                              "</interface>"
                              "<interface name=\"com.feralinteractive.GameMode\">"
                              "  <property name=\"ClientCount\" type=\"i\" access=\"read\"/>"
                              "</interface>");
    }

    bool handleMessage(const QDBusMessage& message, const QDBusConnection& connection) override {
        if (message.interface() == QLatin1String("org.freedesktop.DBus.Properties") &&
            message.member() == QLatin1String("Get")) {
            const QList<QVariant> args = message.arguments();
            if (args.size() == 2 &&
                args.at(0).toString() == QLatin1String("com.feralinteractive.GameMode") &&
                args.at(1).toString() == QLatin1String("ClientCount")) {
                return connection.send(
                    message.createReply(QVariant::fromValue(QDBusVariant(m_clientCount))));
            }
        }
        return false;
    }

private:
    qint32 m_clientCount;
};

class FakeGameModeRegistration {
public:
    explicit FakeGameModeRegistration(FakeGameModeService* svc)
        : m_bus(QDBusConnection::sessionBus()) {
        if (! m_bus.isConnected()) return;
        m_objectRegistered =
            m_bus.registerVirtualObject(QStringLiteral("/com/feralinteractive/GameMode"), svc);
        m_serviceRegistered =
            m_bus.registerService(QStringLiteral("com.feralinteractive.GameMode"));
    }
    ~FakeGameModeRegistration() { unregisterNow(); }

    void unregisterNow() {
        if (m_serviceRegistered) {
            m_bus.unregisterService(QStringLiteral("com.feralinteractive.GameMode"));
            m_serviceRegistered = false;
        }
        if (m_objectRegistered) {
            m_bus.unregisterObject(QStringLiteral("/com/feralinteractive/GameMode"));
            m_objectRegistered = false;
        }
    }

    bool ok() const { return m_objectRegistered && m_serviceRegistered; }

private:
    QDBusConnection m_bus;
    bool            m_objectRegistered { false };
    bool            m_serviceRegistered { false };
};

} // namespace

void TestGameModeVrMonitor::privateBus_initialQueryPropertiesChangedAndServiceCrash() {
    if (qEnvironmentVariable("WEK_TEST_PRIVATE_DBUS") != QLatin1String("1")) {
        QSKIP("private D-Bus integration test requires WEK_TEST_PRIVATE_DBUS=1 (dbus-run-session)");
    }

    QDBusConnection bus = QDBusConnection::sessionBus();
    if (! bus.isConnected()) QSKIP("private session bus unavailable");

    FakeGameModeService      svc(/*initialCount=*/1);
    FakeGameModeRegistration reg(&svc);
    if (! reg.ok()) QSKIP("could not register fake com.feralinteractive.GameMode on private bus");

    GameModeVrMonitor mon(
        bus,
        [] {
            return false;
        },
        /*vrPollIntervalMs=*/60000);
    // Disabled monitor must NOT query D-Bus yet.
    QTest::qWait(100);
    QCOMPARE(mon.isGameModeActive(), false);

    // Enabling triggers async Properties.Get(ClientCount) -> picks up initial count=1.
    mon.setEnabled(true);
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), true, 2000);
    QCOMPARE(mon.isActive(), true);

    // Live PropertiesChanged(ClientCount=0) transitions back to inactive.
    svc.setClientCount(0);
    QDBusMessage propsChanged =
        QDBusMessage::createSignal(QStringLiteral("/com/feralinteractive/GameMode"),
                                   QStringLiteral("org.freedesktop.DBus.Properties"),
                                   QStringLiteral("PropertiesChanged"));
    propsChanged << QStringLiteral("com.feralinteractive.GameMode")
                 << QVariantMap { { QStringLiteral("ClientCount"), qint32(0) } } << QStringList {};
    QVERIFY(bus.send(propsChanged));
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), false, 2000);

    // Live GameRegistered activates immediately.
    svc.setClientCount(1);
    QDBusMessage registered =
        QDBusMessage::createSignal(QStringLiteral("/com/feralinteractive/GameMode"),
                                   QStringLiteral("com.feralinteractive.GameMode"),
                                   QStringLiteral("GameRegistered"));
    registered << qint32(9999)
               << QVariant::fromValue(
                      QDBusObjectPath(QStringLiteral("/com/feralinteractive/GameMode/Games/9999")));
    QVERIFY(bus.send(registered));
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), true, 2000);

    // Service drops off the bus (simulating gamemoded crash) -> resets to false.
    reg.unregisterNow();
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), false, 2000);

    // Service restarts with active client=2 -> serviceRegistered re-queries -> active=true.
    FakeGameModeService      svc2(/*initialCount=*/2);
    FakeGameModeRegistration reg2(&svc2);
    QVERIFY(reg2.ok());
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), true, 2000);

    // GameUnregistered re-queries ClientCount when PropertiesChanged wasn't emitted.
    svc2.setClientCount(0);
    QDBusMessage unregistered =
        QDBusMessage::createSignal(QStringLiteral("/com/feralinteractive/GameMode"),
                                   QStringLiteral("com.feralinteractive.GameMode"),
                                   QStringLiteral("GameUnregistered"));
    unregistered << qint32(9999)
                 << QVariant::fromValue(QDBusObjectPath(
                        QStringLiteral("/com/feralinteractive/GameMode/Games/9999")));
    QVERIFY(bus.send(unregistered));
    QTRY_COMPARE_WITH_TIMEOUT(mon.isGameModeActive(), false, 2000);
}

QTEST_MAIN(TestGameModeVrMonitor)
#include "tst_gamemodevrmonitor.moc"
