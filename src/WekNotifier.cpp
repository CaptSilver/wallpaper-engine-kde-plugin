#include "WekNotifier.hpp"
#include <KLocalizedString>
#include <KNotification>
#include <chrono>
#include <map>
#include <mutex>
#include <utility>

namespace wekde
{

namespace
{
// Component name resolves to the same string the KF6 daemon expects to find
// `wek.notifyrc` under.  KNotification::setComponentName takes a QString, and
// QStringLiteral wraps a literal at preprocessor time — it cannot consume a
// `constexpr auto kComponentName = "wek"` symbol.  QString::fromUtf8 over the
// static `const char*` produces the same QString at one extra (tiny) cost per
// notification.
inline QString componentName() { return QString::fromUtf8(WekNotifier::componentNameLiteral()); }

using DedupKey = std::pair<QString, QString>;

struct DedupState {
    std::mutex                 mutex;
    std::map<DedupKey, qint64> lastSentMs;
    WekNotifier::SendHook      sendHook;
    WekNotifier::ClockFn       clock;
};

DedupState& dedupState() {
    static DedupState instance;
    return instance;
}

qint64 steadyNowMs() {
    using namespace std::chrono;
    return static_cast<qint64>(
        duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count());
}

qint64 currentTimeMs() {
    WekNotifier::ClockFn clock;
    {
        std::lock_guard<std::mutex> lock(dedupState().mutex);
        clock = dedupState().clock;
    }
    return clock ? clock() : steadyNowMs();
}

WekNotifier::SendHook copySendHook() {
    std::lock_guard<std::mutex> lock(dedupState().mutex);
    return dedupState().sendHook;
}

// Process-wide dedup latch: every per-screen plasmoid instance lives in one
// plasmashell process, so suppressing matching (eventId, dedupKey) calls
// inside kDefaultDedupWindowMs collapses multi-monitor bursts without hiding
// distinct failures on secondary screens.
bool shouldEmit(const QString& eventId, const QString& dedupKey) {
    const qint64                now = currentTimeMs();
    auto&                       s   = dedupState();
    std::lock_guard<std::mutex> lock(s.mutex);
    std::erase_if(s.lastSentMs, [now](const auto& entry) {
        const qint64 elapsed = now - entry.second;
        return elapsed < 0 || elapsed >= WekNotifier::kDefaultDedupWindowMs;
    });
    const DedupKey key { eventId, dedupKey };
    if (s.lastSentMs.contains(key)) return false;
    s.lastSentMs.emplace(key, now);
    return true;
}
} // namespace

void WekNotifier::setSendHookForTest(SendHook hook) {
    std::lock_guard<std::mutex> lock(dedupState().mutex);
    dedupState().sendHook = std::move(hook);
}

void WekNotifier::setClockForTest(ClockFn clock) {
    std::lock_guard<std::mutex> lock(dedupState().mutex);
    dedupState().clock = std::move(clock);
}

void WekNotifier::resetDedupStateForTest() {
    std::lock_guard<std::mutex> lock(dedupState().mutex);
    dedupState().lastSentMs.clear();
}

void WekNotifier::dispatch(const QString& eventId, const QString& dedupKey, const QString& title,
                           const QString& text, const QString& iconName) {
    if (! shouldEmit(eventId, dedupKey)) return;
    if (auto hook = copySendHook()) {
        hook(NotificationPayload { eventId, dedupKey, title, text, iconName });
        return;
    }
    auto* notification = new KNotification(eventId);
    notification->setComponentName(componentName());
    notification->setTitle(title);
    notification->setText(text);
    notification->setIconName(iconName);
    // Defensive: if KNotification errors on sendEvent (rare; bus down), delete
    // to prevent leak.  KF6 6.x KNotification::closed() takes no parameter.
    QObject::connect(notification, &KNotification::closed, notification, &QObject::deleteLater);
    notification->sendEvent();
}

void WekNotifier::wallpaperLoadFailed(const QString& workshopId, const QString& reason) {
    dispatch(
        QStringLiteral("wallpaperLoadFailed"),
        workshopId,
        i18nc("@title notification, wallpaper failed to load", "Wallpaper could not be loaded"),
        i18nc("@info notification, %1=workshop id, %2=reason",
              "Workshop entry %1 — %2",
              workshopId,
              reason),
        QStringLiteral("dialog-warning"));
}

void WekNotifier::playlistAdvanced(const QString& workshopId, const QString& title, int itemIndex,
                                   int totalItems, const QString& playlistName) {
    dispatch(
        QStringLiteral("playlistAdvanced"),
        workshopId,
        i18nc("@title notification, %1=playlist name", "Wallpaper changed in %1", playlistName),
        i18nc("@info notification, %1=wallpaper title, %2=item index, %3=total items",
              "%1 (item %2 of %3)",
              title,
              itemIndex,
              totalItems),
        QStringLiteral("preferences-desktop-wallpaper"));
}

void WekNotifier::assetsMissing(const QString& workshopId, const QString& path) {
    dispatch(QStringLiteral("assetsMissing"),
             workshopId,
             i18nc("@title notification, wallpaper assets missing", "Wallpaper assets missing"),
             i18nc("@info notification, %1=workshop id, %2=path",
                   "Workshop %1 — expected file not found at %2. "
                   "Re-subscribe from Steam Workshop, or remove from playlist.",
                   workshopId,
                   path),
             QStringLiteral("dialog-warning"));
}

void WekNotifier::backendUnavailable(const QString& backendName, const QString& reason) {
    dispatch(QStringLiteral("backendUnavailable"),
             backendName,
             i18nc("@title notification, wallpaper backend not available",
                   "Wallpaper backend not available"),
             i18nc("@info notification, %1=backend name, %2=reason",
                   "%1 backend disabled: %2",
                   backendName,
                   reason),
             QStringLiteral("dialog-error"));
}

void WekNotifier::wallpaperStillPaused() {
    dispatch(QStringLiteral("wallpaperStillPaused"),
             QString(),
             i18nc("@title notification, wallpaper still paused after restart",
                   "Wallpaper still paused"),
             i18nc("@info notification, wallpaper still paused after restart",
                   "The wallpaper was paused before the last restart and is still paused."),
             QStringLiteral("media-playback-pause"));
}

} // namespace wekde
