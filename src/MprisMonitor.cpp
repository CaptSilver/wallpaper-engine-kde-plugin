#include "MprisMonitor.hpp"

#include <QDBusInterface>
#include <QDBusObjectPath>
#include <QDBusMessage>
#include <QDBusPendingCall>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusReply>
#include <QDBusVariant>
#include <QImage>
#include <QNetworkReply>
#include <QThreadPool>
#include <QSet>
#include <QUrl>
#include <QDebug>
#include <QLoggingCategory>
#include <algorithm>
#include <chrono>
#include <cmath>

using namespace wekde;

// Qt's default logging category disables debug-level output out of the box
// (isDebugEnabled() is false with no rules file or QT_LOGGING_RULES set at
// all) — a bare qDebug() connection trace never reaches the journal in a
// normal plasmashell session. Route it through a named category at Info
// level instead, the way the renderer's wekdeScene category already does.
Q_LOGGING_CATEGORY(lcWekMpris, "wekde.mpris")

static const char* MPRIS_PREFIX    = "org.mpris.MediaPlayer2.";
static const char* MPRIS_PATH      = "/org/mpris/MediaPlayer2";
static const char* MPRIS_PLAYER_IF = "org.mpris.MediaPlayer2.Player";
static const char* DBUS_PROPS_IF   = "org.freedesktop.DBus.Properties";
// Generation stamped onto each cover-fetch reply so onArtDownloaded can tell a
// current reply from one issued for a track that has already gone by.
static const char* ART_GEN_PROPERTY = "wekArtGeneration";

int wekde::toPlaybackState(const QString& status) {
    if (status == "Playing") return 1;
    if (status == "Paused") return 2;
    return 0; // Stopped or unknown
}

QString wekde::mprisPlayerShortName(const QString& service) {
    const QString prefix = QString::fromLatin1(MPRIS_PREFIX);
    if (service.startsWith(prefix)) return service.mid(prefix.size());
    return service;
}

QString wekde::mprisPlayerBaseName(const QString& service) {
    QString         shortName = mprisPlayerShortName(service);
    const QString   marker    = QStringLiteral(".instance");
    const qsizetype idx       = shortName.indexOf(marker, 0, Qt::CaseInsensitive);
    if (idx >= 0) shortName.truncate(idx);
    return shortName;
}

QString wekde::normalizeMprisPlayerFilter(const QString& filter) {
    QString       trimmed = filter.trimmed();
    const QString prefix  = QString::fromLatin1(MPRIS_PREFIX);
    if (trimmed.startsWith(prefix, Qt::CaseInsensitive)) {
        trimmed = trimmed.mid(prefix.size()).trimmed();
    }
    return trimmed;
}

bool wekde::mprisPlayerMatchesFilter(const QString& service, const QString& filter) {
    const QString prefix = QString::fromLatin1(MPRIS_PREFIX);
    if (! service.startsWith(prefix)) return false;
    const QString shortName = service.mid(prefix.size());
    if (shortName.isEmpty()) return false;

    const QString norm = normalizeMprisPlayerFilter(filter);
    if (norm.isEmpty()) return true;
    if (shortName.compare(norm, Qt::CaseInsensitive) == 0) return true;
    return shortName.startsWith(norm + QStringLiteral(".instance"), Qt::CaseInsensitive);
}

QStringList wekde::mprisAvailablePlayersFromNames(const QStringList& busNames) {
    const QString prefix = QString::fromLatin1(MPRIS_PREFIX);
    QSet<QString> seenLower;
    QStringList   players;
    for (const QString& name : busNames) {
        if (! name.startsWith(prefix)) continue;
        const QString base = mprisPlayerBaseName(name);
        if (base.isEmpty()) continue;
        const QString key = base.toLower();
        if (seenLower.contains(key)) continue;
        seenLower.insert(key);
        players << base;
    }
    std::sort(players.begin(), players.end(), [](const QString& a, const QString& b) {
        return a.compare(b, Qt::CaseInsensitive) < 0;
    });
    return players;
}

