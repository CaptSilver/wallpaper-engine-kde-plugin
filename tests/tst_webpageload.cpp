// Real-Chromium checks for loading a web wallpaper whose index.html is too
// big for WebEngineView.loadHtml(). loadHtml() hands the page to Chromium as a
// percent-encoded data: URL, and Chromium aborts the load without an error
// string past 2 MiB; QtWebView.qml loads such pages by file URL instead, with
// the page shim registered as a DocumentCreation user script. These pin the
// engine behaviour that fix relies on.
//
// Needs a custom main(): QtWebEngineQuick::initialize() must run before the
// QGuiApplication exists, which QTEST_MAIN cannot do.

#include "TestSandbox.h"
#include "WebPageShim.h"
#include "WebProfileRegistry.hpp"
#include "WebUrlInterceptor.hpp"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QGuiApplication>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QScopedPointer>
#include <QTemporaryDir>
#include <QTest>
#include <QUrl>
#include <QVariantMap>
#include <QtWebEngineQuick/qtwebenginequickglobal.h>

using wekde::WebProfileRegistry;
using wekde::WebUrlInterceptor;

namespace
{

constexpr int kLoadSucceeded = 2;
constexpr int kLoadFailed    = 3;

bool writeFile(const QString& path, const QByteArray& bytes) {
    QFile f(path);
    if (! f.open(QIODevice::WriteOnly)) return false;
    return f.write(bytes) == bytes.size();
}

// A page whose only bulk is a script comment of '<' (three bytes each once
// percent-encoded), so a few hundred KiB of source already overflows a data URL.
QByteArray pageWithPad(qsizetype padChars, const QByteArray& script) {
    return "<!DOCTYPE html><html><head><title>t</title></head><body><script>/*" +
           QByteArray(padChars, '<') + "*/" + script + "</script></body></html>";
}

// The URLs and the shim are passed in as properties: a raw "//" inside this
// literal reads as a line comment to moc and eats the rest of the string.
const char* kViewQml = R"QML(
    import QtQuick
    import QtWebEngine 1.10
    Item {
        id: root
        property var    profileObj
        property string mode: "url"
        property string html: ""
        property string baseUrl: ""
        property string pageUrl: ""
        property string shimJs: ""
        property int    status: -1
        property string errorString: "unset"
        property string probeResult: ""
        WebEngineView {
            id: view
            onLoadingChanged: (info) => {
                root.status = info.status;
                root.errorString = info.errorString;
            }
            Component.onCompleted: {
                profile = root.profileObj;
                if (root.shimJs !== "") {
                    userScripts.insert([{
                        name: "WallpaperEnginePageShim",
                        worldId: WebEngineScript.MainWorld,
                        injectionPoint: WebEngineScript.DocumentCreation,
                        sourceCode: root.shimJs
                    }]);
                }
                if (root.mode === "html")
                    loadHtml(root.html, root.baseUrl);
                else
                    url = root.pageUrl;
            }
        }
        function probe() {
            view.runJavaScript("document.title", function(r) { root.probeResult = String(r); });
        }
    }
)QML";

} // namespace

class TestWebPageLoad : public QObject {
    Q_OBJECT

    QQmlEngine         m_engine;
    QTemporaryDir      m_tmp;
    WebProfileRegistry m_reg;

    QString dirFor(const QString& name) {
        const QString d = m_tmp.filePath(name);
        QDir().mkpath(d);
        return d;
    }

    // Registers the wallpaper dir with the interceptor (as QtWebView.qml does
    // before every load) and builds a view bound to that wallpaper's profile.
    QObject* makeView(const QString& id, const QString& baseDir, QVariantMap props) {
        auto* icept = qobject_cast<WebUrlInterceptor*>(m_reg.interceptorFor(id));
        if (! icept) return nullptr;
        icept->setWallpaperBaseDir(baseDir);
        props.insert(QStringLiteral("profileObj"), QVariant::fromValue(m_reg.profileFor(id)));
        QQmlComponent component(&m_engine);
        component.setData(kViewQml, QUrl());
        if (! component.isReady()) {
            qWarning() << component.errorString();
            return nullptr;
        }
        return component.createWithInitialProperties(props);
    }

    static void waitStatus(QObject* view, int status, int timeoutMs = 20000) {
        QTRY_VERIFY2_WITH_TIMEOUT(view->property("status").toInt() == status,
                                  qPrintable(QStringLiteral("status=%1 err=%2")
                                                 .arg(view->property("status").toInt())
                                                 .arg(view->property("errorString").toString())),
                                  timeoutMs);
    }

