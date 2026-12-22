// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include <QByteArrayView>
#include <QString>

// Header-only and Qt Core only, so a test can use it without linking FileHelper
// (which pulls in mpv).

namespace wekde
{

// Mirrors Chromium's url::kMaxURLChars. QtWebEngine turns loadHtml() content
// into a percent-encoded data: URL and aborts the load, with no error string,
// when that URL is longer than this.
inline constexpr qsizetype kMaxDataUrlChars = 2 * 1024 * 1024;

// Headroom for URL canonicalization, which can lengthen the spec a little.
inline constexpr qsizetype kDataUrlBudget = kMaxDataUrlChars - 4096;

inline constexpr QByteArrayView kDataUrlPrefix = "data:text/html;charset=UTF-8,";

// True when `utf8` still fits the data: URL limit once percent-encoded.
// Counts instead of encoding so a 60 MiB page does not allocate 180 MiB.
// QByteArray::toPercentEncoding keeps only A-Z a-z 0-9 - . _ ~.
inline bool fitsDataUrl(QByteArrayView utf8) {
    qsizetype total = kDataUrlPrefix.size();
    for (const char ch : utf8) {
        const bool plain = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
                           (ch >= '0' && ch <= '9') || ch == '-' || ch == '.' || ch == '_' ||
                           ch == '~';
        total += plain ? 1 : 3;
        if (total > kDataUrlBudget) return false;
    }
    return true;
}

// Page-side script: logs uncaught errors and rejections, and swallows the
// SecurityError history.pushState/replaceState throw on file: pages. It has to
// run before the page's own scripts (Angular and friends route on load). The
// guard keeps it from wrapping twice when a page gets it inline and as a user
// script.
//
// It also defines window.wallpaperRegisterAudioListener. Wallpaper Engine has
// it before any page script runs and pages call it from their first inline
// script; a page that finds it missing throws. The QWebChannel bridge only
// connects later, so listeners are queued in window.__wekAudioListeners and
// the channel init connects each one. A listener registered after that
// connects at once.
inline QString pageShimSource() {
    return QStringLiteral(
        "(function(){"
        "if(window.__wekPageShim)return;window.__wekPageShim=true;"
        // console.error so the QML onJavaScriptConsoleMessage handler sees them at level 2;
        // the prefixes make `journalctl ... | grep WEK-page` catch all of them.
        "window.addEventListener('error',function(e){"
        "var src=(e.filename||'<inline>')+':'+(e.lineno||0)+':'+(e.colno||0);"
        "console.error('[WEK-page UNCAUGHT] '+src+' '+(e.message||e.error));"
        "if(e.error&&e.error.stack)console.error('[WEK-page STACK] '+e.error.stack);"
        "});"
        "window.addEventListener('unhandledrejection',function(e){"
        "var r=e.reason&&(e.reason.stack||e.reason.message||e.reason);"
        "console.error('[WEK-page UNHANDLED-PROMISE] '+r);"
        "});"
        "var oR=history.replaceState,oP=history.pushState;"
        "history.replaceState=function(){"
        "try{return oR.apply(this,arguments)}"
        "catch(e){if(e.name!=='SecurityError')throw e}"
        "};"
        "history.pushState=function(){"
        "try{return oP.apply(this,arguments)}"
        "catch(e){if(e.name!=='SecurityError')throw e}"
        "};"
        "window.__wekAudioListeners=[];"
        "window.wallpaperRegisterAudioListener=function(l){"
        "window.__wekAudioListeners.push(l);"
        "if(window.wpeQml)window.wpeQml.sigAudio.connect(l)"
        "}"
        "})();");
}

} // namespace wekde