bool wekde::mprisShouldRescanOnPlaybackSignal(const QString& interface, const QVariantMap& changed,
                                              int activePlaybackState) {
    if (activePlaybackState == 1) return false;
    if (interface != MPRIS_PLAYER_IF) return false;
    if (! changed.contains(QStringLiteral("PlaybackStatus"))) return false;
    return toPlaybackState(changed.value(QStringLiteral("PlaybackStatus")).toString()) == 1;
}

QString wekde::mapShortcutToMpris(const QString& name) {
    // Lowercase comparison — WE shortcut names are author-chosen and mixed case.
    const QString n = name.toLower();
    // Canonical control names (wallpapers that follow the WE "bplay/bnext/bprev"
    // convention map 1:1).  Plus numeric aliases used by solar system (3662790108)
    // — b11 = next track, b12 = previous track (per project.json:
    // "下一首 Next" / "上一首 Previous" labels).  If more wallpapers show up
    // with different conventions this map grows; unknown names fall through
    // to the scene event bus so scripts can still self-handle them.
    if (n == "bplay" || n == "bplaypause" || n == "bpause" || n == "playpause") return "PlayPause";
    if (n == "bplayonly" || n == "play") return "Play";
    if (n == "bstop" || n == "stop") return "Stop";
    if (n == "bnext" || n == "next" || n == "b11") return "Next";
    if (n == "bprev" || n == "bprevious" || n == "previous" || n == "b12") return "Previous";
    return {};
}

void MprisMonitor::invokePlayer(const QString& method) {
    // Lazy-engage on first use so wallpapers without media-control
    // SceneScripts don't pay the 1Hz position-poll cost. Repeated calls
    // are cheap (ensureEngaged is idempotent).
    ensureEngaged();
    if (method.isEmpty() || m_activeService.isEmpty()) return;
    // Only allow the well-known MPRIS2 Player methods — defense against a
    // compromised scene JS smuggling arbitrary DBus calls through the shim.
    static const QSet<QString> allowed { "PlayPause", "Play", "Pause", "Stop", "Next", "Previous" };
    if (! allowed.contains(method)) {
        qWarning() << "MprisMonitor::invokePlayer: rejecting non-allowlisted method" << method;
        return;
    }
    QDBusMessage msg =
        QDBusMessage::createMethodCall(m_activeService, MPRIS_PATH, MPRIS_PLAYER_IF, method);
    // Async send — we don't need the reply, just the side effect.
    m_sessionBus.asyncCall(msg);
}

bool MprisMonitor::invokeShortcut(const QString& name) {
    QString method = mapShortcutToMpris(name);
    if (method.isEmpty()) return false;
    invokePlayer(method);
    return true;
}

MprisMetadata wekde::parseMprisMetadata(const QVariantMap& meta) {
    MprisMetadata out;
    out.title           = meta.value("xesam:title").toString();
    QStringList artists = meta.value("xesam:artist").toStringList();
    out.artist          = artists.isEmpty() ? QString() : artists.join(", ");
    out.album           = meta.value("xesam:album").toString();
    out.albumArtist     = meta.value("xesam:albumArtist").toStringList().join(", ");
    out.genres          = meta.value("xesam:genre").toStringList().join(", ");
    out.artUrl          = meta.value("mpris:artUrl").toString();
    // An object path on the bus; plain-map callers (tests) may pass a string.
    const QVariant trackId = meta.value("mpris:trackid");
    out.trackId  = trackId.canConvert<QDBusObjectPath>() ? trackId.value<QDBusObjectPath>().path()
                                                         : trackId.toString();
    out.duration = meta.value("mpris:length", 0).toLongLong() / 1e6; // µs → s
    return out;
}

int wekde::mprisPlayerRank(const QString& service, bool playing) {
    static const QString browserIntegration =
        QStringLiteral("org.mpris.MediaPlayer2.plasma-browser-integration");
    return (playing ? 2 : 0) + (service == browserIntegration ? 1 : 0);
}

bool wekde::mprisScanCandidateBetter(int rank, int index, int bestRank, int bestIndex) {
    if (bestIndex < 0) return true;
    return rank > bestRank || (rank == bestRank && index < bestIndex);
}

QString wekde::mprisEffectiveArtUrl(const QString& prevTrack, const QString& prevArt,
                                    const QString& newTrack, const QString& newArt) {
    if (newArt.isEmpty() && newTrack == prevTrack) return prevArt;
    return newArt;
}

