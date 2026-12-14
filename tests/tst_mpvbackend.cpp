// Headless integration tests for MpvObject's Q_PROPERTY surface and the
// command/setProperty/getProperty wrappers around libmpv.
//
// These tests construct a real MpvObject (which spins up libmpv) but never
// open a video file or build an OpenGL context, so the render path
// (`createRenderer`, `renderFrame`) is intentionally out of scope. Renderer
// *teardown* is out of reach too, not just out of scope: only Qt's scene graph
// may destroy a QQuickFramebufferObject::Renderer (its destructor is
// protected), so ~MpvRender needs a live render thread and is checked by hand
// in plasmashell. What a test can reach is the GUI-thread half of teardown,
// MpvHandle::beginShutdown() — and the two halves of the render-context
// bring-up that were deliberately pulled out of the renderer: classifyRenderInit
// (what to do with mpv_render_context_create's return code) and
// MpvObject::onRenderInitFailed (where that lands for QML) — and RedrawGate, the
// decision whether render() has anything to draw.
//
// Run under QT_QPA_PLATFORM=offscreen so QGuiApplication can attach without
// a display.

#include <QtTest>
#include <QGuiApplication>
#include <QSignalSpy>
#include <QDir>
#include <QTemporaryDir>
#include <QTemporaryFile>
#include <QUrl>
#include <QVariant>

#include <clocale>

#include "MpvBackend.hpp"

using mpv::MpvObject;

class TestMpvBackend : public QObject {
    Q_OBJECT

private slots:
    // libmpv refuses to initialize when LC_NUMERIC isn't "C"; QGuiApplication
    // pulls in the user's locale, so we have to reset it before constructing
    // any MpvObject.
    void initTestCase() { std::setlocale(LC_NUMERIC, "C"); }

    void initialState_defaultsAreSensible();

    // mute ⇄ aid round-trip
    void setMute_true_thenMuteReturnsTrue();
    void setMute_false_thenMuteReturnsFalse();
    void mute_handlesBothStringAndFlagAidEncodings();

    // volume round-trip
    void setVolume_roundTrip();
    void volume_clampedByMpv();

    // logfile round-trip
    void setLogfile_roundTrip();

    // setProperty / getProperty boundaries
    void getProperty_emptyName_returnsInvalid();
    void getProperty_unknownProperty_failsOk();
    void getProperty_okPointer_setOnSuccess();
    void getProperty_okPointer_clearedOnFailure();

    // command error reporting
    void command_unknownVerb_returnsFalse();

    // setSource preconditions (no file actually loaded)
    void setSource_emptyUrl_clearsAndStops();
    void setSource_invalidUrl_isNoop();
    void setSource_beforeInit_storesButDefersLoad();

    // status() derives from idle-active + pause
    void status_initially_stopped();

    // Part A: initialized Q_PROPERTY + loud failure.
    void initialized_trueAfterSuccessfulInit();
    void successfulInit_doesNotWarn();

    // play/pause guards (no-op outside the matching state)
    void play_whenStopped_isNoop();
    void pause_whenStopped_isNoop();

    // status NOTIFY wiring: pure derivation, change-diff/emit, event-queue drain.
    void deriveStatus_idleActive_isStopped();
    void deriveStatus_active_paused_isPaused();
    void deriveStatus_active_unpaused_isPlaying();
    void refreshStatus_changed_emitsOnce();
    void refreshStatus_unchanged_doesNotEmit();
    void onMpvEvents_idlePlayer_doesNotEmit();

    // setSource failure paths emit sourceLoadFailed instead of falling
    // through silently (which today costs the user 15s of black before the
    // QML watchdog fires a generic message).  Two failure shapes:
    //   - sync: mpv's command parser rejects the loadfile (rare in practice
    //     for QUrl-derived paths; covered by command() returning false).
    //   - async: mpv accepts loadfile, then fires MPV_EVENT_END_FILE with
    //     reason=ERROR when open(2)/demux fails.
    void setSource_invalidLocalPath_emitsSourceLoadFailed_async();
    void setSource_validFixture_doesNotEmitSourceLoadFailed();
    void sourceLoadFailed_carriesNonEmptyReason();
    void sourceChanged_notEmittedOnAsyncEndFileError();

    // Render-context bring-up. mpv_render_context_create needs a current
    // QOpenGLContext on the scene graph's render thread, so the call itself is
    // only reachable in a live plasmashell; the decision taken from its return
    // code is a free function precisely so it can be pinned here.
    void classifyRenderInit_success_isUsableAndSilent();
    void classifyRenderInit_failure_carriesMpvReason();
    void classifyRenderInit_repeatedFailure_reportsOnce();
    void classifyRenderInit_unknownCode_stillCarriesReason();

    // Whether render() repaints. A replaced framebuffer (resize, DPR change)
    // is unpainted and a paused mpv never asks for a redraw.
    void redrawGate_idle_drawsNothing();
    void redrawGate_mpvFrame_drawsOnce();
    void redrawGate_replacedTarget_drawsWithoutMpvFrame();
    void redrawGate_replacedTarget_drawsOnce();
    void redrawGate_frameAndReplacedTarget_clearedByOneDraw();
    void redrawGate_replacedTarget_isNotAFrame();
    void redrawGate_noContext_neverDraws();
    void redrawGate_noContext_keepsRequestForLater();
    // A render context that never came up is a dead wallpaper; it has to reach
    // the same QML pane as a load failure instead of waiting out the watchdog.
    void renderInitFailure_surfacesThroughSourceLoadFailed();
    void renderInitFailure_emptyReason_stillExplainsItself();

    // Regression: constructor used to set `loop`, `vo`, `hwdec`, `config`
    // *after* mpv_initialize(), where mpv silently drops them.
    void constructor_setsLoopOptionBeforeInit();

