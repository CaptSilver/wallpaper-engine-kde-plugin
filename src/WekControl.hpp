#pragma once
#include <QDBusConnection>
#include <QObject>
#include <QPointer>
#include <QString>

namespace wekde
{

// D-Bus session-bus surface for headless control of the wallpaper engine.
// Service:   com.github.captsilver.WallpaperEngine
// Object:    /WallpaperEngine
// Interface: com.github.captsilver.WallpaperEngine
//
// All methods forward to the running QML PlaylistController via
// QMetaObject::invokeMethod; the C++ side is a thin adapter. See
// PlaylistController.qml for the QML-side export layer that this class
// invokes.
//
// Bus/object ownership is first-instance-wins: on multi-monitor, every
// wallpaper plasmoid lives in the same plasmashell process on one
// session-bus connection, so whichever WekControl exports /WallpaperEngine
// first owns the surface; the losers log and go silent (see registerOn()).
// But every instance -- winner and loser alike -- registers its own
// screen's PlaylistController into a process-wide registry the moment
// setPlaylistController() is called, and the write actions (Next,
// Previous, Pause, Resume, Toggle, Mute, Unmute, ToggleMute,
// ActivatePlaylist, Reload) broadcast to every registered controller, not
// just the exporting instance's own screen. A D-Bus Pause therefore pauses
// every screen, even though only one instance answers the D-Bus call.
//
// CurrentWorkshopId/CurrentPlaylistId/CurrentItemIndex/IsPaused and the
// WallpaperChanged signal are the one place this stays single-screen: they
// answer for the exporting instance's own screen only. There's no way to
// return "every screen's answer" from a single scalar value or an
// unlabeled signal without a wider API change, so this is a deliberate
// scope line, not an oversight.
class WekControl : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "com.github.captsilver.WallpaperEngine")

public:
    // Default constructor: lazy-registers on the session bus at construction.
    // Used by QML element instantiation. Silently no-ops on multi-monitor
    // secondaries (the object path is already exported) or environments
    // without a session bus.
    explicit WekControl(QObject* parent = nullptr);

    // Hands the bus name back after a screen unplug, wallpaper-plugin switch
    // or containment re-create, and queues a takeover by a surviving
    // default-constructed instance in this process, if there is one.
    ~WekControl() override;

    // Factory: registers on the session bus immediately. Returns nullptr if
    // another instance in this process already exports the object path
    // (multi-monitor case), another process owns the name, or the bus is
    // unavailable.
    static WekControl* registerOnSessionBus(QObject* parent = nullptr);

    // Test-only overload — accept an injected QDBusConnection so tests can
    // bring up a private peer-to-peer connection without dbus-launch.  Per
    // feedback_distrobox_dbus_launch_missing — neither dbus-launch nor
    // dbus-run-session ship in the Bazzite Fedora toolbox.
    static WekControl* registerOnConnection(QDBusConnection bus, QObject* parent = nullptr);

    // Like the default constructor but on an injected connection: always
    // returns an instance, which stands by as a takeover candidate when it
    // loses the registration. Lets tests exercise the hand-off on a private
    // bus.
    static WekControl* createOnConnection(QDBusConnection bus, QObject* parent = nullptr);

    // True if the bus registration succeeded — and therefore whether this
    // instance is the one that must release the name.  False on
    // multi-monitor secondaries, or when no session bus is available.
    bool isRegistered() const { return m_registered; }

    // Set by the QML root once PlaylistController.qml is created. Calls
    // before this is set silently no-op (the slot bodies check m_controller).
    Q_INVOKABLE void setPlaylistController(QObject* controller);

    // Bridge for QML-side WallpaperChanged emission — when the QML
    // PlaylistController detects a workshop-id transition, it calls this to
    // fire the D-Bus signal.
    Q_INVOKABLE void emitWallpaperChanged(const QString& workshopId, const QString& playlistId);

public slots:
    // Playlist navigation
    Q_NOREPLY void Next();
    Q_NOREPLY void Previous();
    Q_NOREPLY void Pause();
    Q_NOREPLY void Resume();
    Q_NOREPLY void Toggle();

    // Audio
    Q_NOREPLY void Mute();
    Q_NOREPLY void Unmute();
    Q_NOREPLY void ToggleMute();

    // Activation
    Q_NOREPLY void ActivatePlaylist(const QString& id);
    Q_NOREPLY void Reload();

    // Query (sync, returns a value — D-Bus method, not signal/property)
    QString CurrentWorkshopId() const;
    QString CurrentPlaylistId() const;
    int     CurrentItemIndex() const;
    bool    IsPaused() const;

signals:
    // Broadcast on every wallpaper change. Third-party panel widgets
    // subscribe to this to update "now playing" displays.
    void WallpaperChanged(const QString& workshopId, const QString& playlistId);

private:
    // Registers if this instance does not own the surface yet; run queued
    // from the owner's destructor.
    void takeOver();

    // Private constructor for the static factories.
    WekControl(QObject* parent, QDBusConnection bus);

    bool registerOn(QDBusConnection& bus);

    QPointer<QObject> m_controller;
    QDBusConnection   m_bus;
    bool              m_registered = false;
};

} // namespace wekde
