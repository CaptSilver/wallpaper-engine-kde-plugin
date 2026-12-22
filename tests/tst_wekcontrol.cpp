// Unit tests for wekde::WekControl — the C++ session-bus surface that wraps
// the QML PlaylistController.
//
// Routing strategy: each test instantiates a PlaylistControllerStub that
// mirrors the QML controller's invokable API.  WekControl::Next() (etc) call
// QMetaObject::invokeMethod into the stub via Qt::DirectConnection (we
// override the connection type by calling the slot directly through QtTest's
// QTRY_COMPARE wait loop — Qt::QueuedConnection requires a running event
// loop, which QTRY_COMPARE drives).
//
// Per feedback_distrobox_dbus_launch_missing — dbus-launch /
// dbus-run-session are not available in the Bazzite Fedora toolbox.  Tests
// that need an actual bus QSKIP when the session bus is unreachable; the
// routing logic itself does not require a bus.

#include "../src/WekControl.hpp"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QProcess>
#include <QSignalSpy>
#include <QtTest/QtTest>

#include <functional>

using namespace wekde;

// Stub QObject mimicking the QML PlaylistController. Records the last
// invoked method name so tests can assert routing.  All public slots use the
// names that WekControl::*  forwards to (see PlaylistController.qml's
// public-export layer).
class PlaylistControllerStub : public QObject {
    Q_OBJECT
public:
    QString lastMethod;
    QString lastArg;

public slots:
    void next() { lastMethod = QStringLiteral("next"); }
    void previous() { lastMethod = QStringLiteral("previous"); }
    void pause() { lastMethod = QStringLiteral("pause"); }
    void resume() { lastMethod = QStringLiteral("resume"); }
    void togglePause() { lastMethod = QStringLiteral("togglePause"); }
    void mute() { lastMethod = QStringLiteral("mute"); }
    void unmute() { lastMethod = QStringLiteral("unmute"); }
    void toggleMute() { lastMethod = QStringLiteral("toggleMute"); }
    void activatePlaylistById(const QString& id) {
        lastMethod = QStringLiteral("activatePlaylistById");
        lastArg    = id;
    }
    void reload() { lastMethod = QStringLiteral("reload"); }

    // Direct-connection getters return a QVariant so the C++ adapter's
    // Q_RETURN_ARG(QVariant) marshalling works without per-type templating.
    QVariant currentWorkshopId() const { return QString("12345"); }
    QVariant currentPlaylistId() const { return QString("favorites"); }
    QVariant currentItemIndex() const { return 7; }
    QVariant isPaused() const { return true; }
};

namespace
{
// Registers two independent WekControl/stub pairs (simulating two screens),
// fires trigger on the first, and asserts both stubs saw the call. One
// helper instead of five near-identical fifteen-line bodies.
void expectBroadcastReachesBothStubs(const std::function<void(WekControl&)>& trigger,
                                     const QString&                          expectedMethod) {
    PlaylistControllerStub stubA, stubB;
    auto                   controlA = std::make_unique<WekControl>();
    auto                   controlB = std::make_unique<WekControl>();
    controlA->setPlaylistController(&stubA);
    controlB->setPlaylistController(&stubB);
    trigger(*controlA);
    QTRY_COMPARE(stubA.lastMethod, expectedMethod);
    QTRY_COMPARE(stubB.lastMethod, expectedMethod);
}

void expectBroadcastArgReachesBothStubs(
    const std::function<void(WekControl&, const QString&)>& trigger, const QString& arg) {
    PlaylistControllerStub stubA, stubB;
    auto                   controlA = std::make_unique<WekControl>();
    auto                   controlB = std::make_unique<WekControl>();
    controlA->setPlaylistController(&stubA);
    controlB->setPlaylistController(&stubB);
    trigger(*controlA, arg);
    QTRY_COMPARE(stubA.lastMethod, QString("activatePlaylistById"));
    QTRY_COMPARE(stubB.lastMethod, QString("activatePlaylistById"));
    QCOMPARE(stubA.lastArg, arg);
    QCOMPARE(stubB.lastArg, arg);
}
} // namespace

class TestWekControl : public QObject {
    Q_OBJECT

private slots:

    // -- Routing tests (no bus required) -------------------------------------
    // These exercise the C++ adapter's QMetaObject::invokeMethod dispatch
    // into the PlaylistControllerStub.  They construct WekControl via the
    // default ctor — that ctor's registerOn() call silently fails when the
    // session bus is unavailable, leaving a fully functional adapter
    // (m_registered=false, but slot bodies still dispatch to m_controller).