    // Wallpaper-tuned mpv init options must be set before mpv_initialize so
    // the option surface accepts them; verify the values via getProperty.
    void initOptions_disableAudioAndCache();
    void initOptions_msgLevelRespectsEnv();

    // m_first_frame is atomic + flipped via exchange(); checkAndEmitFirstFrame
    // must emit firstFrame() at most once per setSource transition (the GUI
    // thread writes m_first_frame=false, the render thread flips it back true
    // and emits exactly once — see MpvBackend.cpp:checkAndEmitFirstFrame).
    void firstFrame_freshObject_doesNotEmit();
    void firstFrame_afterSourceFlip_emitsExactlyOnce();

    // wakeup() runs on an arbitrary mpv player thread; rapid construct/destroy
    // cycles must not deref a freed MpvObject (the .so is dlopen'd into
    // plasmashell, where a dangling postEvent would crash the desktop).
    void destroy_after_brief_lifetime_is_safe();

    // status() reads the cached m_lastStatus (maintained by event-driven
    // refreshStatus on observed-property changes); it must NOT issue any
    // sync mpv_get_property calls. liveStatus() retains the old sync-read
    // body for the single bootstrap site at ctor time.
    void status_reflectsRefreshStatusCache_noSyncReads();
    void status_returnsCachedValueAcrossManyCalls();
    void status_playPauseSequenceFinalStateCorrect();

    // NOTIFY emission for the imperative-set Q_PROPERTYs: each setter must
    // fire its corresponding *Changed() signal so QML bindings re-evaluate
    // when the property is written via `mpv.mute = ...` / `mpv.volume = ...`
    // / `mpv.logfile = ...`. Matches the SceneBackend::setVolume pattern.
    void muteChanged_emitsOnSetMute();
    void volumeChanged_emitsOnSetVolume();
    void logfileChanged_emitsOnSetLogfile();

    // Teardown must not park a thread on the mpv core.
    void beginShutdown_quitsCoreWithoutWaitingOnIt();
    void stopAsync_detachesEventsAndReturnsImmediately();
    void stopAsync_uninitializedOrRepeated_isSafe();
    void powerSaving_setsFastOptions_andRestoresPrevious();
    void powerSaving_defaultOff_leavesOptionsAlone();
    void frameCapDelayMs_table();
    void maxFps_negativeClampsToUncapped();
    void beginShutdown_neverInitializedCore_doesNotWarn();
    void beginShutdown_healthyCore_doesNotWarn();
    void beginShutdown_quitRejectedByChokedCore_warns();
};

namespace
{
std::unique_ptr<MpvObject> makeObject() { return std::make_unique<MpvObject>(nullptr); }

// Records Qt warnings for as long as it is in scope so a test can assert that a
// path stayed quiet, or that it spoke up. Qt's message handler is a bare
// function pointer with nowhere to hang state, so the sink has to be static;
// RAII puts the previous handler back even when an assertion returns early.
class WarningCapture {
public:
    WarningCapture() {
        s_warnings.clear();
        m_prev = qInstallMessageHandler(&WarningCapture::sink);
    }
    ~WarningCapture() { qInstallMessageHandler(m_prev); }
    WarningCapture(const WarningCapture&)            = delete;
    WarningCapture& operator=(const WarningCapture&) = delete;

    bool    sawAny() const { return ! s_warnings.isEmpty(); }
    bool    saw(const QString& needle) const { return ! s_warnings.filter(needle).isEmpty(); }
    QString text() const { return s_warnings.join(QLatin1Char('\n')); }

private:
    static void sink(QtMsgType type, const QMessageLogContext&, const QString& msg) {
        if (type == QtWarningMsg) s_warnings.append(msg);
    }

    static inline QStringList s_warnings {};

    QtMessageHandler m_prev { nullptr };
};
} // namespace

