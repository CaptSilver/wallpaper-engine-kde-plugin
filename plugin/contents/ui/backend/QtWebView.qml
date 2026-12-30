import QtQuick
import QtWebEngine 1.10
import QtWebChannel 1.10
import com.github.captsilver.wallpaperEngineKde 1.2
import ".."
import "../js/utils.mjs" as Utils

Item {
    id: webItem
    // Set once this backend has put a frame on screen; main.qml keeps the
    // previous backend visible until then.
    property bool frameShown: false
    anchors.fill: parent
    property url source
    property bool hasLib: background.hasLib
    property int fps: background.fps
    // No default binding to background.workshopid. QML evaluates a
    // property's default binding during beginCreate, before
    // Component.createObject's initial-properties argument (main.qml's
    // `properties.workshopId`) overrides it -- so a live binding here would
    // briefly resolve to whatever wallpaper was current a moment ago, not
    // the one this view is being built for. On a scene->web switch that's
    // a scene's id, which has no web profile, so wallpaperProfile below
    // would build a needless Chromium context and on-disk directory for
    // it. main.qml's loadBackend() always supplies workshopId as a
    // constructor property; tests that declare QtWebView directly must set
    // `workshopId: background.workshopid` themselves.
    property string workshopId: ""
    property var readfile
    property var patchedHtml
    // Answers whether an HTML string still fits the data: URL that
    // WebEngineView.loadHtml() builds (see FileHelper::fitsDataUrl).
    property var htmlFitsDataUrl
    // Page-side shim, registered as a DocumentCreation user script so a page
    // loaded by file URL gets it too.
    property string pageShimJs: ""
    property string qwebChannelJs: ""
    // Injected by main.qml at load time; tests may override directly on
    // the QtWebView. permissionHandler.handle() reads webItem.pyext.
    property var pyext: null
    // Test seams: production is null. The permission flow exposes the
    // active dialog and a hook that bypasses pyext.write_wallpaper_config
    // so QML harnesses can drive Allow / Deny without a Pyext promise stub.
    // _lastConsoleForward captures the most recent JS console message the
    // onJavaScriptConsoleMessage handler forwarded (for E6 assertions).
    property var _lastPermissionDialog: null
    property var _persistDecisionForTest: null
    property var _lastConsoleForward: null
    // The profile is looked up by name and ref-counted per live view -- see
    // the WebProfileRegistry declaration below for why. null until workshopId
    // is set, so a QtWebView built without one (or not yet given one) never
    // asks the registry to build a profile nobody can name. Exposed as a
    // property so QML tests can introspect it without walking the child
    // object tree.
    property var _heldProfile: null
    property string _heldWorkshopId: ""
    readonly property var wallpaperProfile: workshopId ? profiles.acquireProfile(workshopId, webItem) : null

    // Release a previous claim only when the view switches to a different
    // non-null profile: Binding below uses RestoreNone when wallpaperProfile
    // becomes null, so web.profile keeps referencing _heldProfile until the
    // view moves to another profile or is destroyed.
    onWallpaperProfileChanged: {
        if (wallpaperProfile !== null) {
            if (_heldProfile !== null && _heldProfile !== wallpaperProfile && _heldWorkshopId)
                profiles.releaseProfile(_heldWorkshopId, webItem);
            _heldProfile = wallpaperProfile;
            _heldWorkshopId = workshopId;
        }
    }

    // Long-pause escalation: after this many ms of sustained pause, the
    // WebEngineView is escalated from Frozen → Discarded.  Discarded
    // terminates the Chromium renderer process (~50 MB RSS reclaim) and we
    // drop the cached snapshot bytes (~32 MB at 4K) too.  On resume the
    // wallpaper is reloaded from URL; localStorage survives.  Tuneable so
    // tests can drive the path without wall-clock waits.
    property int longPauseMs: 5 * 60 * 1000
    // Flag flipped true by longPauseTimer.onTriggered and cleared by
    // onPausedChanged on resume; tells the resume path to reload rather than
    // simply thaw lifecycleState back to Active.
    property bool _isDiscarded: false
    // Test instrumentation — counts loadWallpaper() invocations so the
    // discarded-resume path can be observed without mocking the entire
    // function.  Read-only u32 in production; zero overhead.
    property int _testReloadCallCount: 0

    // Load patched HTML when source changes (after scripts are ready)
    onSourceChanged: {
        if (web._scriptsReady)
            loadWallpaper();
    }

    function loadWallpaper() {
        webItem._testReloadCallCount += 1;
        var fileUrl = webItem.source.toString();
        if (!fileUrl) return;

        // The document the bridge was talking to is about to be replaced —
        // by another wallpaper, or by the reload after a discard. Clear loaded
        // so the LoadSucceededStatus that follows is a real false->true edge;
        // the bridge dedupes true->true, and a swallowed edge means nobody
        // reads the new project.json and the page renders its built-in
        // defaults instead of the user's values.
        webobjCtl.setLoaded(false);

        var filePath = Common.urlNative(fileUrl);
        var baseUrl = fileUrl.substring(0, fileUrl.lastIndexOf('/') + 1);
        var baseDir = Common.urlNative(baseUrl); // strip file:// once

        // Scope subsequent file:// requests from the page to this wallpaper's
        // directory; without this, malicious wallpapers can fetch arbitrary
        // local files (e.g. /etc/passwd, ~/.ssh/id_rsa). The interceptor
        // lives in the registry alongside its profile (see below), not as a
        // sibling of this view. Guarded the same way wallpaperProfile is --
        // an empty workshopId must never make the registry build a profile
        // (and interceptor) for a wallpaper nobody can name.
        if (workshopId) profiles.interceptorFor(workshopId).setWallpaperBaseDir(baseDir);

        // Read HTML and inject History API patch before Angular/etc scripts
        var html = webItem.patchedHtml(filePath);
        if (html && html.length > 0 && webItem.htmlFitsDataUrl(html)) {
            console.log("[WEK] loadHtml baseUrl=" + baseUrl + " htmlLen=" + html.length);
            web.loadHtml(html, baseUrl);
        } else if (html && html.length > 0) {
            // loadHtml hands the page to Chromium as a percent-encoded data:
            // URL and Chromium refuses anything over 2 MiB, aborting the load
            // with an empty error string. Load the file itself instead; the
            // page shim reaches it as a user script (see onCompleted).
            console.log("[WEK] page too big for a data URL (htmlLen=" + html.length
                        + "), loading file url=" + fileUrl);
            web.url = webItem.source;
        } else {
            // Fallback: load URL directly (non-HTML wallpapers, read errors)
            console.log("[WEK] fallback direct url=" + fileUrl);
            web.url = webItem.source;
        }
    }

    property string userPropsJson: background.userPropsJson

    onUserPropsJsonChanged: {
        if (!webobj.loaded || !webobj.userProperties) return;
        if (!userPropsJson) return;
        try {
            var saved = JSON.parse(userPropsJson);
            // Build a delta object with only changed properties AND a fresh
            // userProperties snapshot to push back into the bridge (its
            // userProperties is READ-only from QML now — writes are silent).
            var delta = {};
            var fresh = JSON.parse(JSON.stringify(webobj.userProperties));
            for (var key in saved) {
                if (fresh.hasOwnProperty(key)) {
                    // Clone the property definition, update value
                    delta[key] = Object.assign({}, fresh[key]);
                    delta[key].value = saved[key];
                    fresh[key].value = saved[key];
                }
            }
            if (Object.keys(delta).length > 0) {
                console.log("[WEK] Sending updated user properties:", JSON.stringify(Object.keys(delta)));
                webobjCtl.pushUserProperties(fresh);
                // pushUserProperties fires sigUserProperties(fresh) — but the
                // existing contract was to fire sigUserProperties(delta), not the
                // full map. Preserve that by firing the delta-flavoured signal
                // explicitly so wallpapers iterating the payload still see only
                // the changed keys.
                webobj.sigUserProperties(delta);
            }
        } catch(e) {
            console.warn("[WEK] Failed to parse userPropsJson:", e);
        }
    }

    onFpsChanged: {
        if (webobj.loaded) {
            var g = JSON.parse(JSON.stringify(webobj.generalProperties || {}));
            g.fps = webItem.fps;
            webobjCtl.pushGeneralProperties(g);
            // pushGeneralProperties auto-fires sigGeneralProperties(g).
        }
    }

    Image {
        id: pauseImage
        anchors.fill: parent
        visible: true
        enabled: false
    }

    // Forwards system audio FFT spectrum into the wallpaper through
    // QWebChannel.  Active only while the global "System Audio Capture"
    // setting is on; audio-reactive wallpapers (Perfect Wallpaper, Colorful
    // Fluid, Module Visualizer …) register listeners via
    // wallpaperRegisterAudioListener() and receive a 128-element array
    // (64 left bands + 64 right bands).
    WebAudioBridge {
        id: audioBridge
        enabled: background.systemAudioCapture
        onAudioBuffer: function(samples) {
            if (webobj.loaded) webobj.sigAudio(samples);
        }
    }

    SafeWallpaperBridge {
        id: webobj
        WebChannel.id: "wpeQml"
        onLoadedChanged: {
            if (!loaded) return;  // only react to false->true (lifecycle thaws are silent)
            if (!webobj.generalProperties || Object.keys(webobj.generalProperties).length === 0)
                webobjCtl.pushGeneralProperties({fps: 24});
            var wpDir = Common.urlNative(webItem.source.toString());
            wpDir = wpDir.substring(0, wpDir.lastIndexOf('/'));
            // Load user properties from project.json BEFORE signaling,
            // so the wallpaper has zone/property data when it initializes.
            readfile(wpDir + "/project.json").then(function(text) {
                const json = Utils.parseJson(text);
                var userProps = (json && json.general && json.general.properties) || {};
                // Apply any saved user property overrides
                if (webItem.userPropsJson) {
                    try {
                        var saved = JSON.parse(webItem.userPropsJson);
                        for (var key in saved) {
                            if (userProps.hasOwnProperty(key))
                                userProps[key].value = saved[key];
                        }
                    } catch(e) {}
                }
                console.log("[WEK] project.json loaded, properties:", JSON.stringify(Object.keys(userProps)));
                // pushUserProperties + pushGeneralProperties each fire their
                // matching sig* signal automatically — no explicit emit needed.
                webobjCtl.pushUserProperties(userProps);
                webobjCtl.pushGeneralProperties(webobj.generalProperties || {fps: 24});
            });
        }
    }
    // QML-only forwarder onto webobj's plain-public setters (setLoaded /
    // pushUserProperties / pushGeneralProperties). Never register this on
    // the WebChannel below — its methods are Q_INVOKABLE precisely so QML
    // can reach them, and anything Q_INVOKABLE on a channel-registered
    // object is callable by the wallpaper's own JS.
    SafeWallpaperBridgeController {
        id: webobjCtl
        bridge: webobj
    }
    WebChannel {
        id: channel
        registeredObjects: [webobj]
    }

    // One browser context per wallpaper, keyed on its workshop id: its own
    // storage directory, its own file:// gate. That used to mean one
    // WebEngineProfile declared inline here per QtWebView instance -- but Qt
    // never shares a context by name, so two profile objects that happen to
    // land on the same name are two contexts pointed at one on-disk
    // directory, and whichever one starts loading second silently stalls,
    // wedging that name for the rest of the process. Two views can easily
    // want the same wallpaper's profile alive at once: the same web
    // wallpaper on two monitors, or a web-to-web swap, where main.qml keeps
    // the outgoing backend (and its profile) alive until the incoming one
    // shows its first frame, then fades it out for 250 ms (handoffTimeout
    // caps the whole overlap at 25 s). WebProfileRegistry fixes
    // that by handing every view of a wallpaper the SAME live profile
    // object, looked up by workshop id instead of built fresh per view; the
    // file:// interceptor and the cache cap (50 MiB, DiskHttpCache) are
    // created alongside it -- see WebProfileRegistry.cpp.
    WebProfileRegistry {
        id: profiles
    }

    // Consents are persisted under the wallpaper config's `permissions` key
    // as { "<featureNum>": "allow" | "deny" }.  No prior decision → ask.
    QtObject {
        id: permissionHandler

        // Test seam (production: null) — see web._persistDecisionForTest.
        property var _persistDecisionForTest: null

        function handle(view, origin, feature) {
            const px = webItem.pyext;
            const wid = webItem.workshopId;
            const key = String(feature);
            if (! wid || ! px || ! px.read_wallpaper_config) {
                // Missing frozen workshop id or pyext not ready — safe default: deny.
                view.grantFeaturePermission(origin, feature, false);
                return;
            }
            px.read_wallpaper_config(wid).then(function(cfg) {
                const saved = (cfg && cfg.permissions) || {};
                if (saved[key] === "allow") {
                    view.grantFeaturePermission(origin, feature, true);
                    return;
                }
                if (saved[key] === "deny") {
                    view.grantFeaturePermission(origin, feature, false);
                    return;
                }
                // No prior decision — surface the dialog.
                permissionDialog.askFor(view, origin, feature,
                        function(allow, remember) {
                    view.grantFeaturePermission(origin, feature, allow);
                    console.log("[WEK] permission " + (allow ? "GRANTED" : "DENIED")
                        + " feature=" + feature + " origin=" + origin
                        + " wid=" + wid + " remember=" + remember);
                    if (remember) {
                        saved[key] = allow ? "allow" : "deny";
                        if (webItem._persistDecisionForTest) {
                            webItem._persistDecisionForTest(
                                wid, key, saved[key]);
                        } else {
                            px.write_wallpaper_config(wid,
                                { permissions: saved });
                        }
                    }
                });
                webItem._lastPermissionDialog = permissionDialog;
            });
        }
    }

    PermissionDialog {
        id: permissionDialog
    }

    // WebEngineView.profile can't be a plain `profile: wallpaperProfile`
    // property binding on the view itself: a property's default-value
    // binding evaluates during the object tree's beginCreate pass, before
    // any Binding element or Component.onCompleted has run, and reading
    // `profile` (or `settings`, or just reaching componentComplete)
    // triggers QQuickWebEngineView::initializeProfile(), which substitutes
    // Qt's own global "Default" profile for whatever is bound at that exact
    // instant. During beginCreate wallpaperProfile is workshopId's default
    // ("" -> null), so a plain property binding would hand the view a null
    // profile right when it initializes -- forcing Qt's Default context and
    // on-disk directory into existence, the same needless-profile problem
    // workshopId's own default binding used to cause.
    //
    // A Binding element applies at ITS OWN componentComplete, not during
    // beginCreate, and componentComplete runs across the object tree in
    // declaration order -- so this MUST stay declared before the
    // WebEngineView below. By the time it runs, createObject's initial
    // properties have already supplied the real workshopId (main.qml passes
    // it that way precisely so this ordering can rely on it), so
    // wallpaperProfile is never null when this binding actually applies;
    // `when` is still here as a defensive fallback for a QtWebView built
    // with no workshopId at all (in that case web.profile is simply never
    // set, and Qt's componentComplete()-triggered Default profile takes
    // over until a real workshopId arrives).
    Binding {
        target: web
        property: "profile"
        value: webItem.wallpaperProfile
        when: webItem.wallpaperProfile !== null
        restoreMode: Binding.RestoreNone
    }

    WebEngineView {
    //WebView {
        id: web
        anchors.fill: parent
        enabled: true
        audioMuted: background.mute
        activeFocusOnPress: false
        webChannel: channel

        property bool paused: false
        property bool _scriptsReady: false

        //onContextMenuRequested: function(request) {
        //    request.accepted = true;
        //}
        // Track whether the first page load succeeded — in-page nav
        // failures after that shouldn't kick the user to InfoShow.
        property bool _firstLoadOk: false

        onLoadingChanged: (loadingInfo) => {
            console.log("[WEK] onLoadingChanged status=" + loadingInfo.status
                + " url=" + loadingInfo.url
                + " (Succeeded=" + WebEngineView.LoadSucceededStatus
                + " Failed=" + WebEngineView.LoadFailedStatus + ")");
            if (loadingInfo.status == WebEngineView.LoadFailedStatus) {
                console.warn("[WEK] LOAD FAILED: " + loadingInfo.errorString);
                // Only surface as a wallpaper-load failure if the FIRST
                // top-level navigation never succeeded. Otherwise this is
                // an in-page nav failure (broken link inside the wallpaper)
                // and shouldn't yank the user to InfoShow.
                if (! web._firstLoadOk && webItem.parent
                    && typeof webItem.parent.loadInfoShow === "function") {
                    webItem.parent.loadInfoShow(
                        i18nc("@info:status web wallpaper load failure, %1=reason",
                              "Web wallpaper failed to load: %1", loadingInfo.errorString));
                }
            }
            if(loadingInfo.status == WebEngineView.LoadSucceededStatus) {
                web._firstLoadOk = true;
                // Fire the bridge's setLoaded(true) here — replaces the legacy
                // page-injected wpeQml.loaded = true writeback (which a malicious
                // wallpaper could re-trigger to re-fire the project.json load).
                // The bridge dedupes redundant true->true transitions and
                // fires sigInit once per document, so in-page navs that
                // re-fire LoadSucceededStatus are harmless.
                webobjCtl.setLoaded(true);
                // check pause after load
                if(paused) {
                    webItem.play();
                    webItem.pause();
                }
                webItem.frameShown = true;
                background.sig_backendFirstFrame('QtWebEngine');
            }
        }

        // Dangerous-feature consent (geolocation, microphone, camera, mouse
        // lock, desktop capture, notifications).  Per-(workshop-id, feature)
        // decisions are persisted via pyext.write_wallpaper_config; first
        // encounter opens permissionDialog. Test seams (_lastPermissionDialog,
        // _persistDecisionForTest, pyext) live on the outer webItem.
        onFeaturePermissionRequested: function(securityOrigin, feature) {
            permissionHandler.handle(web, securityOrigin, feature);
        }

        // JS console + parse-error bridge so silent black-screen wallpapers
        // can be diagnosed via:
        //   journalctl /usr/bin/plasmashell -f | grep "WEK-page"
        // Qt levels: 0=Info, 1=Warning, 2=Error.  The FileHelper-injected
        // window.addEventListener('error') shim emits via console.error so
        // uncaught throws land at level 2.
        onJavaScriptConsoleMessage: (level, message, lineNumber, sourceID) => {
            const levelTag = level === 2 ? "ERROR" : (level === 1 ? "WARN" : "INFO");
            const src      = sourceID && sourceID.length > 0 ? sourceID : "<inline>";
            const msg      = "[WEK-page " + levelTag + "] " + src + ":" + lineNumber
                           + " " + message;
            const qmlLevel = level === 2 ? "error" : (level === 1 ? "warn" : "log");
            if (level === 2)      console.error(msg);
            else if (level === 1) console.warn(msg);
            else                  console.log(msg);
            webItem._lastConsoleForward = {
                level: level, message: msg, lineNumber: lineNumber,
                sourceID: src, qmlLevel: qmlLevel,
            };
        }

        onPausedChanged: {
            if(paused) {
                pauseTimer.start();         // Frozen after 300 ms.
                longPauseTimer.start();     // Discarded after longPauseMs.
            }
            else {
                longPauseTimer.stop();
                if(webItem._isDiscarded) {
                    webItem._isDiscarded = false;
                    // Discarded discards page state; reload from URL.
                    // localStorage backing survives (the HTTP cache cap on
                    // the wallpaperProfile is independent).
                    web.visible = true;
                    pauseImage.visible = false;
                    webItem.loadWallpaper();
                }
                else {
                    web.visible = true;
                    web.lifecycleState = WebEngineView.LifecycleState.Active;
                    pauseImage.visible = false;
                }
            }
        }

        Component.onCompleted: {
            // Was a `property bool _init: { settings.xxx = ...; }` creation-
            // time binding. Reading `settings` here is safe now (see the
            // Binding element above this view): componentComplete() runs
            // before onCompleted, and componentComplete() is itself one of
            // the three call sites that trigger initializeProfile(), so by
            // the time this line runs the view has already initialized --
            // using the real per-wallpaper profile the Binding applied
            // during its own, earlier componentComplete, not Qt's Default.
            settings.fullScreenSupportEnabled = true;
            settings.autoLoadIconsForPage = false;
            settings.printElementBackgrounds = false;
            settings.playbackRequiresUserGesture = false;
            settings.pdfViewerEnabled = false;
            settings.showScrollBars = false;
            settings.localContentCanAccessRemoteUrls = true;
            // Geolocation + other dangerous features are NOT auto-granted;
            // see onFeaturePermissionRequested + permissionHandler below.

            console.log("[WEK] WebEngineView.onCompleted");

            if (!webItem.qwebChannelJs || webItem.qwebChannelJs.length < 100)
                console.log("[WEK] qwebchannel source missing or truncated (" + webItem.qwebChannelJs.length + " chars)");
            else
                console.log("[WEK] qwebchannel source loaded (" + webItem.qwebChannelJs.length + " chars)");

            // The channel init script is Deferred; the page shim is the one
            // script that has to run early, at DocumentCreation, so the history
            // wrappers and wallpaperRegisterAudioListener exist before the
            // page's own scripts. A page loaded by file URL has no inline
            // copy of it.
            userScripts.insert([
                {
                    worldId: WebEngineScript.MainWorld,
                    injectionPoint: WebEngineScript.DocumentCreation,
                    name: "WallpaperEnginePageShim",
                    sourceCode: webItem.pageShimJs
                },
                {
                    worldId: WebEngineScript.MainWorld,
                    injectionPoint: WebEngineScript.Deferred,
                    // QWebChannel + channel init. The audio listener
                    // registration lives in the page shim, so it exists
                    // before the page's own scripts.
                    name: "WallpaperEngineInit",
                    sourceCode: `
                    ` + webItem.qwebChannelJs + `
                        console.log('[WEK] Deferred script running, QWebChannel=' + typeof QWebChannel);
                        new QWebChannel(qt.webChannelTransport, function(channel) {
                            console.log('[WEK] QWebChannel connected');
                            window.wpeQml = channel.objects.wpeQml;
                            var wpeQml = window.wpeQml;
                            var propertyListener = window.wallpaperPropertyListener;
                            (window.__wekAudioListeners || []).forEach(function(l) {
                                wpeQml.sigAudio.connect(l);
                            });
                            if(propertyListener) {
                                if(propertyListener.applyGeneralProperties)
                                    wpeQml.sigGeneralProperties.connect(propertyListener.applyGeneralProperties);
                                if(propertyListener.applyUserProperties)
                                    wpeQml.sigUserProperties.connect(propertyListener.applyUserProperties);
                            }
                            // No more wpeQml.loaded = true — the QML side now drives
                            // init via setLoaded(true) on LoadSucceededStatus, fired
                            // from QtWebView.qml's onLoadingChanged handler. Wallpapers
                            // needing an "I'm ready" hook can connect to the bridge's
                            // sigInit signal.
                            console.log('[WEK] QWebChannel handshake complete');
                        });
                        document.getElementsByTagName('body')[0].ondragstart = function() { return false; }
                    `
                }
            ])

            // Scripts registered — now safe to load wallpaper
            web._scriptsReady = true;
            webItem.loadWallpaper();

            background.nowBackend = 'QtWebEngine';
        }

    }
    // There is no signal for frame complete, so use timer to make sure not black result
    Timer{
        id: pauseTimer
        running: false
        repeat: false
        interval: 300
        onTriggered: {
            // only check paused status on timer, not set
            // this is async
            web.grabToImage(function(result) {
                // check for paused again, make sure web is visible
                if(web.paused == false || web.visible == false) return;
                pauseImage.source = result.url;
                pauseImage.visible = true;
                web.visible = false;
                web.lifecycleState = WebEngineView.LifecycleState.Frozen;
            });
        }
    }
    // Long-pause escalation: when the wallpaper has been paused for
    // webItem.longPauseMs ms (default 5 min), terminate the Chromium
    // renderer (Discarded) and drop the cached snapshot.  Memory reclaim is
    // ~50 MB renderer RSS + ~32 MB snapshot bytes per wallpaper; on resume
    // we reload from URL and localStorage survives.
    Timer{
        id: longPauseTimer
        running: false
        repeat: false
        interval: webItem.longPauseMs
        onTriggered: {
            if(! web.paused) return;
            pauseImage.source = "";
            web.lifecycleState = WebEngineView.LifecycleState.Discarded;
            webItem._isDiscarded = true;
            // The renderer dies with the document, so stop reporting a live
            // page: fps, user-property and audio pushes are all gated on
            // loaded and have nowhere to go until the resume reloads.
            webobjCtl.setLoaded(false);
            console.log("[WEK] WebEngineView escalated to Discarded after long pause");
        }
    }
    Component.onCompleted: {
        if (wallpaperProfile !== null && _heldProfile === null) {
            _heldProfile = wallpaperProfile;
            _heldWorkshopId = workshopId;
        }
    }
    Component.onDestruction: {
        const wid = _heldWorkshopId || workshopId;
        if (wid) {
            profiles.releaseProfile(wid, webItem);
            _heldProfile = null;
            _heldWorkshopId = "";
        }
    }

    function play(){
        web.paused = false;
    }
    function pause(){
        // Set status first
        web.paused = true;
    }
    // main.qml calls this when the backend becomes the outgoing layer of a
    // handoff: background.* then describes the next wallpaper, so pin the
    // options this one is showing instead of following them.
    function freezeOptions() {
        userPropsJson = userPropsJson;
        web.audioMuted = web.audioMuted;
    }
    function getMouseTarget() {
        web.activeFocusOnPress = true;
        return Qt.binding(function() { return web.children[0]; })
    }
}