MprisArtUrlKind wekde::classifyArtUrl(const QString& artUrl) {
    if (artUrl.isEmpty()) return MprisArtUrlKind::Empty;
    QUrl url(artUrl);
    if (url.isLocalFile()) return MprisArtUrlKind::LocalFile;
    if (url.scheme() == "http" || url.scheme() == "https") return MprisArtUrlKind::Http;
    return MprisArtUrlKind::Unknown;
}

MprisMonitor::MprisMonitor(QQuickItem* parent)
    : QQuickItem(parent), m_sessionBus(QDBusConnection::sessionBus()) {
    // Defer all D-Bus watching + position polling to the first time a
    // wallpaper actually uses media controls. Wallpapers that don't call
    // invokeShortcut / invokePlayer (the vast majority) avoid the 1Hz
    // poll + persistent PropertiesChanged subscription. ensureEngaged()
    // takes care of the lazy hook-up when needed.
    m_pool.setMaxThreadCount(1);
    // Inactivity bound on cover fetches. A CDN that accepts the connection and
    // then goes quiet would otherwise hold the request open for the life of the
    // wallpaper, and the palette would sit on the previous track forever.
    m_nam.setTransferTimeout(std::chrono::seconds(10));
}

MprisMonitor::~MprisMonitor() {
    // Drop anything not yet started, then block until the running album-art
    // decode finishes, so no pool lambda can call back into this QObject after
    // it is destroyed. clear() keeps the worst case to one in-progress decode
    // rather than the whole queue: this runs on the compositor thread during
    // teardown.
    m_pool.clear();
    m_pool.waitForDone();
}

void MprisMonitor::setPreferredPlayer(const QString& player) {
    const QString normalized = wekde::normalizeMprisPlayerFilter(player);
    if (m_preferredPlayer == normalized) return;
    m_preferredPlayer = normalized;
    emit preferredPlayerChanged(m_preferredPlayer);

    if (! m_engaged) return;

    if (! m_activeService.isEmpty() &&
        ! wekde::mprisPlayerMatchesFilter(m_activeService, m_preferredPlayer)) {
        disconnectFromPlayer();
    }
    if (m_activeService.isEmpty() || m_preferredPlayer.isEmpty()) {
        findActivePlayer();
    }
}

void MprisMonitor::refreshAvailablePlayers() {
    if (! m_sessionBus.isConnected()) return;
    const quint64 gen     = ++m_availableGen;
    QDBusMessage  listMsg = QDBusMessage::createMethodCall(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames");
    auto* watcher = new QDBusPendingCallWatcher(m_sessionBus.asyncCall(listMsg), this);
    connect(
        watcher, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher* w) {
            w->deleteLater();
            if (gen != m_availableGen) return;
            QDBusPendingReply<QStringList> reply = *w;
            if (! reply.isValid()) return;
            const QStringList next = wekde::mprisAvailablePlayersFromNames(reply.value());
            if (next != m_availablePlayers) {
                m_availablePlayers = next;
                emit availablePlayersChanged(m_availablePlayers);
            }
        });
}

void MprisMonitor::ensureEngaged() {
    if (m_engaged) return;
    if (! m_sessionBus.isConnected()) {
        qWarning("MprisMonitor: cannot connect to session D-Bus");
        return;
    }
    m_engaged = true;

    // Watch for MPRIS player services appearing/disappearing
    m_sessionBus.connect("org.freedesktop.DBus",
                         "/org/freedesktop/DBus",
                         "org.freedesktop.DBus",
                         "NameOwnerChanged",
                         this,
                         SLOT(handleNameOwnerChanged(QString, QString, QString)));

    // Watch PlaybackStatus announcements from any MPRIS player so a newly
    // playing player can take over while the currently bound player is paused
    // or stopped (e.g. Spotify starting while plasma-browser-integration sits
    // paused on an open browser tab).
    m_sessionBus.connect(QString(),
                         MPRIS_PATH,
                         DBUS_PROPS_IF,
                         "PropertiesChanged",
                         this,
                         SLOT(handleAnyPlayerPropertiesChanged(QString, QVariantMap, QStringList)));

    // Position polling timer (1 Hz while playing)
    m_positionTimer.setInterval(1000);
    connect(&m_positionTimer, &QTimer::timeout, this, &MprisMonitor::pollPosition);

    // Find any already-running player
    findActivePlayer();
}