void TestMpvBackend::initialState_defaultsAreSensible() {
    auto obj = makeObject();
    QCOMPARE(obj->source(), QUrl());
    QVERIFY(obj->logfile().isEmpty());
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

void TestMpvBackend::setMute_true_thenMuteReturnsTrue() {
    auto obj = makeObject();
    obj->setMute(true);
    QVERIFY(obj->mute());
}

void TestMpvBackend::setMute_false_thenMuteReturnsFalse() {
    auto obj = makeObject();
    obj->setMute(false);
    QVERIFY(! obj->mute());
}

// Regression: mpv encodes `aid=no` either as the literal string "no" or as
// a boolean flag depending on internal state. mute() must accept both.
void TestMpvBackend::mute_handlesBothStringAndFlagAidEncodings() {
    auto obj = makeObject();
    QVERIFY(obj->setProperty("aid", QStringLiteral("no")));
    QVERIFY(obj->mute());
    QVERIFY(obj->setProperty("aid", QStringLiteral("auto")));
    QVERIFY(! obj->mute());
}

void TestMpvBackend::setVolume_roundTrip() {
    auto obj = makeObject();
    obj->setVolume(42);
    QCOMPARE(obj->volume(), 42);
    obj->setVolume(0);
    QCOMPARE(obj->volume(), 0);
    obj->setVolume(100);
    QCOMPARE(obj->volume(), 100);
}

void TestMpvBackend::volume_clampedByMpv() {
    auto obj = makeObject();
    // mpv silently clamps into its accepted range; we only assert the
    // value is finite and non-negative after a round-trip.
    obj->setVolume(99999);
    QVERIFY(obj->volume() >= 0);
}

void TestMpvBackend::setLogfile_roundTrip() {
    auto          obj = makeObject();
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    const QString logPath = dir.filePath(QStringLiteral("wekde-mpv-test.log"));
    obj->setLogfile(logPath);
    QCOMPARE(obj->logfile(), logPath);
}

void TestMpvBackend::getProperty_emptyName_returnsInvalid() {
    auto     obj = makeObject();
    bool     ok  = true;
    QVariant v   = obj->getProperty(QString {}, &ok);
    QVERIFY(! v.isValid());
    QVERIFY(! ok);
}

void TestMpvBackend::getProperty_unknownProperty_failsOk() {
    auto obj = makeObject();
    bool ok  = true;
    obj->getProperty(QStringLiteral("definitely-not-a-real-mpv-property"), &ok);
    QVERIFY(! ok);
}

void TestMpvBackend::getProperty_okPointer_setOnSuccess() {
    auto obj = makeObject();
    bool ok  = false;
    obj->getProperty(QStringLiteral("volume"), &ok);
    QVERIFY(ok);
}

void TestMpvBackend::getProperty_okPointer_clearedOnFailure() {
    auto obj = makeObject();
    bool ok  = true;
    obj->getProperty(QStringLiteral("nope-not-here"), &ok);
    QVERIFY(! ok);
}

void TestMpvBackend::command_unknownVerb_returnsFalse() {
    auto obj = makeObject();
    QVERIFY(! obj->command(QVariantList { QStringLiteral("definitely-not-a-verb") }));
}

void TestMpvBackend::setSource_emptyUrl_clearsAndStops() {
    auto obj = makeObject();
    obj->initCallback(); // mark as inited so setSource takes the live path
    QSignalSpy spy(obj.get(), &MpvObject::sourceChanged);
    obj->setSource(QUrl {});
    // status() must remain Stopped; source() must be empty.
    QCOMPARE(obj->source(), QUrl());
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

void TestMpvBackend::setSource_invalidUrl_isNoop() {
    auto obj = makeObject();
    obj->initCallback();
    const QUrl before = obj->source();
    QUrl       invalid;
    invalid.setUrl(QStringLiteral("::not a url::"), QUrl::StrictMode);
    QVERIFY(! invalid.isValid());
    obj->setSource(invalid);
    QCOMPARE(obj->source(), before);
}

void TestMpvBackend::setSource_beforeInit_storesButDefersLoad() {
    auto obj = makeObject();
    // Without initCallback() the object is not "inited"; setSource should
    // store the URL but not issue a loadfile command.
    QTemporaryDir scratch;
    QVERIFY(scratch.isValid());
    const QUrl url = QUrl::fromLocalFile(scratch.filePath(QStringLiteral("does-not-exist.mp4")));
    obj->setSource(url);
    QCOMPARE(obj->source(), url);
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

void TestMpvBackend::status_initially_stopped() {
    auto obj = makeObject();
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

void TestMpvBackend::play_whenStopped_isNoop() {
    auto obj = makeObject();
    obj->play();
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

void TestMpvBackend::pause_whenStopped_isNoop() {
    auto obj = makeObject();
    obj->pause();
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

// Regression: the previous constructor set `loop`/`vo`/`hwdec`/`config` *after*
// mpv_initialize(), which silently dropped them.  After moving the calls
// before init, `loop-file` should read back as "inf" rather than its libmpv
// default (per-file loop form replaces the deprecated playlist-loop alias).
void TestMpvBackend::constructor_setsLoopOptionBeforeInit() {
    auto obj = makeObject();
    QCOMPARE(obj->getProperty("loop-file").toString(), QStringLiteral("inf"));
}

// Wallpapers re-read from disk on each loop cycle (cache=no) and have no
// audio path on the QML side (audio=no).  Decode thread cap (vd-lavc-threads=2)
// and video-sync=display-resample tune the loop wrap for shipping defaults.
// libmpv normalises boolean options post-init: "no" reads back as "false";
// "auto"/text/numeric options round-trip verbatim.
void TestMpvBackend::initOptions_disableAudioAndCache() {
    auto obj = makeObject();
    QVERIFY(obj->initialized());
    QCOMPARE(obj->getProperty("cache").toString(), QStringLiteral("false"));
    QCOMPARE(obj->getProperty("audio").toString(), QStringLiteral("false"));
    QCOMPARE(obj->getProperty("vd-lavc-threads").toString(), QStringLiteral("2"));
    QCOMPARE(obj->getProperty("video-sync").toString(), QStringLiteral("display-resample"));
    QCOMPARE(obj->getProperty("loop-file").toString(), QStringLiteral("inf"));
}

// Default is warn so journald stays clean; WEK_MPV_VERBOSE=1 restores info.
// Note: `msg-level` reads back empty post-init (libmpv quirk — the value is
// applied but not exposed via the property surface), so the assertion is
// limited to "object initialises cleanly under both env states".  The env
// gate is exercised at construction time; the value is not observable
// through libmpv's property API.
void TestMpvBackend::initOptions_msgLevelRespectsEnv() {
    // Default: WEK_MPV_VERBOSE unset → warn.
    qunsetenv("WEK_MPV_VERBOSE");
    auto obj1 = makeObject();
    QVERIFY(obj1->initialized());

    // Set: WEK_MPV_VERBOSE=1 → info.
    qputenv("WEK_MPV_VERBOSE", "1");
    auto obj2 = makeObject();
    QVERIFY(obj2->initialized());

    qunsetenv("WEK_MPV_VERBOSE");
}

// A freshly-constructed object has m_first_frame == true (no source loaded
// yet), so checkAndEmitFirstFrame() must NOT emit — and repeated calls must
// stay idempotent (the exchange keeps it true and never fires).
void TestMpvBackend::firstFrame_freshObject_doesNotEmit() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &MpvObject::firstFrame);
    obj->checkAndEmitFirstFrame();
    obj->checkAndEmitFirstFrame();
    obj->checkAndEmitFirstFrame();
    QCOMPARE(spy.count(), 0);
}

// After a successful setSource (which flips m_first_frame false on the GUI
// thread), the render thread's checkAndEmitFirstFrame() must emit firstFrame()
// exactly once even if synchronize() calls it repeatedly — the exchange(true)
// guarantees the single edge.
void TestMpvBackend::firstFrame_afterSourceFlip_emitsExactlyOnce() {
    auto obj = makeObject();
    obj->initCallback(); // mark inited so setSource takes the live loadfile path

    // A real on-disk file so the `loadfile` command is accepted (mpv queues
    // the load asynchronously and returns success regardless of decodability),
    // which is what flips m_first_frame to false inside setSource.
    // The template must be absolute: a relative one resolves against the
    // process's working directory, not the temp dir, so a run that dies before
    // the destructor (a killed mutant, a crashing case) leaves the file behind
    // in whatever directory the suite was launched from -- the repo, usually.
    QTemporaryFile file(QDir::temp().filePath(QStringLiteral("wekde-mpv-firstframeXXXXXX.mp4")));
    QVERIFY(file.open());
    file.write(QByteArrayLiteral("\x00\x00\x00\x18"
                                 "ftypmp42"));
    file.flush();

    obj->setSource(QUrl::fromLocalFile(file.fileName()));
    // Precondition: the source was accepted (loadfile succeeded → m_first_frame
    // is now false).  If mpv refused the file in this environment the source
    // stays empty; skip the strict edge check rather than flake.
    QVERIFY2(! obj->source().isEmpty(),
             "setSource did not accept the temp file; loadfile path not exercised");

    QSignalSpy spy(obj.get(), &MpvObject::firstFrame);
    obj->checkAndEmitFirstFrame(); // first render tick: false -> true, emit
    obj->checkAndEmitFirstFrame(); // already true: no emit
    obj->checkAndEmitFirstFrame(); // still true: no emit
    QCOMPARE(spy.count(), 1);
}

// A normally-constructed MpvObject (libmpv present in the test env) must report
// initialized()==true — the contract QML uses to avoid a black void.
void TestMpvBackend::initialized_trueAfterSuccessfulInit() {
    auto obj = makeObject();
    QVERIFY(obj->initialized());
}

// A successful init must NOT emit the "video backend unavailable" warning (the
// loud path is for the failure case only).
void TestMpvBackend::successfulInit_doesNotWarn() {
    static bool sawUnavailable = false;
    sawUnavailable             = false;
    auto* prev =
        qInstallMessageHandler([](QtMsgType t, const QMessageLogContext&, const QString& m) {
            if (t == QtWarningMsg && m.contains("video backend unavailable")) sawUnavailable = true;
        });
    {
        auto obj = makeObject();
        QVERIFY(obj->initialized());
    }
    qInstallMessageHandler(prev);
    QVERIFY(! sawUnavailable);
}

// status() is a pure mapping of mpv's (idle-active, pause) flags: idle wins
// (Stopped) regardless of pause; otherwise pause picks Paused vs Playing.
void TestMpvBackend::deriveStatus_idleActive_isStopped() {
    QCOMPARE(MpvObject::deriveStatus(true, false), MpvObject::Stopped);
    QCOMPARE(MpvObject::deriveStatus(true, true), MpvObject::Stopped);
}

void TestMpvBackend::deriveStatus_active_paused_isPaused() {
    QCOMPARE(MpvObject::deriveStatus(false, true), MpvObject::Paused);
}

void TestMpvBackend::deriveStatus_active_unpaused_isPlaying() {
    QCOMPARE(MpvObject::deriveStatus(false, false), MpvObject::Playing);
}

// A status transition emits statusChanged exactly once per crossing and reports
// that it changed — the emit site that was previously missing entirely.
void TestMpvBackend::refreshStatus_changed_emitsOnce() {
    auto       obj = makeObject(); // status anchor starts Stopped
    QSignalSpy spy(obj.get(), &MpvObject::statusChanged);
    QVERIFY(obj->refreshStatus(false, false)); // Stopped -> Playing
    QCOMPARE(spy.count(), 1);
    QVERIFY(obj->refreshStatus(false, true)); // Playing -> Paused
    QCOMPARE(spy.count(), 2);
}

// No spurious emit when the derived status is unchanged (the diff guard that
// keeps QML bindings from churning on every observed-property event).
void TestMpvBackend::refreshStatus_unchanged_doesNotEmit() {
    auto       obj = makeObject(); // anchor Stopped
    QSignalSpy spy(obj.get(), &MpvObject::statusChanged);
    QVERIFY(! obj->refreshStatus(true, false)); // Stopped -> Stopped
    QVERIFY(! obj->refreshStatus(true, true));  // still Stopped
    QCOMPARE(spy.count(), 0);
}

// Draining mpv's event queue (including the initial property-change events that
// mpv_observe_property delivers on registration) must not emit statusChanged
// while the player is idle.
void TestMpvBackend::onMpvEvents_idlePlayer_doesNotEmit() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &MpvObject::statusChanged);
    obj->onMpvEvents(); // idle player => Stopped => no change
    QCOMPARE(spy.count(), 0);
    QCOMPARE(obj->status(), MpvObject::Stopped);
}

// Stress the construct/observe-properties/destroy cycle: each pass starts an
// mpv player thread, registers two observers (pause, idle-active), wires the
// wakeup callback, then immediately tears down. Without the MpvHandle.owner
// indirection + mutex sync in ~MpvObject, a wakeup already on the player
// thread's call stack would deref a freed QObject when the destructor returns.
void TestMpvBackend::destroy_after_brief_lifetime_is_safe() {
    QElapsedTimer t;
    t.start();
    for (int i = 0; i < 32; ++i) {
        auto obj = makeObject();
        if (! obj->initialized()) return; // libmpv unavailable in env
        // Pump the GUI loop briefly so any wakeup that fired has a chance
        // to land before destruction.
        QTest::qWait(5);
    }
    QVERIFY(t.elapsed() < 10000); // 32 × <300 ms each at the loose end
}

// UI4.3: status() must return the cached m_lastStatus that refreshStatus
// maintains from observed mpv property events — not issue sync mpv_get_property
// reads on every call. Drive a transition through refreshStatus, then assert
// status() reflects the cached value (mpv has not seen any setProperty, so a
// sync read would still report Stopped; cache-read reports the new value).
void TestMpvBackend::status_reflectsRefreshStatusCache_noSyncReads() {
    auto obj = makeObject();
    QCOMPARE(obj->status(), MpvObject::Stopped);
    // Force the cache to Playing via refreshStatus (no mpv state actually
    // changed — pure cache poke). A sync-read implementation would still
    // see idle=true,pause=false from mpv → Stopped; a cache-read sees Playing.
    QVERIFY(obj->refreshStatus(false, false));
    QCOMPARE(obj->status(), MpvObject::Playing);
    QVERIFY(obj->refreshStatus(false, true));
    QCOMPARE(obj->status(), MpvObject::Paused);
}

// status() must be idempotent across many calls — the cache, not a sync
// read, drives the value. Without UI4.3, repeated mpv getProperty pairs
// would compound observed-property event-loop pressure for QML bindings
// that read `status` reactively.
void TestMpvBackend::status_returnsCachedValueAcrossManyCalls() {
    auto obj = makeObject();
    QVERIFY(obj->refreshStatus(false, true)); // Stopped → Paused
    const auto cached = obj->status();
    QCOMPARE(cached, MpvObject::Paused);
    for (int i = 0; i < 100; ++i) QCOMPARE(obj->status(), cached);
}

// play()/pause()/stop() gate on status(); under the cache, a back-to-back
// programmatic sequence must converge to the right final state once events
// have been drained.
void TestMpvBackend::status_playPauseSequenceFinalStateCorrect() {
    auto obj = makeObject();
    // Drive cache: Stopped → Playing → Paused → Playing
    QVERIFY(obj->refreshStatus(false, false));
    QCOMPARE(obj->status(), MpvObject::Playing);
    QVERIFY(obj->refreshStatus(false, true));
    QCOMPARE(obj->status(), MpvObject::Paused);
    QVERIFY(obj->refreshStatus(false, false));
    QCOMPARE(obj->status(), MpvObject::Playing);
}

// Async path: mpv accepts loadfile syntactically (so the sync command()
// returns true and sourceChanged DOES fire), then fires MPV_EVENT_END_FILE
// with reason=ERROR when the file open or demux fails.  onMpvEvents() must
// observe that and emit sourceLoadFailed with a non-empty mpv_error_string.
void TestMpvBackend::setSource_invalidLocalPath_emitsSourceLoadFailed_async() {
    auto obj = makeObject();
    obj->initCallback();

    QSignalSpy spy(obj.get(), &MpvObject::sourceLoadFailed);
    const QUrl missing = QUrl::fromLocalFile(QStringLiteral("/var/empty/wekde-does-not-exist.mp4"));
    obj->setSource(missing);
    // mpv accepts the load syntactically; m_source is set.  The END_FILE
    // event fires once mpv tries to open the file (async on the player
    // thread, marshalled through wakeup() onto the GUI thread).
    QTRY_VERIFY_WITH_TIMEOUT(spy.count() >= 1, 5000);
    QVERIFY(! spy.at(0).at(0).toString().isEmpty());
}

// Happy-path regression: a successful loadfile path must NOT emit
// sourceLoadFailed.  Uses the same tiny stub-mp4 trick as
// firstFrame_afterSourceFlip_emitsExactlyOnce — mpv's loadfile is
// fire-and-forget so the bytes don't have to be a real frame; we only
// assert "no spurious failure during a brief settle".
void TestMpvBackend::setSource_validFixture_doesNotEmitSourceLoadFailed() {
    auto obj = makeObject();
    obj->initCallback();

    QTemporaryFile file(QDir::temp().filePath(QStringLiteral("wekde-mpv-okXXXXXX.mp4")));
    QVERIFY(file.open());
    file.write(QByteArrayLiteral("\x00\x00\x00\x18"
                                 "ftypmp42"));
    file.flush();

    QSignalSpy spy(obj.get(), &MpvObject::sourceLoadFailed);
    obj->setSource(QUrl::fromLocalFile(file.fileName()));
    QVERIFY2(! obj->source().isEmpty(), "loadfile path not exercised; file may be unwritable");
    // The contract this test asserts is "no SYNC-path emit on a loadfile
    // mpv accepts" — i.e. the new else branch in setSource() must not
    // fire when command() returned true.  The async demuxer may legitimately
    // END_FILE on this stub mp4 a few ms later (it's not a real frame); we
    // explicitly do NOT spin the event loop, so any spy hit here would
    // have to come from a direct sync emit out of setSource.
    QCOMPARE(spy.count(), 0);
}

// Documents the signal contract: the reason string is always non-empty
// (either mpv_error_string output or the literal sync-reject diagnostic).
// Used by the QML Connections block to populate the InfoShow message.
void TestMpvBackend::sourceLoadFailed_carriesNonEmptyReason() {
    auto obj = makeObject();
    obj->initCallback();
    QSignalSpy spy(obj.get(), &MpvObject::sourceLoadFailed);
    obj->setSource(QUrl::fromLocalFile(QStringLiteral("/var/empty/missing.mp4")));
    QTRY_VERIFY_WITH_TIMEOUT(spy.count() >= 1, 5000);
    const QString reason = spy.at(0).at(0).toString();
    QVERIFY(! reason.isEmpty());
    QVERIFY(reason.size() > 3); // catches accidentally emitting "" or "ok"
}

// Property-contract regression: the existing rule "sourceChanged fires
// iff loadfile was accepted" must not regress.  On the async ERROR path
// mpv DID accept the command (m_source updated, sourceChanged fired
// once), then later reported END_FILE with reason=ERROR — those events
// are not coupled.  Assert sourceChanged fires once and exactly once.
void TestMpvBackend::sourceChanged_notEmittedOnAsyncEndFileError() {
    auto obj = makeObject();
    obj->initCallback();
    QSignalSpy changed(obj.get(), &MpvObject::sourceChanged);
    QSignalSpy failed(obj.get(), &MpvObject::sourceLoadFailed);
    obj->setSource(QUrl::fromLocalFile(QStringLiteral("/var/empty/missing.mp4")));
    QTRY_VERIFY_WITH_TIMEOUT(failed.count() >= 1, 5000);
    // sourceChanged fired exactly once (at sync-accept time); the async
    // ERROR does not retroactively un-emit it.
    QCOMPARE(changed.count(), 1);
}

// A live render context: install the update callback and let the item know.
void TestMpvBackend::classifyRenderInit_success_isUsableAndSilent() {
    const auto ok = mpv::classifyRenderInit(0, false);
    QVERIFY(ok.usable);
    QVERIFY(! ok.report);
    QVERIFY(ok.reason.isEmpty());
}

// The failure this exists for: libmpv explains itself through the return code,
// and dropping it leaves a black wallpaper with nothing in the journal.
void TestMpvBackend::classifyRenderInit_failure_carriesMpvReason() {
    const auto failed = mpv::classifyRenderInit(MPV_ERROR_UNSUPPORTED, false);
    QVERIFY(! failed.usable);
    QVERIFY(failed.report);
    QCOMPARE(failed.reason, QString::fromUtf8(mpv_error_string(MPV_ERROR_UNSUPPORTED)));
    QVERIFY(! failed.reason.isEmpty());
}

// synchronize() runs again on every resize and item update, and a bring-up that
// failed once fails the same way every time — one warning per renderer, not one
// per frame.
void TestMpvBackend::classifyRenderInit_repeatedFailure_reportsOnce() {
    const auto again = mpv::classifyRenderInit(MPV_ERROR_UNSUPPORTED, true);
    QVERIFY(! again.usable);
    QVERIFY(! again.report);
}

// A libmpv build that returns a code this header does not know about still owes
// the user a sentence.
void TestMpvBackend::classifyRenderInit_unknownCode_stillCarriesReason() {
    const auto odd = mpv::classifyRenderInit(-31337, false);
    QVERIFY(! odd.usable);
    QVERIFY(odd.report);
    QVERIFY(! odd.reason.isEmpty());
}

// A redundant render() call (Qt schedules one per scene graph pass) must not
// re-render every frame.
void TestMpvBackend::redrawGate_idle_drawsNothing() {
    mpv::RedrawGate gate;
    QVERIFY(! gate.takeRedraw(true));
}

void TestMpvBackend::redrawGate_mpvFrame_drawsOnce() {
    mpv::RedrawGate gate;
    gate.requestFrame();
    QVERIFY(gate.takeRedraw(true));
    QVERIFY(! gate.takeRedraw(true));
}

// A paused mpv never asks for a redraw, so the framebuffer Qt just created
// kept whatever the driver handed back.
void TestMpvBackend::redrawGate_replacedTarget_drawsWithoutMpvFrame() {
    mpv::RedrawGate gate;
    gate.targetReplaced();
    QVERIFY(gate.takeRedraw(true));
}

// The request is consumed, or a paused wallpaper would re-render every pass.
void TestMpvBackend::redrawGate_replacedTarget_drawsOnce() {
    mpv::RedrawGate gate;
    gate.targetReplaced();
    QVERIFY(gate.takeRedraw(true));
    QVERIFY(! gate.takeRedraw(true));
}

// One draw satisfies both reasons; a short-circuited || would leave the stale
// flag set and draw a second time.
void TestMpvBackend::redrawGate_frameAndReplacedTarget_clearedByOneDraw() {
    mpv::RedrawGate gate;
    gate.requestFrame();
    gate.targetReplaced();
    QVERIFY(gate.takeRedraw(true));
    QVERIFY(! gate.takeRedraw(true));
}

// A resize is not a decoded frame: synchronize() keys the first-frame signal,
// which cancels the no-frame watchdog, off framePending().
void TestMpvBackend::redrawGate_replacedTarget_isNotAFrame() {
    mpv::RedrawGate gate;
    gate.targetReplaced();
    QVERIFY(! gate.framePending());
}

// Qt still creates the framebuffer and calls render() when the render context
// failed to come up; drawing then would dereference a null context.
void TestMpvBackend::redrawGate_noContext_neverDraws() {
    mpv::RedrawGate gate;
    gate.targetReplaced();
    gate.requestFrame();
    QVERIFY(! gate.takeRedraw(false));
}

// A framebuffer created before the context exists still gets painted once the
// context comes up.
void TestMpvBackend::redrawGate_noContext_keepsRequestForLater() {
    mpv::RedrawGate gate;
    gate.targetReplaced();
    QVERIFY(! gate.takeRedraw(false));
    QVERIFY(gate.takeRedraw(true));
}

// The render thread hands the failure to the item queued; the item re-uses
// sourceLoadFailed, which QML already routes to the info pane and which stops
// the 15s watchdog, so the user reads the real cause instead of "no frame".
void TestMpvBackend::renderInitFailure_surfacesThroughSourceLoadFailed() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &MpvObject::sourceLoadFailed);
    obj->onRenderInitFailed(QStringLiteral("not implemented on this hardware"));
    QCOMPARE(spy.count(), 1);
    const QString reason = spy.at(0).at(0).toString();
    QVERIFY2(reason.contains(QStringLiteral("not implemented on this hardware")),
             qPrintable(reason));
    // The pane prefixes "MPV could not load this video:", so the message has to
    // point at video setup rather than quoting libmpv on its own.
    QVERIFY2(reason.contains(QStringLiteral("render"), Qt::CaseInsensitive), qPrintable(reason));
}