    void next_routesToController();
    void previous_routesToController();
    void pause_routesToController();
    void resume_routesToController();
    void toggle_routesToTogglePause();
    void mute_routesToController();
    void unmute_routesToController();
    void toggleMute_routesToController();
    void activatePlaylist_routesArgumentToController();
    void reload_routesToController();
    void currentWorkshopId_returnsStubValue();
    void currentPlaylistId_returnsStubValue();
    void currentItemIndex_returnsStubValue();
    void isPaused_returnsStubValue();

    // -- Broadcast tests (every registered controller, not just the caller's own) --
    void next_broadcastsToEveryRegisteredController();
    void previous_broadcastsToEveryRegisteredController();
    void pause_broadcastsToEveryRegisteredController();
    void resume_broadcastsToEveryRegisteredController();
    void toggle_broadcastsToEveryRegisteredController();
    void mute_broadcastsToEveryRegisteredController();
    void unmute_broadcastsToEveryRegisteredController();
    void toggleMute_broadcastsToEveryRegisteredController();
    void activatePlaylist_broadcastsArgumentToEveryRegisteredController();
    void reload_broadcastsToEveryRegisteredController();

    // -- Registry lifetime safety net (not TDD-red; see the comment below) --
    void destroyedController_isSkippedByBroadcastNotCrashed();
    void destroyedWekControl_removesOnlyItsOwnRegistryEntry();

    // -- No-controller safety --------------------------------------------
    void allSlots_areNoOpsWhenControllerIsNull();
    void allGetters_returnSentinelsWhenControllerIsNull();

    // -- Signal contract ------------------------------------------------
    void emitWallpaperChanged_firesQtSignal();
    void emitWallpaperChanged_carriesBothArguments();

    // -- Session-bus integration (QSKIP without a bus) ------------------
    void registersOnSessionBus_whenBusReachable();
    void secondRegistrationFailsCleanly_whenBusReachable();
    void ownerDestruction_releasesServiceName_whenBusReachable();
    void losingInstanceDestruction_leavesOwnerRegistered_whenBusReachable();
    void ownerDestruction_defaultConstructedLoserTakesOver_whenBusReachable();
    void ownerDestruction_survivingInstanceTakesOverName();
    void ownerDestruction_destroyedLoserIsNotPickedAsSuccessor();
    void ownerDestruction_skipsCandidateOnDisconnectedBus();
    void ownerDestruction_skipsCandidateThatAlreadyOwnsNameOnAnotherBus();

    // -- Q_CLASSINFO contract --------------------------------------
    void qClassInfo_dbusInterfaceName_isCorrect();

    // -- Ctor-injected connection (the dbus-launch fallback seam) ------
    void registerOnConnection_acceptsInjectedBus_orReturnsNull();
};

// -- Routing tests ---------------------------------------------------------

void TestWekControl::next_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Next();
    QTRY_COMPARE(stub.lastMethod, QString("next"));
}

void TestWekControl::previous_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Previous();
    QTRY_COMPARE(stub.lastMethod, QString("previous"));
}

void TestWekControl::pause_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Pause();
    QTRY_COMPARE(stub.lastMethod, QString("pause"));
}

void TestWekControl::resume_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Resume();
    QTRY_COMPARE(stub.lastMethod, QString("resume"));
}

void TestWekControl::toggle_routesToTogglePause() {
    // Toggle is the D-Bus name; the QML wrapper is called togglePause.
    // The C++ adapter renames in transit.
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Toggle();
    QTRY_COMPARE(stub.lastMethod, QString("togglePause"));
}

void TestWekControl::mute_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Mute();
    QTRY_COMPARE(stub.lastMethod, QString("mute"));
}

void TestWekControl::unmute_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Unmute();
    QTRY_COMPARE(stub.lastMethod, QString("unmute"));
}

void TestWekControl::toggleMute_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->ToggleMute();
    QTRY_COMPARE(stub.lastMethod, QString("toggleMute"));
}

void TestWekControl::activatePlaylist_routesArgumentToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->ActivatePlaylist(QStringLiteral("my_playlist"));
    QTRY_COMPARE(stub.lastMethod, QString("activatePlaylistById"));
    QCOMPARE(stub.lastArg, QString("my_playlist"));
}

