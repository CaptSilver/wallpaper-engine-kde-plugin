#pragma once
#include <QQuickItem>
#include <QDBusConnection>
#include <QDBusPendingCall>
#include <QDBusPendingCallWatcher>
#include <QPointer>
#include <QSet>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QNetworkAccessManager>
#include <QThreadPool>

// Forward declaration in the global namespace so the friend declaration
// inside wekde::MprisMonitor (below) refers to the global ::TestMprisColors
// rather than wekde::TestMprisColors. The test fixture lives outside
// the wekde namespace.
class TestMprisColors;

namespace wekde
{

// Extract dominant colors from an image. Returns flat QVariantList of 15 floats:
// [primaryR,G,B, secondaryR,G,B, tertiaryR,G,B, textR,G,B, contrastR,G,B]
// All values in 0-1 range. Pure function, no Qt Quick dependency — testable.
QVariantList extractDominantColors(const QImage& img);

// MPRIS metadata extracted from a QVariantMap (the "Metadata" dbus property).
// Title/artist/album/albumArtist/genres are joined strings; duration is seconds.
// Pure helper; lives outside the QObject so it can be unit-tested without DBus.
struct MprisMetadata {
    QString title;
    QString artist;
    QString album;
    QString albumArtist;
    QString genres;
    QString artUrl;
    QString trackId;
    double  duration { 0 };
};
MprisMetadata parseMprisMetadata(const QVariantMap& meta);

// Classify an art URL into categories the monitor handles differently.
enum class MprisArtUrlKind
{
    Empty,
    LocalFile,
    Http,
    Unknown
};
MprisArtUrlKind classifyArtUrl(const QString& artUrl);

// Preference among several MPRIS players; higher wins, equal ranks fall back to
// D-Bus name order. A playing player always beats a paused one. Among equals,
// plasma-browser-integration wins: a browser playing media also exposes its own
// player for the same tab, and that one can carry a placeholder title and no
// art (Flatpak Firefox reports "YouTube Music" and nothing else), while the
// integration's copy has the real track and cover. Plasma's own media widget
// prefers it too.
int mprisPlayerRank(const QString& service, bool playing);

// findActivePlayer's fan-in step: whether a candidate with `rank` at ListNames
// position `index` beats the best so far (`bestIndex` < 0 means none yet).
// Higher rank wins; equal ranks go to the lower index, so the result does not
// depend on the order the async PlaybackStatus replies arrive in.
bool mprisScanCandidateBetter(int rank, int index, int bestRank, int bestIndex);

// The art URL to act on for an incoming metadata update. `prevTrack` /
// `newTrack` identify the track (see applyMetadata). An update for the same
// track that carries no art keeps `prevArt`: plasma-browser-integration follows
// every track's update with a second one that adds the album and drops
// mpris:artUrl, which would otherwise clear the cover a second after it lands.
QString mprisEffectiveArtUrl(const QString& prevTrack, const QString& prevArt,
                             const QString& newTrack, const QString& newArt);

// Convert MPRIS PlaybackStatus string to the int state the QML layer expects.
// 0 = stopped, 1 = playing, 2 = paused, 0 for anything else.
int toPlaybackState(const QString& status);

// Strip the leading "org.mpris.MediaPlayer2." prefix from a D-Bus service name
// (leaving any ".instance..." suffix intact). Non-MPRIS strings pass through.
QString mprisPlayerShortName(const QString& service);

// Base player name for UI listing: strips both the "org.mpris.MediaPlayer2."
// prefix and any MPRIS2 ".instance..." multi-instance suffix.
QString mprisPlayerBaseName(const QString& service);

// Normalize a user-supplied MPRIS player filter: trims whitespace and strips an
// optional "org.mpris.MediaPlayer2." prefix (case-insensitively). Empty means
// Automatic (match any player).
QString normalizeMprisPlayerFilter(const QString& filter);

// Whether a D-Bus service name is an MPRIS player allowed by `filter`. An empty
// normalized filter allows every valid "org.mpris.MediaPlayer2.<name>" service;
// a non-empty filter matches case-insensitively against the short name or its
// ".instance..." multi-instance variants (without prefix-matching distinct apps
// like "spotifyd" for "spotify").
bool mprisPlayerMatchesFilter(const QString& service, const QString& filter);

// Extract sorted, case-insensitively deduplicated base player names from a raw
// org.freedesktop.DBus.ListNames reply.
QStringList mprisAvailablePlayersFromNames(const QStringList& busNames);

// Whether an incoming bus-wide PropertiesChanged signal announces another
// player starting playback while our active player is not playing.
bool mprisShouldRescanOnPlaybackSignal(const QString& interface, const QVariantMap& changed,
                                       int activePlaybackState);

// Map a SceneScript user-shortcut name to a standard MPRIS Player method.
// WE wallpaper authors pick arbitrary names (solar's `b11`/`b12`/`bplay`,
// generic `bnext`/`bprev`/`bplaypause` etc.) — we recognize the common
// media-control patterns and return the MPRIS2 method to invoke.  Empty
// string means the name isn't a recognized media control (caller falls
// back to the scene event bus).  Pure helper so it's unit-testable
// without the DBus session.
QString mapShortcutToMpris(const QString& name);

// Decode the bytes from an MPRIS artUrl HTTP fetch into a flat color list
// plus the decoded image itself. Returns true + fills `outColors` (15
// floats) and `outImage` when the payload decoded into a valid QImage;
// returns false + clears `outColors` and leaves `outImage` null for network
// errors, empty payloads, and undecodable bytes.  Pure helper — no QObject /
// DBus dependency, directly unit-testable without spinning up
// QNetworkAccessManager.
bool decodeArtReplyBytes(const QByteArray& data, bool networkError, QVariantList& outColors,
                         QImage& outImage);

class MprisMonitor : public QQuickItem {
    Q_OBJECT
    // Deliberately not called `enabled`: QQuickItem already owns that name,
    // and it reads true for every live item, so QML asking it whether a media
    // player is around would be told "yes" forever.
    Q_PROPERTY(bool mediaAvailable READ mediaAvailable NOTIFY mediaAvailableChanged)
    // Optional MPRIS player filter (e.g. "spotify", "vlc", or full D-Bus name
    // "org.mpris.MediaPlayer2.spotify"). Empty means automatic player selection.
    Q_PROPERTY(QString preferredPlayer READ preferredPlayer WRITE setPreferredPlayer NOTIFY
                   preferredPlayerChanged)
    // Sorted base names of MPRIS players currently on the session bus, populated
    // asynchronously by refreshAvailablePlayers().
    Q_PROPERTY(QStringList availablePlayers READ availablePlayers NOTIFY availablePlayersChanged)
    // Test seam: lets tst_mpriscolors invoke the private disconnectFromPlayer
    // and applyPlaybackStatus without promoting them to public/Q_INVOKABLE
    // (production has no external caller for either; the slots are only
    // reached through D-Bus signal dispatch). ::TestMprisColors lives in the
    // global namespace (see forward decl above).
    friend class ::TestMprisColors;

public:
    MprisMonitor(QQuickItem* parent = nullptr);
    ~MprisMonitor() override;