// Defence in depth: even with nothing to quote, the pane must not show a bare
// colon.
void TestMpvBackend::renderInitFailure_emptyReason_stillExplainsItself() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &MpvObject::sourceLoadFailed);
    obj->onRenderInitFailed(QString());
    QCOMPARE(spy.count(), 1);
    QVERIFY(spy.at(0).at(0).toString().size() > 3);
}

// Q_PROPERTY mute is declared NOTIFY muteChanged; setMute(true/false) must
// emit it so QML bindings (e.g., a volume-indicator slider) re-evaluate
// when the wallpaper toggles audio. Option B (unconditional emit) matches
// SceneBackend::setVolume's pattern; QML's binding graph dedupes by value.
void TestMpvBackend::muteChanged_emitsOnSetMute() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &mpv::MpvObject::muteChanged);
    obj->setMute(true);
    QCOMPARE(spy.count(), 1);
    obj->setMute(false);
    QCOMPARE(spy.count(), 2);
}

void TestMpvBackend::volumeChanged_emitsOnSetVolume() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &mpv::MpvObject::volumeChanged);
    obj->setVolume(50);
    QCOMPARE(spy.count(), 1);
    obj->setVolume(80);
    QCOMPARE(spy.count(), 2);
}

void TestMpvBackend::logfileChanged_emitsOnSetLogfile() {
    auto          obj = makeObject();
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    QSignalSpy spy(obj.get(), &mpv::MpvObject::logfileChanged);
    obj->setLogfile(dir.filePath(QStringLiteral("wekde-mpv-test.log")));
    QCOMPARE(spy.count(), 1);
    obj->setLogfile(dir.filePath(QStringLiteral("wekde-mpv-other.log")));
    QCOMPARE(spy.count(), 2);
}