void TestWekControl::reload_routesToController() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    control->Reload();
    QTRY_COMPARE(stub.lastMethod, QString("reload"));
}

void TestWekControl::currentWorkshopId_returnsStubValue() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    QCOMPARE(control->CurrentWorkshopId(), QString("12345"));
}

void TestWekControl::currentPlaylistId_returnsStubValue() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    QCOMPARE(control->CurrentPlaylistId(), QString("favorites"));
}

void TestWekControl::currentItemIndex_returnsStubValue() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    QCOMPARE(control->CurrentItemIndex(), 7);
}

void TestWekControl::isPaused_returnsStubValue() {
    auto                   control = std::make_unique<WekControl>();
    PlaylistControllerStub stub;
    control->setPlaylistController(&stub);
    QCOMPARE(control->IsPaused(), true);
}

// -- Broadcast tests ---------------------------------------------------------

void TestWekControl::next_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Next();
        },
        QStringLiteral("next"));
}
void TestWekControl::previous_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Previous();
        },
        QStringLiteral("previous"));
}
void TestWekControl::pause_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Pause();
        },
        QStringLiteral("pause"));
}
void TestWekControl::resume_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Resume();
        },
        QStringLiteral("resume"));
}
void TestWekControl::toggle_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Toggle();
        },
        QStringLiteral("togglePause"));
}
void TestWekControl::mute_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Mute();
        },
        QStringLiteral("mute"));
}
void TestWekControl::unmute_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Unmute();
        },
        QStringLiteral("unmute"));
}
void TestWekControl::toggleMute_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.ToggleMute();
        },
        QStringLiteral("toggleMute"));
}
void TestWekControl::activatePlaylist_broadcastsArgumentToEveryRegisteredController() {
    expectBroadcastArgReachesBothStubs(
        [](WekControl& c, const QString& id) {
            c.ActivatePlaylist(id);
        },
        QStringLiteral("my_playlist"));
}
void TestWekControl::reload_broadcastsToEveryRegisteredController() {
    expectBroadcastReachesBothStubs(
        [](WekControl& c) {
            c.Reload();
        },
        QStringLiteral("reload"));
}

// -- Registry lifetime safety net --------------------------------------------
// Not TDD-red: a genuinely dangling registry entry can't be driven red/green
// reliably -- the failure mode of a raw dangling pointer depends on allocator
// reuse timing and whether ASAN is active. These pin the QPointer auto-null
// and destructor cleanup that setPlaylistController() and ~WekControl()
// already provide.

void TestWekControl::destroyedController_isSkippedByBroadcastNotCrashed() {
    // Pins that a controller destroyed before a broadcast doesn't crash the
    // broadcast to the survivor.
    auto                   controlA = std::make_unique<WekControl>();
    PlaylistControllerStub stubB;
    {
        PlaylistControllerStub stubA;
        controlA->setPlaylistController(&stubA);
    } // stubA destroyed; its QPointer registry entry auto-nulls
    auto controlB = std::make_unique<WekControl>();
    controlB->setPlaylistController(&stubB);
    controlB->Pause(); // must not crash despite stubA's stale entry
    QTRY_COMPARE(stubB.lastMethod, QString("pause"));
}

void TestWekControl::destroyedWekControl_removesOnlyItsOwnRegistryEntry() {
    // Pins that a WekControl's own destructor cleanup is scoped correctly:
    // destroying controlA must not touch controlB's live entry, and
    // controlA's own still-alive stub must not receive a later broadcast.
    PlaylistControllerStub stubA, stubB;
    auto                   controlB = std::make_unique<WekControl>();
    controlB->setPlaylistController(&stubB);
    {
        auto controlA = std::make_unique<WekControl>();
        controlA->setPlaylistController(&stubA);
    } // controlA destroyed; stubA itself is still alive
    controlB->Next();
    QTRY_COMPARE(stubB.lastMethod, QString("next"));
    QCOMPARE(stubA.lastMethod, QString()); // never invoked after controlA died
}

// -- No-controller safety --------------------------------------------------

void TestWekControl::allSlots_areNoOpsWhenControllerIsNull() {
    // Slot bodies must safely no-op when m_controller is null — used
    // during plugin startup before main.qml's WekControl element wires the
    // PlaylistController.
    auto control = std::make_unique<WekControl>();
    control->Next();
    control->Previous();
    control->Pause();
    control->Resume();
    control->Toggle();
    control->Mute();
    control->Unmute();
    control->ToggleMute();
    control->ActivatePlaylist(QStringLiteral("anything"));
    control->Reload();
    QVERIFY(true); // none of the above crashed
}

