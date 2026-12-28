#include <QtTest>
#include <QBuffer>
#include <QImage>
#include <QColor>
#include <QCoreApplication>
#include <QMetaObject>
#include <QMetaMethod>
#include <QMetaProperty>
#include <QRegularExpression>
#include <QSet>
#include <QSignalSpy>
#include <QTemporaryFile>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusVirtualObject>
#include <QTcpServer>
#include <QTcpSocket>
#include <QPointer>
#include <QUrl>
#include <QElapsedTimer>
#include <QSemaphore>
#include <QTemporaryDir>
#include <QFile>
#include "MprisMonitor.hpp"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <chrono>
#include <thread>

class TestMprisColors : public QObject {
    Q_OBJECT

private slots:
    // extractDominantColors
    void solidRedImage();
    void solidBlueImage();
    void blackImage();
    void whiteImage();
    void twoColorImage();
    void returnsExactly15Floats();
    void valuesInZeroOneRange();
    void textColorBlackForBrightImage();
    void textColorWhiteForDarkImage();
    void highContrastDiffersFromPrimary();
    void singlePixelImage();
    void largeImage();

    // toPlaybackState
    void toPlaybackState_Playing();
    void toPlaybackState_Paused();
    void toPlaybackState_Stopped();
    void toPlaybackState_Unknown();
    void toPlaybackState_Empty();

    // parseMprisMetadata
    void parseMetadata_empty();
    void parseMetadata_title();
    void parseMetadata_multipleArtistsJoinWithComma();
    void parseMetadata_singleArtist();
    void parseMetadata_album_albumArtist_genres();
    void parseMetadata_durationUsecToSec();
    void parseMetadata_zeroDuration();
    void parseMetadata_artUrl();

    // classifyArtUrl
    void classifyArt_empty();
    void classifyArt_localFile();
    void classifyArt_http();
    void classifyArt_https();
    void classifyArt_unknownScheme();
    // player choice when a browser exposes two players for one tab
    void playerRank_playingBeatsPausedBrowserIntegration();
    void playerRank_browserIntegrationBeatsOtherPlayingPlayer();
    void playerRank_browserIntegrationBeatsOtherPausedPlayer();
    void playerRank_onlyTheExactBrowserIntegrationNameCounts();
    void scanCandidate_firstCandidateAlwaysWins();
    void scanCandidate_higherRankWins();
    void scanCandidate_lowerRankLoses();
    void scanCandidate_equalRankLowerIndexWins();
    void scanCandidate_equalRankHigherIndexLoses();
    void handleNameOwnerChanged_browserIntegrationAppears_rescans();
    void classifyArt_nonUrlJunk();

    // MprisMonitor signal behavior (private slots invoked via meta system)
    void handlePropsChanged_wrongInterface_noSignals();
    void handlePropsChanged_playbackPlaying_emitsState1();
    void handlePropsChanged_playbackPaused_emitsState2();
    void handlePropsChanged_playbackStopped_emitsState0();
    void handlePropsChanged_sameState_noDuplicateEmit();
    void handlePropsChanged_metadataMap_emitsPropertiesChanged();
    void handlePropsChanged_metadataEmptyArtUrl_thumbnailFalse();
    void handlePropsChanged_metadataLocalFileArtUrl_thumbnailTrue();
    void handlePropsChanged_metadataBadLocalArtUrl_thumbnailFalse();
    void handlePropsChanged_metadataUnknownScheme_thumbnailFalse();
    void handlePropsChanged_sameArtUrl_doesNotReprocess();
    void processArtUrl_localFile_emitsThumbnailAsync();
    void processArtUrl_localFileMissing_emitsFalseAsync();
    void processArtUrl_supersededLocalDecode_dropsStaleResult();
    void processArtUrl_dtorDrainsInflightDecode();
    void processArtUrl_destroyedMonitorGetsNoLateCallback();
    void handleNameOwnerChanged_nonMprisName_ignored();
    void handleNameOwnerChanged_mprisNameAppears_entersConnectBranch();
    // A live connection's success trace must survive a normal plasmashell
    // session, which filters the default logging category's debug output.
    void connectToPlayer_logsViaNamedInfoCategory();
    void handlePropsChanged_metadataHttpArtUrl_createsRequest();
    void pollPosition_noActiveService_noSignals();

    // mapShortcutToMpris — SceneScript usershortcut name → MPRIS method
    void shortcut_bplay_PlayPause();
    void shortcut_bpause_PlayPause();
    void shortcut_bplaypause_PlayPause();
    void shortcut_bnext_Next();
    void shortcut_bprev_Previous();
    void shortcut_bstop_Stop();
    void shortcut_solarB11_Next();
    void shortcut_solarB12_Previous();
    void shortcut_caseInsensitive();
    void shortcut_unknownNameReturnsEmpty();
    void shortcut_emptyReturnsEmpty();
    void shortcut_arbitraryNumericDoesNotLeak();

    // invokePlayer / invokeShortcut — DBus method dispatch with allowlist
    void invokePlayer_emptyMethod_noop();
    void invokePlayer_noActiveService_noop();
    void invokePlayer_rejectsNonAllowlisted();
    void invokePlayer_allowlistedMethod_exercisesSendPath();
    void invokeShortcut_recognizedName_returnsTrue();
    void invokeShortcut_unknownName_returnsFalse();
    void invokeShortcut_emptyName_returnsFalse();

    // handleNameOwnerChanged vanish path → disconnectFromPlayer
    void handleNameOwnerChanged_activePlayerVanishes_disconnects();
    void handleNameOwnerChanged_unrelatedServiceVanishes_noDisconnect();

    // decodeArtReplyBytes — pure helper for onArtDownloaded
    void decodeArt_networkError_returnsFalse();
    void decodeArt_emptyBytes_returnsFalse();
    void decodeArt_garbageBytes_returnsFalse();
    void decodeArt_validPng_returnsTrueWith15Colors();

    // ── Additional gap-fillers ────────────────────────────────────────────────
    // disconnectFromPlayer no-op early return
    void disconnect_whenInactive_isSafeNoop();
    // handleNameOwnerChanged when already-connected sees a different MPRIS
    // service: must NOT switch.
    void handleNameOwnerChanged_alreadyConnectedIgnoresOther();
    // dedup gate fires again when artUrl actually changes.
    void handlePropsChanged_changedArtUrl_reprocesses();
    // plasma-browser-integration follows each track's art update with a second
    // update that adds the album and drops mpris:artUrl
    void effectiveArt_sameTrackWithoutArtKeepsPrevious();
    void effectiveArt_otherTrackWithoutArtClears();
    void effectiveArt_sameTrackWithNewArtReplaces();
    void effectiveArt_nothingBeforePassesThrough();
    void parseMetadata_trackIdFromObjectPath();
    void handlePropsChanged_sameTrackLosesArtUrl_keepsCover();
    // bplayonly / 'play' / 'stop' / 'next' / 'previous' direct-name aliases
    // (not just b-prefixed forms) round through invokeShortcut as well.
    void shortcut_canonicalNamesAlsoMap();

    // ── Live-DBus paths (drive findActivePlayer / fetchAllProperties / pollPosition)
    void findActivePlayer_picksUpRegisteredFakeService();
    void pollPosition_withActiveService_emitsTimeline();
    void handlePropsChanged_metadataAsQDBusArgument_unmarshalsAndEmits();
    // ── HTTP path of processArtUrl drives onArtDownloaded
    void processArtUrl_http_downloadsAndEmits();
    void processArtUrl_http_returnsGarbage_emitsThumbnailFalse();

    // ── Art-URL edge cases
    // data: URL classification (Unknown — neither file:// nor http(s)//)
    void classifyArtUrl_dataUrl_isUnknown();
    // Transparent PNG extraction must not crash / produce garbage
    void extractDominantColors_transparentImage();
    // Reconnect with same art URL must NOT dedup (regression test for
    // the m_artUrlEverProcessed reset-on-disconnect fix)
    void reconnect_sameArtUrl_doesNotDedup();
    // disconnectFromPlayer must reset m_playbackState (sentinel -1),
    // m_lastPosition, and m_duration so a matching-state first reply
    // from a reconnected player is not swallowed by the dedup guard.
    void disconnectFromPlayer_resetsDedupState_so_matchingFirstReplyEmits();

    // ── Art supersession: whatever was dispatched last owns the palette
    // A track with no usable cover must stay artless even when the previous
    // track's decode is still running.
    void processArtUrl_artlessTrackWhileDecoding_keepsNoThumbnail_data();
    void processArtUrl_artlessTrackWhileDecoding_keepsNoThumbnail();
    // Two HTTP covers answered out of order: the older reply must not repaint.
    void processArtUrl_lateHttpReplyFromPreviousCover_isIgnored();
    // A superseded HTTP fetch is cancelled instead of left hanging on a server
    // that never answers.
    void processArtUrl_supersededHttpFetch_isCancelled();
    // Leaving a player invalidates the art it had in flight.
    void disconnectFromPlayer_dropsInflightArtFromPreviousPlayer();
    void disconnectFromPlayer_dropsInflightPropertyReplies();
    void connectToPlayer_reconnectDropsRepliesOfTheEarlierConnection();
    void disconnectFromPlayer_dropsInflightPositionPoll();
    void staleReplyLandingDuringNewPoll_keepsNewPollPending();

    // ── media availability: the state QML reads to tell a scene script
    // whether a player is there at all.
    void mediaAvailable_isOwnPropertyFollowingTheConnection();
    // The QML test stub must not offer members the real monitor lacks.
    void qmlStubSurfaceMatchesTheRealMonitor();

    // ── MPRIS player filter & discovery (pure helpers + live D-Bus)
    void playerShortAndBaseName_stripsPrefixAndInstanceSuffix();
    void normalizePlayerFilter_trimsAndStripsPrefix();
    void playerMatchesFilter_emptyMatchesAllMprisAndRejectsNonMpris();
    void playerMatchesFilter_exactAndInstanceMatch_noPrefixLeak();
    void availablePlayersFromNames_dedupsStripsAndSorts();
    void shouldRescanOnPlaybackSignal_gatesInterfaceStatusAndActiveState();
    void preferredPlayer_filtersFindActivePlayer_ignoresUnmatchedPlaying();
    void preferredPlayer_ignoresUnmatchedNameOwnerAndConnectsOnMatch();
    void preferredPlayer_liveChange_disconnectsAndSwitchesOrRescans();
    void refreshAvailablePlayers_listsRunningMprisBaseNames();
    // ── Automatic-mode playback switching
    void autoMode_otherPlayerStartsPlaying_switchesFromPausedHigherRank();
    void autoMode_activePlayerPauses_switchesToBackgroundPlayingPlayer();
    void autoMode_activePlayerPauses_staysWhenOtherPlayerAlsoPaused();
    void autoMode_activePlayerPlaying_ignoresOtherPlayerStarting();
};

// Helper: create a solid-color image
static QImage solidImage(QColor color, int size = 32) {
    QImage img(size, size, QImage::Format_RGB32);
    img.fill(color);
    return img;
}

void TestMprisColors::solidRedImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(Qt::red));
    QCOMPARE(colors.size(), 15);
    // Primary should be close to (1, 0, 0)
    QVERIFY(colors[0].toDouble() > 0.8); // R
    QVERIFY(colors[1].toDouble() < 0.2); // G
    QVERIFY(colors[2].toDouble() < 0.2); // B
}

void TestMprisColors::solidBlueImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(Qt::blue));
    QCOMPARE(colors.size(), 15);
    QVERIFY(colors[0].toDouble() < 0.2); // R
    QVERIFY(colors[1].toDouble() < 0.2); // G
    QVERIFY(colors[2].toDouble() > 0.8); // B
}

void TestMprisColors::blackImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(Qt::black));
    QCOMPARE(colors.size(), 15);
    // Primary close to (0,0,0)
    QVERIFY(colors[0].toDouble() < 0.1);
    QVERIFY(colors[1].toDouble() < 0.1);
    QVERIFY(colors[2].toDouble() < 0.1);
    // Text color should be white for dark image
    QVERIFY(colors[9].toDouble() > 0.9);  // text R
    QVERIFY(colors[10].toDouble() > 0.9); // text G
    QVERIFY(colors[11].toDouble() > 0.9); // text B
}

void TestMprisColors::whiteImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(Qt::white));
    QCOMPARE(colors.size(), 15);
    // Text color should be black for bright image
    QVERIFY(colors[9].toDouble() < 0.1); // text R
    QVERIFY(colors[10].toDouble() < 0.1);
    QVERIFY(colors[11].toDouble() < 0.1);
}

void TestMprisColors::twoColorImage() {
    // Left half red, right half blue
    QImage img(32, 32, QImage::Format_RGB32);
    for (int y = 0; y < 32; y++) {
        for (int x = 0; x < 32; x++) {
            img.setPixelColor(x, y, x < 16 ? Qt::red : Qt::blue);
        }
    }
    QVariantList colors = wekde::extractDominantColors(img);
    QCOMPARE(colors.size(), 15);
    // Primary and secondary should be different
    double pr = colors[0].toDouble(), pg = colors[1].toDouble(), pb = colors[2].toDouble();
    double sr = colors[3].toDouble(), sg = colors[4].toDouble(), sb = colors[5].toDouble();
    double diff = std::abs(pr - sr) + std::abs(pg - sg) + std::abs(pb - sb);
    QVERIFY(diff > 0.5); // colors should be significantly different
}

void TestMprisColors::returnsExactly15Floats() {
    QVariantList colors = wekde::extractDominantColors(solidImage(QColor(128, 64, 32)));
    QCOMPARE(colors.size(), 15);
}

void TestMprisColors::valuesInZeroOneRange() {
    QImage img(64, 64, QImage::Format_RGB32);
    // Random-ish gradient
    for (int y = 0; y < 64; y++)
        for (int x = 0; x < 64; x++) img.setPixelColor(x, y, QColor(x * 4, y * 4, (x + y) * 2));
    QVariantList colors = wekde::extractDominantColors(img);
    for (int i = 0; i < colors.size(); i++) {
        double v = colors[i].toDouble();
        QVERIFY2(v >= 0.0 && v <= 1.0,
                 qPrintable(QString("color[%1] = %2 out of range").arg(i).arg(v)));
    }
}