void MprisMonitor::findActivePlayer(bool onlyIfPlaying) {
    // Async fan-out/fan-in.  Start a new scan generation so any late replies
    // from a previous (now-superseded) scan are ignored — e.g. when an active
    // player vanishes and re-triggers this while an earlier scan is still in
    // flight.
    const quint64 gen            = ++m_scanGeneration;
    const bool    requirePlaying = onlyIfPlaying && ! m_activeService.isEmpty();
    m_scanPending                = 0;
    m_scanBest.clear();
    m_scanBestRank = -1;

    QDBusMessage listMsg = QDBusMessage::createMethodCall(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames");
    auto* listWatcher = new QDBusPendingCallWatcher(m_sessionBus.asyncCall(listMsg), this);
    connect(listWatcher,
            &QDBusPendingCallWatcher::finished,
            this,
            [this, gen, requirePlaying](QDBusPendingCallWatcher* w) {
                w->deleteLater();
                if (gen != m_scanGeneration) return; // superseded by a newer scan
                QDBusPendingReply<QStringList> reply = *w;
                if (! reply.isValid()) return;

                // Collect MPRIS-prefixed names matching the filter, preserving
                // ListNames order so the first-seen preference (when nothing is
                // "Playing") is stable regardless of async reply arrival order.
                QStringList players;
                for (const QString& name : reply.value()) {
                    if (wekde::mprisPlayerMatchesFilter(name, m_preferredPlayer)) players << name;
                }
                if (players.isEmpty()) return;

                m_scanPending   = players.size();
                m_scanBestIndex = -1;
                for (int i = 0; i < players.size(); ++i) {
                    const QString name = players.at(i);
                    QDBusMessage  statusMsg =
                        QDBusMessage::createMethodCall(name, MPRIS_PATH, DBUS_PROPS_IF, "Get");
                    statusMsg << QString(MPRIS_PLAYER_IF) << QStringLiteral("PlaybackStatus");
                    auto* sw = new QDBusPendingCallWatcher(m_sessionBus.asyncCall(statusMsg), this);
                    connect(sw,
                            &QDBusPendingCallWatcher::finished,
                            this,
                            [this, gen, requirePlaying, i, name](QDBusPendingCallWatcher* sw2) {
                                sw2->deleteLater();
                                if (gen != m_scanGeneration) return; // superseded
                                QDBusPendingReply<QVariant> statusReply = *sw2;
                                const bool playing = statusReply.isValid() &&
                                                     statusReply.value().toString() == "Playing";
                                if (! requirePlaying || playing) {
                                    const int  rank   = wekde::mprisPlayerRank(name, playing);
                                    const bool better = wekde::mprisScanCandidateBetter(
                                        rank, i, m_scanBestRank, m_scanBestIndex);
                                    if (better) {
                                        m_scanBestIndex = i;
                                        m_scanBest      = name;
                                        m_scanBestRank  = rank;
                                    }
                                }

                                if (--m_scanPending <= 0 && ! m_scanBest.isEmpty()) {
                                    connectToPlayer(m_scanBest);
                                }
                            });
                }
            });
}

void MprisMonitor::connectToPlayer(const QString& service) {
    if (m_activeService == service) return;
    disconnectFromPlayer();

    m_activeService = service;
    m_sessionBus.connect(service,
                         MPRIS_PATH,
                         DBUS_PROPS_IF,
                         "PropertiesChanged",
                         this,
                         SLOT(handlePropertiesChanged(QString, QVariantMap, QStringList)));

    m_mediaAvailable = true;
    emit mediaAvailableChanged(true);

    fetchAllProperties();
    qCInfo(lcWekMpris) << "MprisMonitor: connected to" << service;
}

void MprisMonitor::disconnectFromPlayer() {
    if (m_activeService.isEmpty()) return;
    m_sessionBus.disconnect(m_activeService,
                            MPRIS_PATH,
                            DBUS_PROPS_IF,
                            "PropertiesChanged",
                            this,
                            SLOT(handlePropertiesChanged(QString, QVariantMap, QStringList)));
    m_activeService.clear();
    // Pending property and position replies belong to the player we leave. The
    // in-flight poll's reply is dropped now, so its flag must not stay set and
    // block the next player's polling.
    ++m_connGeneration;
    m_pollPending = false;
    m_positionTimer.stop();
    // Reset state-edge dedup. Mirrors the art-URL reset below: the dedup
    // fields are bound to the previous connection's lifetime, not the
    // wallpaper's, and an initial reply from a new player whose Playing
    // state happens to match the previous player's would otherwise be
    // swallowed by the `state != m_playbackState` guard in
    // applyPlaybackStatus(). Use sentinel -1 (not 0=Stopped) so the
    // first reply always emits, regardless of value.
    m_playbackState = -1;
    m_lastPosition  = 0;
    m_duration      = 0;
    // Reset the art-URL dedup tracker. Without this, reconnecting to a
    // different MPRIS player whose first art URL happens to match the
    // previous player's m_lastArtUrl silently dedups and the thumbnail
    // never updates. m_lastArtUrl + m_artUrlEverProcessed are bound to
    // the previous connection's lifetime, not the wallpaper's.
    m_lastArtUrl.clear();
    m_lastTrackKey.clear();
    m_artUrlEverProcessed = false;
    // Art already in flight belongs to the player we are leaving: without this
    // a decode or cover fetch from player A repaints on top of player B.
    supersedeArt();
    if (m_mediaAvailable) {
        m_mediaAvailable = false;
        emit mediaAvailableChanged(false);
    }
}

void MprisMonitor::applyPlaybackStatus(const QString& status) {
    const int state = toPlaybackState(status);
    if (state != m_playbackState) {
        const bool wasPlaying = (m_playbackState == 1);
        m_playbackState       = state;
        emit playbackStateChanged(state);
        if (state == 1) {
            m_positionTimer.start();
        } else {
            m_positionTimer.stop();
            // When the active player pauses or stops, yield to another
            // matching player if one is actively playing — without letting a
            // paused higher-ranked player (like plasma-browser-integration)
            // hijack focus when nothing else is playing.
            if (wasPlaying && m_engaged && ! m_activeService.isEmpty()) {
                findActivePlayer(/*onlyIfPlaying=*/true);
            }
        }
    }
}

void MprisMonitor::applyMetadata(const QVariantMap& meta) {
    auto md    = parseMprisMetadata(meta);
    m_duration = md.duration;
    emit propertiesChanged(md.title, md.artist, md.album, md.albumArtist, md.genres, m_duration);
    // plasma-browser-integration gives every track the constant trackid
    // .../1337, so the title and artist are what tell its tracks apart.
    const QString trackKey = md.trackId + QChar(0x1f) + md.title + QChar(0x1f) + md.artist;
    const QString artUrl = mprisEffectiveArtUrl(m_lastTrackKey, m_lastArtUrl, trackKey, md.artUrl);
    m_lastTrackKey       = trackKey;
    if (artUrl != m_lastArtUrl || ! m_artUrlEverProcessed) {
        m_lastArtUrl          = artUrl;
        m_artUrlEverProcessed = true;
        processArtUrl(artUrl);
    }
}

// Issue an async org.freedesktop.DBus.Properties.Get(MPRIS_PLAYER_IF, prop)
// against the active player. The reply is delivered on a later event-loop turn
// (so a hung player never blocks the GUI thread) and routed to `onReply` with
// the unwrapped property QVariant. Returns the watcher (parented to `this`, so
// it self-cleans) or nullptr when there's no active service.
template<class Fn>
static QDBusPendingCallWatcher*
asyncGetProperty(QObject* parent, QDBusConnection& bus, const QString& service, const QString& path,
                 const QString& iface, const QString& prop, Fn onReply) {
    if (service.isEmpty()) return nullptr;
    QDBusMessage msg = QDBusMessage::createMethodCall(service, path, DBUS_PROPS_IF, "Get");
    msg << iface << prop;
    auto* watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg), parent);
    QObject::connect(
        watcher, &QDBusPendingCallWatcher::finished, parent, [onReply](QDBusPendingCallWatcher* w) {
            QDBusPendingReply<QVariant> reply = *w;
            if (reply.isValid()) onReply(reply.value());
            w->deleteLater();
        });
    return watcher;
}