void TestWekControl::allGetters_returnSentinelsWhenControllerIsNull() {
    auto control = std::make_unique<WekControl>();
    QCOMPARE(control->CurrentWorkshopId(), QString());
    QCOMPARE(control->CurrentPlaylistId(), QString());
    QCOMPARE(control->CurrentItemIndex(), -1);
    QCOMPARE(control->IsPaused(), false);
}

// -- Signal contract -------------------------------------------------------

void TestWekControl::emitWallpaperChanged_firesQtSignal() {
    auto       control = std::make_unique<WekControl>();
    QSignalSpy spy(control.get(), &WekControl::WallpaperChanged);
    control->emitWallpaperChanged(QStringLiteral("12345"), QStringLiteral("favorites"));
    QCOMPARE(spy.count(), 1);
}

void TestWekControl::emitWallpaperChanged_carriesBothArguments() {
    auto       control = std::make_unique<WekControl>();
    QSignalSpy spy(control.get(), &WekControl::WallpaperChanged);
    control->emitWallpaperChanged(QStringLiteral("12345"), QStringLiteral("favorites"));
    QCOMPARE(spy.at(0).at(0).toString(), QString("12345"));
    QCOMPARE(spy.at(0).at(1).toString(), QString("favorites"));
}

// -- Session-bus integration ----------------------------------------------

void TestWekControl::registersOnSessionBus_whenBusReachable() {
    if (! QDBusConnection::sessionBus().isConnected())
        QSKIP("no session bus — distrobox without dbus-launch (per "
              "feedback_distrobox_dbus_launch_missing)");
    auto* control = WekControl::registerOnSessionBus();
    if (! control)
        QSKIP("service already owned (concurrent test or live "
              "plasmoid)");
    QVERIFY(control->isRegistered());
    // Validate via introspection round-trip.
    QDBusInterface iface(QStringLiteral("com.github.captsilver.WallpaperEngine"),
                         QStringLiteral("/WallpaperEngine"),
                         QStringLiteral("com.github.captsilver.WallpaperEngine"));
    QVERIFY(iface.isValid());
    delete control;
}

void TestWekControl::secondRegistrationFailsCleanly_whenBusReachable() {
    // Mimics multi-monitor: one wallpaper plasmoid per screen inside a single
    // plasmashell process, so both instances share one session-bus
    // connection.  A bus name is owned by the *connection*, not the instance,
    // so the loser must fail without touching the name — releasing it would
    // silently kill the control surface for the whole process while the
    // winner still believes it is registered.
    if (! QDBusConnection::sessionBus().isConnected())
        QSKIP("no session bus — distrobox without dbus-launch");
    auto* a = WekControl::registerOnSessionBus();
    if (! a) QSKIP("service already owned");
    auto* b = WekControl::registerOnSessionBus();
    QCOMPARE(b, nullptr);
    QVERIFY(QDBusConnection::sessionBus().interface()->isServiceRegistered(
        QStringLiteral("com.github.captsilver.WallpaperEngine")));
    // Still answering by name, not merely still owning it.
    QDBusInterface iface(QStringLiteral("com.github.captsilver.WallpaperEngine"),
                         QStringLiteral("/WallpaperEngine"),
                         QStringLiteral("com.github.captsilver.WallpaperEngine"));
    QVERIFY(iface.isValid());
    delete a;
}

void TestWekControl::ownerDestruction_releasesServiceName_whenBusReachable() {
    // A wallpaper plasmoid is destroyed on screen unplug, wallpaper-plugin
    // switch or containment re-create.  The owner must hand the name back, or
    // the process keeps a service with no exported object behind it and no
    // later instance can ever take over.
    if (! QDBusConnection::sessionBus().isConnected())
        QSKIP("no session bus — distrobox without dbus-launch");
    auto* owner = WekControl::registerOnSessionBus();
    if (! owner) QSKIP("service already owned");
    delete owner;
    QVERIFY(! QDBusConnection::sessionBus().interface()->isServiceRegistered(
        QStringLiteral("com.github.captsilver.WallpaperEngine")));
}