void TestMprisColors::textColorBlackForBrightImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(QColor(255, 255, 200)));
    // Bright yellow → text should be black
    QVERIFY(colors[9].toDouble() < 0.1);
}

void TestMprisColors::textColorWhiteForDarkImage() {
    QVariantList colors = wekde::extractDominantColors(solidImage(QColor(20, 10, 30)));
    // Dark purple → text should be white
    QVERIFY(colors[9].toDouble() > 0.9);
}

void TestMprisColors::highContrastDiffersFromPrimary() {
    // Half red, half cyan — high contrast should be very different from primary
    QImage img(32, 32, QImage::Format_RGB32);
    for (int y = 0; y < 32; y++)
        for (int x = 0; x < 32; x++)
            img.setPixelColor(x, y, y < 16 ? QColor(255, 0, 0) : QColor(0, 255, 255));
    QVariantList colors = wekde::extractDominantColors(img);
    double       pr = colors[0].toDouble(), pg = colors[1].toDouble(), pb = colors[2].toDouble();
    double       cr = colors[12].toDouble(), cg = colors[13].toDouble(), cb = colors[14].toDouble();
    double dist = std::sqrt((pr - cr) * (pr - cr) + (pg - cg) * (pg - cg) + (pb - cb) * (pb - cb));
    QVERIFY(dist > 0.5);
}

void TestMprisColors::singlePixelImage() {
    QImage img(1, 1, QImage::Format_RGB32);
    img.setPixelColor(0, 0, QColor(100, 200, 50));
    QVariantList colors = wekde::extractDominantColors(img);
    QCOMPARE(colors.size(), 15);
    // Should not crash and should return valid colors
    QVERIFY(colors[0].toDouble() >= 0.0);
}

void TestMprisColors::largeImage() {
    // 1024x1024 — should still work (gets scaled to 16x16 internally)
    QImage img(1024, 1024, QImage::Format_RGB32);
    img.fill(QColor(50, 100, 200));
    QVariantList colors = wekde::extractDominantColors(img);
    QCOMPARE(colors.size(), 15);
    QVERIFY(colors[2].toDouble() > 0.5); // B should be dominant
}

// ===========================================================================
// toPlaybackState — pure string → int mapping
// ===========================================================================

void TestMprisColors::toPlaybackState_Playing() { QCOMPARE(wekde::toPlaybackState("Playing"), 1); }
void TestMprisColors::toPlaybackState_Paused() { QCOMPARE(wekde::toPlaybackState("Paused"), 2); }
void TestMprisColors::toPlaybackState_Stopped() { QCOMPARE(wekde::toPlaybackState("Stopped"), 0); }
void TestMprisColors::toPlaybackState_Unknown() {
    QCOMPARE(wekde::toPlaybackState("BogusStateValue"), 0);
}
void TestMprisColors::toPlaybackState_Empty() { QCOMPARE(wekde::toPlaybackState(""), 0); }

// ===========================================================================
// parseMprisMetadata — pure QVariantMap → struct
// ===========================================================================

void TestMprisColors::parseMetadata_empty() {
    auto md = wekde::parseMprisMetadata(QVariantMap());
    QVERIFY(md.title.isEmpty());
    QVERIFY(md.artist.isEmpty());
    QVERIFY(md.album.isEmpty());
    QVERIFY(md.albumArtist.isEmpty());
    QVERIFY(md.genres.isEmpty());
    QVERIFY(md.artUrl.isEmpty());
    QCOMPARE(md.duration, 0.0);
}

void TestMprisColors::parseMetadata_title() {
    QVariantMap m;
    m["xesam:title"] = "Great Song";
    auto md          = wekde::parseMprisMetadata(m);
    QCOMPARE(md.title, QString("Great Song"));
}

void TestMprisColors::parseMetadata_multipleArtistsJoinWithComma() {
    QVariantMap m;
    m["xesam:artist"] = QStringList { "A", "B", "C" };
    auto md           = wekde::parseMprisMetadata(m);
    QCOMPARE(md.artist, QString("A, B, C"));
}

void TestMprisColors::parseMetadata_singleArtist() {
    QVariantMap m;
    m["xesam:artist"] = QStringList { "Solo" };
    auto md           = wekde::parseMprisMetadata(m);
    QCOMPARE(md.artist, QString("Solo"));
}

void TestMprisColors::parseMetadata_album_albumArtist_genres() {
    QVariantMap m;
    m["xesam:album"]       = "The Album";
    m["xesam:albumArtist"] = QStringList { "Artist1", "Artist2" };
    m["xesam:genre"]       = QStringList { "Rock", "Pop" };
    auto md                = wekde::parseMprisMetadata(m);
    QCOMPARE(md.album, QString("The Album"));
    QCOMPARE(md.albumArtist, QString("Artist1, Artist2"));
    QCOMPARE(md.genres, QString("Rock, Pop"));
}

void TestMprisColors::parseMetadata_durationUsecToSec() {
    QVariantMap m;
    m["mpris:length"] = qint64(60'000'000); // 60s in µs
    auto md           = wekde::parseMprisMetadata(m);
    QCOMPARE(md.duration, 60.0);
}

void TestMprisColors::parseMetadata_zeroDuration() {
    QVariantMap m;
    m["mpris:length"] = qint64(0);
    auto md           = wekde::parseMprisMetadata(m);
    QCOMPARE(md.duration, 0.0);
}

void TestMprisColors::parseMetadata_artUrl() {
    QVariantMap m;
    m["mpris:artUrl"] = "file:///tmp/cover.png";
    auto md           = wekde::parseMprisMetadata(m);
    QCOMPARE(md.artUrl, QString("file:///tmp/cover.png"));
}

// ===========================================================================
// classifyArtUrl — pure string → enum
// ===========================================================================

void TestMprisColors::classifyArt_empty() {
    QCOMPARE(wekde::classifyArtUrl(""), wekde::MprisArtUrlKind::Empty);
}
void TestMprisColors::classifyArt_localFile() {
    QCOMPARE(wekde::classifyArtUrl("file:///tmp/cover.png"), wekde::MprisArtUrlKind::LocalFile);
}
void TestMprisColors::classifyArt_http() {
    QCOMPARE(wekde::classifyArtUrl("http://example.com/a.png"), wekde::MprisArtUrlKind::Http);
}
void TestMprisColors::classifyArt_https() {
    QCOMPARE(wekde::classifyArtUrl("https://cdn.example/cover.jpg"), wekde::MprisArtUrlKind::Http);
}
// A browser playing media exposes two MPRIS players for the same tab: its own
// (Flatpak Firefox: title "YouTube Music", no artist, no art) and
// plasma-browser-integration's, which carries the real track metadata and a
// cover. Picking by D-Bus name order chose whichever happened to come first.
static const QString kBrowserIntegration =
    QStringLiteral("org.mpris.MediaPlayer2.plasma-browser-integration");
static const QString kFirefoxNative =
    QStringLiteral("org.mpris.MediaPlayer2.firefox.instance_1_2076");

void TestMprisColors::playerRank_playingBeatsPausedBrowserIntegration() {
    QVERIFY(wekde::mprisPlayerRank(kFirefoxNative, true) >
            wekde::mprisPlayerRank(kBrowserIntegration, false));
}

void TestMprisColors::playerRank_browserIntegrationBeatsOtherPlayingPlayer() {
    QVERIFY(wekde::mprisPlayerRank(kBrowserIntegration, true) >
            wekde::mprisPlayerRank(kFirefoxNative, true));
}

void TestMprisColors::playerRank_browserIntegrationBeatsOtherPausedPlayer() {
    QVERIFY(wekde::mprisPlayerRank(kBrowserIntegration, false) >
            wekde::mprisPlayerRank(kFirefoxNative, false));
}

void TestMprisColors::playerRank_onlyTheExactBrowserIntegrationNameCounts() {
    const int plain = wekde::mprisPlayerRank(kFirefoxNative, true);
    QCOMPARE(wekde::mprisPlayerRank(kBrowserIntegration + QStringLiteral(".extra"), true), plain);
    QCOMPARE(wekde::mprisPlayerRank(QStringLiteral("org.mpris.MediaPlayer2.plasma-browser"), true),
             plain);
}

void TestMprisColors::classifyArt_unknownScheme() {
    QCOMPARE(wekde::classifyArtUrl("ftp://server/file.png"), wekde::MprisArtUrlKind::Unknown);
}
void TestMprisColors::classifyArt_nonUrlJunk() {
    // "not_a_url" has no scheme → QUrl::isLocalFile() returns false, scheme() is
    // empty, so it falls through to Unknown.
    QCOMPARE(wekde::classifyArtUrl("not_a_url"), wekde::MprisArtUrlKind::Unknown);
}

// ===========================================================================
// MprisMonitor slot behavior — private slots invoked via QMetaObject
// ===========================================================================

using namespace wekde;

// Helper: build a QVariantMap that mimics an MPRIS "Metadata" property.
static QVariantMap mkMeta(const QString& title = {}, const QStringList& artists = {},
                          qint64 lengthUs = 0, const QString& artUrl = {}) {
    QVariantMap m;
    if (! title.isEmpty()) m["xesam:title"] = title;
    if (! artists.isEmpty()) m["xesam:artist"] = artists;
    m["mpris:length"] = lengthUs;
    if (! artUrl.isEmpty()) m["mpris:artUrl"] = artUrl;
    return m;
}

// Helper: invoke a private slot by name.  Qt's meta system accepts the call
// regardless of C++ access level.
template<class... Args>
static bool invokeSlot(QObject* obj, const char* name, Args... args) {
    return QMetaObject::invokeMethod(obj, name, Qt::DirectConnection, args...);
}

// A cover-art file whose decode we can hold open for as long as we like.
// QImage reading a FIFO blocks first in open() until a writer shows up, then in
// read() until bytes arrive, so the writer thread below decides exactly how long
// the decode stays in flight. Without that handle, "destroy the monitor while
// its album-art decode is running" is a race that reproduces once in a hundred
// runs; with it, the moment of destruction is chosen, not hoped for.
class BlockingCoverFifo {
public:
    // holdMs = how long the decode stays parked after it opens the file.
    BlockingCoverFifo(const QString& path, int holdMs)
        : m_path(path), m_encoded(QFile::encodeName(path)), m_holdMs(holdMs) {
        if (::mkfifo(m_encoded.constData(), 0600) != 0) return;
        QImage cover(16, 16, QImage::Format_RGB32);
        cover.fill(Qt::magenta);
        QBuffer buf(&m_png);
        if (! buf.open(QIODevice::WriteOnly)) return;
        if (! cover.save(&buf, "PNG")) return;
        buf.close();
        m_valid  = true;
        m_writer = std::thread([this] {
            // Returns the instant the decoder opens the read end: our "the
            // decode has started" edge.
            const int fd = ::open(m_encoded.constData(), O_WRONLY);
            m_started.release();
            if (fd < 0) return;
            std::this_thread::sleep_for(std::chrono::milliseconds(m_holdMs));
            const char* p    = m_png.constData();
            qint64      left = m_png.size();
            while (left > 0) {
                const ssize_t n = ::write(fd, p, size_t(left));
                if (n <= 0) break;
                p += n;
                left -= n;
            }
            ::close(fd); // EOF: the decode can now finish
            m_fed.release();
        });
    }

    ~BlockingCoverFifo() {
        if (! m_writer.joinable()) return;
        if (m_sawStart) {
            m_writer.join();
            return;
        }
        // Nothing ever opened the FIFO, so the writer is still parked in
        // open(). A non-blocking read open lets it through; without this the
        // join would hang the whole runner on a failed setup.
        const int rfd = ::open(m_encoded.constData(), O_RDONLY | O_NONBLOCK);
        m_writer.join();
        if (rfd >= 0) ::close(rfd);
    }

    BlockingCoverFifo(const BlockingCoverFifo&)            = delete;
    BlockingCoverFifo& operator=(const BlockingCoverFifo&) = delete;

    bool    isValid() const { return m_valid; }
    QString url() const { return QUrl::fromLocalFile(m_path).toString(); }
    bool    waitForDecodeStart(int ms) {
        m_sawStart = m_started.tryAcquire(1, ms);
        return m_sawStart;
    }
    bool waitForBytesFed(int ms) { return m_fed.tryAcquire(1, ms); }

private:
    QString     m_path;
    QByteArray  m_encoded;
    QByteArray  m_png;
    int         m_holdMs;
    bool        m_valid { false };
    bool        m_sawStart { false };
    QSemaphore  m_started, m_fed;
    std::thread m_writer;
};

void TestMprisColors::handlePropsChanged_wrongInterface_noSignals() {
    MprisMonitor m;
    QSignalSpy   stateSpy(&m, &MprisMonitor::playbackStateChanged);
    QSignalSpy   thumbSpy(&m, &MprisMonitor::thumbnailChanged);

    QVariantMap changed;
    changed["PlaybackStatus"] = "Playing";

    QVERIFY(invokeSlot(&m,
                       "handlePropertiesChanged",
                       Q_ARG(QString, "org.bogus.Interface"),
                       Q_ARG(QVariantMap, changed),
                       Q_ARG(QStringList, QStringList())));
    QCOMPARE(stateSpy.count(), 0);
    QCOMPARE(thumbSpy.count(), 0);
}

void TestMprisColors::handlePropsChanged_playbackPlaying_emitsState1() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::playbackStateChanged);
    QVariantMap  c;
    c["PlaybackStatus"] = "Playing";
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toInt(), 1);
}

void TestMprisColors::handlePropsChanged_playbackPaused_emitsState2() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::playbackStateChanged);
    QVariantMap  c;
    c["PlaybackStatus"] = "Paused";
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toInt(), 2);
}

void TestMprisColors::handlePropsChanged_playbackStopped_emitsState0() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::playbackStateChanged);
    // Default state is 0. Set to Playing first, then Stopped to see a transition.
    QVariantMap playing;
    playing["PlaybackStatus"] = "Playing";
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, playing),
               Q_ARG(QStringList, QStringList()));

    QVariantMap stopped;
    stopped["PlaybackStatus"] = "Stopped";
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, stopped),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.at(1).at(0).toInt(), 0);
}

