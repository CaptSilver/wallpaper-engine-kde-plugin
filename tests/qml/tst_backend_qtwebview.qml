import QtQuick
import QtTest
import QtWebEngine 1.10
import com.github.captsilver.wallpaperEngineKde 1.2

import "../../plugin/contents/ui" as Plugin
import "../../plugin/contents/ui/backend" as Backend
import Helpers 1.0

TestCase {
    name: "Backend_QtWebView"
    width: 200; height: 100
    when: windowShown

    BackgroundFake { id: background }

    // loadInfoShow recorder — production's onLoadingChanged failed branch
    // calls `webItem.parent.loadInfoShow(msg)` for the FIRST top-level
    // nav failure (QtWebView.qml:182-186). webItem's parent is this
    // TestCase, so the routed call lands here.
    property int    loadInfoShowCount: 0
    property string lastLoadInfoMsg:   ""
    function loadInfoShow(msg) {
        loadInfoShowCount += 1;
        lastLoadInfoMsg    = msg;
    }

    // patchedHtml + readfile recorders — production calls these from
    // loadWallpaper() and the webobj onLoadedChanged handler. Recording
    // here is test-local (no stub modification) and lets us assert the
    // forwarded call paths without relying on Chromium-internal observables.
    // Answer the (stub) data-URL budget check; flip to false for an oversize page.
    property bool   fitsAnswer: true
    property int    patchedHtmlCount: 0
    property var    lastPatchedHtmlArg: undefined
    property int    readfileCount: 0
    property var    lastReadfileArg: undefined

    // web is declared here, not built by main.qml's loadBackend(), so it
    // has no constructor property handing it a workshopId -- QtWebView.qml
    // itself has no default binding for one (see its comment on
    // workshopId), so a test that wants live tracking has to bind it
    // explicitly, same as main.qml supplies it explicitly in production.
    // Tests below that reassign background.workshopid on this SAME
    // instance exercise a live-rebinding shape production never hits
    // (production always constructs a fresh view with a fixed id instead),
    // and Qt's QML engine logs a "Binding loop detected for property
    // wallpaperProfile" QWARN when they do: wallpaperProfile's binding
    // reads workshopId, and another binding elsewhere reads wallpaperProfile
    // back, so a change that actually swaps the returned object re-enters
    // mid-evaluation. Harmless and expected here.
    Backend.QtWebView {
        id: web
        source: "file:///tmp/fake_wallpaper.html"
        workshopId: background.workshopid
        readfile: function(p) {
            // QtWebView reads project.json via readfile() to populate
            // userProperties. Return a parseable JSON string in a thenable.
            // The second wallpaper declares a different default so a test can
            // tell whose properties were delivered.
            readfileCount  += 1;
            lastReadfileArg = p;
            const dflt = p.indexOf("second_wallpaper") !== -1 ? 33 : 50;
            return {
                then: function(cb) {
                    cb('{"general":{"properties":{"sliderProp":{"value":'
                       + dflt + '}}}}');
                    return this;
                },
            };
        }
        patchedHtml: function(p) {
            patchedHtmlCount  += 1;
            lastPatchedHtmlArg = p;
            return "<html><body>stub</body></html>";
        }
        htmlFitsDataUrl: function(h) { return fitsAnswer; }
        pageShimJs: "<<shim-stub>>"
        qwebChannelJs: "<<qwebchannel-js-stub-content>>".repeat(20);
    }

    SignalSpy { id: userPropsSpy;    signalName: "sigUserProperties"    }
    SignalSpy { id: generalPropsSpy; signalName: "sigGeneralProperties" }

    // A separate, disposable QtWebView for the empty-workshopId case below --
    // the shared `web` instance above always has a live workshopId binding,
    // and this needs one that genuinely never gets one at construction.
    Component { id: freshWebComp; Backend.QtWebView {} }

    // Tests flip fitsAnswer; restore it even when a compare aborts the body.
    function cleanup() {
        fitsAnswer = true;
    }

    function test_loadWallpaper_callsPatchedHtmlEvenWhenScriptsNotReady() {
        // loadWallpaper() unconditionally invokes patchedHtml(filePath)
        // (QtWebView.qml:32) regardless of web._scriptsReady — that gate
        // only protects the onSourceChanged auto-fire path. So calling
        // it directly should always route through patchedHtml. We
        // observe via the test-local recorder.
        const n = patchedHtmlCount;
        web.loadWallpaper();
        compare(patchedHtmlCount, n + 1);
        verify(typeof lastPatchedHtmlArg === "string");
    }

    function test_loadWallpaper_pageTooBigForDataUrl_loadsFileUrl() {
        // loadHtml goes through a data: URL Chromium caps at 2 MiB and fails
        // without an error string; an oversize page has to load by file URL.
        const wev = _findWebEngineView();
        verify(wev !== null);
        fitsAnswer = false;
        const n = wev.loadHtmlCount;
        web.source = "file:///tmp/oversize_wallpaper/index.html";
        compare(wev.loadHtmlCount, n);
        compare(String(wev.url), "file:///tmp/oversize_wallpaper/index.html");
    }

    function test_loadWallpaper_pageFitsDataUrl_usesLoadHtml() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        fitsAnswer = true;
        const n = wev.loadHtmlCount;
        web.source = "file:///tmp/small_wallpaper/index.html";
        compare(wev.loadHtmlCount, n + 1);
        compare(wev.lastLoadHtmlBaseUrl, "file:///tmp/small_wallpaper/");
    }

    function test_loadWallpaper_oversizePage_stillSetsBaseDirFirst() {
        background.workshopid = "oversize-basedir";
        const profiles = _findProfileRegistry();
        verify(profiles !== null);
        const it = profiles.interceptorFor(web.workshopId);
        const wev = _findWebEngineView();
        verify(wev !== null);
        fitsAnswer = false;
        // Sample the view's url the moment the base dir is set: the page must
        // not have been pointed at the new file yet, or its first requests
        // would run before the file:// scope exists.
        let urlAtBaseDir = null;
        it.onSetBaseDir = function() { urlAtBaseDir = String(wev.url); };
        const n = it.setBaseDirCount;
        web.source = "file:///tmp/oversize-basedir/index.html";
        compare(it.setBaseDirCount, n + 1);
        verify(it.lastBaseDir.indexOf("/tmp/oversize-basedir") !== -1);
        verify(urlAtBaseDir !== null);
        verify(urlAtBaseDir !== "file:///tmp/oversize-basedir/index.html",
               "base dir must be set before the url is written");
        compare(String(wev.url), "file:///tmp/oversize-basedir/index.html");
        it.onSetBaseDir = null;
    }

    function test_pageShim_registeredAtDocumentCreation() {
        // A directly loaded page has no inline copy of the shim, and the
        // history wrappers must exist before the page's own scripts.
        const wev = _findWebEngineView();
        verify(wev !== null);
        let shim = null;
        for (const sc of wev._insertedScripts)
            if (sc.name === "WallpaperEnginePageShim") shim = sc;
        verify(shim !== null, "page shim script must be registered");
        compare(shim.injectionPoint, WebEngineScript.DocumentCreation);
        compare(shim.worldId, WebEngineScript.MainWorld);
        compare(shim.sourceCode, "<<shim-stub>>");
    }

    function test_channelInit_connectsQueuedAudioListeners() {
        // The shim owns wallpaperRegisterAudioListener; the deferred init
        // script must not redefine it (that would replace the early function
        // and drop queued listeners) and must connect every queued listener.
        const wev = _findWebEngineView();
        verify(wev !== null);
        let init = null;
        for (const sc of wev._insertedScripts)
            if (sc.name === "WallpaperEngineInit") init = sc;
        verify(init !== null, "channel init script must be registered");
        verify(init.sourceCode.indexOf("__wekAudioListeners") >= 0);
        verify(init.sourceCode.indexOf("sigAudio.connect") >= 0);
        verify(init.sourceCode.indexOf("window.wallpaperRegisterAudioListener =") < 0);
        verify(init.sourceCode.indexOf("wallpaperRegisterAudioListener=") < 0);
    }

    function test_play_pause_togglePausedFlag() {
        // play()  → web.paused = false  (QtWebView.qml:289-291)
        // pause() → web.paused = true   (QtWebView.qml:292-295)
        // The inner WebEngineView stub exposes `paused` as a plain bool
        // property; we read it back to confirm the toggle round-trips.
        const wev = _findWebEngineView();
        verify(wev !== null);
        web.pause();
        compare(wev.paused, true);
        web.play();
        compare(wev.paused, false);
    }

    function test_getMouseTargetReturnsBinding() {
        const t = web.getMouseTarget();
        verify(t !== undefined);
    }

    function test_userPropsJsonChange_earlyReturnsWhenWebobjUnloaded() {
        // onUserPropsJsonChanged early-returns when !webobj.loaded
        // (QtWebView.qml:46). The delta-emit code path that fires
        // webobj.sigUserProperties MUST be skipped — assert via SignalSpy
        // count.  (Reset loaded to false in case a prior alphabetic test
        // — e.g. test_audioBuffer / test_webobjLoaded — flipped it.)
        const webobj = _findWebobj();
        verify(webobj !== null);
        webobj.setLoaded(false);
        userPropsSpy.target = webobj;
        userPropsSpy.clear();
        background.userPropsJson = '{"sliderProp": 75}';
        compare(userPropsSpy.count, 0);
    }

    function test_fpsChange_earlyReturnsWhenWebobjUnloaded() {
        // onFpsChanged is guarded by `if(webobj.loaded)` (QtWebView.qml:70-75)
        // so loaded=false MUST suppress the sigGeneralProperties emission.
        // Reset loaded to false (prior tests may have flipped it).
        const webobj = _findWebobj();
        verify(webobj !== null);
        webobj.setLoaded(false);
        generalPropsSpy.target = webobj;
        generalPropsSpy.clear();
        background.fps = 60;
        compare(generalPropsSpy.count, 0);
    }

    // Switching between two web wallpapers reuses this QtWebView — main.qml
    // just reassigns source — so the bridge outlives the document. The new
    // wallpaper has its own project.json and must be handed its own
    // properties; otherwise it renders with whatever the previous one left
    // in the bridge.
    function test_sourceChange_deliversTheNewWallpapersUserProperties() {
        const wev    = _findWebEngineView();
        const webobj = _findWebobj();
        verify(wev !== null);
        verify(webobj !== null);

        const succeeded = function(url) {
            return { status: WebEngineView.LoadSucceededStatus,
                     url: url, errorString: "" };
        };

        // First wallpaper is up and initialised.
        webobj.setLoaded(false);
        web.userPropsJson = "";
        web.source = "file:///tmp/first_wallpaper/index.html";
        wev.loadingChanged(succeeded("file:///tmp/first_wallpaper/index.html"));
        compare(webobj.loaded, true);

        // The page the second wallpaper loads connects its own listener.
        let delivered = null;
        const onProps = function(props) { delivered = props; };
        webobj.sigUserProperties.connect(onProps);

        web.source = "file:///tmp/second_wallpaper/index.html";
        wev.loadingChanged(succeeded("file:///tmp/second_wallpaper/index.html"));

        webobj.sigUserProperties.disconnect(onProps);
        verify(lastReadfileArg.indexOf("second_wallpaper") !== -1,
            "the new wallpaper's project.json must be the one read");
        verify(delivered !== null,
            "the new wallpaper's page must be handed its user properties");
        compare(delivered.sliderProp.value, 33,
            "delivered properties must come from the new wallpaper's project.json");
    }

    function test_sourceChange_re_triggersLoadWallpaper() {
        // onSourceChanged calls loadWallpaper() iff web._scriptsReady
        // (QtWebView.qml:19-22). Component.onCompleted sets _scriptsReady
        // = true, so a fresh source assignment must trigger another
        // loadWallpaper → patchedHtml(newFilePath). Observe via the
        // patchedHtml recorder.
        const wev = _findWebEngineView();
        verify(wev !== null);
        verify(wev._scriptsReady);
        const n = patchedHtmlCount;
        web.source = "file:///tmp/another_wallpaper.html";
        compare(patchedHtmlCount, n + 1);
        verify(lastPatchedHtmlArg.indexOf("another_wallpaper.html") !== -1);
    }

    function _findInner(predicate) {
        const buckets = [web.children || [], web.data || []];
        for (const b of buckets) {
            for (let i = 0; i < b.length; i++) {
                if (b[i] && predicate(b[i])) return b[i];
            }
        }
        return null;
    }

    function _findWebEngineView() {
        return _findInner(c => typeof c.loadHtml === "function" &&
                               typeof c.audioMuted !== "undefined");
    }

    function _findWebobj() {
        return _findInner(c => c && typeof c.loaded !== "undefined" &&
                               typeof c.sigUserProperties === "function" &&
                               typeof c.sigGeneralProperties === "function");
    }

    // The controller has a `bridge` property the real bridge does not — that
    // is the one thing distinguishing them in the stub, where both types
    // expose setLoaded/push* as plain callable functions (the stub can't
    // reproduce the C++ Q_INVOKABLE-vs-plain-method distinction that keeps
    // the real bridge's setters off the QWebChannel).
    function _findWebobjCtl() {
        return _findInner(c => c && typeof c.bridge !== "undefined" &&
                               typeof c.setLoaded === "function");
    }

    function _findWebChannel() {
        return _findInner(c => c && typeof c.registeredObjects !== "undefined");
    }

    function _findPauseImage() {
        return _findInner(c => c && typeof c.source !== "undefined" &&
                               typeof c.enabled !== "undefined" &&
                               c.enabled === false);
    }

    // ── WebEngineView.onLoadingChanged: 26 LOC handler — covers Failed +
    //    Succeeded branches plus the paused-true re-fire path ───────────────
    function test_webEngineOnLoadingChanged_succeededAndFailed() {
        const wev = _findWebEngineView();
        if (!wev) return;
        // Reset _firstLoadOk so the failed-then-succeeded ordering below
        // exercises the InfoShow path. Component.onCompleted may have
        // already flipped it, depending on stub init order.
        wev._firstLoadOk = false;

        // Failed first — production calls loadInfoShow when
        // !_firstLoadOk + parent supplies it (QtWebView.qml:176-187).
        const ls0 = loadInfoShowCount;
        const failedInfo = { status: 3, url: "", errorString: "broken" };
        wev.loadingChanged(failedInfo);
        compare(loadInfoShowCount, ls0 + 1);
        verify(lastLoadInfoMsg.indexOf("broken") !== -1);

        // Succeeded — sets _firstLoadOk=true, fires
        // background.sig_backendFirstFrame('QtWebEngine')
        // (QtWebView.qml:188-196).
        const ff0 = background.firstFrameCount;
        const succeededInfo = {
            status: 2,  // WebEngineView.LoadSucceededStatus
            url: "file:///tmp/x.html", errorString: "",
        };
        wev.loadingChanged(succeededInfo);
        compare(wev._firstLoadOk, true);
        compare(background.firstFrameCount, ff0 + 1);
        compare(background.lastFirstFrameName, "QtWebEngine");

        // Succeeded again while paused — should fire play() then pause()
        // (QtWebView.qml:191-194) so paused remains true at the end.
        wev.paused = true;
        wev.loadingChanged(succeededInfo);
        compare(wev.paused, true);
    }

    // ── WebAudioBridge.onAudioBuffer@93: relays a 128-sample audio
    //    array to the webobj. Only fires when webobj.loaded is true —
    //    a regression that drops the guard would push audio at an
    //    uninitialised proxy and crash in-page JS.
    function test_audioBuffer_onlyForwardedWhenWebobjLoaded() {
        const bridge = _findInner(c =>
            c && typeof c.audioBuffer === "function" &&
            typeof c.enabled !== "undefined");
        const webobj = _findInner(c =>
            c && typeof c.loaded !== "undefined" &&
            typeof c.sigAudio === "function");
        if (!bridge || !webobj) return;

        let relayed = 0;
        const conn = function(arr) { relayed += 1; };
        webobj.sigAudio.connect(conn);

        // Default state: loaded === false → handler must NOT relay.
        webobj.setLoaded(false);
        try { bridge.audioBuffer([0, 1, 2, 3]); } catch (e) {}
        compare(relayed, 0,
                "audio relay must be gated on webobj.loaded");

        // Flip loaded → relay should now fire.
        webobj.setLoaded(true);
        try { bridge.audioBuffer([4, 5, 6, 7]); } catch (e) {}
        compare(relayed, 1,
                "loaded webobj must receive audio samples");

        webobj.sigAudio.disconnect(conn);
    }

    // ── webobj.onLoadedChanged@91: fired when webobj.loaded toggles true.
    //    The 26 LOC body reads project.json via readfile() and emits
    //    sigUserProperties + sigGeneralProperties on the webobj. ──────────
    function test_webobjLoaded_triggersUserPropertyLoad() {
        // webobj is a SafeWallpaperBridge sibling of WebEngineView with a
        // `loaded` property and signals `sigUserProperties` +
        // `sigGeneralProperties`.  Reset loaded to false first — prior tests
        // (alphabetically: test_webEngineOnLoadingChanged...) may have
        // flipped it via setLoaded(true).
        const webobj = _findWebobj();
        verify(webobj !== null);
        webobj.setLoaded(false);
        userPropsSpy.target    = webobj;
        generalPropsSpy.target = webobj;
        userPropsSpy.clear();
        generalPropsSpy.clear();
        const rfn = readfileCount;

        // Set webItem.userPropsJson so the inner overrides loop runs too.
        web.userPropsJson = '{"sliderProp":42}';
        webobj.setLoaded(true);

        // Production reads project.json then emits BOTH signals on the
        // webobj (QtWebView.qml:114-131). The test's readfile() invokes
        // the .then() callback synchronously, so by this point all three
        // observables must have advanced.
        compare(readfileCount, rfn + 1);
        verify(lastReadfileArg.indexOf("project.json") !== -1);
        compare(userPropsSpy.count, 1);
        compare(generalPropsSpy.count, 1);
    }

    // The interceptor no longer lives as a sibling Item under QtWebView --
    // it's owned by WebProfileRegistry alongside its profile, so tests reach
    // it the same way production does, through the registry.
    function _findProfileRegistry() {
        const buckets = [web.children || [], web.data || []];
        for (const b of buckets) {
            for (let i = 0; i < b.length; i++) {
                const c = b[i];
                if (c && typeof c.profileFor === "function" &&
                    typeof c.interceptorFor === "function") return c;
            }
        }
        return null;
    }

    // ── WebUrlInterceptor (file:// sandbox) wiring ─────────────────────────
    // loadWallpaper() must call profiles.interceptorFor(workshopId)
    // .setWallpaperBaseDir(baseDir) BEFORE invoking patchedHtml / loadHtml,
    // with the wallpaper's DIRECTORY (not the file URL).  The QML stub for
    // WebUrlInterceptor is a recorder.
    function test_loadWallpaper_callsSetWallpaperBaseDir_withDirPath() {
        background.workshopid = "sec-web1-suite";
        const profiles = _findProfileRegistry();
        verify(profiles !== null, "WebProfileRegistry sibling must exist");
        const it = profiles.interceptorFor(web.workshopId);
        verify(it !== null, "interceptorFor must return the wallpaper's interceptor");

        const n = it.setBaseDirCount;
        web.source = "file:///tmp/sec-web1-suite/index.html";
        // onSourceChanged → loadWallpaper() under _scriptsReady; advances.
        compare(it.setBaseDirCount, n + 1);
        verify(it.lastBaseDir.indexOf("/tmp/sec-web1-suite") !== -1,
            "interceptor base must be the wallpaper directory, not the file URL");
        verify(it.lastBaseDir.indexOf("index.html") === -1,
            "base must strip the filename");
    }

    // The real WebEngineProfile has NO QML urlRequestInterceptor property (that
    // binding shipped broken and aborted every web wallpaper); the interceptor
    // must be installed in C++ via WebUrlInterceptor.installOn(profile), which
    // WebProfileRegistry now does once when it first builds a profile.  Pin
    // that wiring so it can't regress to a non-existent property again.
    function test_interceptor_installedOnProfile_viaInstallOn() {
        background.workshopid = "sec-interceptor-install";
        const profiles = _findProfileRegistry();
        verify(profiles !== null, "WebProfileRegistry sibling must exist");
        const it = profiles.interceptorFor(web.workshopId);
        verify(it !== null, "interceptorFor must return the wallpaper's interceptor");
        verify(it.installOnCount >= 1,
            "interceptor must be installed on the profile via installOn() (no QML property exists)");
        compare(it.lastInstalledProfile, web.wallpaperProfile,
            "interceptor must be installed on the wallpaper's own profile");
    }

    // ── Feature-permission consent (geolocation, mic, camera, …) ──────────
    // Helper to build a fake Pyext whose read_wallpaper_config returns the
    // supplied object via a synchronous .then() (matches the QtWebView code
    // path which expects a promise-like).
    function _makeFakePyext(cfgReturn) {
        return {
            _writes: [],
            read_wallpaper_config: function(_id) {
                return { then: function(cb) { cb(cfgReturn); return this; } };
            },
            write_wallpaper_config: function(id, cfg) {
                this._writes.push({ id: id, cfg: cfg });
            },
        };
    }

    function test_featurePermissionRequested_noPriorDecision_promptsAndPersistsAllow() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        verify(typeof wev.grantFeaturePermission === "function",
            "stub must expose grantFeaturePermission recorder");
        // Test-only persist hook bypasses pyext.write_wallpaper_config so
        // we don't need to stub a full FileHelper round-trip here.
        let persisted = null;
        web._persistDecisionForTest = function(wid, key, value) {
            persisted = { wid: wid, key: key, value: value };
        };
        background.workshopid = "sec-web2-allow";
        web.pyext = _makeFakePyext({});
        web._lastPermissionDialog = null;
        const before = wev.grantPermissionCount;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        verify(typeof web._lastPermissionDialog === "object" &&
               web._lastPermissionDialog !== null,
            "permissionDialog ref must be exposed to tests");
        web._lastPermissionDialog.allow();
        compare(wev.grantPermissionCount, before + 1);
        compare(wev.lastGrantArgs.allow, true);
        compare(wev.lastGrantArgs.feature, 1);
        verify(persisted !== null, "remembered allow must persist");
        compare(persisted.key, "1");
        compare(persisted.value, "allow");
    }

    function test_featurePermissionRequested_priorAllow_grantsSync_noDialog() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-cached-allow";
        web.pyext = _makeFakePyext({ permissions: { "1": "allow" } });
        web._lastPermissionDialog = null;
        web._persistDecisionForTest = null;
        const before = wev.grantPermissionCount;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        compare(wev.grantPermissionCount, before + 1);
        compare(wev.lastGrantArgs.allow, true);
        verify(web._lastPermissionDialog === null,
            "cached allow must not open the dialog");
    }

    function test_featurePermissionRequested_priorDeny_grantsFalse_noDialog() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-cached-deny";
        web.pyext = _makeFakePyext({ permissions: { "1": "deny" } });
        web._lastPermissionDialog = null;
        const before = wev.grantPermissionCount;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        compare(wev.grantPermissionCount, before + 1);
        compare(wev.lastGrantArgs.allow, false);
        verify(web._lastPermissionDialog === null,
            "cached deny must not open the dialog");
    }

    function test_micRequest_geolocationAllowedDoesNotShortCircuit() {
        // Per-feature decisions: geolocation cached as allow should NOT skip
        // the dialog for a mic request (MediaAudioCapture = 2).
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-multi-feature";
        web.pyext = _makeFakePyext({ permissions: { "1": "allow" } });
        web._lastPermissionDialog = null;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 2);
        verify(web._lastPermissionDialog !== null,
            "feature without prior decision must open the dialog");
        // Resolve to avoid leaking the open dialog into the next test.
        web._lastPermissionDialog.deny();
    }

    function test_featurePermission_resetPath_reOpensDialog() {
        // After cached config is cleared, the next request must prompt again.
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-reset";
        web.pyext = _makeFakePyext({ permissions: { "1": "allow" } });
        web._lastPermissionDialog = null;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        verify(web._lastPermissionDialog === null);
        // Swap to empty config (simulating resetWallpaperConfig).
        web.pyext = _makeFakePyext({});
        web._lastPermissionDialog = null;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        verify(web._lastPermissionDialog !== null,
            "reset path must re-prompt the user");
        web._lastPermissionDialog.deny();
    }

    function test_featurePermission_noPyext_deniesSafely() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-no-pyext";
        web.pyext = null;
        web._lastPermissionDialog = null;
        const before = wev.grantPermissionCount;
        wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
        compare(wev.grantPermissionCount, before + 1);
        compare(wev.lastGrantArgs.allow, false,
            "no pyext must deny safely");
    }

    function test_featurePermission_usesFrozenWorkshopIdNotLiveBackground() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        background.workshopid = "sec-web2-frozen-A";
        web.workshopId = "sec-web2-frozen-A"; // breaks binding to background.workshopid
        background.workshopid = "sec-web2-frozen-B";

        const readIds = [];
        web._persistDecisionForTest = function() {};
        web.pyext = {
            read_wallpaper_config: function(id) {
                readIds.push(id);
                const cfg = (id === "sec-web2-frozen-B")
                    ? { permissions: { "1": "allow" } }
                    : { permissions: { "1": "deny" } };
                return { then: function(cb) { cb(cfg); return { catch: function() {} }; } };
            },
            write_wallpaper_config: function() {}
        };
        web._lastPermissionDialog = null;
        try {
            const before = wev.grantPermissionCount;
            wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
            compare(readIds.length, 1);
            compare(readIds[0], "sec-web2-frozen-A",
                "permission lookup must use frozen webItem.workshopId, not background.workshopid");
            compare(wev.grantPermissionCount, before + 1);
            compare(wev.lastGrantArgs.allow, false, "A denies even though B allows");

            // Empty workshopId must deny without reading or writing config.
            readIds.length = 0;
            let wroteConfig = false;
            web.pyext.write_wallpaper_config = function() { wroteConfig = true; };
            web.workshopId = "";
            wev.featurePermissionRequested("file:///tmp/fake_wallpaper.html", 1);
            compare(readIds.length, 0, "empty workshopId must not read wallpaper config");
            compare(wroteConfig, false, "empty workshopId must not write wallpaper config");
            compare(wev.lastGrantArgs.allow, false, "empty workshopId must deny safely");
        } finally {
            // Restore live binding even if an assertion fails above.
            web._persistDecisionForTest = null;
            web.workshopId = Qt.binding(function() { return background.workshopid; });
        }
    }

    // ── JS console + onerror bridge ─────────────────────────────────────────
    // The production handler forwards (level, msg, line, src) to QML console
    // with a [WEK-page LEVELTAG] prefix.  We assert against the
    // _lastConsoleForward seam on the outer webItem (production: null).
    function test_javaScriptConsoleMessage_routesToQmlConsoleByLevel() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        web._lastConsoleForward = null;
        wev.javaScriptConsoleMessage(0, "info hello", 12, "wp.js");
        verify(web._lastConsoleForward !== null);
        compare(web._lastConsoleForward.qmlLevel, "log");
        verify(web._lastConsoleForward.message.indexOf("[WEK-page INFO]") !== -1);
        verify(web._lastConsoleForward.message.indexOf("wp.js:12") !== -1);

        web._lastConsoleForward = null;
        wev.javaScriptConsoleMessage(1, "warn there", 45, "wp.js");
        compare(web._lastConsoleForward.qmlLevel, "warn");
        verify(web._lastConsoleForward.message.indexOf("[WEK-page WARN]") !== -1);

        web._lastConsoleForward = null;
        wev.javaScriptConsoleMessage(2, "boom", 78, "wp.js");
        compare(web._lastConsoleForward.qmlLevel, "error");
        verify(web._lastConsoleForward.message.indexOf("[WEK-page ERROR]") !== -1);
    }

    function test_javaScriptConsoleMessage_emptySourceID_usesInlineLabel() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        web._lastConsoleForward = null;
        wev.javaScriptConsoleMessage(0, "from inline", 3, "");
        verify(web._lastConsoleForward !== null);
        verify(web._lastConsoleForward.message.indexOf("<inline>:3") !== -1,
            "empty sourceID must surface as <inline>");
    }

    function test_pageError_routesThroughOnJavaScriptConsoleMessage_atLevelError() {
        // End-to-end: a level-2 console message (which the page-side
        // [WEK-page UNCAUGHT] shim emits) maps to the qml console.error path.
        // The handler wraps with its own [WEK-page ERROR] prefix; double
        // tagging is expected and harmless (the grep workflow still matches).
        const wev = _findWebEngineView();
        verify(wev !== null);
        web._lastConsoleForward = null;
        wev.javaScriptConsoleMessage(2,
            "[WEK-page UNCAUGHT] wp.js:42:7 ReferenceError: foo is not defined",
            42, "wp.js");
        verify(web._lastConsoleForward !== null);
        compare(web._lastConsoleForward.qmlLevel, "error");
        verify(web._lastConsoleForward.message.indexOf("[WEK-page ERROR]") !== -1);
        verify(web._lastConsoleForward.message.indexOf("UNCAUGHT") !== -1);
    }

    // ── pauseTimer onTriggered@242: grabToImage + lifecycle freeze ──────────
    function test_pauseTimerTriggered_freezesWebViewWhenPaused_constructs() {
        // Genuine "constructs / runs without throw" case.  The timer's
        // onTriggered calls web.grabToImage(cb) (QtWebView.qml:275) and
        // the freeze body inside cb early-returns when
        // `web.visible == false` (QtWebView.qml:277) — and a child Item
        // under a TestCase has effective visible=false because the
        // TestCase doesn't expose its window contents.  QML method
        // properties on the stub are read-only so we cannot install a
        // grabToImage recorder either.  Assert the structural contract
        // (300 ms interval, exists on the Backend.QtWebView) and that
        // firing triggered() after pause() executes without throwing.
        // (Coverage gap: stubbing grabToImage as a recordable signal
        // would let us assert the production scheduled exactly one
        // grab — see tests/qml/_stubs/QtWebEngine/WebEngineView.qml.)
        function findPauseTimer(parent) {
            const buckets = [parent.children || [], parent.data || []];
            for (const b of buckets) {
                for (let i = 0; i < b.length; i++) {
                    const t = b[i];
                    if (t && typeof t.start === "function" &&
                        typeof t.interval !== "undefined" &&
                        t.interval == 300) return t;
                }
            }
            return null;
        }
        const timer = findPauseTimer(web);
        verify(timer !== null);
        compare(timer.interval, 300);
        const wev = _findWebEngineView();
        verify(wev !== null);
        web.pause();             // sets web.paused = true
        compare(wev.paused, true);
        timer.triggered();       // exercises the freeze path
    }

    // ── longPauseTimer Frozen→Discarded escalation ──────────────────────────
    // Production stops at WebEngineView.LifecycleState.Frozen after 300 ms of
    // pause; the long-pause timer fires after 5 min and escalates to
    // Discarded, terminating the Chromium renderer and freeing the cached
    // pauseImage snapshot.  Tests reach the timer by id alias and trigger it
    // synchronously to avoid wall-clock waits.
    function _findLongPauseTimer() {
        // The long-pause Timer is a sibling of the existing pauseTimer (300ms);
        // distinguish by the much larger interval (the production default is
        // 5*60*1000 ms but tests may override it via longPauseMs).  Any Timer
        // with an interval > pauseTimer.interval and start/triggered methods
        // is the long-pause timer.
        const buckets = [web.children || [], web.data || []];
        for (const b of buckets) {
            for (let i = 0; i < b.length; i++) {
                const t = b[i];
                if (t && typeof t.start === "function" &&
                    typeof t.triggered === "function" &&
                    typeof t.interval !== "undefined" &&
                    t.interval > 300) return t;
            }
        }
        return null;
    }

    function test_longPause_escalatesToDiscarded() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        const longTimer = _findLongPauseTimer();
        verify(longTimer !== null,
            "longPauseTimer must be declared adjacent to pauseTimer");
        // Reset state from any prior test.
        web._isDiscarded = false;
        wev.paused = true;        // longPauseTimer.onTriggered checks paused
        wev.lifecycleState = WebEngineView.Frozen;
        // Simulate the snapshot path having already populated pauseImage —
        // the long-pause escalation must clear it so the bytes get freed.
        const pauseImg = _findPauseImage();
        verify(pauseImg !== null);
        pauseImg.source = "file:///tmp/fake_snapshot.png";

        longTimer.triggered();

        compare(wev.lifecycleState, WebEngineView.Discarded,
            "long pause must escalate Frozen → Discarded");
        compare(pauseImg.source.toString(), "",
            "long pause must drop the snapshot to free its bytes");
        compare(web._isDiscarded, true,
            "long pause must flag _isDiscarded so resume reloads");
    }

    function test_resumeFromDiscarded_reloads() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        const longTimer = _findLongPauseTimer();
        verify(longTimer !== null);

        // First, escalate to Discarded via the timer.
        web._isDiscarded = false;
        wev.paused = true;
        longTimer.triggered();
        compare(web._isDiscarded, true);

        // Snapshot how many times loadWallpaper has fired so far, then resume.
        const before = web._testReloadCallCount;
        wev.paused = false;

        verify(web._testReloadCallCount > before,
            "resume from Discarded must trigger loadWallpaper()");
        compare(web._isDiscarded, false,
            "resume from Discarded must clear the flag");
    }

    // A discard kills the renderer and the document with it. The reloaded
    // document connects a brand-new wallpaperPropertyListener, so the resume
    // has to hand it the user properties all over again — otherwise the
    // wallpaper comes back rendering the project.json defaults instead of the
    // values the user configured.
    function test_resumeFromDiscarded_reDeliversUserPropertiesToFreshPage() {
        const wev       = _findWebEngineView();
        const webobj    = _findWebobj();
        const longTimer = _findLongPauseTimer();
        verify(wev !== null);
        verify(webobj !== null);
        verify(longTimer !== null);

        // project.json (the readfile stub above) defaults sliderProp to 50;
        // 77 is the value the user picked in the settings UI.
        webobj.setLoaded(false);
        web._isDiscarded = false;
        wev.paused = false;
        web.userPropsJson = '{"sliderProp":77}';

        const succeeded = {
            status: WebEngineView.LoadSucceededStatus,
            url: "file:///tmp/fake_wallpaper.html", errorString: "",
        };
        wev.loadingChanged(succeeded);      // first document finishes loading
        compare(webobj.loaded, true);

        // Long pause → Discarded.
        wev.paused = true;
        longTimer.triggered();
        compare(web._isDiscarded, true);

        // Stand in for the reloaded page's property listener: it is connected
        // by the injected script of the NEW document, so it has heard nothing
        // that was pushed before the discard.
        let delivered = null;
        let initCount = 0;
        const onProps = function(props) { delivered = props; };
        const onInit  = function() { initCount += 1; };
        webobj.sigUserProperties.connect(onProps);
        webobj.sigInit.connect(onInit);

        const reloads = web._testReloadCallCount;
        wev.paused = false;                 // resume → loadWallpaper()
        verify(web._testReloadCallCount > reloads,
            "resume from Discarded must reload the wallpaper");
        wev.loadingChanged(succeeded);      // reloaded document finishes

        webobj.sigUserProperties.disconnect(onProps);
        webobj.sigInit.disconnect(onInit);

        verify(delivered !== null,
            "reloaded page must be handed its user properties again");
        compare(delivered.sliderProp.value, 77,
            "reloaded page must get the configured value, not the project.json default");
        compare(initCount, 1,
            "reloaded page must get its own init handshake");
    }

    // Rapid pause/resume must NOT escalate — the long-pause timer is stopped
    // before it fires, and _isDiscarded remains false so the resume path does
    // NOT trigger an unnecessary reload.
    function test_rapidPauseResume_doesNotEscalate() {
        const wev = _findWebEngineView();
        verify(wev !== null);
        const longTimer = _findLongPauseTimer();
        verify(longTimer !== null);

        web._isDiscarded = false;
        const reloadsBefore = web._testReloadCallCount;

        wev.paused = true;
        // No triggered() call — simulating the long-pause timer being stopped
        // before its interval elapses.  The resume path should take the
        // normal "thaw to Active" branch, not the discarded-reload branch.
        wev.paused = false;

        compare(web._isDiscarded, false,
            "rapid pause/resume must not flip _isDiscarded");
        compare(web._testReloadCallCount, reloadsBefore,
            "rapid pause/resume must not trigger a reload");
        compare(wev.lifecycleState, WebEngineView.Active,
            "rapid resume must restore Active lifecycle state");
        // Resumed-from-non-discarded path also flips pauseImage.visible = false.
        const pauseImg = _findPauseImage();
        verify(pauseImg !== null);
        compare(pauseImg.visible, false,
            "rapid resume must hide the pause snapshot");
    }

    // ── WebEngineProfile cache cap ──────────────────────────────────────────
    // The wallpaper profile must declare an explicit DiskHttpCache type and a
    // 50 MB max size so animated web wallpapers can't grow the profile's
    // on-disk cache toward Chromium's implicit "1% of disk free" cap over
    // long sessions. WebProfileRegistry sets both when it builds the
    // profile, so this is really pinning the registry's construction, not a
    // QtWebView-local binding.
    // localStorage persistence (offTheRecord=false + storageName) is unaffected.
    function test_profileHasCacheCap() {
        background.workshopid = "sec-cache-cap";
        verify(typeof web.wallpaperProfile !== "undefined" && web.wallpaperProfile !== null,
            "QtWebView root must expose wallpaperProfile once workshopId is set");
        compare(web.wallpaperProfile.httpCacheType,
                WebEngineProfile.DiskHttpCache,
                "wallpaperProfile must declare DiskHttpCache explicitly");
        compare(web.wallpaperProfile.httpCacheMaximumSize,
                50 * 1024 * 1024,
                "wallpaperProfile must cap the on-disk HTTP cache at 50 MB");
    }

    // ── WebProfileRegistry per-wallpaper storage ────────────────────────────
    // wallpaperProfile is now `profiles.profileFor(workshopId)`, looked up by
    // name rather than owned by this view, so two ids that sanitize to the
    // same name must come back as the identical object -- not just an object
    // with a matching storageName string. That distinction is the whole
    // point: two DIFFERENT profile objects sharing one storage name is
    // exactly the bug (two live Chromium contexts on one on-disk directory,
    // the second view's load silently stalling) that the registry exists to
    // rule out.
    function test_profileStorageNameIsPerWallpaper() {
        background.workshopid = "3801034513";
        const a = web.wallpaperProfile;
        compare(a.storageName, "wek-wp-3801034513",
            "storage name is the workshop id under the wek-wp- prefix");

        background.workshopid = "3757331413";
        const b = web.wallpaperProfile;
        compare(b.storageName, "wek-wp-3757331413");
        verify(a !== b,
            "different wallpapers must not share a profile object");

        background.workshopid = "38/01 034+513";
        compare(web.wallpaperProfile.storageName, "wek-wp-3801034513",
            "characters outside [A-Za-z0-9_-] are stripped from the id");
        verify(web.wallpaperProfile === a,
            "the same sanitized id must return the SAME profile object");

        background.workshopid = "";
    }

    // An empty workshopId must never reach the registry at all -- not even
    // to land on the "wek-wp-local" bucket. profileFor() is only ever safe
    // to call with a real id; QtWebView.qml's own workshopId has no default
    // binding precisely so this can't happen by accident during
    // construction (see its comment), and wallpaperProfile's ternary
    // enforces the same rule for any OTHER way workshopId ends up empty.
    function test_emptyWorkshopId_hasNullProfile_thenGetsOneWhenSet() {
        const before = WebProfileRegistryStore.liveProfileCount();
        const fresh = freshWebComp.createObject(null);
        verify(fresh !== null);
        compare(fresh.workshopId, "",
            "a QtWebView built with no workshopId must default to empty, not track background.workshopid");
        verify(fresh.wallpaperProfile === null,
            "an empty workshopId must resolve wallpaperProfile to null");
        compare(WebProfileRegistryStore.liveProfileCount(), before,
            "an empty workshopId must never make the registry build a profile");

        fresh.workshopId = "sec-empty-then-set";
        verify(fresh.wallpaperProfile !== null,
            "setting a real workshopId must resolve wallpaperProfile");
        compare(fresh.wallpaperProfile.storageName, "wek-wp-sec-empty-then-set");
        compare(WebProfileRegistryStore.liveProfileCount(), before + 1,
            "setting the id must create exactly the one profile for it");

        fresh.destroy();
    }

    // Pin the SafeWallpaperBridge contract: a direct JS-side write to
    // webobj.loaded (the failure mode pre-fix) MUST NOT change the bridge's
    // state. Demonstrates via QML — the truly end-to-end JS-over-QWebChannel
    // case would need a live QtWebEngine page; this asserts the read-only
    // Q_PROPERTY surface through QML which has the same write-rejection
    // semantics (the C++ Q_PROPERTY has no WRITE clause; the QML stub
    // mirrors that via `readonly property` aliased to a backing field).
    function test_webobjLoaded_jsWriteIsSilentlyDropped() {
        const webobj = _findWebobj();
        verify(webobj !== null);
        webobj.setLoaded(false);
        compare(webobj.loaded, false);
        // Try to assign directly — QML on a readonly property throws a
        // TypeError at runtime; the getter still returns false. Swallow
        // the exception so the test asserts state, not throw shape.
        try { webobj.loaded = true; } catch (e) {}
        compare(webobj.loaded, false,
                "JS-side write to read-only Q_PROPERTY must not change state");
        // Verify the official path still works.
        webobj.setLoaded(true);
        compare(webobj.loaded, true);
    }

    // The controller exists so QML has something invokable to call; it must
    // never itself be reachable from the wallpaper's page. Pin that at the
    // WebChannel: only webobj may ever appear in registeredObjects.
    function test_webChannel_registersOnlyWebobj_notController() {
        const channel = _findWebChannel();
        const webobj  = _findWebobj();
        const ctl     = _findWebobjCtl();
        verify(channel !== null, "WebChannel sibling must exist");
        verify(webobj !== null);
        verify(ctl !== null, "SafeWallpaperBridgeController sibling must exist");

        compare(channel.registeredObjects.length, 1,
            "only one object should ever be registered on the WebChannel");
        compare(channel.registeredObjects[0], webobj,
            "the registered object must be webobj");
        verify(channel.registeredObjects[0] !== ctl,
            "the controller must never be registered on the WebChannel");
    }

    // As the outgoing layer of a wallpaper handoff, the backend must keep its
    // own mute while background.* moves on to the next wallpaper.
    function test_freezeOptions_keeps_mute() {
        background.mute = true;
        const item = freshWebComp.createObject(web.parent);
        const wev = item.data.find(o => o && typeof o.loadHtml === "function"
                                        && typeof o.audioMuted !== "undefined");
        verify(wev !== undefined);
        compare(wev.audioMuted, true);
        item.freezeOptions();
        background.mute = false;
        compare(wev.audioMuted, true, "frozen backend followed the next wallpaper's mute");
        item.destroy();
    }

    // QtWebView must acquire its profile with itself as holder and release
    // that claim on destruction so WebProfileRegistry can evict idle profiles
    // once the last view sharing a storageName closes.
    function test_qtWebView_acquiresAndReleasesProfileHolder() {
        const wid = "evict-holder-lifecycle";
        compare(WebProfileRegistryStore.holderCountFor(wid), 0);

        const view1 = freshWebComp.createObject(null, { workshopId: wid });
        verify(view1 !== null);
        verify(view1.wallpaperProfile !== null);
        compare(WebProfileRegistryStore.holderCountFor(wid), 1,
            "first view must register itself as a holder");

        const view2 = freshWebComp.createObject(null, { workshopId: wid });
        verify(view2 !== null);
        compare(view2.wallpaperProfile, view1.wallpaperProfile,
            "second view on same workshopId must share the same profile");
        compare(WebProfileRegistryStore.holderCountFor(wid), 2,
            "two live views must hold two distinct claims");

        view1.destroy();
        tryVerify(() => WebProfileRegistryStore.holderCountFor(wid) === 1, 2000,
            "destroying view1 must release its claim while view2 remains held");

        view2.destroy();
        tryVerify(() => WebProfileRegistryStore.holderCountFor(wid) === 0, 2000,
            "destroying the last view must drop holderCount to 0");
    }

    function test_qtWebView_switchingWorkshopId_releasesPreviousHolder() {
        const widA = "evict-switch-a";
        const widB = "evict-switch-b";
        const view = freshWebComp.createObject(null, { workshopId: widA });
        verify(view !== null);
        compare(WebProfileRegistryStore.holderCountFor(widA), 1);
        compare(WebProfileRegistryStore.holderCountFor(widB), 0);

        // Switching to a different workshopId must release the old claim and
        // acquire the new one.
        view.workshopId = widB;
        compare(WebProfileRegistryStore.holderCountFor(widA), 0,
            "switching away from widA must release its holder claim");
        compare(WebProfileRegistryStore.holderCountFor(widB), 1,
            "switching to widB must acquire its holder claim");

        // Reassigning an equivalent sanitized spelling must keep the claim.
        view.workshopId = "evict-switch-/b";
        compare(WebProfileRegistryStore.holderCountFor(widB), 1,
            "same sanitized storageName must not falsely release the held profile");

        // Clearing workshopId leaves web.profile on widB (Binding RestoreNone),
        // so the claim stays held until the view is destroyed or acquires a new one.
        view.workshopId = "";
        compare(WebProfileRegistryStore.holderCountFor(widB), 1,
            "clearing workshopId while view is still live must keep widB held");

        view.destroy();
        tryVerify(() => WebProfileRegistryStore.holderCountFor(widB) === 0, 2000,
            "destroying view after clearing workshopId must still release widB");
    }
}