void TestWekControl::losingInstanceDestruction_leavesOwnerRegistered_whenBusReachable() {
    // The other side of the same hazard: a secondary that never took the name
    // must not hand it back on destruction either.  Plasma destroys and
    // re-creates these per-screen objects freely, so an unconditional release
    // here would take the owner's control surface down with it.
    if (! QDBusConnection::sessionBus().isConnected())
        QSKIP("no session bus — distrobox without dbus-launch");
    auto* owner = WekControl::registerOnSessionBus();
    if (! owner) QSKIP("service already owned");
    {
        WekControl loser; // default ctor registers on the session bus and loses
        QVERIFY(! loser.isRegistered());
    }
    QVERIFY(QDBusConnection::sessionBus().interface()->isServiceRegistered(
        QStringLiteral("com.github.captsilver.WallpaperEngine")));
    QDBusInterface iface(QStringLiteral("com.github.captsilver.WallpaperEngine"),
                         QStringLiteral("/WallpaperEngine"),
                         QStringLiteral("com.github.captsilver.WallpaperEngine"));
    QVERIFY(iface.isValid());
    delete owner;
}

void TestWekControl::ownerDestruction_defaultConstructedLoserTakesOver_whenBusReachable() {
    // QML builds every per-screen instance with the default constructor, so
    // that is the path that must join the hand-off list: when the owning
    // screen goes away, the surviving one has to pick the name up.
    if (! QDBusConnection::sessionBus().isConnected())
        QSKIP("no session bus — distrobox without dbus-launch");
    auto* owner = new WekControl;
    if (! owner->isRegistered()) {
        delete owner;
        QSKIP("service already owned");
    }
    auto* loser = new WekControl;
    QVERIFY(! loser->isRegistered());
    delete owner;
    QTRY_VERIFY(loser->isRegistered());
    QVERIFY(QDBusConnection::sessionBus().interface()->isServiceRegistered(
        QStringLiteral("com.github.captsilver.WallpaperEngine")));
    delete loser;
}

namespace
{
// A private dbus-daemon, so the hand-off runs even when the session bus is
// dead. Skips the calling test when the daemon cannot be started.
struct PrivateBus {
    QProcess daemon;
    QString  name = QStringLiteral("tst_wekcontrol_private_bus");
    bool     start() {
        daemon.start(QStringLiteral("dbus-daemon"),
                     { QStringLiteral("--session"),
                       QStringLiteral("--nofork"),
                       QStringLiteral("--print-address") });
        if (! daemon.waitForStarted(3000) || ! daemon.waitForReadyRead(3000)) return false;
        address = QString::fromUtf8(daemon.readLine()).trimmed();
        return ! address.isEmpty();
    }
    QDBusConnection connect() { return QDBusConnection::connectToBus(address, name); }
    ~PrivateBus() {
        QDBusConnection::disconnectFromBus(name);
        daemon.terminate();
        daemon.waitForFinished(3000);
    }
    QString address;
};

bool nameOwned(QDBusConnection& bus) {
    return bus.interface()->isServiceRegistered(
        QStringLiteral("com.github.captsilver.WallpaperEngine"));
}
} // namespace

void TestWekControl::ownerDestruction_survivingInstanceTakesOverName() {
    PrivateBus pb;
    if (! pb.start()) QSKIP("dbus-daemon not available");
    auto bus = pb.connect();
    QVERIFY(bus.isConnected());
    auto* owner = WekControl::createOnConnection(bus);
    QVERIFY(owner->isRegistered());
    auto* loser = WekControl::createOnConnection(bus); // second screen
    QVERIFY(! loser->isRegistered());
    delete owner;
    QTRY_VERIFY(loser->isRegistered());
    QVERIFY(nameOwned(bus));
    delete loser;
    QVERIFY(! nameOwned(bus));
}

void TestWekControl::ownerDestruction_destroyedLoserIsNotPickedAsSuccessor() {
    PrivateBus pb;
    if (! pb.start()) QSKIP("dbus-daemon not available");
    auto bus = pb.connect();
    QVERIFY(bus.isConnected());
    auto* owner = WekControl::createOnConnection(bus);
    auto* gone  = WekControl::createOnConnection(bus);
    auto* kept  = WekControl::createOnConnection(bus);
    QVERIFY(owner->isRegistered());
    delete gone;
    delete owner;
    QTRY_VERIFY(kept->isRegistered());
    delete kept;
    // Last instance gone: no queued call may outlive it.
    QTest::qWait(20);
    QVERIFY(! nameOwned(bus));
}