void MprisMonitor::fetchAllProperties() {
    const QString service = m_activeService;
    const quint64 gen     = m_connGeneration;

    // PlaybackStatus — async; the reply may arrive after a later event-loop turn.
    asyncGetProperty(this,
                     m_sessionBus,
                     service,
                     MPRIS_PATH,
                     MPRIS_PLAYER_IF,
                     "PlaybackStatus",
                     [this, gen](const QVariant& v) {
                         if (gen != m_connGeneration) return;
                         applyPlaybackStatus(v.toString());
                     });

    // Metadata — async; unmarshal the QDBusArgument before handing to the
    // shared applyMetadata helper.
    asyncGetProperty(this,
                     m_sessionBus,
                     service,
                     MPRIS_PATH,
                     MPRIS_PLAYER_IF,
                     "Metadata",
                     [this, gen](const QVariant& v) {
                         if (gen != m_connGeneration) return;
                         applyMetadata(qdbus_cast<QVariantMap>(v.value<QDBusArgument>()));
                     });

    // Position — async; emits its own timelineChanged when it lands.
    asyncGetProperty(this,
                     m_sessionBus,
                     service,
                     MPRIS_PATH,
                     MPRIS_PLAYER_IF,
                     "Position",
                     [this, gen](const QVariant& v) {
                         if (gen != m_connGeneration) return;
                         m_lastPosition = v.toLongLong() / 1e6;
                         emit timelineChanged(m_lastPosition, m_duration, m_playbackState);
                     });
}