    // Invoke a method on the currently-tracked player's MPRIS2 Player
    // interface.  Safe no-op when no player is connected.  Used by Scene.qml
    // to route SceneScript engine.openUserShortcut() calls to media actions.
    Q_INVOKABLE void invokePlayer(const QString& method);
    // Convenience: map a SceneScript usershortcut name to an MPRIS method
    // and invoke if recognized.  Returns true when a media action was sent,
    // false for names the helper doesn't know (Scene.qml can then fall back
    // to logging / scene-bus event).
    Q_INVOKABLE bool invokeShortcut(const QString& name);

    // Currently-tracked MPRIS service name (e.g. "org.mpris.MediaPlayer2.vlc"),
    // or empty when no player is connected.  QML can surface this as a
    // "now tracking <source>" label; tests use it to introspect the state
    // after handleNameOwnerChanged / connectToPlayer runs.
    Q_INVOKABLE QString activeService() const { return m_activeService; }

    // True while an MPRIS player is connected. Scene wallpapers see the
    // transitions as the scene script's mediaStatusChanged event.
    bool mediaAvailable() const { return m_mediaAvailable; }

    QString preferredPlayer() const { return m_preferredPlayer; }
    void    setPreferredPlayer(const QString& player);

    QStringList availablePlayers() const { return m_availablePlayers; }
    // Query org.freedesktop.DBus.ListNames asynchronously and update
    // availablePlayers without engaging playback tracking or 1Hz polling.
    Q_INVOKABLE void refreshAvailablePlayers();