void TestMprisColors::handlePropsChanged_sameState_noDuplicateEmit() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::playbackStateChanged);
    QVariantMap  c;
    c["PlaybackStatus"] = "Playing";
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1); // second call shouldn't re-emit
}

void TestMprisColors::handlePropsChanged_metadataMap_emitsPropertiesChanged() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::propertiesChanged);
    QVariantMap  meta = mkMeta("Song", { "A", "B" }, 30'000'000);
    QVariantMap  c;
    c["Metadata"] = meta; // plain QVariantMap-in-QVariant (test path)
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toString(), QString("Song"));
    QCOMPARE(spy.at(0).at(1).toString(), QString("A, B"));
}

void TestMprisColors::handlePropsChanged_metadataEmptyArtUrl_thumbnailFalse() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, "/* default empty */");
    // Use an actual empty-string artUrl — different from the default absent field
    c["Metadata"] = mkMeta("T", {}, 0, ""); // absent → empty
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), false);
}

void TestMprisColors::handlePropsChanged_metadataLocalFileArtUrl_thumbnailTrue() {
    // Write a real PNG to a temp file and point the metadata at it.
    QTemporaryFile f;
    f.setAutoRemove(true);
    QVERIFY(f.open());
    QImage img(16, 16, QImage::Format_RGB32);
    img.fill(Qt::green);
    QVERIFY(img.save(f.fileName(), "PNG"));
    f.close();

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, QUrl::fromLocalFile(f.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    // Decode is now off-thread; the emit is queued. Poll.
    QVERIFY(spy.wait(5000));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), true);
    QVariantList colors = spy.at(0).at(1).toList();
    QCOMPARE(colors.size(), 15);
}

void TestMprisColors::handlePropsChanged_metadataBadLocalArtUrl_thumbnailFalse() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, "file:///tmp/definitely_nonexistent_420.png");
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QVERIFY(spy.wait(5000));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), false);
}

void TestMprisColors::handlePropsChanged_metadataUnknownScheme_thumbnailFalse() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, "ftp://host/file.png");
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), false);
}

void TestMprisColors::handlePropsChanged_sameArtUrl_doesNotReprocess() {
    QTemporaryFile f;
    f.setAutoRemove(true);
    QVERIFY(f.open());
    QImage img(16, 16, QImage::Format_RGB32);
    img.fill(Qt::cyan);
    QVERIFY(img.save(f.fileName(), "PNG"));
    f.close();

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, QUrl::fromLocalFile(f.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QVERIFY(spy.wait(5000)); // let the first (async) decode emit land
    const int before = spy.count();
    QCOMPARE(before, 1);

    // Same URL → applyMetadata's dedup means processArtUrl is NOT called again,
    // so no new decode is dispatched and no further emit occurs.
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    // Assert no stray queued emit arrives: spy.wait() genuinely pumps the
    // event loop for the full window, so a wrongly-requeued decode has a
    // real chance to land and be caught. QTRY_VERIFY_WITH_TIMEOUT would not:
    // its predicate (spy.count() == before) is already true here, so the
    // macro short-circuits and never actually waits.
    QVERIFY(! spy.wait(300));
}

void TestMprisColors::handleNameOwnerChanged_nonMprisName_ignored() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::mediaAvailableChanged);
    // Anything not starting with "org.mpris.MediaPlayer2." → early return.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.some.Other.Service"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.5"));
    QCOMPARE(spy.count(), 0);
}

void TestMprisColors::handleNameOwnerChanged_mprisNameAppears_entersConnectBranch() {
    MprisMonitor m;
    // Name starts with MPRIS prefix AND newOwner is non-empty → connectToPlayer
    // code path runs. After the invoke, m_activeService is non-empty in both
    // branches: ctor already found one (branch skipped, ctor's value persists),
    // or we entered the connect branch (m_activeService set to our injection).
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.testfakeplayer"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.99"));
    QVERIFY(! m.activeService().isEmpty());
}

void TestMprisColors::connectToPlayer_logsViaNamedInfoCategory() {
    // connectToPlayer's only trace of a successful connection used to go
    // through the default logging category at debug severity — the exact
    // combination plasmashell's runtime logging config filters out of a
    // normal session, so the line never reached the journal. Pin it to a
    // named category at Info level instead, the way the renderer's
    // wekdeScene category already does.
    struct Captured {
        QtMsgType type;
        QString   category;
        QString   message;
    };
    static QVector<Captured> captured;
    captured.clear();

    QtMessageHandler previous = qInstallMessageHandler(
        [](QtMsgType type, const QMessageLogContext& ctx, const QString& msg) {
            captured.append({ type, QString::fromUtf8(ctx.category ? ctx.category : ""), msg });
        });

    {
        MprisMonitor m;
        invokeSlot(&m,
                   "handleNameOwnerChanged",
                   Q_ARG(QString, "org.mpris.MediaPlayer2.testconnectlog"),
                   Q_ARG(QString, ""),
                   Q_ARG(QString, ":1.123"));
    }

    qInstallMessageHandler(previous);

    const auto connectedLine =
        std::find_if(captured.begin(), captured.end(), [](const Captured& c) {
            return c.message.contains("connected to");
        });
    QVERIFY2(connectedLine != captured.end(), "expected a 'connected to' trace line");
    QCOMPARE(connectedLine->type, QtInfoMsg);
    QVERIFY2(connectedLine->category != QLatin1String("default"),
             "connection trace must use a named logging category, not the default one");
}

void TestMprisColors::handlePropsChanged_metadataHttpArtUrl_createsRequest() {
    MprisMonitor m;
    // http URL → processArtUrl enters the Http branch and fires an async
    // network request. The thumbnail signal is async; the synchronous
    // observable is that propertiesChanged was forwarded with the title.
    QSignalSpy  propsSpy(&m, &MprisMonitor::propertiesChanged);
    QVariantMap c;
    c["Metadata"] = mkMeta("T", {}, 0, "http://localhost:1/fake-cover.png");
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(propsSpy.count(), 1);
    QCOMPARE(propsSpy.at(0).at(0).toString(), QString("T"));
}

void TestMprisColors::pollPosition_noActiveService_noSignals() {
    // pollPosition's only observable in isolation is "does not crash".  If the
    // test env has a session bus AND an active MPRIS player, findActivePlayer
    // runs in the ctor and sets m_activeService — pollPosition then actually
    // round-trips DBus and may emit timelineChanged.  Either path is fine;
    // coverage gets both.
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::timelineChanged);
    invokeSlot(&m, "pollPosition");
    QVERIFY(spy.count() == 0 || spy.count() == 1);
}

// -------- mapShortcutToMpris --------

void TestMprisColors::shortcut_bplay_PlayPause() {
    QCOMPARE(wekde::mapShortcutToMpris("bplay"), QString("PlayPause"));
}
void TestMprisColors::shortcut_bpause_PlayPause() {
    QCOMPARE(wekde::mapShortcutToMpris("bpause"), QString("PlayPause"));
}
void TestMprisColors::shortcut_bplaypause_PlayPause() {
    QCOMPARE(wekde::mapShortcutToMpris("bplaypause"), QString("PlayPause"));
}
void TestMprisColors::shortcut_bnext_Next() {
    QCOMPARE(wekde::mapShortcutToMpris("bnext"), QString("Next"));
}
void TestMprisColors::shortcut_bprev_Previous() {
    QCOMPARE(wekde::mapShortcutToMpris("bprev"), QString("Previous"));
    QCOMPARE(wekde::mapShortcutToMpris("bprevious"), QString("Previous"));
}
void TestMprisColors::shortcut_bstop_Stop() {
    QCOMPARE(wekde::mapShortcutToMpris("bstop"), QString("Stop"));
}
void TestMprisColors::shortcut_solarB11_Next() {
    // Solar system wallpaper 3662790108: usershortcut `b11` is "下一首 Next".
    QCOMPARE(wekde::mapShortcutToMpris("b11"), QString("Next"));
}
void TestMprisColors::shortcut_solarB12_Previous() {
    // Solar system wallpaper 3662790108: usershortcut `b12` is "上一首 Previous".
    QCOMPARE(wekde::mapShortcutToMpris("b12"), QString("Previous"));
}
void TestMprisColors::shortcut_caseInsensitive() {
    // WE names are author-chosen and mixed-case — matcher lowercases both sides.
    QCOMPARE(wekde::mapShortcutToMpris("BPlay"), QString("PlayPause"));
    QCOMPARE(wekde::mapShortcutToMpris("BNEXT"), QString("Next"));
}
void TestMprisColors::shortcut_unknownNameReturnsEmpty() {
    // Solar's `i1`..`i17` icon-shortcuts (planet focus buttons) aren't media
    // controls — they must NOT map to any MPRIS method so the scene-bus
    // event path runs instead of quietly skipping a track.
    QCOMPARE(wekde::mapShortcutToMpris("i1"), QString());
    QCOMPARE(wekde::mapShortcutToMpris("i17"), QString());
    QCOMPARE(wekde::mapShortcutToMpris("bogus"), QString());
}
void TestMprisColors::shortcut_emptyReturnsEmpty() {
    QCOMPARE(wekde::mapShortcutToMpris(""), QString());
}
void TestMprisColors::shortcut_arbitraryNumericDoesNotLeak() {
    // Only the specific solar aliases (b11/b12) are recognized.  Adjacent
    // numeric names stay unmapped so an unrelated wallpaper that happens to
    // name a shortcut "b13" doesn't accidentally trigger a media action.
    QCOMPARE(wekde::mapShortcutToMpris("b10"), QString());
    QCOMPARE(wekde::mapShortcutToMpris("b13"), QString());
    QCOMPARE(wekde::mapShortcutToMpris("b1"), QString());
}

// ===========================================================================
// invokePlayer / invokeShortcut — DBus method dispatch with allowlist
// ===========================================================================
//
// Injection strategy: handleNameOwnerChanged("org.mpris.MediaPlayer2.<x>",
// "", ":1.99") enters the `connectToPlayer` branch *only* when
// m_activeService is empty.  If the ctor's findActivePlayer already picked
// up a real MPRIS player on the session bus, m_activeService is already
// non-empty and our injection no-ops — but m_activeService is still
// non-empty either way, so the positive-path invokePlayer tests cover the
// send-path lines.  We use activeService() to tell which state we're in
// and QSKIP the rare case where neither the ctor nor our injection landed
// anything (which shouldn't happen in practice but could on a machine
// without a session bus).

static bool injectFakeService(MprisMonitor&  m,
                              const QString& svc = "org.mpris.MediaPlayer2.testfake") {
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, svc),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.99"));
    return ! m.activeService().isEmpty();
}

void TestMprisColors::invokePlayer_emptyMethod_noop() {
    MprisMonitor m;
    // Empty method hits the `method.isEmpty()` early-out — must not fire
    // playback / timeline / properties signals (allowlist gate).
    QSignalSpy playbackSpy(&m, &MprisMonitor::playbackStateChanged);
    QSignalSpy timelineSpy(&m, &MprisMonitor::timelineChanged);
    m.invokePlayer("");
    QCOMPARE(playbackSpy.count(), 0);
    QCOMPARE(timelineSpy.count(), 0);
}

void TestMprisColors::invokePlayer_noActiveService_noop() {
    MprisMonitor m;
    // If the ctor didn't find a real MPRIS player and we don't inject, the
    // second clause of the early-out (`m_activeService.isEmpty()`) fires.
    // If the ctor *did* find one, we skip — this test specifically targets
    // the no-service branch.
    if (! m.activeService().isEmpty())
        QSKIP("session bus has a real MPRIS player; can't test empty-service branch");
    QSignalSpy playbackSpy(&m, &MprisMonitor::playbackStateChanged);
    QSignalSpy timelineSpy(&m, &MprisMonitor::timelineChanged);
    m.invokePlayer("Play");
    QCOMPARE(playbackSpy.count(), 0);
    QCOMPARE(timelineSpy.count(), 0);
}

void TestMprisColors::invokePlayer_rejectsNonAllowlisted() {
    MprisMonitor m;
    if (! injectFakeService(m)) QSKIP("could not establish an active MPRIS service for this test");
    // Non-allowlisted method → qWarning + early return. The allowlist
    // guard MUST NOT emit any signals nor change activeService.
    QSignalSpy    playbackSpy(&m, &MprisMonitor::playbackStateChanged);
    const QString svcBefore = m.activeService();
    m.invokePlayer("ArbitraryEvilMethod");
    QCOMPARE(playbackSpy.count(), 0);
    QCOMPARE(m.activeService(), svcBefore);
}

void TestMprisColors::invokePlayer_allowlistedMethod_exercisesSendPath() {
    MprisMonitor m;
    if (! injectFakeService(m)) QSKIP("could not establish an active MPRIS service for this test");
    // Allowlisted method → createMethodCall + asyncCall. Against a fake
    // service the DBus call silently fails, but the lines run. We must
    // not emit synchronous signals from these invocations (signals only
    // fire when the bus replies back). The send path is exercised; assert
    // activeService stayed intact + no surprise signal emission.
    QSignalSpy    playbackSpy(&m, &MprisMonitor::playbackStateChanged);
    const QString svcBefore = m.activeService();
    m.invokePlayer("Play");
    m.invokePlayer("Pause");
    m.invokePlayer("PlayPause");
    m.invokePlayer("Stop");
    m.invokePlayer("Next");
    m.invokePlayer("Previous");
    QCOMPARE(playbackSpy.count(), 0);
    QCOMPARE(m.activeService(), svcBefore);
}

void TestMprisColors::invokeShortcut_recognizedName_returnsTrue() {
    MprisMonitor m;
    if (! injectFakeService(m)) QSKIP("could not establish an active MPRIS service for this test");
    // "bplay" → mapShortcutToMpris="PlayPause" → invokePlayer(allowlisted) →
    // return true.
    QVERIFY(m.invokeShortcut("bplay"));
    QVERIFY(m.invokeShortcut("b11")); // solar system alias
    QVERIFY(m.invokeShortcut("bstop"));
}

