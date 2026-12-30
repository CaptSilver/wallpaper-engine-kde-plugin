#pragma once
#include <QObject>
#include <QString>

namespace wekde
{

// One browser context per wallpaper, keyed on its workshop id: its own
// storage directory, its own file:// gate. That used to mean one QML
// `WebEngineProfile {}` built fresh per view -- but Qt never shares a
// context by name, so two profile objects that land on the same
// storageName are two contexts pointed at one on-disk directory, and
// whichever one starts loading second silently stalls (no error, just a
// load that never leaves LoadStartedStatus), wedging that name for the rest
// of the process. Two views can easily want the same wallpaper's profile
// alive at once: the same web wallpaper on two monitors, or a web-to-web
// swap, where main.qml's loader keeps the outgoing backend (and its
// profile) alive until the incoming one draws (up to 25 s). This class
// fixes that by handing every view of a wallpaper the SAME live
// QQuickWebEngineProfile, looked up by workshop id instead of built fresh
// per view.
//
// Callers register a view's lifetime with acquireProfile(workshopId, holder)
// and release it via releaseProfile() (QObject::destroyed on `holder` is
// also wired as an automatic fallback). While any holder is live, any
// pending eviction timer is cancelled; once the last holder leaves, a
// single-shot grace timer (default 60 s, safely above the 25 s max handoff
// overlap) tears down the idle profile and closes Chromium's storage FDs.
//
// The table backing this is a function-local static, not a QML singleton:
// a singleton is per-QQmlEngine, and this plugin runs inside several engines
// in one process (one per containment in plasmashell; qmltestrunner starts a
// fresh engine per test file), so a per-engine table would still let two
// engines build two profiles on one name.
class WebProfileRegistry : public QObject {
    Q_OBJECT
public:
    static constexpr int kDefaultIdleEvictDelayMs = 60000;

    explicit WebProfileRegistry(QObject* parent = nullptr);

    // "wek-wp-" + workshopId with every character outside [A-Za-z0-9_-]
    // removed; "wek-wp-local" when nothing survives (no id, or an id that
    // is entirely punctuation / non-ASCII). Mirrors the sanitizing rule
    // QtWebView.qml used to apply inline.
    static QString storageNameFor(const QString& workshopId);

    // Untracked lookup (backward-compatible): creates the profile on first
    // request and cancels any pending idle eviction without registering a
    // holder. Never two objects for one name.
    Q_INVOKABLE QObject* profileFor(const QString& workshopId);

    // Acquire the shared profile for workshopId on behalf of `holder`.
    // Deduplicated per (storageName, holder) and connected to
    // QObject::destroyed on `holder` so a destroyed view always auto-releases
    // even without an explicit releaseProfile() call. Cancels any pending
    // eviction timer while at least one holder is live. A null `holder` falls
    // back to profileFor(workshopId).
    Q_INVOKABLE QObject* acquireProfile(const QString& workshopId, QObject* holder);

    // Explicitly release `holder`'s claim on workshopId's profile. Idempotent
    // for unknown ids, null holders, or holders not currently registered.
    // When the last holder releases, starts a single-shot idle eviction timer
    // of idleEvictDelayMs().
    Q_INVOKABLE void releaseProfile(const QString& workshopId, QObject* holder);

    // The WebUrlInterceptor bound to that profile's file:// gate, created
    // alongside the profile the first time either is requested for a name.
    Q_INVOKABLE QObject* interceptorFor(const QString& workshopId);

    // Test seam: number of distinct live profiles this process currently holds.
    Q_INVOKABLE int liveProfileCount() const;

    // Test seam: number of live holders currently retaining workshopId's profile.
    Q_INVOKABLE int holderCountFor(const QString& workshopId) const;

    // Grace period (ms) before an unreferenced profile is evicted.
    static int  idleEvictDelayMs();
    static void setIdleEvictDelayMsForTest(int delayMs);
};

} // namespace wekde
