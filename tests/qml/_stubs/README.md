# QML test stubs — contract registry

Each row documents one stub's real-source path, behavioural contract, and
known shortcuts. When you add a new test that needs a stub method:

1. Find the real type in the "Real source" column.
2. Add the method with a signature MATCHING the real source (parameters
   included — see the drift log below for an example of why this matters).
3. Update the "Known shortcuts" cell if you bypass a real-world quirk.
4. Bump the "Last contract review" date in the stub file's header comment.

## com/github/captsilver/wallpaperEngineKde/

| Stub                | Real source                                | Contract                                                                                                              | Known shortcuts                                                                  |
|---------------------|--------------------------------------------|-----------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------|
| FileHelper          | src/FileHelper.hpp + src/FileHelper.cpp    | Q_INVOKABLEs: readFile, patchedHtml, qwebChannelSource, getDirSize, requestDirSize, getFolderList, scanVideoFolder, videoExtensions (static in C++), readWallpaperConfig, writeWallpaperConfig, resetWallpaperConfig, readActiveBindings, generateThumbnail, clearCacheDir, addReadRoot, clearReadRoots, videoThumbDir(cacheRoot), pruneOrphanThumbnails(cacheRoot, installedWallpaperDirs, videoFolderPaths), enforceCacheQuota(roots, quotaBytes), enforceCacheQuotaForce(roots, quotaBytes), requestCacheGc(cacheRoot, installedWallpaperDirs, videoFolderPaths, quotaBytes), readWorkshopManifest, allSeenVersions, recordSeenVersion, seenVersion, seedLastSeenVersions(steamLibraryPath). Property: lastGcBytesFreed. Signals: thumbnailReady(videoPath, outPath, ok), dirSizeReady(path, bytes), cacheGcFinished(prunedBytes, evictedBytes). | Method bodies record call counts + last args; thumbnailReady/dirSizeReady fire synchronously via Qt.callLater. clearCacheDir always reports success (real impl gates on cache-root prefix and preserves localstorage*.json). requestCacheGc only records — the real one dispatches onto a QThreadPool and answers via cacheGcFinished. |
| MouseGrabber        | src/MouseGrabber.hpp + src/MouseGrabber.cpp| Properties: target (QQuickItem*), forceCapture (bool); Q_INVOKABLE: sendEvent(QObject*, QEvent*).                     | No real mouse capture path — tests assign target directly; sendEvent() is a no-op recorder. |
| MprisMonitor        | src/MprisMonitor.hpp + src/MprisMonitor.cpp| Signals: playbackStateChanged(int state); propertiesChanged(title, artist, albumTitle, albumArtist, genres, duration); thumbnailChanged(hasThumbnail, colors, image); timelineChanged(position, duration, state); mediaAvailableChanged(bool available). Q_INVOKABLEs: invokeShortcut(name), engage(). | Machine-checked: `tst_mpriscolors::qmlStubSurfaceMatchesTheRealMonitor` diffs this stub against MprisMonitor's metaobject. The real `mediaAvailable` property is absent — declaring it in QML would auto-generate a second, parameterless `mediaAvailableChanged`. |
| Mpv                 | src/backend_mpv/                           | Properties: source, volume, mute, powerSaving, maxFps. Functions: play, pause, stop, stopAsync (backend/Mpv.qml's prepareDestroy calls it), command(cmd), setProperty(name, val). Signals: firstFrame, sourceLoadFailed(reason). | source setter no-op; no real libmpv decoder.                                     |
| PlaylistManager     | src/PlaylistManager.hpp + src/PlaylistManager.cpp | Owns PlaylistsModel + PlaylistItemsModel; Q_INVOKABLE CRUD: createPlaylist, deletePlaylist, renamePlaylist, setMode, setIntervalMin, addItem, removeItem, moveItem, activate, deactivate, skipCurrent, acceptPick, pauseTicks, resumeTicks, setFilteredLibraryIntervalMin, reload, pickShuffle, playlistContains, itemsModel. Signals: tick, requestFilteredPick, activationFailed, persistFailed, persisted. | Models in-memory only; itemsModel returns a fresh empty ListModel each call. playlistContains always false. pickShuffleImpl is a deterministic round-robin (override on stub instance for fixed sequences). `timerActive` is a test-only property (no real Q_PROPERTY counterpart) modelling `m_timer.isActive()` just enough to catch pause/activate ordering bugs: activate() arms it (except the filtered-library sentinel, which defers to acceptPick); pauseTicks()/resumeTicks() mirror the real early-return semantics. skipCurrent/stepBy/acceptPick don't touch it. |
| PluginInfo          | src/PluginInfo.hpp + src/PluginInfo.cpp    | Properties: version, cache_path.                                                                                       | Synthetic test-stub version + empty cache_path by default.                       |
| SafeWallpaperBridge | src/SafeWallpaperBridge.hpp + src/SafeWallpaperBridge.cpp | READ-only properties: generalProperties, userProperties, loaded (mutation only via pushGeneralProperties / pushUserProperties / setLoaded). Signals: sigGeneralProperties, sigUserProperties, sigAudio, sigInit, generalPropertiesChanged, userPropertiesChanged, loadedChanged. | sigInit is one-shot via _initFired guard. Stub mirrors production READ-only QWebChannel posture. |
| SafeWallpaperBridgeController | src/SafeWallpaperBridgeController.hpp + .cpp | `bridge` property; Q_INVOKABLE setLoaded / pushUserProperties / pushGeneralProperties forwarding to the bridge. | QML-only: the real type is never registered on the WebChannel, which is why the bridge's own properties can stay READ-only. |
| SceneViewer         | src/plugin.cpp registers scenebackend::SceneObject (see src/backend_scene/qml_helper/) | Properties: source, assets, fps, speed, displayMode, fillMode (enum FillMode), userProperties, muted, volume, stats, mouseInput, hdrOutput, postprocessingOverride, systemAudioCapture, nativeAspectRatio. Functions: play, pause, setAcceptMouse, setAcceptHover. Signals: firstFrame, userShortcutRequested(name), mediaPlaybackChanged(state), mediaPropertiesChanged(title, artist, albumTitle, albumArtist, genres, duration), mediaThumbnailChanged(hasThumbnail, colors, image), mediaTimelineChanged(position, duration, state), mediaStatusChanged(enabled), videoDecodeFailed(summary). | No Vulkan / Quick3D — surface only.                                              |
| ScreenSaverMonitor  | src/ScreenSaverMonitor.hpp + src/ScreenSaverMonitor.cpp | Property: active (bool). Signal: screenSaverActiveChanged(active).                                                    | Tests poke active directly; binding chain handles the notify.                    |
| GameModeVrMonitor   | src/GameModeVrMonitor.hpp + src/GameModeVrMonitor.cpp | Properties: gameModeActive (bool), vrActive (bool), active (bool = gameModeActive \|\| vrActive), enabled (bool). | No D-Bus or /proc polling; tests poke gameModeActive, vrActive, or active directly. |
| TTYSwitchMonitor    | src/TTYSwitchMonitor.hpp + src/TTYSwitchMonitor.cpp | Signal: ttySwitch(sleep: bool).                                                                                       | No D-Bus — tests emit the signal synthetically.                                  |
| WebAudioBridge      | src/WebAudioBridge.hpp + src/WebAudioBridge.cpp | Properties: enabled, intervalMs. Q_INVOKABLEs: feedTestPcm(samples, channels), runOneTick. Signal: audioBuffer(samples). | feedTestPcm returns false; runOneTick is a no-op.                                |
| WebProfileRegistry  | src/WebProfileRegistry.hpp + src/WebProfileRegistry.cpp | Static: storageNameFor(workshopId). Q_INVOKABLEs: profileFor(workshopId), interceptorFor(workshopId), liveProfileCount(). | Every WebProfileRegistry {} element forwards to WebProfileRegistryStore, a `pragma Singleton` QtObject with no C++ counterpart (it exists only to give the stub's per-instance facades one shared table, the way the real class shares one process-wide table). The store's cache and call log live in a `.pragma library` JS module (WebProfileRegistryData.js), not as QML properties -- a property read inside profileFor() would make Qt's dependency tracker attribute it to whichever OTHER binding called profileFor(), so an unrelated lookup could re-trigger an already-settled one. `callsSnapshot()` / `resetCalls()` expose the call log (every workshopId passed to profileFor()) for tests asserting which ids a swap looked up. |
| WebUrlInterceptor   | src/WebUrlInterceptor.hpp + src/WebUrlInterceptor.cpp | Property: baseDir. Q_INVOKABLE: setWallpaperBaseDir(dir).                                                              | Records call counts + last baseDir; no actual interception path.                 |
| WekDiagnostics      | src/WekDiagnostics.hpp + src/WekDiagnostics.cpp | Q_INVOKABLEs: startBundle() (+ bundleReady/bundleFailed signals), exportBundle(srcPath, dest), lastError(), logPauseTransition(source, playing), setVerboseLogging(enabled). | No real bundle/journal collection — startBundle emits bundleReady(nextBundlePath), or bundleFailed(nextLastError) when nextBundlePath is empty, at once (or on settle() when settleImmediately is false, in which case a second startBundle returns false while pending); exportBundle returns exportSucceeds; logPauseTransition just appends {source, playing} to pauseTransitionLog instead of writing to journald; setVerboseLogging just appends the bool to verboseLoggingLog instead of touching the renderer log gate. |
| WekNotifier         | src/WekNotifier.hpp + src/WekNotifier.cpp  | Q_INVOKABLEs: wallpaperLoadFailed(workshopId, reason), playlistAdvanced(workshopId, title, itemIndex, totalItems, playlistName), assetsMissing(workshopId, path), backendUnavailable(backendName, reason), wallpaperStillPaused(). | No real KNotification; each call just records lastEvent/lastArgs so a QML caller's routing can be asserted. |

## QtWebEngine/

| Stub             | Real source           | Contract                                                                                       | Known shortcuts                                                                        |
|------------------|-----------------------|------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------|
| WebEngineProfile | Qt 6 QtWebEngine docs | Properties: urlRequestInterceptor, offTheRecord, storageName.                                  | Surface-only; no real Chromium request path.                                           |
| WebEngineScript  | Qt 6 QtWebEngine docs | Properties: sourceCode, sourceUrl, name, injectionPoint (enum), worldId (enum), runOnSubframes.| Enum types match Qt 6; values inert.                                                   |
| WebEngineView    | Qt 6 QtWebEngine docs | Properties: url, html, title, audioMuted, settings, profile, webChannel, userScripts, lifecycleState, activeFocusOnPress. Functions: loadHtml(html, baseUrl), reload, stop, runJavaScript(code, cb), grabToImage(cb), grantFeaturePermission(origin, feature, allow). Signals: loadingChanged(loadRequest), javaScriptConsoleMessage(level, message, lineNumber, sourceID), featurePermissionRequested(origin, feature). Enums: Feature, LoadStatus, LifecycleState. | runJavaScript callback fires synchronously with undefined; grabToImage callback fires synchronously with empty url. grantFeaturePermission records counts + last args. loadHtml records loadHtmlCount / lastLoadHtml / lastLoadHtmlBaseUrl; userScripts.insert appends to `_insertedScripts`. |

## QtMultimedia/

| Stub        | Real source           | Contract                                                                              | Known shortcuts                              |
|-------------|-----------------------|---------------------------------------------------------------------------------------|----------------------------------------------|
| AudioOutput | Qt 6 QtMultimedia docs| Properties: volume, muted.                                                            | No real audio device.                        |
| MediaPlayer | Qt 6 QtMultimedia docs| Properties: source, playbackRate, videoOutput, audioOutput, loops. Functions: play, pause, stop. Enum: Loops. | play / pause / stop are no-ops; no real decoder. |
| VideoOutput | Qt 6 QtMultimedia docs| Property: fillMode (enum FillMode).                                                   | Inherits Item; no actual video sink.         |

## org/kde/kwindowsystem/

| Stub          | Real source                           | Contract                                                                     | Known shortcuts                                              |
|---------------|---------------------------------------|------------------------------------------------------------------------------|--------------------------------------------------------------|
| KWindowSystem | KWindowSystem (KF6) QML singleton     | Property: showingDesktop (bool, notify showingDesktopChanged).               | Tests assign showingDesktop directly; no compositor behind it. |

## org/kde/plasma/

| Stub            | Real source                         | Contract                                                                                   | Known shortcuts                                                                            |
|-----------------|-------------------------------------|--------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------|
| DataSource      | plasma5support (Plasma 6 framework) | Properties: engine, connectedSources, sources, data. Functions: connectSource, disconnectSource. | data is an empty map by default so safe-fallback bindings (`data['Battery'] \|\| {}`) collapse. |
| SortFilterModel | plasma5support (Plasma 6 framework) | Properties: sourceModel, filterRole, filterRegExp, sortRole, sortOrder, count. Signal: dataChanged. | No actual filter / sort — properties are inert.                                            |
| WallpaperItem   | plasmoid (Plasma 6 framework)       | Headless Item stand-in for the Plasma WallpaperItem root type used by main.qml.            | Plain Item; no Plasma containment runtime.                                                 |

## org/kde/taskmanager/

| Stub               | Real source                          | Contract                                                                                                                                                                  | Known shortcuts                                                                                              |
|--------------------|--------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| AbstractTasksModel | libtaskmanager (Plasma framework)    | Singleton exposing the Role enum (AppName=257 ... IsWindow=268) + readonly camelCase aliases.                                                                             | Enum values match real numeric IDs so TasksModel.data() switch matches.                                      |
| ActivityInfo       | libtaskmanager (Plasma framework)    | Property: currentActivity (string).                                                                                                                                       | Empty string by default; tests assign directly.                                                              |
| TasksModel         | libtaskmanager (Plasma framework)    | Properties: count, filterByScreen, filterByActivity, activity, screenGeometry, virtualDesktop, sortMode, groupMode, filterByVirtualDesktop. Functions: makeModelIndex(i), data(idx, role). Signal: activeTaskChanged. Enums: SortOrder, GroupMode. | _windows array drives data() lookups by role-ID; activeTaskChanged is manually emitted by tests.             |
| VirtualDesktopInfo | libtaskmanager (Plasma framework)    | Property: currentDesktop.                                                                                                                                                 | Always 0; tests assign directly.                                                                             |

## Rules for stub authors

1. **Match the real signal signature** even if the test ignores the
   parameters. A previous QML test bug surfaced because a parameterless
   stub silently dropped a parameter that the production C++ signal
   carried; converting a stub from parameterless to parameterised forced
   the consumer wrapper to drop a JS `function(arg)` binding that was
   shadowing the property.
2. **Document shortcuts in the "Known shortcuts" cell** when you bypass a
   real-world quirk for test simplicity.
3. **Bump the "Last contract review" date** in the stub file's header
   comment when you touch the stub.
4. **Update this README in the same commit** that adds/modifies a stub.

## Drift log

What drift costs, and what stops it.

- **MprisMonitor.qml** carried a `bool enabled` the real monitor never
  declared. `MprisMonitor` is a `QQuickItem`, so `enabled` resolved to the
  base class's always-true property: production read a constant while the
  QML test wrote the stub's invented one and went green. The monitor now
  answers with `mediaAvailable`, and
  `tst_mpriscolors::qmlStubSurfaceMatchesTheRealMonitor` reads this stub's
  source and fails on any member `MprisMonitor` does not declare itself, on
  a wrong argument count, and on a wrong argument type. Test-only recorders
  are named in an allowlist inside that case, so adding one is a visible act.
  The same pass closed the older `playbackStateChanged(string state)` drift
  (the real signal is `int state`, 0=stopped 1=playing 2=paused).

Every other stub here is hand-maintained: the rows above are claims about
the real type, not guarantees, and nothing fails when one goes stale.

## Related helpers

See `tests/qml/Helpers/` for shared behavioural primitives — AsyncUtil
(microtask + tryCompare pumps), BackgroundFake, BackgroundStageFake,
ScreenRig, WallpaperFake. Stubs in this directory satisfy QML import
resolution; helpers in `Helpers/` provide reusable test scaffolding.