void MprisMonitor::handlePropertiesChanged(const QString& interface, const QVariantMap& changed,
                                           const QStringList& /*invalidated*/) {
    if (interface != MPRIS_PLAYER_IF) return;

    if (changed.contains("PlaybackStatus")) {
        applyPlaybackStatus(changed["PlaybackStatus"].toString());
    }

    if (changed.contains("Metadata")) {
        // handlePropertiesChanged may be invoked from tests with a plain
        // QVariantMap wrapper (not a real QDBusArgument).  Handle both: if it's
        // a QDBusArgument, unmarshal via qdbus_cast; otherwise take the map
        // directly.  The unmarshalled map is then handed to applyMetadata,
        // shared with the fetchAllProperties async-reply path.
        QVariantMap     meta;
        const QVariant& v = changed["Metadata"];
        if (v.canConvert<QDBusArgument>()) {
            meta = qdbus_cast<QVariantMap>(v.value<QDBusArgument>());
        }
        if (meta.isEmpty()) {
            meta = v.toMap();
        }
        applyMetadata(meta);
    }
}

void MprisMonitor::handleAnyPlayerPropertiesChanged(const QString&     interface,
                                                    const QVariantMap& changed,
                                                    const QStringList& /*invalidated*/) {
    if (! wekde::mprisShouldRescanOnPlaybackSignal(interface, changed, m_playbackState)) return;
    findActivePlayer(/*onlyIfPlaying=*/true);
}

void MprisMonitor::handleNameOwnerChanged(const QString& name, const QString& oldOwner,
                                          const QString& newOwner) {
    Q_UNUSED(oldOwner)
    if (! name.startsWith(MPRIS_PREFIX)) return;

    if (name == m_activeService && newOwner.isEmpty()) {
        // Our active player vanished — try to find another matching player
        disconnectFromPlayer();
        findActivePlayer();
        return;
    }

    if (! wekde::mprisPlayerMatchesFilter(name, m_preferredPlayer)) return;

    if (! newOwner.isEmpty() && m_activeService.isEmpty()) {
        // New matching player appeared and we have no active one
        connectToPlayer(name);
    } else if (! newOwner.isEmpty() && name != m_activeService &&
               wekde::mprisPlayerRank(name, false) >
                   wekde::mprisPlayerRank(m_activeService, false)) {
        // A player preferred on name alone (plasma-browser-integration, which
        // often registers just after the browser's own player): rescan so the
        // ranking can move to it if it is playing.
        findActivePlayer();
    }
}