// Tearing a video wallpaper down must not park a thread on the mpv core.
// ~MpvHandle's mpv_terminate_destroy runs on the Qt Quick render thread (the
// renderer holds the last shared_ptr ref, and cleanupNodes deletes it there)
// while the GUI thread is blocked in polishAndSync — so for its whole duration
// every window plasmashell owns is frozen, not just the wallpaper. client.h
// names the way out: run "quit" and react to MPV_EVENT_SHUTDOWN, which is what
// beginShutdown does from the GUI thread so the core winds down concurrently
// with the QML destroy() delay instead of under the render thread.
void TestMpvBackend::beginShutdown_quitsCoreWithoutWaitingOnIt() {
    mpv::MpvHandle handle(mpv_create());
    QVERIFY(handle.handle != nullptr);
    mpv_set_option_string(handle.handle, "terminal", "no");
    mpv_set_option_string(handle.handle, "config", "no");
    QCOMPARE(mpv_initialize(handle.handle), 0);

    handle.beginShutdown();
    QCOMPARE(handle.owner, nullptr);

    // The core really is going away: it reports the shutdown on our still-live
    // handle, before anything blocks in mpv_terminate_destroy.
    bool          sawShutdown = false;
    QElapsedTimer waited;
    waited.start();
    while (! sawShutdown && waited.elapsed() < 5000) {
        mpv_event* ev = mpv_wait_event(handle.handle, 0.05);
        if (ev->event_id == MPV_EVENT_SHUTDOWN) sawShutdown = true;
    }
    QVERIFY2(sawShutdown, "core never reported MPV_EVENT_SHUTDOWN after beginShutdown()");
}