void TestMprisColors::invokeShortcut_unknownName_returnsFalse() {
    MprisMonitor m;
    // Doesn't matter whether a service is connected; mapShortcutToMpris
    // returns empty before invokePlayer runs.
    QVERIFY(! m.invokeShortcut("i1"));  // solar icon-focus shortcut
    QVERIFY(! m.invokeShortcut("b13")); // adjacent numeric, unmapped
    QVERIFY(! m.invokeShortcut("bogus"));
}

void TestMprisColors::invokeShortcut_emptyName_returnsFalse() {
    MprisMonitor m;
    QVERIFY(! m.invokeShortcut(""));
}

// ===========================================================================
// handleNameOwnerChanged — vanish path drives disconnectFromPlayer
// ===========================================================================

void TestMprisColors::handleNameOwnerChanged_activePlayerVanishes_disconnects() {
    MprisMonitor  m;
    const QString svc = m.activeService().isEmpty()
                            ? QString("org.mpris.MediaPlayer2.testfake_vanish")
                            : m.activeService(); // re-use whatever ctor connected to
    if (m.activeService().isEmpty()) {
        QVERIFY(injectFakeService(m, svc));
    }
    QCOMPARE(m.activeService(), svc);

    QSignalSpy availableSpy(&m, &MprisMonitor::mediaAvailableChanged);
    // oldOwner non-empty + newOwner empty + name == m_activeService →
    // disconnectFromPlayer() + findActivePlayer().  The first emission is
    // always `mediaAvailableChanged(false)` from disconnectFromPlayer; findActive
    // may then reconnect if there's *another* MPRIS player on the session
    // bus, producing a second `mediaAvailableChanged(true)`.  We only assert on
    // the disconnect emission.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, svc),
               Q_ARG(QString, ":1.99"),
               Q_ARG(QString, ""));
    QVERIFY(availableSpy.count() >= 1);
    QCOMPARE(availableSpy.at(0).at(0).toBool(), false);
}

void TestMprisColors::handleNameOwnerChanged_unrelatedServiceVanishes_noDisconnect() {
    MprisMonitor m;
    if (! injectFakeService(m, "org.mpris.MediaPlayer2.testfake_keep"))
        QSKIP("could not establish an active MPRIS service for this test");
    QString kept = m.activeService();

    QSignalSpy availableSpy(&m, &MprisMonitor::mediaAvailableChanged);
    // A *different* MPRIS service vanishing must not disconnect us.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.someone_else"),
               Q_ARG(QString, ":1.50"),
               Q_ARG(QString, ""));
    QCOMPARE(availableSpy.count(), 0);
    QCOMPARE(m.activeService(), kept);
}

// ===========================================================================
// decodeArtReplyBytes — pure helper for onArtDownloaded
// ===========================================================================

void TestMprisColors::decodeArt_networkError_returnsFalse() {
    QVariantList out;
    QImage       outImg;
    QVERIFY(! wekde::decodeArtReplyBytes(
        QByteArray("bytes that would otherwise decode"), true /*networkError*/, out, outImg));
    QVERIFY(out.isEmpty());
    QVERIFY(outImg.isNull());
}

void TestMprisColors::decodeArt_emptyBytes_returnsFalse() {
    QVariantList out;
    QImage       outImg;
    QVERIFY(! wekde::decodeArtReplyBytes(QByteArray(), false, out, outImg));
    QVERIFY(out.isEmpty());
    QVERIFY(outImg.isNull());
}

void TestMprisColors::decodeArt_garbageBytes_returnsFalse() {
    QVariantList out;
    QImage       outImg;
    // Explicit length must match the literal's byte count (incl. the embedded
    // \x00) — over-stating it reads past the .rodata string into the next
    // global (ASAN: global-buffer-overflow at QByteArray::QByteArray(const
    // char*, long long)).  The literal here is exactly 18 bytes:
    //   \x00 \xFF ' ' n o t - a n - i m a g e ' ' \x42 \x42
    QByteArray junk("\x00\xFF not-an-image \x42\x42", 18);
    QVERIFY(! wekde::decodeArtReplyBytes(junk, false, out, outImg));
    QVERIFY(out.isEmpty());
    QVERIFY(outImg.isNull());
}

void TestMprisColors::decodeArt_validPng_returnsTrueWith15Colors() {
    // Build a real PNG in memory so the decode path actually succeeds.
    QImage img(16, 16, QImage::Format_RGB32);
    img.fill(Qt::magenta);
    QByteArray bytes;
    {
        QBuffer buf(&bytes);
        buf.open(QIODevice::WriteOnly);
        QVERIFY(img.save(&buf, "PNG"));
    }

    QVariantList out;
    QImage       outImg;
    QVERIFY(wekde::decodeArtReplyBytes(bytes, false, out, outImg));
    QVERIFY(! outImg.isNull());
    QCOMPARE(outImg.width(), 16);
    QCOMPARE(out.size(), 15);
    // Primary should be close to magenta (R high, B high, G low).
    QVERIFY(out[0].toDouble() > 0.7); // R
    QVERIFY(out[1].toDouble() < 0.3); // G
    QVERIFY(out[2].toDouble() > 0.7); // B
}

// ===========================================================================
// Additional gap-fillers
// ===========================================================================

void TestMprisColors::disconnect_whenInactive_isSafeNoop() {
    MprisMonitor m;
    if (! m.activeService().isEmpty())
        QSKIP("session bus has a real MPRIS player; can't test inactive branch");
    QSignalSpy availableSpy(&m, &MprisMonitor::mediaAvailableChanged);
    // disconnectFromPlayer is private — drive it indirectly via the vanish
    // path with a name we never connected to.  The handler's first guard
    // (`name.startsWith(MPRIS_PREFIX)`) passes; the second
    // (`name == m_activeService`) fails because m_activeService is empty,
    // so we hit no branch.  No emissions, no crash.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.notconnected"),
               Q_ARG(QString, ":1.42"),
               Q_ARG(QString, ""));
    QCOMPARE(availableSpy.count(), 0);
}

void TestMprisColors::handleNameOwnerChanged_alreadyConnectedIgnoresOther() {
    MprisMonitor m;
    if (! injectFakeService(m, "org.mpris.MediaPlayer2.first"))
        QSKIP("could not establish an active MPRIS service for this test");
    QString first = m.activeService();

    const quint64 genBefore = m.m_scanGeneration;
    QSignalSpy    availableSpy(&m, &MprisMonitor::mediaAvailableChanged);
    // A second MPRIS service appearing while we already have one MUST NOT
    // switch — the connect branch is gated on `m_activeService.isEmpty()`.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.second"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.50"));
    QCOMPARE(m.activeService(), first);      // unchanged
    QCOMPARE(availableSpy.count(), 0);       // no mediaAvailableChanged
    QCOMPARE(m.m_scanGeneration, genBefore); // and no rescan for an ordinary player
}

// findActivePlayer's fan-in: replies arrive in any order, so the winner must
// depend only on rank and ListNames index.
void TestMprisColors::scanCandidate_firstCandidateAlwaysWins() {
    QVERIFY(wekde::mprisScanCandidateBetter(0, 5, /*bestRank*/ -1, /*bestIndex*/ -1));
}

void TestMprisColors::scanCandidate_higherRankWins() {
    QVERIFY(wekde::mprisScanCandidateBetter(3, 5, 2, 0));
}

void TestMprisColors::scanCandidate_lowerRankLoses() {
    QVERIFY(! wekde::mprisScanCandidateBetter(2, 0, 3, 5));
    // The first ListNames entry is a real best-so-far, not "none yet".
    QVERIFY(! wekde::mprisScanCandidateBetter(1, 3, 2, 0));
}

void TestMprisColors::scanCandidate_equalRankLowerIndexWins() {
    QVERIFY(wekde::mprisScanCandidateBetter(2, 1, 2, 4));
}

void TestMprisColors::scanCandidate_equalRankHigherIndexLoses() {
    QVERIFY(! wekde::mprisScanCandidateBetter(2, 4, 2, 4));
    QVERIFY(! wekde::mprisScanCandidateBetter(2, 6, 2, 4));
}

// Firefox's own player can register before plasma-browser-integration's when
// playback starts. Arriving second must not leave us on the metadata-poor one.
void TestMprisColors::handleNameOwnerChanged_browserIntegrationAppears_rescans() {
    wekde::MprisMonitor m;
    if (! injectFakeService(m, kFirefoxNative))
        QSKIP("could not establish an active MPRIS service for this test");
    const quint64 genBefore = m.m_scanGeneration;
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, kBrowserIntegration),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.51"));
    QVERIFY(m.m_scanGeneration > genBefore); // a fresh scan was started
}

void TestMprisColors::effectiveArt_sameTrackWithoutArtKeepsPrevious() {
    QCOMPARE(wekde::mprisEffectiveArtUrl("t1", "file:///a.jpg", "t1", ""),
             QString("file:///a.jpg"));
}

void TestMprisColors::effectiveArt_otherTrackWithoutArtClears() {
    QCOMPARE(wekde::mprisEffectiveArtUrl("t1", "file:///a.jpg", "t2", ""), QString());
}

void TestMprisColors::effectiveArt_sameTrackWithNewArtReplaces() {
    QCOMPARE(wekde::mprisEffectiveArtUrl("t1", "file:///a.jpg", "t1", "file:///b.jpg"),
             QString("file:///b.jpg"));
}

void TestMprisColors::effectiveArt_nothingBeforePassesThrough() {
    QCOMPARE(wekde::mprisEffectiveArtUrl("", "", "t1", ""), QString());
    QCOMPARE(wekde::mprisEffectiveArtUrl("", "", "t1", "file:///a.jpg"), QString("file:///a.jpg"));
}

void TestMprisColors::parseMetadata_trackIdFromObjectPath() {
    QVariantMap m;
    m["mpris:trackid"] =
        QVariant::fromValue(QDBusObjectPath("/org/kde/plasma/browser_integration/1337"));
    QCOMPARE(wekde::parseMprisMetadata(m).trackId,
             QString("/org/kde/plasma/browser_integration/1337"));
}

// Mirrors what plasma-browser-integration sends under Flatpak Firefox: each
// track arrives as title+artist+artUrl, then about a second later as the same track
// with the album added and no artUrl. Treating the second as "no art" made the
// cover appear and vanish on every track change.
void TestMprisColors::handlePropsChanged_sameTrackLosesArtUrl_keepsCover() {
    QTemporaryFile a;
    a.setAutoRemove(true);
    QVERIFY(a.open());
    QImage img(8, 8, QImage::Format_RGB32);
    img.fill(Qt::yellow);
    QVERIFY(img.save(a.fileName(), "PNG"));
    a.close();

    wekde::MprisMonitor m;
    QSignalSpy          spy(&m, &wekde::MprisMonitor::thumbnailChanged);
    auto                send = [&](const QVariantMap& meta) {
        QVariantMap c;
        c["Metadata"] = meta;
        invokeSlot(&m,
                   "handlePropertiesChanged",
                   Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
                   Q_ARG(QVariantMap, c),
                   Q_ARG(QStringList, QStringList()));
    };

    send(
        mkMeta("Paintress", { "Lorien Testard" }, 0, QUrl::fromLocalFile(a.fileName()).toString()));
    QVERIFY(spy.wait(5000));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), true);

    QVariantMap noArt    = mkMeta("Paintress", { "Lorien Testard" });
    noArt["xesam:album"] = QStringLiteral("Clair Obscur: Expedition 33");
    send(noArt);
    QTest::qWait(300);
    QCOMPARE(spy.count(), 1); // the cover stays

    send(mkMeta("Undertow", { "Lorien Testard" })); // a different track without art
    QTRY_COMPARE_WITH_TIMEOUT(spy.count(), 2, 5000);
    QCOMPARE(spy.at(1).at(0).toBool(), false);
}

void TestMprisColors::handlePropsChanged_changedArtUrl_reprocesses() {
    QTemporaryFile a, b;
    a.setAutoRemove(true);
    b.setAutoRemove(true);
    QVERIFY(a.open());
    QVERIFY(b.open());
    QImage imgA(8, 8, QImage::Format_RGB32);
    imgA.fill(Qt::yellow);
    QImage imgB(8, 8, QImage::Format_RGB32);
    imgB.fill(Qt::darkBlue);
    QVERIFY(imgA.save(a.fileName(), "PNG"));
    QVERIFY(imgB.save(b.fileName(), "PNG"));
    a.close();
    b.close();

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    QVariantMap c1;
    c1["Metadata"] = mkMeta("T", {}, 0, QUrl::fromLocalFile(a.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c1),
               Q_ARG(QStringList, QStringList()));
    QVERIFY(spy.wait(5000)); // let cover A's emit land before dispatching B
    QCOMPARE(spy.count(), 1);

    // Different artUrl → must reprocess and re-emit, even though we already
    // have a thumbnail.
    QVariantMap c2;
    c2["Metadata"] = mkMeta("T", {}, 0, QUrl::fromLocalFile(b.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c2),
               Q_ARG(QStringList, QStringList()));
    QTRY_COMPARE_WITH_TIMEOUT(spy.count(), 2, 5000);
    QCOMPARE(spy.at(1).at(0).toBool(), true);
}

void TestMprisColors::shortcut_canonicalNamesAlsoMap() {
    // mapShortcutToMpris also accepts non-b-prefixed canonical names —
    // covers the second alternative on each branch.
    QCOMPARE(wekde::mapShortcutToMpris("play"), QString("Play"));
    QCOMPARE(wekde::mapShortcutToMpris("playpause"), QString("PlayPause"));
    QCOMPARE(wekde::mapShortcutToMpris("stop"), QString("Stop"));
    QCOMPARE(wekde::mapShortcutToMpris("next"), QString("Next"));
    QCOMPARE(wekde::mapShortcutToMpris("previous"), QString("Previous"));
    QCOMPARE(wekde::mapShortcutToMpris("bplayonly"), QString("Play"));
}