void MprisMonitor::pollPosition() {
    if (m_activeService.isEmpty()) return;
    // Skip if a previous poll is still in flight — a slow/hung player must not
    // let the 1Hz timer pile up overlapping Get(Position) calls.
    if (m_pollPending) return;

    QDBusMessage msg =
        QDBusMessage::createMethodCall(m_activeService, MPRIS_PATH, DBUS_PROPS_IF, "Get");
    msg << QString(MPRIS_PLAYER_IF) << QStringLiteral("Position");
    const quint64 gen = m_connGeneration;
    m_pollPending     = true;
    auto* watcher     = new QDBusPendingCallWatcher(m_sessionBus.asyncCall(msg), this);
    connect(
        watcher, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher* w) {
            // A stale reply must not clear the flag of a poll started since.
            const bool current = gen == m_connGeneration;
            if (current) m_pollPending = false;
            QDBusPendingReply<QVariant> reply = *w;
            if (current && reply.isValid()) {
                m_lastPosition = reply.value().toLongLong() / 1e6;
                emit timelineChanged(m_lastPosition, m_duration, m_playbackState);
            }
            w->deleteLater();
        });
}

quint64 MprisMonitor::supersedeArt() {
    // Bump before the abort: abort() can deliver finished() right here, and
    // onArtDownloaded must already see that reply as stale.
    const quint64 gen = ++m_artGeneration;
    if (m_artReply) m_artReply->abort();
    m_artReply = nullptr;
    return gen;
}

void MprisMonitor::processArtUrl(const QString& artUrl) {
    // Every dispatch supersedes what came before it, including the two kinds
    // that answer immediately: an artless track emits "no art" on the spot, and
    // the previous track's decode or cover fetch must not paint over it
    // afterwards. Nothing downstream reconciles — the QML side just forwards
    // the signal edge — so the last emit is what the wallpaper keeps.
    const quint64 gen = supersedeArt();
    switch (classifyArtUrl(artUrl)) {
    case MprisArtUrlKind::Empty:
    case MprisArtUrlKind::Unknown: emit thumbnailChanged(false, {}, QImage()); return;
    case MprisArtUrlKind::LocalFile: {
        const QString localPath = QUrl(artUrl).toLocalFile();
        m_pool.start([this, localPath, gen]() {
            QImage img(localPath); // decode off the compositor thread
            if (img.isNull()) {
                QMetaObject::invokeMethod(
                    this,
                    [this, gen]() {
                        if (gen != m_artGeneration) return; // superseded by a newer cover
                        emit thumbnailChanged(false, {}, QImage());
                    },
                    Qt::QueuedConnection);
                return;
            }
            // extractDominantColors touches no `this`/shared state — safe here.
            const QVariantList colors = wekde::extractDominantColors(img);
            QMetaObject::invokeMethod(
                this,
                [this, gen, colors, img]() {
                    if (gen != m_artGeneration) return; // superseded by a newer cover
                    emit thumbnailChanged(true, colors, img);
                },
                Qt::QueuedConnection);
        });
        return;
    }
    case MprisArtUrlKind::Http: {
        QNetworkReply* reply = m_nam.get(QNetworkRequest(QUrl(artUrl)));
        // The reply carries its own generation: HTTP replies come back in
        // whatever order the network gives them, so the check cannot use a
        // single "latest" field.
        reply->setProperty(ART_GEN_PROPERTY, QVariant::fromValue(gen));
        m_artReply = reply;
        connect(reply, &QNetworkReply::finished, this, &MprisMonitor::onArtDownloaded);
        return;
    }
    }
}

bool wekde::decodeArtReplyBytes(const QByteArray& data, bool networkError, QVariantList& outColors,
                                QImage& outImage) {
    outColors.clear();
    outImage = QImage();
    if (networkError) return false;
    QImage img;
    img.loadFromData(data);
    if (img.isNull()) return false;
    outColors = extractDominantColors(img);
    outImage  = std::move(img);
    return true;
}