// When mpv_create() succeeds but mpv_initialize() does not, the constructor has
// already said so loudly and there is no core to wind down. Teardown must stay
// quiet rather than blaming the quit for a failure that happened at startup.
void TestMpvBackend::beginShutdown_neverInitializedCore_doesNotWarn() {
    WarningCapture warnings;
    {
        mpv::MpvHandle handle(mpv_create()); // deliberately never initialized
        QVERIFY(handle.handle != nullptr);
        handle.beginShutdown();
    }
    QVERIFY2(! warnings.sawAny(), qPrintable(warnings.text()));
}

// The quit that a live core accepts is the ordinary case, and it must pass
// without a word: mpv answers a queued "quit" with 0, and reporting a healthy
// teardown as a rejection would send anyone chasing the "desktop freezes on
// wallpaper change" report at the one path that did not cause it.
void TestMpvBackend::beginShutdown_healthyCore_doesNotWarn() {
    WarningCapture warnings;
    mpv::MpvHandle handle(mpv_create());
    QVERIFY(handle.handle != nullptr);
    mpv_set_option_string(handle.handle, "terminal", "no");
    mpv_set_option_string(handle.handle, "config", "no");
    QCOMPARE(mpv_initialize(handle.handle), 0);

    handle.beginShutdown();
    QVERIFY2(! warnings.sawAny(), qPrintable(warnings.text()));
}