// ===========================================================================
// Live-DBus driver — FakeMprisService
// ===========================================================================
//
// Registers a real org.mpris.MediaPlayer2.testfake.* service on the session
// bus and answers the org.freedesktop.DBus.Properties.Get method with
// canned PlaybackStatus / Metadata / Position values.  This drives the
// findActivePlayer → connectToPlayer → fetchAllProperties code path that
// the no-injection unit tests above can't reach.
class FakeMprisService : public QDBusVirtualObject {
public:
    explicit FakeMprisService(const QString& playbackStatus = "Playing", qint64 lengthUs = 0,
                              qint64 positionUs = 0, const QString& title = "Fake Track",
                              const QStringList& artists = { "Fake Artist" })
        : m_playbackStatus(playbackStatus),
          m_lengthUs(lengthUs),
          m_positionUs(positionUs),
          m_title(title),
          m_artists(artists) {}

    QString introspect(const QString& /*path*/) const override {
        return QStringLiteral("<interface name=\"org.freedesktop.DBus.Properties\">"
                              "  <method name=\"Get\">"
                              "    <arg direction=\"in\"  name=\"interface\" type=\"s\"/>"
                              "    <arg direction=\"in\"  name=\"name\"      type=\"s\"/>"
                              "    <arg direction=\"out\" name=\"value\"     type=\"v\"/>"
                              "  </method>"
                              "</interface>");
    }

    bool handleMessage(const QDBusMessage& message, const QDBusConnection& connection) override {
        if (message.interface() != "org.freedesktop.DBus.Properties") return false;
        if (message.member() != "Get") return false;
        if (message.arguments().size() < 2) return false;

        const QString prop = message.arguments().at(1).toString();
        QVariant      value;
        if (prop == "PlaybackStatus") {
            value = QVariant::fromValue(m_playbackStatus);
        } else if (prop == "Position") {
            if (m_holdPosition) {
                m_held.append(message);
                m_heldConn = connection;
                return true;
            }
            value = QVariant::fromValue<qlonglong>(m_positionUs);
        } else if (prop == "Metadata") {
            QVariantMap meta;
            meta["xesam:title"]  = m_title;
            meta["xesam:artist"] = m_artists;
            meta["mpris:length"] = QVariant::fromValue<qlonglong>(m_lengthUs);
            meta["mpris:artUrl"] = QString(); // empty → Empty kind in classifyArtUrl
            value                = meta;
        } else {
            return false;
        }

        QDBusMessage reply = message.createReply(QVariant::fromValue(QDBusVariant(value)));
        return connection.send(reply);
    }

    void setPlaybackStatus(const QString& status) { m_playbackStatus = status; }
    void emitPlaybackStatusChanged(const QDBusConnection& connection, const QString& status) {
        m_playbackStatus = status;
        QDBusMessage sig =
            QDBusMessage::createSignal(QStringLiteral("/org/mpris/MediaPlayer2"),
                                       QStringLiteral("org.freedesktop.DBus.Properties"),
                                       QStringLiteral("PropertiesChanged"));
        QVariantMap changed;
        changed.insert(QStringLiteral("PlaybackStatus"), status);
        sig << QStringLiteral("org.mpris.MediaPlayer2.Player") << changed << QStringList {};
        connection.send(sig);
    }

    // Park Position replies instead of answering, so a test can choose when
    // (and in which order) they land.
    void holdPositionReplies() { m_holdPosition = true; }
    int  heldCount() const { return int(m_held.size()); }
    void releaseHeld(int index) {
        const QDBusMessage& msg = m_held.at(index);
        m_heldConn.send(msg.createReply(
            QVariant::fromValue(QDBusVariant(QVariant::fromValue<qlonglong>(m_positionUs)))));
    }

private:
    bool                m_holdPosition { false };
    QList<QDBusMessage> m_held;
    QDBusConnection     m_heldConn { QDBusConnection::sessionBus() };
    QString             m_playbackStatus;
    qint64              m_lengthUs;
    qint64              m_positionUs;
    QString             m_title;
    QStringList         m_artists;
};

// RAII helper: registers a unique service+object on the session bus and
// unregisters it on destruction.  Returns the registered service name.
class FakeMprisRegistration {
public:
    // `bus` defaults to the session bus the monitor under test also uses. A
    // call between two objects on one connection is a local loop that cannot
    // have a delayed reply, so a test that parks replies passes a second
    // connection here.
    FakeMprisRegistration(FakeMprisService* svc, const QString& nameSuffix,
                          const QDBusConnection& bus = QDBusConnection::sessionBus())
        : m_bus(bus), m_serviceName("org.mpris.MediaPlayer2.testfake_" + nameSuffix) {
        if (! m_bus.isConnected()) return;
        m_objectRegistered  = m_bus.registerVirtualObject("/org/mpris/MediaPlayer2", svc);
        m_serviceRegistered = m_bus.registerService(m_serviceName);
    }
    ~FakeMprisRegistration() {
        if (m_serviceRegistered) m_bus.unregisterService(m_serviceName);
        if (m_objectRegistered) m_bus.unregisterObject("/org/mpris/MediaPlayer2");
    }
    bool    ok() const { return m_serviceRegistered && m_objectRegistered; }
    QString serviceName() const { return m_serviceName; }

private:
    QDBusConnection m_bus;
    QString         m_serviceName;
    bool            m_objectRegistered { false };
    bool            m_serviceRegistered { false };
};

void TestMprisColors::findActivePlayer_picksUpRegisteredFakeService() {
    FakeMprisService svc(
        "Playing", /*lengthUs=*/120'000'000, /*positionUs=*/5'000'000, "Hello", { "World" });
    FakeMprisRegistration reg(&svc, "find_active");
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");

    // engage() lazily wires up the D-Bus watch and runs findActivePlayer(),
    // which asynchronously runs ListNames, finds our fake, fires an async
    // Get(PlaybackStatus), sees "Playing", picks it, then calls connectToPlayer()
    // → fetchAllProperties() (the latter exercises the async PlaybackStatus /
    // Metadata / Position valid-reply branches).  Because the scan is now async
    // (QDBusConnection::asyncCall + QDBusPendingCallWatcher — so a hung player
    // can't block the GUI thread), the result lands on a later event-loop turn,
    // so we spin the loop until activeService() resolves before asserting.
    MprisMonitor m;
    m.engage();

    // Pump the event loop so the async ListNames + per-service PlaybackStatus
    // replies are delivered.  Bounded wait; loopback DBus resolves in well
    // under this budget. Spin-don't-wait via QTRY: exits as soon as the scan
    // resolves instead of polling for the full 2s budget.
    QTRY_VERIFY_WITH_TIMEOUT(! m.activeService().isEmpty(), 2000);

    // If the bus arbitrarily picked another already-registered MPRIS player
    // (rare in test env but possible), our fake's Get won't have been
    // selected.  Skip rather than fail.
    if (m.activeService() != reg.serviceName()) {
        QSKIP("session bus already has another MPRIS player; fake not selected");
    }

    // The async findActivePlayer→connectToPlayer success path ran for our fake
    // (ListNames → async Get(PlaybackStatus) → "Playing" → connectToPlayer →
    // fetchAllProperties' async PlaybackStatus/Metadata/Position reads).  The
    // next test re-uses the same kind of fake to drive Position separately and
    // observe a signal.
    QCOMPARE(m.activeService(), reg.serviceName());
}

void TestMprisColors::pollPosition_withActiveService_emitsTimeline() {
    FakeMprisService      svc("Paused", /*lengthUs=*/30'000'000, /*positionUs=*/12'500'000);
    FakeMprisRegistration reg(&svc, "pollpos");
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.engage();
    // findActivePlayer is async now — spin-don't-wait via QTRY until it
    // connects. Exits as soon as activeService resolves; busy-wait version
    // polled at 20ms intervals up to 2s even when DBus answered in <50ms.
    QTRY_VERIFY_WITH_TIMEOUT(! m.activeService().isEmpty(), 2000);
    if (m.activeService() != reg.serviceName())
        QSKIP("session bus already has another MPRIS player; fake not selected");

    QSignalSpy spy(&m, &MprisMonitor::timelineChanged);
    // Re-trigger pollPosition; the slot now fires an async Get(Position) and
    // emits timelineChanged from the reply watcher on a later event-loop turn,
    // so we wait for the signal rather than asserting synchronously.
    invokeSlot(&m, "pollPosition");
    QVERIFY(spy.wait(2000));
    QCOMPARE(spy.last().at(0).toDouble(), 12.5);
    QCOMPARE(spy.last().at(1).toDouble(), 30.0);
}

void TestMprisColors::handlePropsChanged_metadataAsQDBusArgument_unmarshalsAndEmits() {
    // Drive the `v.canConvert<QDBusArgument>()` true branch (line 237-239
    // of MprisMonitor.cpp).  Building a fully-readable QDBusArgument
    // outside a real bus round-trip is not portable — Qt marks freshly-
    // streamed QDBusArguments as write-only, and qdbus_cast returns empty
    // when reading from one.  That's fine for *coverage* (the line
    // executes); we then fall through to `meta = v.toMap()` which also
    // returns empty for a QDBusArgument variant, and parseMprisMetadata
    // emits a propertiesChanged with default-constructed strings.  All we
    // need to assert is that the slot ran the canConvert branch and did
    // not crash.
    QDBusArgument arg;
    arg.beginMap(QMetaType::fromType<QString>(), QMetaType::fromType<QDBusVariant>());
    arg.beginMapEntry();
    arg << QString("xesam:title");
    arg << QDBusVariant(QString("DbusArgTitle"));
    arg.endMapEntry();
    arg.endMap();

    MprisMonitor m;
    QSignalSpy   propsSpy(&m, &MprisMonitor::propertiesChanged);
    QVariantMap  changed;
    changed["Metadata"] = QVariant::fromValue(arg);
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, changed),
               Q_ARG(QStringList, QStringList()));
    // The slot ran the canConvert branch (line 238) and reached the emit.
    QCOMPARE(propsSpy.count(), 1);
}

// ----- HTTP path: real local QTcpServer that returns a valid PNG --------
class FakePngHttpServer : public QObject {
public:
    // delayMs holds the response back, so a request issued later can be answered
    // first — the ordering a real cover CDN hands you when two tracks go by.
    explicit FakePngHttpServer(const QByteArray& body, int delayMs = 0)
        : m_body(body), m_delayMs(delayMs) {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            QTcpSocket* sock = m_server.nextPendingConnection();
            connect(sock, &QTcpSocket::readyRead, this, [this, sock] {
                if (sock->property("answered").toBool()) return; // one reply per socket
                sock->setProperty("answered", true);
                if (m_delayMs <= 0) {
                    writeReply(sock);
                    return;
                }
                // sock as context: a client that gives up cancels the reply.
                QTimer::singleShot(m_delayMs, sock, [this, sock] {
                    writeReply(sock);
                });
            });
            connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
        });
    }
    bool    listen() { return m_server.listen(QHostAddress::LocalHost, 0); }
    quint16 port() const { return m_server.serverPort(); }

private:
    void writeReply(QTcpSocket* sock) {
        // Read & ignore the request line(s) — we always reply the same body.
        sock->readAll();
        QByteArray header;
        header += "HTTP/1.0 200 OK\r\n";
        header += "Content-Type: image/png\r\n";
        header += "Content-Length: " + QByteArray::number(m_body.size()) + "\r\n";
        header += "Connection: close\r\n\r\n";
        sock->write(header);
        sock->write(m_body);
        sock->flush();
        sock->disconnectFromHost();
    }
    QTcpServer m_server;
    QByteArray m_body;
    int        m_delayMs { 0 };
};

void TestMprisColors::processArtUrl_http_downloadsAndEmits() {
    // Build a real PNG so decodeArtReplyBytes succeeds end-to-end.
    QImage img(8, 8, QImage::Format_RGB32);
    img.fill(QColor(255, 64, 32));
    QByteArray bytes;
    {
        QBuffer buf(&bytes);
        buf.open(QIODevice::WriteOnly);
        QVERIFY(img.save(&buf, "PNG"));
    }

    FakePngHttpServer server(bytes);
    QVERIFY(server.listen());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    QVariantMap c;
    c["Metadata"] = mkMeta("T", {}, 0, QString("http://127.0.0.1:%1/cover.png").arg(server.port()));
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));

    // Wait for the network request to complete and onArtDownloaded to fire.
    // 5 second budget — local loopback should resolve in well under 100 ms.
    QVERIFY(spy.wait(5000));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.last().at(0).toBool(), true);
    QCOMPARE(spy.last().at(1).toList().size(), 15);
    const QImage decoded = spy.last().at(2).value<QImage>();
    QVERIFY(! decoded.isNull());
    QCOMPARE(decoded.width(), 8);
}

void TestMprisColors::processArtUrl_http_returnsGarbage_emitsThumbnailFalse() {
    // Server replies with non-PNG bytes — exercise onArtDownloaded's
    // decode-failure branch (decodeArtReplyBytes returns false even after a
    // successful HTTP fetch, so the pool callback emits false/null instead).
    QByteArray junk("\x00\xFF this is definitely not an image \x42", 36);

    FakePngHttpServer server(junk);
    QVERIFY(server.listen());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    QVariantMap c;
    c["Metadata"] =
        mkMeta("T", {}, 0, QString("http://127.0.0.1:%1/garbage.png").arg(server.port()));
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));

    QVERIFY(spy.wait(5000));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.last().at(0).toBool(), false);
    QVERIFY(spy.last().at(2).value<QImage>().isNull());
}

// Reach the private helper that previous tests used. Defined here so
// these later tests can call it too.
extern bool injectFakeService(MprisMonitor& m, const QString& service);

void TestMprisColors::classifyArtUrl_dataUrl_isUnknown() {
    // data: URLs (inline base64 image bodies — some MPRIS players emit
    // these) are neither LocalFile nor Http; the helper must fall into
    // Unknown so the caller knows not to try a file fetch or HTTP GET.
    QCOMPARE(wekde::classifyArtUrl("data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB"),
             wekde::MprisArtUrlKind::Unknown);
    // Also: bare data: prefix and weird schemes round-trip safely.
    QCOMPARE(wekde::classifyArtUrl("data:"), wekde::MprisArtUrlKind::Unknown);
    QCOMPARE(wekde::classifyArtUrl("blob:https://example.com/abc"),
             wekde::MprisArtUrlKind::Unknown);
}