    // Start watching D-Bus for MPRIS player services + poll position.
    // Call from QML when the wallpaper subscribes to media-info signals
    // (propertiesChanged / playbackStateChanged / timelineChanged /
    // thumbnailChanged). Wallpapers that never touch media controls
    // skip this and avoid the 1Hz poll + persistent subscription.
    // Idempotent.
    Q_INVOKABLE void engage() { ensureEngaged(); }

signals:
    void playbackStateChanged(int state); // 0=stopped, 1=playing, 2=paused
    // `duration` carries the most recent known track length so SceneScript
    // can read mediaPropertiesChanged event.duration alongside title/artist
    // (some WE scripts read duration from this event rather than waiting for
    // a separate timeline tick).  0.0 when unknown.
    void propertiesChanged(const QString& title, const QString& artist, const QString& albumTitle,
                           const QString& albumArtist, const QString& genres, double duration);
    void thumbnailChanged(bool hasThumbnail, const QVariantList& colors, const QImage& image);
    // `state` mirrors playbackStateChanged (0=stopped 1=playing 2=paused) so
    // SceneScript can read event.state from the timeline event without
    // synchronizing against the separate playbackStateChanged signal.
    void timelineChanged(double position, double duration, int state);
    // Carries the new value so a QML handler forwards the argument rather
    // than reading the property back off the item.
    void mediaAvailableChanged(bool available);
    void preferredPlayerChanged(const QString& player);
    void availablePlayersChanged(const QStringList& players);

private slots:
    void handlePropertiesChanged(const QString& interface, const QVariantMap& changed,
                                 const QStringList& invalidated);
    void handleAnyPlayerPropertiesChanged(const QString& interface, const QVariantMap& changed,
                                          const QStringList& invalidated);
    void handleNameOwnerChanged(const QString& name, const QString& oldOwner,
                                const QString& newOwner);
    void pollPosition();
    void onArtDownloaded();

private:
    void connectToPlayer(const QString& service);
    void disconnectFromPlayer();
    void findActivePlayer(bool onlyIfPlaying = false);
    void fetchAllProperties();
    void processArtUrl(const QString& artUrl);
    // Invalidate album art already in flight and return the generation the
    // caller's own work should carry. Cancels a cover fetch that is still out
    // so a server that stopped answering doesn't keep the socket.
    quint64 supersedeArt();
    // Apply a PlaybackStatus string (the value of the "PlaybackStatus" MPRIS
    // property): map to the int state, emit playbackStateChanged on a real
    // transition, and start/stop the 1Hz position poll. Shared by the
    // fetchAllProperties async reply path and handlePropertiesChanged. Pure
    // side-effect on member state + signals; no DBus I/O.
    void applyPlaybackStatus(const QString& status);
    // Apply an already-unmarshalled "Metadata" QVariantMap: parse it, cache
    // the duration, emit propertiesChanged, and (de-duplicated on artUrl)
    // kick off art processing. Takes a plain QVariantMap so both the async
    // reply path (which unmarshals the QDBusArgument first) and the
    // PropertiesChanged path (which keeps its test-friendly fallback) can
    // share the body. No DBus I/O.
    void applyMetadata(const QVariantMap& meta);
    // Idempotent: subscribe to NameOwnerChanged + scan for an active
    // MPRIS player. Called lazily on the first invokePlayer /
    // invokeShortcut so wallpapers that never touch media controls
    // don't pay the 1Hz position-poll cost. Tests can force-engage by
    // calling either Q_INVOKABLE.
    void ensureEngaged();