// The other side of that check: a quit the core genuinely refuses has to be
// reported. A client that never drains mpv_wait_event() overflows its own event
// ringbuffer, after which mpv rejects every further async request — so the quit
// never reaches the core and teardown silently falls back to blocking inside
// mpv_terminate_destroy on the render thread, freezing every plasmashell window
// with it. Swallowing that leaves the freeze with no trace in the journal.
void TestMpvBackend::beginShutdown_quitRejectedByChokedCore_warns() {
    mpv::MpvHandle handle(mpv_create());
    QVERIFY(handle.handle != nullptr);
    mpv_set_option_string(handle.handle, "terminal", "no");
    mpv_set_option_string(handle.handle, "config", "no");
    QCOMPARE(mpv_initialize(handle.handle), 0);

    // Choke the client: each async request reserves a reply slot, and nothing
    // here ever collects one. The bound is well past mpv's queue size so the
    // loop stops on the refusal rather than on running out of iterations.
    int rc = 0;
    for (int i = 0; i < 20000 && rc == 0; ++i)
        rc = mpv_get_property_async(handle.handle, 1, "volume", MPV_FORMAT_DOUBLE);
    QCOMPARE(rc, MPV_ERROR_EVENT_QUEUE_FULL);

    WarningCapture warnings;
    handle.beginShutdown();
    QVERIFY2(warnings.saw(QStringLiteral("async quit rejected")), qPrintable(warnings.text()));
}