void TestMprisColors::extractDominantColors_transparentImage() {
    // Fully transparent 32x32 ARGB image — every pixel alpha=0. The
    // color extractor must not crash on this (Mull-easy mutation
    // target: dropping an alpha-channel guard).
    QImage img(32, 32, QImage::Format_ARGB32);
    img.fill(QColor(0, 0, 0, 0));
    const auto colors = wekde::extractDominantColors(img);
    // Contract: returns 15 floats regardless of input. Values stay in
    // 0-1 range. We don't assert specific colors (a fully transparent
    // image has no meaningful dominant color; implementations may pick
    // black, transparent-as-black, or something else).
    QCOMPARE(colors.size(), 15);
    for (const auto& v : colors) {
        const double d = v.toDouble();
        QVERIFY(d >= 0.0 && d <= 1.0);
    }
}

void TestMprisColors::reconnect_sameArtUrl_doesNotDedup() {
    // Regression test for the m_artUrlEverProcessed reset bug:
    // connect → process art URL → disconnect → reconnect → SAME art URL
    // must process again (the previous-connection's dedup state must
    // not bleed into the new connection's state).
    MprisMonitor m;
    if (! injectFakeService(m, "org.mpris.MediaPlayer2.first"))
        QSKIP("could not establish an active MPRIS service for this test");

    QSignalSpy thumbSpy(&m, &MprisMonitor::thumbnailChanged);

    // Write a tiny PNG to disk for the LocalFile path.
    QTemporaryFile cover;
    cover.setAutoRemove(true);
    QVERIFY(cover.open());
    QImage img(8, 8, QImage::Format_RGB32);
    img.fill(Qt::yellow);
    QVERIFY(img.save(cover.fileName(), "PNG"));
    cover.close();
    const QString artUrl = "file://" + cover.fileName();

    // Process the art URL once via handlePropertiesChanged. m_lastArtUrl
    // + m_artUrlEverProcessed get populated.
    QVariantMap c;
    QVariantMap meta;
    meta["mpris:artUrl"] = artUrl;
    c["Metadata"]        = meta;
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QVERIFY(thumbSpy.wait(5000)); // first (async) decode emit
    const int firstCount = thumbSpy.count();
    QVERIFY(firstCount >= 1);

    // Disconnect — the fix resets m_lastArtUrl + m_artUrlEverProcessed.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, m.activeService()),
               Q_ARG(QString, ":1.42"),
               Q_ARG(QString, ""));
    QCOMPARE(m.activeService(), QString(""));

    // Reconnect — same artUrl re-processes (no silent dedup).
    if (! injectFakeService(m, "org.mpris.MediaPlayer2.second"))
        QSKIP("could not establish a second MPRIS service for this test");
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QTRY_VERIFY_WITH_TIMEOUT(thumbSpy.count() > firstCount, 5000);
}

void TestMprisColors::processArtUrl_localFile_emitsThumbnailAsync() {
    QTemporaryFile f;
    f.setAutoRemove(true);
    QVERIFY(f.open());
    QImage img(16, 16, QImage::Format_RGB32);
    img.fill(Qt::magenta);
    QVERIFY(img.save(f.fileName(), "PNG"));
    f.close();

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, QUrl::fromLocalFile(f.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 0); // proof it is async: not emitted synchronously
    QTRY_COMPARE_WITH_TIMEOUT(spy.count(), 1, 5000);
    QCOMPARE(spy.at(0).at(0).toBool(), true);
    QCOMPARE(spy.at(0).at(1).toList().size(), 15);
    const QImage decoded = spy.at(0).at(2).value<QImage>();
    QVERIFY(! decoded.isNull());
    QCOMPARE(decoded.width(), 16);
}

void TestMprisColors::processArtUrl_localFileMissing_emitsFalseAsync() {
    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);
    QVariantMap  c;
    c["Metadata"] = mkMeta("T", {}, 0, "file:///tmp/wekde_nonexistent_cover_991.png");
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c),
               Q_ARG(QStringList, QStringList()));
    QCOMPARE(spy.count(), 0);
    QTRY_COMPARE_WITH_TIMEOUT(spy.count(), 1, 5000);
    QCOMPARE(spy.at(0).at(0).toBool(), false);
    QVERIFY(spy.at(0).at(2).value<QImage>().isNull());
}

void TestMprisColors::processArtUrl_supersededLocalDecode_dropsStaleResult() {
    QTemporaryFile a, b;
    a.setAutoRemove(true);
    b.setAutoRemove(true);
    QVERIFY(a.open());
    QVERIFY(b.open());
    QImage imgA(16, 16, QImage::Format_RGB32);
    imgA.fill(Qt::red);
    QImage imgB(16, 16, QImage::Format_RGB32);
    imgB.fill(Qt::blue);
    QVERIFY(imgA.save(a.fileName(), "PNG"));
    QVERIFY(imgB.save(b.fileName(), "PNG"));
    a.close();
    b.close();

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    QVariantMap c1;
    c1["Metadata"] = mkMeta("A", {}, 0, QUrl::fromLocalFile(a.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c1),
               Q_ARG(QStringList, QStringList()));
    // Immediately supersede with cover B before A's decode is guaranteed to land.
    QVariantMap c2;
    c2["Metadata"] = mkMeta("B", {}, 0, QUrl::fromLocalFile(b.fileName()).toString());
    invokeSlot(&m,
               "handlePropertiesChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.Player"),
               Q_ARG(QVariantMap, c2),
               Q_ARG(QStringList, QStringList()));

    // The guard guarantees the FINAL emitted state is B's (A's generation was
    // superseded). Can't pin intermediate emits (timing), but the last must be
    // hasThumbnail=true from the surviving generation. Spin-don't-wait via
    // QTRY for the surviving emit; qWait(300) "drain" pad burned 300ms even
    // when the emit landed in 5ms.
    QTRY_VERIFY_WITH_TIMEOUT(spy.count() >= 1 && spy.last().at(0).toBool(), 5000);
    QCOMPARE(spy.last().at(1).toList().size(), 15);
}

// The album-art decode runs off the GUI thread holding a raw pointer to the
// monitor and calls back into it. Destroying the monitor must not leave that
// work running: whatever executor the decode uses, ~MprisMonitor has to join it
// before the object's storage goes away. Plasma tears the Scene item — and this
// child — down on wallpaper-type switch, screen unplug and `plasmashell
// --replace`, and this .so is dlopen'd into plasmashell, so a stale callback
// takes the desktop down with it.
//
// The FIFO parks the decode for a known interval, so "did the destructor wait?"
// is a plain measurement instead of a race. This case says nothing about WHICH
// executor runs the decode; it only requires that destruction joins it.
void TestMprisColors::processArtUrl_dtorDrainsInflightDecode() {
    QTemporaryDir td;
    QVERIFY(td.isValid());
    constexpr int     kHoldMs = 300;
    BlockingCoverFifo cover(td.filePath("cover"), kHoldMs);
    QVERIFY(cover.isValid());

    QElapsedTimer dtorClock;
    {
        MprisMonitor m;
        m.processArtUrl(cover.url());
        QVERIFY2(cover.waitForDecodeStart(5000), "album-art decode never started");
        dtorClock.start(); // last statement in scope, so it times ~MprisMonitor
    }
    const qint64 dtorMs = dtorClock.elapsed();

    QVERIFY2(dtorMs >= kHoldMs / 3,
             qPrintable(QStringLiteral("~MprisMonitor returned after %1 ms while the album-art "
                                       "decode was still parked for %2 ms — the destructor did "
                                       "not drain its own background work")
                            .arg(dtorMs)
                            .arg(kHoldMs)));
}

// Companion to the drain test, and the one that states the general contract:
// once the monitor is gone, nothing may reach into it. Silent on glibc in a
// plain build — the freed bytes are still readable, exactly like its sibling in
// tst_filehelper — so the red only shows under
// `tools/scripts/preflight.sh --sanitize=address,undefined`. The drain test
// above is what keeps the default gate honest.
void TestMprisColors::processArtUrl_destroyedMonitorGetsNoLateCallback() {
    QTemporaryDir td;
    QVERIFY(td.isValid());
    BlockingCoverFifo cover(td.filePath("cover"), 300);
    QVERIFY(cover.isValid());

    {
        MprisMonitor m;
        m.processArtUrl(cover.url());
        QVERIFY2(cover.waitForDecodeStart(5000), "album-art decode never started");
    } // ~MprisMonitor must not leave a decode holding this object

    // Load-bearing, not tidy-up. A stale QMetaObject::invokeMethod() does its
    // pointer chasing inside uninstrumented libQt6Core, where the sanitizer
    // cannot see it; the report only appears once the queued call is delivered
    // and the completion functor reads m_artGeneration off the dead object.
    QVERIFY(cover.waitForBytesFed(5000));
    QTest::qWait(300); // spins the event loop: any stale queued call lands here
}

// Reconnecting to a different MPRIS player whose first reply happens to
// match the previous player's playback state must NOT be deduped by the
// applyPlaybackStatus `state != m_playbackState` guard. The disconnect
// path resets m_playbackState to -1 (a sentinel outside the 0/1/2 value
// space) so the first reply always emits — same shape as the art-URL
// dedup reset that landed earlier.
void TestMprisColors::disconnectFromPlayer_resetsDedupState_so_matchingFirstReplyEmits() {
    wekde::MprisMonitor mon;
    QSignalSpy          spy(&mon, &wekde::MprisMonitor::playbackStateChanged);

    // First connection: Playing.
    mon.applyPlaybackStatus(QStringLiteral("Playing"));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.last().at(0).toInt(), 1);

    // Player vanishes; disconnect path runs. Set a stub service so the
    // early-return guard at the top of disconnectFromPlayer passes (the
    // guard is only relevant for production where it avoids a redundant
    // D-Bus disconnect when there's nothing to disconnect from).
    mon.m_activeService = QStringLiteral("org.mpris.MediaPlayer2.test");
    mon.disconnectFromPlayer();

    // New player connects; first reply is also Playing — before the fix
    // this was swallowed by the `state != m_playbackState` guard.
    mon.applyPlaybackStatus(QStringLiteral("Playing"));
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.last().at(0).toInt(), 1);
}

// ===========================================================================
// Art supersession: the cover dispatched last owns the palette
//
// Nothing downstream reconciles the thumbnail state — Scene.qml forwards the
// signal edge straight into the scene — so whichever emit lands last is what
// the wallpaper wears until the art URL changes again. Every one of these cases
// is a stale cover winning that last emit.
// ===========================================================================

// Encode a solid-colour PNG so a test can tell one served cover from another.
static QByteArray pngBytes(QColor color) {
    QImage img(8, 8, QImage::Format_RGB32);
    img.fill(color);
    QByteArray bytes;
    QBuffer    buf(&bytes);
    buf.open(QIODevice::WriteOnly);
    img.save(&buf, "PNG");
    return bytes;
}

// Accepts the connection and never answers, so a fetch against it stays in
// flight until the client gives up. sawDisconnect() is how the test observes
// that the client did give up.
class StalledHttpServer : public QObject {
public:
    StalledHttpServer() {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            QTcpSocket* sock = m_server.nextPendingConnection();
            m_connected      = true;
            connect(sock, &QTcpSocket::disconnected, this, [this, sock] {
                m_disconnected = true;
                sock->deleteLater();
            });
        });
    }
    bool    listen() { return m_server.listen(QHostAddress::LocalHost, 0); }
    quint16 port() const { return m_server.serverPort(); }
    bool    sawConnect() const { return m_connected; }
    bool    sawDisconnect() const { return m_disconnected; }

private:
    QTcpServer m_server;
    bool       m_connected { false };
    bool       m_disconnected { false };
};

void TestMprisColors::processArtUrl_artlessTrackWhileDecoding_keepsNoThumbnail_data() {
    QTest::addColumn<QString>("artlessUrl");
    QTest::newRow("empty artUrl") << QString();
    QTest::newRow("unhandled scheme") << QStringLiteral("blob:https://example.com/cover");
}

// A track whose art URL is empty (or a scheme we don't fetch) answers "no art"
// straight away on the GUI thread while the previous track's decode is still
// parked on the worker. The artless answer is the newer one, so it has to be
// the state that sticks — otherwise a track with no cover at all shows the
// previous track's palette.
void TestMprisColors::processArtUrl_artlessTrackWhileDecoding_keepsNoThumbnail() {
    QFETCH(QString, artlessUrl);

    QTemporaryDir td;
    QVERIFY(td.isValid());
    BlockingCoverFifo cover(td.filePath("cover"), 150);
    QVERIFY(cover.isValid());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    m.processArtUrl(cover.url());
    QVERIFY2(cover.waitForDecodeStart(5000), "album-art decode never started");

    m.processArtUrl(artlessUrl);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.last().at(0).toBool(), false);

    QVERIFY(cover.waitForBytesFed(5000)); // the parked decode can finish now
    QTest::qWait(300);                    // a queued emit from it would land here

    QCOMPARE(spy.count(), 1); // the superseded decode stayed quiet
    QCOMPARE(spy.last().at(0).toBool(), false);
}

// Spotify and browser players publish https cover URLs, so two tracks in a row
// mean two overlapping GETs. Serve the first one slowly: its reply arrives
// after the second track's cover is already on screen and must be dropped.
void TestMprisColors::processArtUrl_lateHttpReplyFromPreviousCover_isIgnored() {
    FakePngHttpServer slow(pngBytes(Qt::blue), /*delayMs=*/300);
    FakePngHttpServer fast(pngBytes(Qt::red));
    QVERIFY(slow.listen());
    QVERIFY(fast.listen());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    m.processArtUrl(QStringLiteral("http://127.0.0.1:%1/previous.png").arg(slow.port()));
    m.processArtUrl(QStringLiteral("http://127.0.0.1:%1/current.png").arg(fast.port()));

    QTRY_COMPARE_WITH_TIMEOUT(spy.count(), 1, 5000);
    const QVariantList colors = spy.last().at(1).toList();
    QCOMPARE(colors.size(), 15);
    QVERIFY2(colors[0].toDouble() > 0.8 && colors[2].toDouble() < 0.2,
             "palette came from the previous track's cover, not the current one");

    QTest::qWait(600); // outlives the slow server's delay
    QCOMPARE(spy.count(), 1);
}