    static QString probeUntil(QObject* view, const QString& expectedPrefix, int timeoutMs = 20000) {
        QElapsedTimer t;
        t.start();
        while (t.elapsed() < timeoutMs) {
            QMetaObject::invokeMethod(view, "probe");
            QTest::qWait(100);
            const QString r = view->property("probeResult").toString();
            if (r.startsWith(expectedPrefix)) return r;
        }
        return view->property("probeResult").toString();
    }

private slots:
    void initTestCase() {
        wek::test_sandbox::enableIsolated();
        QVERIFY(m_tmp.isValid());
    }

    // An over-budget page handed to loadHtml fails with load status 3 and an
    // empty errorString, and fitsDataUrl reports it as not fitting.
    void loadHtml_overDataUrlBudget_failsWithEmptyError() {
        const QByteArray page = pageWithPad(800000, "document.title='x';");
        QVERIFY(! wekde::fitsDataUrl(page));
        const QString           dir = dirFor("c1");
        QVariantMap             p { { "mode", "html" },
                                    { "html", QString::fromUtf8(page) },
                                    { "baseUrl", QUrl::fromLocalFile(dir + "/").toString() } };
        QScopedPointer<QObject> view(makeView("t-page-c1", dir, p));
        QVERIFY(view);
        waitStatus(view.data(), kLoadFailed);
        if (QTest::currentTestFailed()) return;
        QCOMPARE(view->property("errorString").toString(), QString());
    }

    // The largest page the predicate accepts has to load, so its margin
    // covers whatever canonicalization adds to the data URL.
    void loadHtml_atDataUrlBudget_succeeds() {
        const QByteArray tail = "*/document.title='fit';</script></body></html>";
        const QByteArray head =
            "<!DOCTYPE html><html><head><title>t</title></head><body><script>/*";
        qsizetype lo = 0, hi = 800000;
        while (lo < hi) { // largest pad of '<' that still fits
            const qsizetype mid = (lo + hi + 1) / 2;
            if (wekde::fitsDataUrl(head + QByteArray(mid, '<') + tail))
                lo = mid;
            else
                hi = mid - 1;
        }
        const QByteArray page = head + QByteArray(lo, '<') + tail;
        QVERIFY(wekde::fitsDataUrl(page));
        QVERIFY(lo > 600000); // near 2 MiB / 3, so the page really is at the limit

        const QString           dir = dirFor("c2");
        QVariantMap             p { { "mode", "html" },
                                    { "html", QString::fromUtf8(page) },
                                    { "baseUrl", QUrl::fromLocalFile(dir + "/").toString() } };
        QScopedPointer<QObject> view(makeView("t-page-c2", dir, p));
        QVERIFY(view);
        waitStatus(view.data(), kLoadSucceeded);
        if (QTest::currentTestFailed()) return;
    }

    // The fix: the same oversize page loaded by file URL inside the base dir.
    void directLoad_bigPage_succeedsInsideBaseDir() {
        const QString    dir  = dirFor("c3");
        const QByteArray page = pageWithPad(800000, "document.title='big-ok';");
        QVERIFY(! wekde::fitsDataUrl(page));
        QVERIFY(writeFile(dir + "/index.html", page));
        QVariantMap p { { "pageUrl", QUrl::fromLocalFile(dir + "/index.html").toString() } };
        QScopedPointer<QObject> view(makeView("t-page-c3", dir, p));
        QVERIFY(view);
        waitStatus(view.data(), kLoadSucceeded);
        if (QTest::currentTestFailed()) return;
        QCOMPARE(probeUntil(view.data(), "big-ok"), QStringLiteral("big-ok"));
    }

    // History wrappers have to exist before the page's first inline script.
    // Without the shim the file: page gets a SecurityError (control); with it
    // registered at DocumentCreation the call is swallowed.
    void directLoad_firstInlineScript_historyPathChange() {
        const QString    dir  = dirFor("c4");
        const QByteArray page = "<!DOCTYPE html><html><head><title>t</title></head><body><script>"
                                "try{history.pushState({},'','/route');document.title='ok'}"
                                "catch(e){document.title=e.name}"
                                "</script></body></html>";
        QVERIFY(writeFile(dir + "/index.html", page));
        const QString url = QUrl::fromLocalFile(dir + "/index.html").toString();

        {
            QVariantMap             p { { "pageUrl", url } };
            QScopedPointer<QObject> view(makeView("t-page-c4-control", dir, p));
            QVERIFY(view);
            waitStatus(view.data(), kLoadSucceeded);
            if (QTest::currentTestFailed()) return;
            QCOMPARE(probeUntil(view.data(), "SecurityError"), QStringLiteral("SecurityError"));
        }
        {
            QVariantMap             p { { "pageUrl", url }, { "shimJs", wekde::pageShimSource() } };
            QScopedPointer<QObject> view(makeView("t-page-c4-shim", dir, p));
            QVERIFY(view);
            waitStatus(view.data(), kLoadSucceeded);
            if (QTest::currentTestFailed()) return;
            QCOMPARE(probeUntil(view.data(), "ok"), QStringLiteral("ok"));
        }
    }

