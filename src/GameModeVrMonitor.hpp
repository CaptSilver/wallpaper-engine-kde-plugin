#pragma once

#include <QDBusConnection>
#include <QDBusObjectPath>
#include <QDBusServiceWatcher>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariant>
#include <QVariantMap>
#include <functional>
#include <memory>
#include <optional>
#include <string_view>

namespace wekde
{

// Monitors Feral GameMode (via session D-Bus events, zero polling) and active
// VR runtimes (SteamVR / WiVRn / Monado via a lightweight periodic /proc scan
// only while enabled). Exposes individual gameModeActive / vrActive flags plus
// their logical OR (`active`) so main.qml can pause wallpaper rendering while
// gaming or in VR and free GPU time / VRAM.
//
// Starts disabled (`enabled == false`) so no D-Bus subscriptions, initial
// queries, or VR polling timers run until the user's configuration enables it.
class GameModeVrMonitor : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool gameModeActive READ isGameModeActive NOTIFY gameModeActiveChanged)
    Q_PROPERTY(bool vrActive READ isVrActive NOTIFY vrActiveChanged)
    Q_PROPERTY(bool active READ isActive NOTIFY activeChanged)
    Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)

public:
    using VrScanner = std::function<bool()>;

    static constexpr int kDefaultVrPollIntervalMs = 3000;

    explicit GameModeVrMonitor(QObject* parent = nullptr);

    // Injectable constructor for unit tests: accepts a caller-supplied D-Bus
    // connection (which may be disconnected), VR scanner callback, and polling
    // interval so tests never touch real host D-Bus or real /proc.
    GameModeVrMonitor(QDBusConnection bus, VrScanner vrScanner,
                      int vrPollIntervalMs = kDefaultVrPollIntervalMs, QObject* parent = nullptr);

    ~GameModeVrMonitor() override;

    bool isGameModeActive() const { return m_gameModeActive; }
    bool isVrActive() const { return m_vrActive; }
    bool isActive() const { return m_active; }
    bool isEnabled() const { return m_enabled; }
    void setEnabled(bool enabled);

    int  vrPollIntervalMs() const { return m_vrPollIntervalMs; }
    void setVrPollIntervalMs(int intervalMs);

    quint64 currentGameModeEpoch() const { return m_gameModeEpoch; }

    // Pure helpers (unit-testable without D-Bus or real /proc).
    static std::optional<qint64> parseClientCount(const QVariant& value);
    static bool                  isVrRuntimeComm(std::string_view comm);
    static bool                  scanProcForVrRuntime(const QString& procRoot);

signals:
    void gameModeActiveChanged(bool active);
    void vrActiveChanged(bool active);
    void activeChanged(bool active);
    void enabledChanged(bool enabled);

public slots:
    void handlePropertiesChanged(const QString& interfaceName, const QVariantMap& changedProperties,
                                 const QStringList& invalidatedProperties);
    void handleGameRegistered(int pid, const QDBusObjectPath& objectPath);
    void handleGameUnregistered(int pid, const QDBusObjectPath& objectPath);
    void handleGameModeServiceRegistered(const QString& serviceName);
    void handleGameModeServiceUnregistered(const QString& serviceName);
    void handleClientCountQueried(qint64 count, quint64 queryEpoch);
    void pollVrNow();

private:
    void wireDbus();
    void unwireDbus();
    void queryClientCount();
    void setGameModeActive(bool active);
    void setVrActive(bool active);

    bool                                 m_gameModeActive { false };
    bool                                 m_vrActive { false };
    bool                                 m_active { false };
    bool                                 m_enabled { false };
    int                                  m_vrPollIntervalMs { kDefaultVrPollIntervalMs };
    bool                                 m_useSessionBus { true };
    bool                                 m_dbusWired { false };
    std::optional<QDBusConnection>       m_bus;
    std::unique_ptr<QDBusServiceWatcher> m_serviceWatcher;
    quint64                              m_gameModeEpoch { 0 };
    VrScanner                            m_vrScanner;
    QTimer                               m_vrTimer;
};

} // namespace wekde
