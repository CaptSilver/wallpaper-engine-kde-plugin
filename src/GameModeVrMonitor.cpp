#include "GameModeVrMonitor.hpp"

#include <QDBusError>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>
#include <QDebug>
#include <QFile>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <limits>
#include <unistd.h>

namespace wekde
{

namespace
{

constexpr const char* kGameModeService         = "com.feralinteractive.GameMode";
constexpr const char* kGameModePath            = "/com/feralinteractive/GameMode";
constexpr const char* kGameModeInterface       = "com.feralinteractive.GameMode";
constexpr const char* kDbusPropertiesInterface = "org.freedesktop.DBus.Properties";

// Active VR compositors / OpenXR runtime daemons (all <= 14 chars so they
// never truncate under Linux's 15-byte TASK_COMM_LEN in /proc/<pid>/comm).
// Launchers and idle frontends (steam, alvr_dashboard) are deliberately
// excluded: ALVR and Steam Link both spin up vrcompositor while a headset
// session is actually active.
constexpr std::array<std::string_view, 3> kVrRuntimeComms = {
    "vrcompositor",
    "wivrn-server",
    "monado-service",
};

bool isAllAsciiDigits(const char* name) {
    if (name == nullptr || *name == '\0') return false;
    for (const auto* p = reinterpret_cast<const unsigned char*>(name); *p != '\0'; ++p) {
        if (*p < '0' || *p > '9') return false;
    }
    return true;
}

std::string_view trimTrailingLineEndings(std::string_view s) {
    while (! s.empty() && (s.back() == '\n' || s.back() == '\r')) {
        s.remove_suffix(1);
    }
    return s;
}

std::optional<std::string_view> readCommFile(int procDirFd, const char* pidName, char* buf,
                                             size_t bufSize) {
    const size_t pidLen = std::strlen(pidName);
    if (pidLen == 0 || pidLen > 20) return std::nullopt;

    char relPath[32];
    std::memcpy(relPath, pidName, pidLen);
    std::memcpy(relPath + pidLen, "/comm", 6);

    const int fd = ::openat(procDirFd, relPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return std::nullopt;

    ssize_t n = 0;
    do {
        n = ::read(fd, buf, bufSize);
    } while (n < 0 && errno == EINTR);
    ::close(fd);

    if (n <= 0) return std::nullopt;
    return trimTrailingLineEndings(std::string_view(buf, static_cast<size_t>(n)));
}

} // namespace

GameModeVrMonitor::GameModeVrMonitor(QObject* parent)
    : QObject(parent), m_vrScanner([] {
          return scanProcForVrRuntime(QStringLiteral("/proc"));
      }) {
    m_vrTimer.setSingleShot(false);
    connect(&m_vrTimer, &QTimer::timeout, this, &GameModeVrMonitor::pollVrNow);
}

GameModeVrMonitor::GameModeVrMonitor(QDBusConnection bus, VrScanner vrScanner, int vrPollIntervalMs,
                                     QObject* parent)
    : QObject(parent),
      m_vrPollIntervalMs(std::max(vrPollIntervalMs, 1)),
      m_useSessionBus(false),
      m_bus(std::move(bus)),
      m_vrScanner(std::move(vrScanner)) {
    m_vrTimer.setSingleShot(false);
    connect(&m_vrTimer, &QTimer::timeout, this, &GameModeVrMonitor::pollVrNow);
}

GameModeVrMonitor::~GameModeVrMonitor() {
    m_vrTimer.stop();
    unwireDbus();
}

void GameModeVrMonitor::setEnabled(bool enabled) {
    if (m_enabled == enabled) return;
    m_enabled = enabled;

    if (enabled) {
        emit enabledChanged(true);
        wireDbus();
        pollVrNow();
        m_vrTimer.start(m_vrPollIntervalMs);
        return;
    }

    m_vrTimer.stop();
    unwireDbus();
    ++m_gameModeEpoch;

    const bool gmEdge     = m_gameModeActive;
    const bool vrEdge     = m_vrActive;
    const bool activeEdge = m_active;
    m_gameModeActive      = false;
    m_vrActive            = false;
    m_active              = false;

    emit enabledChanged(false);
    if (gmEdge) emit gameModeActiveChanged(false);
    if (vrEdge) emit vrActiveChanged(false);
    if (activeEdge) emit activeChanged(false);
}

void GameModeVrMonitor::setVrPollIntervalMs(int intervalMs) {
    const int clamped = std::max(intervalMs, 1);
    if (m_vrPollIntervalMs == clamped) return;
    m_vrPollIntervalMs = clamped;
    if (m_vrTimer.isActive()) m_vrTimer.setInterval(m_vrPollIntervalMs);
}

std::optional<qint64> GameModeVrMonitor::parseClientCount(const QVariant& value) {
    if (! value.isValid()) return std::nullopt;
    const QVariant inner = (value.typeId() == qMetaTypeId<QDBusVariant>())
                               ? value.value<QDBusVariant>().variant()
                               : value;
    if (! inner.isValid()) return std::nullopt;

    switch (inner.typeId()) {
    case QMetaType::SChar:
    case QMetaType::Short:
    case QMetaType::Int:
    case QMetaType::Long:
    case QMetaType::LongLong: return inner.toLongLong();
    case QMetaType::UChar:
    case QMetaType::UShort:
    case QMetaType::UInt:
    case QMetaType::ULong:
    case QMetaType::ULongLong: {
        const quint64 u = inner.toULongLong();
        if (u > static_cast<quint64>(std::numeric_limits<qint64>::max())) return std::nullopt;
        return static_cast<qint64>(u);
    }
    default: return std::nullopt;
    }
}

bool GameModeVrMonitor::isVrRuntimeComm(std::string_view comm) {
    return std::any_of(kVrRuntimeComms.begin(), kVrRuntimeComms.end(), [comm](std::string_view v) {
        return v == comm;
    });
}

bool GameModeVrMonitor::scanProcForVrRuntime(const QString& procRoot) {
    if (procRoot.isEmpty()) return false;
    const QByteArray rootBytes = QFile::encodeName(procRoot);

    std::unique_ptr<DIR, decltype(&::closedir)> dir(::opendir(rootBytes.constData()), &::closedir);
    if (! dir) return false;
    const int rootFd = ::dirfd(dir.get());
    if (rootFd < 0) return false;

    char buf[64];
    while (const dirent* ent = ::readdir(dir.get())) {
        if (! isAllAsciiDigits(ent->d_name)) continue;
        const auto comm = readCommFile(rootFd, ent->d_name, buf, sizeof(buf));
        if (comm.has_value() && isVrRuntimeComm(*comm)) return true;
    }
    return false;
}

void GameModeVrMonitor::wireDbus() {
    if (m_dbusWired) return;
    if (m_useSessionBus) {
        m_bus.emplace(QDBusConnection::sessionBus());
    }
    if (! m_bus.has_value() || ! m_bus->isConnected()) {
        qWarning("wekde::GameModeVrMonitor: session D-Bus unavailable; "
                 "GameMode detection disabled");
        return;
    }

    const bool propsOk =
        m_bus->connect(QString::fromLatin1(kGameModeService),
                       QString::fromLatin1(kGameModePath),
                       QString::fromLatin1(kDbusPropertiesInterface),
                       QStringLiteral("PropertiesChanged"),
                       this,
                       SLOT(handlePropertiesChanged(QString, QVariantMap, QStringList)));
    if (! propsOk) {
        qWarning("wekde::GameModeVrMonitor: could not subscribe to "
                 "com.feralinteractive.GameMode PropertiesChanged");
    }

    const bool regOk = m_bus->connect(QString::fromLatin1(kGameModeService),
                                      QString::fromLatin1(kGameModePath),
                                      QString::fromLatin1(kGameModeInterface),
                                      QStringLiteral("GameRegistered"),
                                      this,
                                      SLOT(handleGameRegistered(int, QDBusObjectPath)));
    if (! regOk) {
        qWarning("wekde::GameModeVrMonitor: could not subscribe to "
                 "com.feralinteractive.GameMode.GameRegistered");
    }

    const bool unregOk = m_bus->connect(QString::fromLatin1(kGameModeService),
                                        QString::fromLatin1(kGameModePath),
                                        QString::fromLatin1(kGameModeInterface),
                                        QStringLiteral("GameUnregistered"),
                                        this,
                                        SLOT(handleGameUnregistered(int, QDBusObjectPath)));
    if (! unregOk) {
        qWarning("wekde::GameModeVrMonitor: could not subscribe to "
                 "com.feralinteractive.GameMode.GameUnregistered");
    }

    m_serviceWatcher = std::make_unique<QDBusServiceWatcher>(
        QString::fromLatin1(kGameModeService),
        *m_bus,
        QDBusServiceWatcher::WatchForRegistration | QDBusServiceWatcher::WatchForUnregistration,
        this);
    connect(m_serviceWatcher.get(),
            &QDBusServiceWatcher::serviceRegistered,
            this,
            &GameModeVrMonitor::handleGameModeServiceRegistered);
    connect(m_serviceWatcher.get(),
            &QDBusServiceWatcher::serviceUnregistered,
            this,
            &GameModeVrMonitor::handleGameModeServiceUnregistered);

    m_dbusWired = true;
    queryClientCount();
}

void GameModeVrMonitor::unwireDbus() {
    if (! m_dbusWired) return;
    m_dbusWired = false;

    if (m_bus.has_value() && m_bus->isConnected()) {
        m_bus->disconnect(QString::fromLatin1(kGameModeService),
                          QString::fromLatin1(kGameModePath),
                          QString::fromLatin1(kDbusPropertiesInterface),
                          QStringLiteral("PropertiesChanged"),
                          this,
                          SLOT(handlePropertiesChanged(QString, QVariantMap, QStringList)));
        m_bus->disconnect(QString::fromLatin1(kGameModeService),
                          QString::fromLatin1(kGameModePath),
                          QString::fromLatin1(kGameModeInterface),
                          QStringLiteral("GameRegistered"),
                          this,
                          SLOT(handleGameRegistered(int, QDBusObjectPath)));
        m_bus->disconnect(QString::fromLatin1(kGameModeService),
                          QString::fromLatin1(kGameModePath),
                          QString::fromLatin1(kGameModeInterface),
                          QStringLiteral("GameUnregistered"),
                          this,
                          SLOT(handleGameUnregistered(int, QDBusObjectPath)));
    }
    m_serviceWatcher.reset();
}

void GameModeVrMonitor::queryClientCount() {
    if (! m_dbusWired || ! m_bus.has_value() || ! m_bus->isConnected()) return;

    QDBusMessage getCount =
        QDBusMessage::createMethodCall(QString::fromLatin1(kGameModeService),
                                       QString::fromLatin1(kGameModePath),
                                       QString::fromLatin1(kDbusPropertiesInterface),
                                       QStringLiteral("Get"));
    // Never D-Bus-activate gamemoded if it isn't already running; if a game
    // starts it later, m_serviceWatcher fires serviceRegistered.
    getCount.setAutoStartService(false);
    getCount << QString::fromLatin1(kGameModeInterface) << QStringLiteral("ClientCount");

    const quint64 queryEpoch = m_gameModeEpoch;
    auto*         watcher    = new QDBusPendingCallWatcher(m_bus->asyncCall(getCount), this);
    connect(watcher,
            &QDBusPendingCallWatcher::finished,
            this,
            [this, queryEpoch](QDBusPendingCallWatcher* w) {
                w->deleteLater();
                QDBusPendingReply<QDBusVariant> reply = *w;
                if (! reply.isValid()) {
                    const QDBusError err = reply.error();
                    if (err.type() != QDBusError::ServiceUnknown &&
                        err.name() != QLatin1String("org.freedesktop.DBus.Error.NameHasNoOwner")) {
                        qWarning("wekde::GameModeVrMonitor: Properties.Get(ClientCount) failed "
                                 "(%s)",
                                 qUtf8Printable(err.message()));
                    }
                    return;
                }
                const auto count = parseClientCount(reply.value().variant());
                if (! count.has_value()) {
                    qWarning("wekde::GameModeVrMonitor: Properties.Get(ClientCount) returned "
                             "non-integer value");
                    return;
                }
                handleClientCountQueried(*count, queryEpoch);
            });
}

void GameModeVrMonitor::handlePropertiesChanged(const QString&     interfaceName,
                                                const QVariantMap& changedProperties,
                                                const QStringList& invalidatedProperties) {
    if (interfaceName != QLatin1String(kGameModeInterface)) return;

    const auto it = changedProperties.constFind(QStringLiteral("ClientCount"));
    if (it != changedProperties.constEnd()) {
        const auto count = parseClientCount(*it);
        if (! count.has_value()) return;
        ++m_gameModeEpoch;
        setGameModeActive(*count > 0);
        return;
    }

    if (invalidatedProperties.contains(QStringLiteral("ClientCount"))) {
        queryClientCount();
    }
}

void GameModeVrMonitor::handleGameRegistered(int /*pid*/, const QDBusObjectPath& /*objectPath*/) {
    ++m_gameModeEpoch;
    setGameModeActive(true);
}

void GameModeVrMonitor::handleGameUnregistered(int /*pid*/, const QDBusObjectPath& /*objectPath*/) {
    queryClientCount();
}

void GameModeVrMonitor::handleGameModeServiceRegistered(const QString& /*serviceName*/) {
    ++m_gameModeEpoch;
    queryClientCount();
}

void GameModeVrMonitor::handleGameModeServiceUnregistered(const QString& /*serviceName*/) {
    ++m_gameModeEpoch;
    setGameModeActive(false);
}

void GameModeVrMonitor::handleClientCountQueried(qint64 count, quint64 queryEpoch) {
    if (queryEpoch != m_gameModeEpoch) return;
    setGameModeActive(count > 0);
}

void GameModeVrMonitor::pollVrNow() {
    const bool detected = m_vrScanner ? m_vrScanner() : false;
    setVrActive(detected);
}

void GameModeVrMonitor::setGameModeActive(bool active) {
    if (m_gameModeActive == active) return;
    m_gameModeActive      = active;
    const bool nextActive = m_gameModeActive || m_vrActive;
    const bool activeEdge = (m_active != nextActive);
    m_active              = nextActive;
    emit gameModeActiveChanged(active);
    if (activeEdge) emit activeChanged(nextActive);
}

void GameModeVrMonitor::setVrActive(bool active) {
    if (m_vrActive == active) return;
    m_vrActive            = active;
    const bool nextActive = m_gameModeActive || m_vrActive;
    const bool activeEdge = (m_active != nextActive);
    m_active              = nextActive;
    emit vrActiveChanged(active);
    if (activeEdge) emit activeChanged(nextActive);
}

} // namespace wekde