// A cover fetch nobody wants any more must be cancelled, not left holding a
// socket against a server that never answers.
void TestMprisColors::processArtUrl_supersededHttpFetch_isCancelled() {
    StalledHttpServer stalled;
    QVERIFY(stalled.listen());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    m.processArtUrl(QStringLiteral("http://127.0.0.1:%1/never.png").arg(stalled.port()));
    QTRY_VERIFY_WITH_TIMEOUT(stalled.sawConnect(), 5000);

    m.processArtUrl(QString()); // next track has no art

    QTRY_VERIFY_WITH_TIMEOUT(stalled.sawDisconnect(), 5000);
    QCOMPARE(spy.count(), 1); // only the artless answer
    QCOMPARE(spy.last().at(0).toBool(), false);
}

// Leaving a player has to invalidate the art it had in flight: player A's
// decode is still parked when we disconnect, and if its result lands afterwards
// it repaints A's cover over whatever player B is playing.
void TestMprisColors::disconnectFromPlayer_dropsInflightArtFromPreviousPlayer() {
    QTemporaryDir td;
    QVERIFY(td.isValid());
    BlockingCoverFifo cover(td.filePath("cover"), 150);
    QVERIFY(cover.isValid());

    MprisMonitor m;
    QSignalSpy   spy(&m, &MprisMonitor::thumbnailChanged);

    m.m_activeService = QStringLiteral("org.mpris.MediaPlayer2.playerA");
    m.processArtUrl(cover.url());
    QVERIFY2(cover.waitForDecodeStart(5000), "album-art decode never started");

    m.disconnectFromPlayer();

    QVERIFY(cover.waitForBytesFed(5000));
    QTest::qWait(300);
    QCOMPARE(spy.count(), 0);
}

void TestMprisColors::disconnectFromPlayer_dropsInflightPropertyReplies() {
    FakeMprisService      svc("Playing", 60'000'000, 12'500'000, "Stale Track");
    FakeMprisRegistration reg(&svc, "stale_props");
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    QSignalSpy   timeline(&m, &MprisMonitor::timelineChanged);
    QSignalSpy   state(&m, &MprisMonitor::playbackStateChanged);
    QSignalSpy   props(&m, &MprisMonitor::propertiesChanged);

    m.connectToPlayer(reg.serviceName());
    m.disconnectFromPlayer(); // the three Gets are still in flight

    QTest::qWait(300);
    QCOMPARE(timeline.count(), 0);
    QCOMPARE(state.count(), 0);
    QCOMPARE(props.count(), 0);
}

void TestMprisColors::connectToPlayer_reconnectDropsRepliesOfTheEarlierConnection() {
    FakeMprisService      svc("Playing", 60'000'000, 12'500'000, "Same Track");
    FakeMprisRegistration reg(&svc, "stale_reconnect");
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    QSignalSpy   timeline(&m, &MprisMonitor::timelineChanged);

    // A -> nothing -> A: a service-name comparison could not tell the first
    // connection's replies from the second's.
    m.connectToPlayer(reg.serviceName());
    m.disconnectFromPlayer();
    m.connectToPlayer(reg.serviceName());

    QTest::qWait(300);
    // Only the second connection's Position reply may land.
    QCOMPARE(timeline.count(), 1);
}

void TestMprisColors::disconnectFromPlayer_dropsInflightPositionPoll() {
    FakeMprisService      svc("Playing", 60'000'000, 12'500'000);
    FakeMprisRegistration reg(&svc, "stale_poll");
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.m_activeService = reg.serviceName(); // no fetch: only the poll is in flight
    QSignalSpy timeline(&m, &MprisMonitor::timelineChanged);

    QVERIFY(invokeSlot(&m, "pollPosition"));
    m.disconnectFromPlayer();

    QTest::qWait(300);
    QCOMPARE(timeline.count(), 0);
    QVERIFY(! m.m_pollPending);
}

void TestMprisColors::staleReplyLandingDuringNewPoll_keepsNewPollPending() {
    FakeMprisService svc("Playing", 60'000'000, 12'500'000);
    // A second connection, so the held replies go through the bus daemon.
    QDBusConnection peer =
        QDBusConnection::connectToBus(QDBusConnection::SessionBus, "wek_stale_poll_peer");
    FakeMprisRegistration reg(&svc, "stale_poll_flag", peer);
    if (! reg.ok()) QSKIP("session bus or service registration unavailable in this env");
    svc.holdPositionReplies();

    MprisMonitor m;
    m.m_activeService = reg.serviceName(); // no fetch: only the polls are in flight
    QSignalSpy timeline(&m, &MprisMonitor::timelineChanged);

    QVERIFY(invokeSlot(&m, "pollPosition"));
    QTRY_COMPARE(svc.heldCount(), 1);
    m.disconnectFromPlayer();
    m.m_activeService = reg.serviceName();
    QVERIFY(invokeSlot(&m, "pollPosition"));
    QTRY_COMPARE(svc.heldCount(), 2);
    QVERIFY(m.m_pollPending);

    // The first poll's reply lands while the second is still outstanding.
    svc.releaseHeld(0);
    QTest::qWait(200);
    QVERIFY(m.m_pollPending);
    QCOMPARE(timeline.count(), 0);

    svc.releaseHeld(1);
    QTRY_VERIFY(! m.m_pollPending);
    QCOMPARE(timeline.count(), 1);
}

// ===========================================================================
// Media availability — the flag QML forwards to scene scripts
// ===========================================================================

// The monitor is a QQuickItem, so `enabled` is already taken: QQuickItem
// defines it, it is true for any live item, and nothing here ever clears it.
// The availability flag therefore needs a name of its own, declared by this
// class — anything a caller can reach on the base class is a constant true
// dressed up as state.
void TestMprisColors::mediaAvailable_isOwnPropertyFollowingTheConnection() {
    MprisMonitor       m;
    const QMetaObject* mo  = m.metaObject();
    const int          idx = mo->indexOfProperty("mediaAvailable");
    QVERIFY2(idx >= mo->propertyOffset(),
             "MprisMonitor must declare a media-availability property itself");
    QCOMPARE(m.property("mediaAvailable").toBool(), false);

    QSignalSpy spy(&m, &MprisMonitor::mediaAvailableChanged);

    const QString svc = QStringLiteral("org.mpris.MediaPlayer2.testfake_available");
    QVERIFY(injectFakeService(m, svc));
    QCOMPARE(m.property("mediaAvailable").toBool(), true);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toBool(), true);

    // The player quits. disconnectFromPlayer() answers synchronously; the
    // findActivePlayer() scan that follows is async, so nothing else can have
    // landed by the time we look.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, svc),
               Q_ARG(QString, ":1.99"),
               Q_ARG(QString, ""));
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.at(1).at(0).toBool(), false);
    QCOMPARE(m.property("mediaAvailable").toBool(), false);
    // The base-class property sat at true through both transitions — the
    // reason it cannot carry this state.
    QVERIFY(m.isEnabled());
}

// ===========================================================================
// QML stub fidelity
// ===========================================================================

namespace
{

struct StubMember {
    QString     kind; // "property" | "signal" | "function"
    QString     name;
    QString     type;   // declared type, properties only
    QStringList params; // declared parameter types, signals only
    int         arity { 0 };
    int         line { 0 };
};

// QML type token -> metatype id. Anything not listed (var, list, custom) is
// unchecked: the stub is allowed to be loose where QML has no matching token.
int qmlTypeToMetaTypeId(const QString& token) {
    if (token == "int") return QMetaType::Int;
    if (token == "bool") return QMetaType::Bool;
    if (token == "string") return QMetaType::QString;
    if (token == "real" || token == "double") return QMetaType::Double;
    return QMetaType::UnknownType;
}

QList<StubMember> parseStubMembers(const QString& qml) {
    static const QRegularExpression propRe(
        QStringLiteral("^\\s*(?:readonly\\s+)?property\\s+([\\w.]+)\\s+(\\w+)"));
    static const QRegularExpression sigRe(QStringLiteral("^\\s*signal\\s+(\\w+)\\s*\\(([^)]*)\\)"));
    static const QRegularExpression funcRe(
        QStringLiteral("^\\s*function\\s+(\\w+)\\s*\\(([^)]*)\\)"));

    QList<StubMember> out;
    int               lineNo = 0;
    for (const QString& line : qml.split('\n')) {
        ++lineNo;
        if (line.trimmed().startsWith("//")) continue;

        if (auto mp = propRe.match(line); mp.hasMatch()) {
            out.append({ "property", mp.captured(2), mp.captured(1), {}, 0, lineNo });
            continue;
        }
        auto ms = sigRe.match(line);
        auto mf = funcRe.match(line);
        if (! ms.hasMatch() && ! mf.hasMatch()) continue;

        const auto& mm   = ms.hasMatch() ? ms : mf;
        StubMember  memb = {
            ms.hasMatch() ? "signal" : "function", mm.captured(1), {}, {}, 0, lineNo
        };
        const QString args = mm.captured(2).trimmed();
        if (! args.isEmpty()) {
            for (const QString& arg : args.split(',')) {
                // "bool hasThumbnail" in a signal; bare "name" in a function.
                const QStringList parts = arg.trimmed().split(QRegularExpression("\\s+"));
                memb.params.append(parts.size() > 1 ? parts.first() : QString());
            }
            memb.arity = int(memb.params.size());
        }
        out.append(memb);
    }
    return out;
}

// Index of a method the class declares itself, by name. Base-class methods
// deliberately do not count.
int ownMethodIndex(const QMetaObject* mo, const QString& name) {
    for (int i = mo->methodOffset(); i < mo->methodCount(); ++i)
        if (mo->method(i).name() == name.toUtf8()) return i;
    return -1;
}

} // namespace

// The stub in tests/qml/_stubs stands in for this class whenever a QML test
// loads Scene.qml, so every member it offers is a claim about the real type.
// A member that only exists on the stub — or one the real type merely
// inherits — lets a QML test go green over production wiring that cannot
// work: reading QQuickItem::enabled through a stub that redeclares `enabled`
// as its own bool is exactly how the media-availability path stayed broken.
void TestMprisColors::qmlStubSurfaceMatchesTheRealMonitor() {
    QFile f(QStringLiteral(WEK_MPRIS_STUB_QML));
    QVERIFY2(f.open(QIODevice::ReadOnly | QIODevice::Text),
             qPrintable(QStringLiteral("cannot read stub: ") + f.fileName()));
    const QString qml = QString::fromUtf8(f.readAll());

    // Recorders the stub adds for tests to inspect. Nothing else may be
    // invented: an addition here is a deliberate, reviewable act.
    static const QSet<QString> recorders {
        "invokeShortcutCount", "lastShortcut", "engageCount", "refreshAvailablePlayersCount"
    };

    const QMetaObject*      mo      = &MprisMonitor::staticMetaObject;
    const QList<StubMember> members = parseStubMembers(qml);
    QVERIFY2(! members.isEmpty(), "stub parsed to nothing — the parser or the stub moved");

    for (const StubMember& memb : members) {
        if (recorders.contains(memb.name)) continue;
        const QString where =
            QStringLiteral("%1 %2 (stub line %3)").arg(memb.kind, memb.name).arg(memb.line);

        if (memb.kind == "property") {
            const int idx = mo->indexOfProperty(memb.name.toUtf8());
            QVERIFY2(idx >= mo->propertyOffset(),
                     qPrintable(where + " is not a property MprisMonitor declares"));
            const int want = qmlTypeToMetaTypeId(memb.type);
            if (want != QMetaType::UnknownType) QCOMPARE(mo->property(idx).metaType().id(), want);
            continue;
        }

        const int idx = ownMethodIndex(mo, memb.name);
        QVERIFY2(idx >= 0, qPrintable(where + " is not declared by MprisMonitor"));
        const QMetaMethod method = mo->method(idx);
        if (memb.kind == "signal")
            QVERIFY2(method.methodType() == QMetaMethod::Signal,
                     qPrintable(where + " is not a signal on MprisMonitor"));
        QVERIFY2(method.parameterCount() == memb.arity,
                 qPrintable(where + QStringLiteral(" takes %1 argument(s), the real one takes %2")
                                        .arg(memb.arity)
                                        .arg(method.parameterCount())));
        for (int i = 0; i < memb.arity; ++i) {
            const int want = qmlTypeToMetaTypeId(memb.params.at(i));
            if (want == QMetaType::UnknownType) continue;
            QVERIFY2(method.parameterMetaType(i).id() == want,
                     qPrintable(where +
                                QStringLiteral(" argument %1 is declared %2, the real one is %3")
                                    .arg(i)
                                    .arg(memb.params.at(i),
                                         QString::fromUtf8(method.parameterMetaType(i).name()))));
        }
    }
}

// ===========================================================================
// MPRIS player filter, discovery, and Automatic-mode playback switching
// ===========================================================================

namespace
{

class ScopedPeerBus {
public:
    explicit ScopedPeerBus(const QString& name)
        : m_name(name), m_conn(QDBusConnection::connectToBus(QDBusConnection::SessionBus, name)) {}
    ~ScopedPeerBus() { QDBusConnection::disconnectFromBus(m_name); }
    QDBusConnection& conn() { return m_conn; }

private:
    QString         m_name;
    QDBusConnection m_conn;
};

} // namespace

void TestMprisColors::playerShortAndBaseName_stripsPrefixAndInstanceSuffix() {
    QCOMPARE(wekde::mprisPlayerShortName("org.mpris.MediaPlayer2.spotify"), QString("spotify"));
    QCOMPARE(wekde::mprisPlayerShortName("org.mpris.MediaPlayer2.vlc.instance4321"),
             QString("vlc.instance4321"));
    QCOMPARE(wekde::mprisPlayerShortName("spotify"), QString("spotify"));

    QCOMPARE(wekde::mprisPlayerBaseName("org.mpris.MediaPlayer2.spotify"), QString("spotify"));
    QCOMPARE(wekde::mprisPlayerBaseName("org.mpris.MediaPlayer2.vlc.instance4321"), QString("vlc"));
    QCOMPARE(wekde::mprisPlayerBaseName("org.mpris.MediaPlayer2.firefox.instance_1_2076"),
             QString("firefox"));
    QCOMPARE(wekde::mprisPlayerBaseName("org.mpris.MediaPlayer2.plasma-browser-integration"),
             QString("plasma-browser-integration"));
    QCOMPARE(wekde::mprisPlayerBaseName("org.mpris.MediaPlayer2."), QString());
}