    // Real Wallpaper Engine has wallpaperRegisterAudioListener before any page
    // script runs, and pages call it from their first inline script. Without it
    // the page throws; with the shim it exists at load time and every listener
    // registered before the QWebChannel connects is queued, not just the last.
    void directLoad_firstInlineScript_registersAudioListeners() {
        const QString    dir  = dirFor("c6");
        const QByteArray page = "<!DOCTYPE html><html><head><title>t</title></head><body><script>"
                                "var t=typeof window.wallpaperRegisterAudioListener;"
                                "if(t==='function'){"
                                "window.wallpaperRegisterAudioListener(function(){});"
                                "window.wallpaperRegisterAudioListener(function(){});}"
                                "document.title=t+' '+(window.__wekAudioListeners"
                                "?window.__wekAudioListeners.length:-1);"
                                "</script></body></html>";
        QVERIFY(writeFile(dir + "/index.html", page));
        const QString url = QUrl::fromLocalFile(dir + "/index.html").toString();

        {
            QVariantMap             p { { "pageUrl", url } };
            QScopedPointer<QObject> view(makeView("t-page-c6-control", dir, p));
            QVERIFY(view);
            waitStatus(view.data(), kLoadSucceeded);
            if (QTest::currentTestFailed()) return;
            QCOMPARE(probeUntil(view.data(), "undefined"), QStringLiteral("undefined -1"));
        }
        {
            QVariantMap             p { { "pageUrl", url }, { "shimJs", wekde::pageShimSource() } };
            QScopedPointer<QObject> view(makeView("t-page-c6-shim", dir, p));
            QVERIFY(view);
            waitStatus(view.data(), kLoadSucceeded);
            if (QTest::currentTestFailed()) return;
            QCOMPARE(probeUntil(view.data(), "function"), QStringLiteral("function 2"));
        }
    }

    // A listener registered after the channel is up connects at once, and is
    // still queued.
    void directLoad_lateAudioListener_connectsImmediately() {
        const QString    dir  = dirFor("c7");
        const QByteArray page = "<!DOCTYPE html><html><head><title>t</title></head><body><script>"
                                "var n=0;"
                                "window.wpeQml={sigAudio:{connect:function(){n++}}};"
                                "var t=typeof window.wallpaperRegisterAudioListener;"
                                "if(t==='function')window.wallpaperRegisterAudioListener("
                                "function(){});"
                                "document.title=t+' '+n+' '+(window.__wekAudioListeners"
                                "?window.__wekAudioListeners.length:-1);"
                                "</script></body></html>";
        QVERIFY(writeFile(dir + "/index.html", page));
        const QString url = QUrl::fromLocalFile(dir + "/index.html").toString();

        QVariantMap             p { { "pageUrl", url }, { "shimJs", wekde::pageShimSource() } };
        QScopedPointer<QObject> view(makeView("t-page-c7-shim", dir, p));
        QVERIFY(view);
        waitStatus(view.data(), kLoadSucceeded);
        if (QTest::currentTestFailed()) return;
        QCOMPARE(probeUntil(view.data(), "function"), QStringLiteral("function 1 1"));
    }

    // The sandbox still holds on the direct path: a sibling file inside the
    // wallpaper dir can be read, one outside it cannot.
    void directLoad_fileOutsideBaseDir_blocked() {
        const QString dir     = dirFor("c5/wp");
        const QString outside = dirFor("c5/outside");
        QVERIFY(writeFile(dir + "/inside.txt", "in"));
        QVERIFY(writeFile(outside + "/secret.txt", "secret"));
        const QByteArray page =
            "<!DOCTYPE html><html><head><title>t</title></head><body><script>"
            "var res={};"
            "function get(k,u){var x=new XMLHttpRequest();"
            "x.onload=function(){res[k]='ok';fin()};"
            "x.onerror=function(){res[k]='err';fin()};"
            "x.open('GET',u);x.send()}"
            "function fin(){if(res.i&&res.o)document.title='done in='+res.i+' out='+res.o}"
            "get('i','inside.txt');get('o','../outside/secret.txt');"
            "</script></body></html>";
        QVERIFY(writeFile(dir + "/index.html", page));
        QVariantMap p { { "pageUrl", QUrl::fromLocalFile(dir + "/index.html").toString() } };
        QScopedPointer<QObject> view(makeView("t-page-c5", dir, p));
        QVERIFY(view);
        waitStatus(view.data(), kLoadSucceeded);
        if (QTest::currentTestFailed()) return;
        QCOMPARE(probeUntil(view.data(), "done"), QStringLiteral("done in=ok out=err"));
    }
};

int main(int argc, char* argv[]) {
    QtWebEngineQuick::initialize();
    QGuiApplication app(argc, argv);
    TestWebPageLoad tc;
    return QTest::qExec(&tc, argc, argv);
}
#include "tst_webpageload.moc"