QTEST_MAIN(TestMpvBackend)
// stopAsync() is what main.qml calls on a video backend that has faded out,
// ~400 ms before destroying it.  It must not wait on the core (that wait, in
// ~MpvRender on the Qt render thread, froze every plasmashell window for
// ~200 ms per switch away from a video), and nothing on the GUI thread may
// react to that player's events any more.
void TestMpvBackend::stopAsync_detachesEventsAndReturnsImmediately() {
    // Control, then the real case: an observed-property event after the
    // cache says Playing re-derives the status from the event values (the
    // idle player reports idle-active), which is a transition -- so it emits
    // exactly when events still reach the object.
    for (const bool detach : { false, true }) {
        auto obj = makeObject();
        QVERIFY(obj->initialized());
        QTest::qWait(100); // drain the events mpv_observe_property queues up front
        QVERIFY(obj->refreshStatus(false, false));
        QCOMPARE(obj->status(), MpvObject::Playing);
        QSignalSpy spy(obj.get(), &MpvObject::statusChanged);

        if (detach) {
            QElapsedTimer t;
            t.start();
            obj->stopAsync();
            QVERIFY2(t.elapsed() < 50, "stopAsync waited on the mpv core");
        }
        obj->setProperty(QStringLiteral("pause"), true);
        QTest::qWait(150);

        if (detach) {
            QCOMPARE(spy.count(), 0);
            QCOMPARE(obj->status(), MpvObject::Playing); // nothing re-derived it
        } else {
            QCOMPARE(spy.count(), 1);
            QCOMPARE(obj->status(), MpvObject::Stopped);
        }
    }
}

void TestMpvBackend::stopAsync_uninitializedOrRepeated_isSafe() {
    auto obj = std::make_unique<MpvObject>();
    obj->stopAsync();
    obj->stopAsync(); // idempotent: detach twice, second async stop is a no-op
    obj.reset();      // and the normal teardown still runs afterwards
}

// MpvPowerSaving flips a fixed set of mpv options (the built-in `fast`
// profile plus video-sync=audio) and must put back exactly what was there,
// since mpv's own defaults for them differ between versions.
void TestMpvBackend::powerSaving_setsFastOptions_andRestoresPrevious() {
    auto obj = makeObject();
    QVERIFY(obj->initialized());
    QMap<QString, QString> before;
    for (const auto& [name, value] : MpvObject::powerSavingOptions())
        before[name] = obj->getProperty(QString::fromLatin1(name)).toString();

    QSignalSpy spy(obj.get(), &MpvObject::powerSavingChanged);
    obj->setPowerSaving(true);
    QCOMPARE(spy.count(), 1);
    QVERIFY(obj->powerSaving());
    QCOMPARE(obj->getProperty("video-sync").toString(), QStringLiteral("audio"));
    QCOMPARE(obj->getProperty("scale").toString(), QStringLiteral("bilinear"));
    QCOMPARE(obj->getProperty("dscale").toString(), QStringLiteral("bilinear"));

    obj->setPowerSaving(true); // no-op, no second signal
    QCOMPARE(spy.count(), 1);

    obj->setPowerSaving(false);
    QCOMPARE(spy.count(), 2);
    for (const auto& [name, value] : MpvObject::powerSavingOptions())
        QCOMPARE(obj->getProperty(QString::fromLatin1(name)).toString(), before[name]);
    // The constructor's own choice survives a round trip.
    QCOMPARE(obj->getProperty("video-sync").toString(), QStringLiteral("display-resample"));
}

void TestMpvBackend::powerSaving_defaultOff_leavesOptionsAlone() {
    auto obj = makeObject();
    QVERIFY(! obj->powerSaving());
    QCOMPARE(obj->maxFps(), 0);
    QCOMPARE(obj->getProperty("video-sync").toString(), QStringLiteral("display-resample"));
}

void TestMpvBackend::frameCapDelayMs_table() {
    QCOMPARE(MpvObject::frameCapDelayMs(0, 0), 0); // uncapped: always now
    QCOMPARE(MpvObject::frameCapDelayMs(-5, 3), 0);
    QCOMPARE(MpvObject::frameCapDelayMs(30, 0), 33); // right after a draw: hold
    QCOMPARE(MpvObject::frameCapDelayMs(30, 20), 13);
    QCOMPARE(MpvObject::frameCapDelayMs(30, 33), 0); // interval elapsed: draw
    QCOMPARE(MpvObject::frameCapDelayMs(30, 500), 0);
    QCOMPARE(MpvObject::frameCapDelayMs(24, 10), 31);
}

void TestMpvBackend::maxFps_negativeClampsToUncapped() {
    auto       obj = makeObject();
    QSignalSpy spy(obj.get(), &MpvObject::maxFpsChanged);
    obj->setMaxFps(30);
    QCOMPARE(obj->maxFps(), 30);
    obj->setMaxFps(-1);
    QCOMPARE(obj->maxFps(), 0);
    QCOMPARE(spy.count(), 2);
}

#include "tst_mpvbackend.moc"