void MprisMonitor::onArtDownloaded() {
    auto* reply = qobject_cast<QNetworkReply*>(sender());
    if (! reply) return;
    reply->deleteLater();
    // Dropped, not painted: this cover was superseded (newer track, or the
    // player went away) while the fetch was still out.
    const quint64 gen = m_artGeneration;
    if (reply->property(ART_GEN_PROPERTY).toULongLong() != gen) return;

    // Decode off the compositor thread, matching the LocalFile branch above
    // — a large/slow-to-decode cover from a remote server shouldn't stall the
    // GUI thread any more than a local one would.
    const QByteArray bytes        = reply->readAll();
    const bool       networkError = reply->error() != QNetworkReply::NoError;
    m_pool.start([this, bytes, networkError, gen]() {
        QVariantList colors;
        QImage       img;
        const bool   ok = decodeArtReplyBytes(bytes, networkError, colors, img);
        QMetaObject::invokeMethod(
            this,
            [this, gen, ok, colors, img]() {
                if (gen != m_artGeneration) return; // superseded by a newer cover
                if (ok) {
                    emit thumbnailChanged(true, colors, img);
                } else {
                    emit thumbnailChanged(false, {}, QImage());
                }
            },
            Qt::QueuedConnection);
    });
}

QVariantList wekde::extractDominantColors(const QImage& img) {
    // Scale to 16x16 for fast color extraction
    QImage small = img.scaled(16, 16, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)
                       .convertToFormat(QImage::Format_RGB32);

    // Collect pixels into hue buckets (6 hue × 3 brightness = 18 bins)
    struct Bucket {
        double r { 0 }, g { 0 }, b { 0 };
        int    count { 0 };
    };
    Bucket bins[18];

    for (int y = 0; y < small.height(); y++) {
        for (int x = 0; x < small.width(); x++) {
            QColor c(small.pixelColor(x, y));
            double r = c.redF(), g = c.greenF(), b = c.blueF();
            // Hue bucket (0-5)
            int h       = c.hsvHue(); // 0-359, -1 for achromatic
            int hBucket = (h < 0) ? 0 : (h * 6 / 360);
            hBucket     = std::clamp(hBucket, 0, 5);
            // Brightness bucket (0-2)
            double lum     = 0.299 * r + 0.587 * g + 0.114 * b;
            int    bBucket = (lum < 0.33) ? 0 : (lum < 0.66) ? 1 : 2;
            int    idx     = hBucket * 3 + bBucket;
            bins[idx].r += r;
            bins[idx].g += g;
            bins[idx].b += b;
            bins[idx].count++;
        }
    }

    // Sort by count descending
    int order[18];
    for (int i = 0; i < 18; i++) order[i] = i;
    std::sort(order, order + 18, [&](int a, int b) {
        return bins[a].count > bins[b].count;
    });

    // Top 3 → primary, secondary, tertiary
    auto avgColor = [&](int idx, double out[3]) {
        auto& bin = bins[idx];
        if (bin.count > 0) {
            out[0] = bin.r / bin.count;
            out[1] = bin.g / bin.count;
            out[2] = bin.b / bin.count;
        } else {
            out[0] = out[1] = out[2] = 0;
        }
    };

    double primary[3], secondary[3], tertiary[3];
    avgColor(order[0], primary);
    avgColor(order[1], secondary);
    avgColor(order[2], tertiary);

    // textColor: black or white based on primary luminance
    double primLum = 0.299 * primary[0] + 0.587 * primary[1] + 0.114 * primary[2];
    double text[3] = { primLum > 0.5 ? 0.0 : 1.0,
                       primLum > 0.5 ? 0.0 : 1.0,
                       primLum > 0.5 ? 0.0 : 1.0 };

    // highContrastColor: bucket most distant from primary in RGB space
    double maxDist = 0;
    int    maxIdx  = order[0];
    for (int i = 0; i < 18; i++) {
        if (bins[i].count == 0) continue;
        double cr[3];
        avgColor(i, cr);
        double dr = cr[0] - primary[0], dg = cr[1] - primary[1], db = cr[2] - primary[2];
        double dist = dr * dr + dg * dg + db * db;
        if (dist > maxDist) {
            maxDist = dist;
            maxIdx  = i;
        }
    }
    double contrast[3];
    avgColor(maxIdx, contrast);

    // Pack as flat QVariantList: [r0,g0,b0, r1,g1,b1, ...]
    QVariantList colors;
    for (auto c : { primary, secondary, tertiary, text, contrast }) {
        colors << c[0] << c[1] << c[2];
    }
    return colors;
}