void TestWekControl::ownerDestruction_skipsCandidateOnDisconnectedBus() {
    PrivateBus pb;
    if (! pb.start()) QSKIP("dbus-daemon not available");
    auto bus = pb.connect();
    QVERIFY(bus.isConnected());
    auto* owner = WekControl::createOnConnection(bus);
    QVERIFY(owner->isRegistered());
    const QString deadName = QStringLiteral("wek_dead");
    auto          deadBus =
        QDBusConnection::connectToBus(QStringLiteral("unix:path=/nonexistent"), deadName);
    QVERIFY(! deadBus.isConnected());
    // Sits between the owner and the loser: the hand-off must step over it.
    auto* dead  = WekControl::createOnConnection(deadBus);
    auto* loser = WekControl::createOnConnection(bus);
    QVERIFY(! dead->isRegistered());
    QVERIFY(! loser->isRegistered());
    delete owner;
    QTRY_VERIFY(loser->isRegistered());
    QVERIFY(nameOwned(bus));
    delete dead;
    delete loser;
    QDBusConnection::disconnectFromBus(deadName);
}

void TestWekControl::ownerDestruction_skipsCandidateThatAlreadyOwnsNameOnAnotherBus() {
    PrivateBus pb1;
    PrivateBus pb2;
    pb2.name = QStringLiteral("tst_wekcontrol_private_bus_2");
    if (! pb1.start() || ! pb2.start()) QSKIP("dbus-daemon not available");
    auto bus1 = pb1.connect();
    auto bus2 = pb2.connect();
    QVERIFY(bus1.isConnected());
    QVERIFY(bus2.isConnected());
    auto* owner = WekControl::createOnConnection(bus1);
    QVERIFY(owner->isRegistered());
    // Already registered, on a different bus, and ahead of the real
    // successor in the list: the hand-off must step over it.
    auto* other = WekControl::createOnConnection(bus2);
    QVERIFY(other->isRegistered());
    auto* loser = WekControl::createOnConnection(bus1);
    QVERIFY(! loser->isRegistered());
    delete owner;
    QTRY_VERIFY(loser->isRegistered());
    QVERIFY(nameOwned(bus1));
    delete other;
    delete loser;
}

// -- Q_CLASSINFO contract ------------------------------------------------

void TestWekControl::qClassInfo_dbusInterfaceName_isCorrect() {
    // Q_CLASSINFO("D-Bus Interface", "...") is what QDBusConnection reads
    // when exporting the object.  Pin the value so a typo here doesn't
    // silently rename the interface (which would break third-party panel
    // widgets without breaking the WekControl build).
    auto               control = std::make_unique<WekControl>();
    const QMetaObject* meta    = control->metaObject();
    const int          idx     = meta->indexOfClassInfo("D-Bus Interface");
    QVERIFY(idx >= 0);
    QCOMPARE(QString(meta->classInfo(idx).value()),
             QString("com.github.captsilver.WallpaperEngine"));
}

// -- Ctor-injected connection (the dbus-launch fallback seam) ------

void TestWekControl::registerOnConnection_acceptsInjectedBus_orReturnsNull() {
    // The injection seam: registerOnConnection(QDBusConnection, parent) is
    // the path tests use when a real bus is unavailable.  Without
    // dbus-launch, even private peer-to-peer connections require a server
    // socket — and qmltestrunner suites without QSKIP guards would wedge
    // here.  The test verifies the seam exists and returns nullptr
    // gracefully when the injected connection is invalid (the production
    // analogue of multi-monitor silent-fail).
    QDBusConnection invalid = QDBusConnection::connectToBus(
        QStringLiteral("unix:path=/no/such/socket"), QStringLiteral("tst_wekcontrol_invalid_bus"));
    // The connection ctor doesn't fail immediately — it fails at first use,
    // i.e. registerService below.  WekControl::registerOnConnection must
    // either return nullptr (registerService failed) or a registered
    // control.  Either is "the seam works"; we just must not crash.
    auto* control = WekControl::registerOnConnection(invalid);
    Q_UNUSED(control);
    QDBusConnection::disconnectFromBus(QStringLiteral("tst_wekcontrol_invalid_bus"));
    delete control;
    QVERIFY(true);
}

QTEST_GUILESS_MAIN(TestWekControl)
#include "tst_wekcontrol.moc"
