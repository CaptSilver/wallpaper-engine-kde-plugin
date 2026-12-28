#pragma once
#include <QObject>
#include <QString>
#include <QtGlobal>
#include <functional>

namespace wekde
{

// Thin C++ wrapper around KNotification — exposes five Q_INVOKABLE slots
// matching the [Event/...] groups in wek.notifyrc. Per-monitor dedup is
// handled here via a process-wide latch keyed on (event, target key) over
// kDefaultDedupWindowMs, so all per-screen plasmoid instances in plasmashell
// collapse duplicate events into one notification while keeping distinct
// per-screen failures separate.
//
// KNotification self-deletes after Plasma's notification daemon processes
// the event; no manual deletion needed in the typical path. A defensive
// closed -> deleteLater connect catches the rare bus-down case.
class WekNotifier : public QObject {
    Q_OBJECT
public:
    struct NotificationPayload {
        QString eventId;
        QString dedupKey;
        QString title;
        QString text;
        QString iconName;
    };
    using SendHook = std::function<void(const NotificationPayload&)>;
    using ClockFn  = std::function<qint64()>;

    static constexpr qint64 kDefaultDedupWindowMs = 2000;

    explicit WekNotifier(QObject* parent = nullptr): QObject(parent) {}

    // Event IDs match the [Event/<id>] groups in wek.notifyrc.
    Q_INVOKABLE void wallpaperLoadFailed(const QString& workshopId, const QString& reason);
    Q_INVOKABLE void playlistAdvanced(const QString& workshopId, const QString& title,
                                      int itemIndex, int totalItems, const QString& playlistName);
    Q_INVOKABLE void assetsMissing(const QString& workshopId, const QString& path);
    Q_INVOKABLE void backendUnavailable(const QString& backendName, const QString& reason);
    Q_INVOKABLE void wallpaperStillPaused();

    // Exposed so the .cpp's anon-ns helper can wrap the C-string in a
    // QString — KNotification::setComponentName takes QString, and
    // QStringLiteral is a preprocessor macro that cannot consume a named
    // constant.
    static constexpr const char* componentNameLiteral() { return kComponentName; }

    // Test hooks — not part of the QML surface. Passing an empty function
    // restores production behaviour (KNotification / steady_clock).
    static void setSendHookForTest(SendHook hook);
    static void setClockForTest(ClockFn clock);
    static void resetDedupStateForTest();

private:
    static void dispatch(const QString& eventId, const QString& dedupKey, const QString& title,
                         const QString& text, const QString& iconName);

    // Component name for KNotification — matches wek.notifyrc filename
    // (without extension).
    static constexpr auto kComponentName = "wek";
};

} // namespace wekde
