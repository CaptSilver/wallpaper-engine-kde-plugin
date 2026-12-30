#include "WebProfileRegistry.hpp"
#include "WebUrlInterceptor.hpp"

#include <QCoreApplication>
#include <QHash>
#include <QPointer>
#include <QQmlEngine>
#include <QQuickWebEngineProfile>
#include <QTimer>

#include <utility>

namespace wekde
{

namespace
{

struct ProfileEntry {
    QPointer<QQuickWebEngineProfile>         profile;
    QPointer<WebUrlInterceptor>              interceptor;
    QPointer<QTimer>                         evictTimer;
    QHash<QObject*, QMetaObject::Connection> holders;
};

// storage name -> the one live profile for it. Tracked entries are evicted
// after idleEvictDelayMs() once their last holder releases or is destroyed,
// closing Chromium's BrowserContext and open storage FDs. Untracked lookups
// via profileFor() keep their entry alive until a tracked holder acquires
// and later releases it.
QHash<QString, ProfileEntry>& profileTable() {
    static QHash<QString, ProfileEntry> table;
    return table;
}

int& idleEvictDelayMsStorage() {
    static int delayMs = WebProfileRegistry::kDefaultIdleEvictDelayMs;
    return delayMs;
}

// Every QML engine that touches these objects will eventually be torn down
// (a containment closing, a qmltestrunner file finishing) well before the
// profile's storage should stop being valid, so the profile and its
// interceptor are parented to the process instead of any one engine's root.
// qApp is unset only in odd test setups that never construct a
// QCoreApplication; the fallback keeps profileFor() usable there too.
QObject* registryOwner() {
    if (qApp != nullptr) return qApp;
    static QObject fallbackOwner;
    return &fallbackOwner;
}

bool isStorageNameChar(QChar ch) {
    const char16_t u = ch.unicode();
    return (u >= u'A' && u <= u'Z') || (u >= u'a' && u <= u'z') || (u >= u'0' && u <= u'9') ||
           u == u'_' || u == u'-';
}

QHash<QString, ProfileEntry>::iterator ensureEntry(const QString& name) {
    auto& table = profileTable();
    auto  it    = table.find(name);
    if (it != table.end() && ! it->profile.isNull()) return it;
    if (it != table.end()) {
        for (const auto& conn : std::as_const(it->holders)) {
            QObject::disconnect(conn);
        }
        if (! it->interceptor.isNull()) it->interceptor->deleteLater();
        if (! it->evictTimer.isNull()) {
            it->evictTimer->stop();
            it->evictTimer->deleteLater();
        }
        table.erase(it);
    }

    // Qt 6.7 (the supported floor) only has the parent-only constructor,
    // and a fresh QQuickWebEngineProfile starts off-the-record, which is why
    // the name goes in first: while off-the-record the name is merely stored,
    // and clearing offTheRecord afterwards builds the persistent storage once,
    // under the final name. Nothing has used the profile yet, so there is no
    // StoragePartition to be left behind (the "rename a live profile" problem
    // only exists once a view has opened one).
    auto* profile = new QQuickWebEngineProfile(registryOwner());
    profile->setStorageName(name);
    profile->setOffTheRecord(false);
    profile->setHttpCacheType(QQuickWebEngineProfile::DiskHttpCache);
    // 50 MiB is well above any single wallpaper's working set and lets
    // Chromium's LRU evict stale assets instead of the cache growing toward
    // Chromium's own default cap, which scales with free disk space, over a
    // long-running session. localStorage (the persistence clock/weather
    // wallpapers depend on) is a separate quota, unaffected by this cap.
    profile->setHttpCacheMaximumSize(50 * 1024 * 1024);
    QQmlEngine::setObjectOwnership(profile, QQmlEngine::CppOwnership);

    auto* interceptor = new WebUrlInterceptor(registryOwner());
    QQmlEngine::setObjectOwnership(interceptor, QQmlEngine::CppOwnership);
    interceptor->installOn(profile);

    ProfileEntry entry;
    entry.profile     = profile;
    entry.interceptor = interceptor;
    return table.insert(name, std::move(entry));
}

void cancelEviction(ProfileEntry& entry) {
    if (! entry.evictTimer.isNull()) {
        entry.evictTimer->stop();
    }
}

void evictIfIdle(const QString& name, const QTimer* expectedTimer) {
    auto& table = profileTable();
    auto  it    = table.find(name);
    if (it == table.end()) return;
    // Ignore stale timeouts from a timer belonging to an already-evicted entry.
    if (it->evictTimer.data() != expectedTimer) return;
    // Re-acquired during the grace period.
    if (! it->holders.isEmpty()) return;

    ProfileEntry entry = std::move(it.value());
    table.erase(it);

    if (! entry.evictTimer.isNull()) {
        entry.evictTimer->stop();
        entry.evictTimer->deleteLater();
    }
    // Detach the interceptor before tearing down the profile so Chromium never
    // observes a dangling interceptor pointer during BrowserContext shutdown.
    if (! entry.profile.isNull()) {
        entry.profile->setUrlRequestInterceptor(nullptr);
        entry.profile->clearHttpCache();
        entry.profile->deleteLater();
    }
    if (! entry.interceptor.isNull()) {
        entry.interceptor->setWallpaperBaseDir(QString());
        entry.interceptor->deleteLater();
    }
}

void scheduleEviction(const QString& name, ProfileEntry& entry) {
    if (entry.evictTimer.isNull()) {
        auto* timer = new QTimer(registryOwner());
        timer->setSingleShot(true);
        QObject::connect(timer, &QTimer::timeout, timer, [name, timer]() {
            evictIfIdle(name, timer);
        });
        entry.evictTimer = timer;
    }
    entry.evictTimer->start(idleEvictDelayMsStorage());
}

void releaseByStorageName(const QString& name, QObject* holder) {
    if (holder == nullptr) return;
    auto& table = profileTable();
    auto  it    = table.find(name);
    if (it == table.end()) return;

    auto holderIt = it->holders.find(holder);
    if (holderIt == it->holders.end()) return;

    QObject::disconnect(holderIt.value());
    it->holders.erase(holderIt);

    if (it->holders.isEmpty()) {
        scheduleEviction(name, it.value());
    }
}

} // namespace

WebProfileRegistry::WebProfileRegistry(QObject* parent): QObject(parent) {}

QString WebProfileRegistry::storageNameFor(const QString& workshopId) {
    QString sanitized;
    sanitized.reserve(workshopId.size());
    for (const QChar ch : workshopId) {
        if (isStorageNameChar(ch)) sanitized.append(ch);
    }
    return QStringLiteral("wek-wp-") + (sanitized.isEmpty() ? QStringLiteral("local") : sanitized);
}

QObject* WebProfileRegistry::profileFor(const QString& workshopId) {
    auto it = ensureEntry(storageNameFor(workshopId));
    cancelEviction(it.value());
    return it->profile.data();
}

QObject* WebProfileRegistry::acquireProfile(const QString& workshopId, QObject* holder) {
    if (holder == nullptr) return profileFor(workshopId);

    const QString name = storageNameFor(workshopId);
    auto          it   = ensureEntry(name);
    cancelEviction(it.value());

    if (! it->holders.contains(holder)) {
        // Connect with registryOwner() as receiver (not `this`) so automatic
        // release survives transient WebProfileRegistry facade objects and
        // disconnects cleanly during qApp teardown.
        QMetaObject::Connection conn =
            QObject::connect(holder, &QObject::destroyed, registryOwner(), [name, holder]() {
                releaseByStorageName(name, holder);
            });
        it->holders.insert(holder, conn);
    }
    return it->profile.data();
}

void WebProfileRegistry::releaseProfile(const QString& workshopId, QObject* holder) {
    releaseByStorageName(storageNameFor(workshopId), holder);
}

QObject* WebProfileRegistry::interceptorFor(const QString& workshopId) {
    auto it = ensureEntry(storageNameFor(workshopId));
    return it->interceptor.data();
}

int WebProfileRegistry::liveProfileCount() const { return static_cast<int>(profileTable().size()); }

int WebProfileRegistry::holderCountFor(const QString& workshopId) const {
    const auto& table = profileTable();
    const auto  it    = table.constFind(storageNameFor(workshopId));
    if (it == table.constEnd()) return 0;
    return static_cast<int>(it->holders.size());
}

int WebProfileRegistry::idleEvictDelayMs() { return idleEvictDelayMsStorage(); }

void WebProfileRegistry::setIdleEvictDelayMsForTest(int delayMs) {
    idleEvictDelayMsStorage() = delayMs < 0 ? 0 : delayMs;
}

} // namespace wekde