    QDBusConnection m_sessionBus;
    QString         m_activeService;
    QString         m_preferredPlayer;
    QStringList     m_availablePlayers;
    quint64         m_availableGen { 0 };
    QTimer          m_positionTimer;
    double          m_lastPosition { 0 };
    double          m_duration { 0 };
    int             m_playbackState { 0 }; // 0=stopped
    bool            m_mediaAvailable { false };
    bool            m_engaged { false }; // true once D-Bus watch started
    QString         m_lastArtUrl;
    QString         m_lastTrackKey;
    bool            m_artUrlEverProcessed { false };
    // Bumped on every art dispatch — all four URL kinds, not just the ones that
    // start background work — and on disconnect. An off-thread LocalFile decode
    // captures the value, an HTTP fetch carries it on the reply, and both drop
    // their result if the generation moved on in the meantime, so a previous
    // cover can't overwrite the newer one's colors. Mirrors m_scanGeneration.
    quint64 m_artGeneration { 0 };
    // The cover fetch currently out, so a new dispatch can cancel it. QPointer
    // because the reply deletes itself once it has been handled.
    QPointer<QNetworkReply> m_artReply;

    // Async D-Bus state. All reads (position poll, the findActivePlayer scan,
    // and fetchAllProperties) now go through QDBusConnection::asyncCall +
    // QDBusPendingCallWatcher so a hung media player can never block the GUI
    // (plasmashell compositor) thread for the 25s D-Bus default.
    //
    // m_pollPending guards against piling up overlapping position polls: the
    // 1Hz timer must not fan out a new Get(Position) while a previous one is
    // still in flight against a slow player.
    bool m_pollPending { false };
    // Bumped in disconnectFromPlayer, which every switch of player passes
    // through. The Get replies of
    // fetchAllProperties and pollPosition capture it and are dropped when it
    // has moved on, so a reply from a player we have since left (or a first
    // connection to the same player) is not applied to the current one. A
    // counter rather than a service-name compare so A -> B -> A still drops
    // the first A's replies.
    quint64 m_connGeneration { 0 };
    // findActivePlayer fan-out/fan-in: m_scanGeneration bumps on every scan so
    // late replies from a superseded scan are ignored; m_scanPending counts the
    // per-service PlaybackStatus probes still outstanding; m_scanBest holds the
    // best candidate so far by mprisPlayerRank, then ListNames index.
    quint64 m_scanGeneration { 0 };
    int     m_scanPending { 0 };
    QString m_scanBest;
    int     m_scanBestIndex { -1 };
    int     m_scanBestRank { -1 };

    QNetworkAccessManager m_nam;

    // Per-instance pool so the destructor can drain it and guarantee no decode
    // lambda reaches back into this QObject (which it does via
    // QMetaObject::invokeMethod) after the object is gone. Plasma destroys the
    // Scene item — and this child — on wallpaper-type switch, screen unplug and
    // `plasmashell --replace`; the process-global pool offers no handle to wait
    // on, and this .so is dlopen'd into plasmashell, so a stale callback takes
    // the desktop down with it.
    //
    // Declared last on purpose: members destruct in reverse declaration order,
    // so ~QThreadPool (which itself waits for running tasks) still drains
    // before m_nam and the rest even if the explicit destructor ever goes
    // away. Capped at one thread — m_artGeneration already serialises
    // results, so a second concurrent decode would buy nothing, and one
    // idle-expiring thread per monitor keeps the multi-monitor cost flat.
    QThreadPool m_pool;
};

} // namespace wekde