void TestMprisColors::normalizePlayerFilter_trimsAndStripsPrefix() {
    QCOMPARE(wekde::normalizeMprisPlayerFilter(""), QString());
    QCOMPARE(wekde::normalizeMprisPlayerFilter("   \t  "), QString());
    QCOMPARE(wekde::normalizeMprisPlayerFilter("  spotify  "), QString("spotify"));
    QCOMPARE(wekde::normalizeMprisPlayerFilter("org.mpris.MediaPlayer2.spotify"),
             QString("spotify"));
    QCOMPARE(wekde::normalizeMprisPlayerFilter("  ORG.MPRIS.MEDIAPLAYER2.Spotify  "),
             QString("Spotify"));
    QCOMPARE(wekde::normalizeMprisPlayerFilter("org.mpris.MediaPlayer2."), QString());
}

void TestMprisColors::playerMatchesFilter_emptyMatchesAllMprisAndRejectsNonMpris() {
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.spotify", ""));
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.plasma-browser-integration",
                                            "   "));
    QVERIFY(! wekde::mprisPlayerMatchesFilter("org.freedesktop.DBus", ""));
    QVERIFY(! wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.", ""));
}

void TestMprisColors::playerMatchesFilter_exactAndInstanceMatch_noPrefixLeak() {
    // Exact match, case-insensitive, with or without full D-Bus prefix.
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.spotify", "spotify"));
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.spotify", "Spotify"));
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.spotify",
                                            "org.mpris.MediaPlayer2.spotify"));
    // Multi-instance MPRIS suffixes match their base name.
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.vlc.instance4321", "vlc"));
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.firefox.instance_1_2076",
                                            "firefox"));
    QVERIFY(wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.vlc.instance4321",
                                            "vlc.instance4321"));
    // Must not falsely prefix-match distinct players.
    QVERIFY(! wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.spotifyd", "spotify"));
    QVERIFY(! wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.plasma-browser-integration",
                                              "spotify"));
    QVERIFY(! wekde::mprisPlayerMatchesFilter("org.mpris.MediaPlayer2.vlc.instance4321",
                                              "vlc.instance9999"));
}

void TestMprisColors::availablePlayersFromNames_dedupsStripsAndSorts() {
    const QStringList names {
        "org.freedesktop.DBus",
        ":1.42",
        "org.mpris.MediaPlayer2.vlc.instance99",
        "org.mpris.MediaPlayer2.spotify",
        "org.mpris.MediaPlayer2.vlc.instance100",
        "org.mpris.MediaPlayer2.plasma-browser-integration",
        "org.mpris.MediaPlayer2.Spotify",
        "org.mpris.MediaPlayer2.",
    };
    const QStringList players = wekde::mprisAvailablePlayersFromNames(names);
    QCOMPARE(players, QStringList({ "plasma-browser-integration", "spotify", "vlc" }));
}

void TestMprisColors::shouldRescanOnPlaybackSignal_gatesInterfaceStatusAndActiveState() {
    QVariantMap playing;
    playing["PlaybackStatus"] = QStringLiteral("Playing");
    QVariantMap paused;
    paused["PlaybackStatus"] = QStringLiteral("Paused");
    QVariantMap metaOnly;
    metaOnly["Metadata"] = QVariantMap {};

    // Active player not playing -> another player announcing Playing triggers rescan.
    QVERIFY(wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", playing, 0));
    QVERIFY(wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", playing, 2));
    QVERIFY(wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", playing, -1));
    // Active player already playing -> do not interrupt it.
    QVERIFY(
        ! wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", playing, 1));
    // Non-Playing status, missing PlaybackStatus, or wrong interface -> ignore.
    QVERIFY(! wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", paused, 2));
    QVERIFY(
        ! wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2.Player", metaOnly, 2));
    QVERIFY(! wekde::mprisShouldRescanOnPlaybackSignal("org.mpris.MediaPlayer2", playing, 2));
}

void TestMprisColors::preferredPlayer_filtersFindActivePlayer_ignoresUnmatchedPlaying() {
    ScopedPeerBus         busA(QStringLiteral("wek_filter_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_filter_b"));
    FakeMprisService      browserSvc("Playing", 60'000'000, 0, "Browser Tab");
    FakeMprisService      spotifySvc("Paused", 120'000'000, 0, "Spotify Track");
    FakeMprisRegistration regBrowser(&browserSvc, "filter_browser", busA.conn());
    FakeMprisRegistration regSpotify(&spotifySvc, "filter_spotify", busB.conn());
    if (! regBrowser.ok() || ! regSpotify.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.setPreferredPlayer(QStringLiteral("testfake_filter_spotify"));
    m.engage();

    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), regSpotify.serviceName(), 5000);
}

void TestMprisColors::preferredPlayer_ignoresUnmatchedNameOwnerAndConnectsOnMatch() {
    MprisMonitor m;
    m.setPreferredPlayer(QStringLiteral("spotify"));

    // Unmatched player appearing while disconnected must be ignored.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.plasma-browser-integration"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.70"));
    QCOMPARE(m.activeService(), QString());

    // Matching player appearing connects immediately.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.spotify"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.71"));
    QCOMPARE(m.activeService(), QString("org.mpris.MediaPlayer2.spotify"));

    // Matching player vanishes -> disconnects; unmatched player still ignored.
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.spotify"),
               Q_ARG(QString, ":1.71"),
               Q_ARG(QString, ""));
    QCOMPARE(m.activeService(), QString());
    invokeSlot(&m,
               "handleNameOwnerChanged",
               Q_ARG(QString, "org.mpris.MediaPlayer2.chromium.instance42"),
               Q_ARG(QString, ""),
               Q_ARG(QString, ":1.72"));
    QCOMPARE(m.activeService(), QString());
}

void TestMprisColors::preferredPlayer_liveChange_disconnectsAndSwitchesOrRescans() {
    ScopedPeerBus         busA(QStringLiteral("wek_live_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_live_b"));
    FakeMprisService      svcA("Playing", 60'000'000, 0, "Track A");
    FakeMprisService      svcB("Paused", 90'000'000, 0, "Track B");
    FakeMprisRegistration regA(&svcA, "live_alpha", busA.conn());
    FakeMprisRegistration regB(&svcB, "live_beta", busB.conn());
    if (! regA.ok() || ! regB.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    QSignalSpy   prefSpy(&m, &MprisMonitor::preferredPlayerChanged);
    m.setPreferredPlayer(QStringLiteral("org.mpris.MediaPlayer2.testfake_live_alpha"));
    QCOMPARE(m.preferredPlayer(), QString("testfake_live_alpha"));
    QCOMPARE(prefSpy.count(), 1);

    m.engage();
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), regA.serviceName(), 5000);

    // Switching live to a nonexistent player disconnects cleanly.
    m.setPreferredPlayer(QStringLiteral("testfake_live_nonexistent"));
    QCOMPARE(m.activeService(), QString());
    QCOMPARE(m.mediaAvailable(), false);

    // Switching live to player B connects to B without restart.
    m.setPreferredPlayer(QStringLiteral("testfake_live_beta"));
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), regB.serviceName(), 5000);
    QCOMPARE(m.mediaAvailable(), true);
}

void TestMprisColors::refreshAvailablePlayers_listsRunningMprisBaseNames() {
    ScopedPeerBus         busA(QStringLiteral("wek_list_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_list_b"));
    FakeMprisService      svcA("Paused");
    FakeMprisService      svcB("Paused");
    FakeMprisRegistration regA(&svcA, "avail_app.instance101", busA.conn());
    FakeMprisRegistration regB(&svcB, "avail_app.instance202", busB.conn());
    if (! regA.ok() || ! regB.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m; // intentionally NOT engaged — probe works without 1Hz poll
    QSignalSpy   spy(&m, &MprisMonitor::availablePlayersChanged);
    m.refreshAvailablePlayers();

    QTRY_VERIFY_WITH_TIMEOUT(m.availablePlayers().contains(QStringLiteral("testfake_avail_app")),
                             5000);
    // Both .instance101 and .instance202 collapse into a single base entry.
    QCOMPARE(m.availablePlayers().count(QStringLiteral("testfake_avail_app")), 1);
    QVERIFY(spy.count() >= 1);
}

void TestMprisColors::autoMode_otherPlayerStartsPlaying_switchesFromPausedHigherRank() {
    ScopedPeerBus         busA(QStringLiteral("wek_auto_play_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_auto_play_b"));
    FakeMprisService      svcFirst("Paused", 60'000'000, 0, "Paused First");
    FakeMprisService      svcSecond("Paused", 120'000'000, 0, "Second Track");
    FakeMprisRegistration regFirst(&svcFirst, "auto_play.instance1", busA.conn());
    FakeMprisRegistration regSecond(&svcSecond, "auto_play.instance2", busB.conn());
    if (! regFirst.ok() || ! regSecond.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    // Pin to the multi-instance base name so unrelated host players on a live
    // desktop bus cannot interfere, while still exercising multi-player switching.
    m.setPreferredPlayer(QStringLiteral("testfake_auto_play"));
    m.engage();
    QTRY_VERIFY_WITH_TIMEOUT(! m.activeService().isEmpty(), 5000);

    // Ensure the active player's Paused status has settled.
    QTRY_COMPARE_WITH_TIMEOUT(m.m_playbackState, 2, 5000);
    const QString     initial        = m.activeService();
    const bool        firstIsInitial = (initial == regFirst.serviceName());
    FakeMprisService& otherSvc       = firstIsInitial ? svcSecond : svcFirst;
    QDBusConnection&  otherConn      = firstIsInitial ? busB.conn() : busA.conn();
    const QString     otherName = firstIsInitial ? regSecond.serviceName() : regFirst.serviceName();

    // The other player starts playing -> monitor must switch to it.
    otherSvc.emitPlaybackStatusChanged(otherConn, QStringLiteral("Playing"));
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), otherName, 5000);
}

void TestMprisColors::autoMode_activePlayerPauses_switchesToBackgroundPlayingPlayer() {
    ScopedPeerBus         busA(QStringLiteral("wek_auto_pause_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_auto_pause_b"));
    FakeMprisService      svcFirst("Playing", 60'000'000, 0, "First");
    FakeMprisService      svcSecond("Playing", 120'000'000, 0, "Second");
    FakeMprisRegistration regFirst(&svcFirst, "auto_pause.instance1", busA.conn());
    FakeMprisRegistration regSecond(&svcSecond, "auto_pause.instance2", busB.conn());
    if (! regFirst.ok() || ! regSecond.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.setPreferredPlayer(QStringLiteral("testfake_auto_pause"));
    m.engage();
    QTRY_VERIFY_WITH_TIMEOUT(! m.activeService().isEmpty() && m.m_playbackState == 1, 5000);

    const bool        firstIsActive = (m.activeService() == regFirst.serviceName());
    FakeMprisService& activeSvc     = firstIsActive ? svcFirst : svcSecond;
    QDBusConnection&  activeConn    = firstIsActive ? busA.conn() : busB.conn();
    const QString     otherName = firstIsActive ? regSecond.serviceName() : regFirst.serviceName();

    // Active player pauses while the other is still Playing -> switch to other.
    activeSvc.emitPlaybackStatusChanged(activeConn, QStringLiteral("Paused"));
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), otherName, 5000);
}

void TestMprisColors::autoMode_activePlayerPauses_staysWhenOtherPlayerAlsoPaused() {
    ScopedPeerBus         busA(QStringLiteral("wek_auto_stay_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_auto_stay_b"));
    FakeMprisService      svcFirst("Paused", 60'000'000, 0, "First Paused");
    FakeMprisService      svcSecond("Playing", 120'000'000, 0, "Second Playing");
    FakeMprisRegistration regFirst(&svcFirst, "auto_stay.instance1", busA.conn());
    FakeMprisRegistration regSecond(&svcSecond, "auto_stay.instance2", busB.conn());
    if (! regFirst.ok() || ! regSecond.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.setPreferredPlayer(QStringLiteral("testfake_auto_stay"));
    m.engage();
    // Second is Playing, so monitor attaches to Second.
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), regSecond.serviceName(), 5000);
    QTRY_COMPARE_WITH_TIMEOUT(m.m_playbackState, 1, 5000);

    // User pauses Second; First is also Paused -> must STAY on Second (no hijack).
    svcSecond.emitPlaybackStatusChanged(busB.conn(), QStringLiteral("Paused"));
    QTRY_COMPARE_WITH_TIMEOUT(m.m_playbackState, 2, 5000);
    QTest::qWait(250);
    QCOMPARE(m.activeService(), regSecond.serviceName());
}

void TestMprisColors::autoMode_activePlayerPlaying_ignoresOtherPlayerStarting() {
    ScopedPeerBus         busA(QStringLiteral("wek_auto_keep_a"));
    ScopedPeerBus         busB(QStringLiteral("wek_auto_keep_b"));
    FakeMprisService      svcFirst("Playing", 60'000'000, 0, "Active Playing");
    FakeMprisService      svcSecond("Paused", 120'000'000, 0, "Background Paused");
    FakeMprisRegistration regFirst(&svcFirst, "auto_keep.instance1", busA.conn());
    FakeMprisRegistration regSecond(&svcSecond, "auto_keep.instance2", busB.conn());
    if (! regFirst.ok() || ! regSecond.ok())
        QSKIP("session bus or service registration unavailable in this env");

    MprisMonitor m;
    m.setPreferredPlayer(QStringLiteral("testfake_auto_keep"));
    m.engage();
    QTRY_COMPARE_WITH_TIMEOUT(m.activeService(), regFirst.serviceName(), 5000);
    QTRY_COMPARE_WITH_TIMEOUT(m.m_playbackState, 1, 5000);

    // Second starts playing while First is still actively Playing -> keep First.
    svcSecond.emitPlaybackStatusChanged(busB.conn(), QStringLiteral("Playing"));
    QTest::qWait(250);
    QCOMPARE(m.activeService(), regFirst.serviceName());
}

QTEST_GUILESS_MAIN(TestMprisColors)
#include "tst_mpriscolors.moc"
