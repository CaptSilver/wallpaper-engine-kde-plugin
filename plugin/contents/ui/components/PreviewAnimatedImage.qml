import QtQuick
import QtQuick.Window

// An animated wallpaper preview that only reaches AnimatedImage once its
// first frame decodes, and unloads AnimatedImage whenever it cannot be seen
// or does not animate.
//
// Qt 6.12's AnimatedImage restarts a finished movie from inside the movie's
// own finished signal. A multi-frame GIF whose first frame fails to decode (a
// truncated or corrupt preview.gif) finishes immediately on every start, so
// the restart recurses until the stack overflows, and one such file anywhere
// in the library took down System Settings or plasmashell as soon as the
// wallpaper page opened. A plain Image decodes that same first frame with the
// same reader: it fails cleanly, and the preview stays static. The same
// recursion follows from a decode width below one pixel, which AnimatedImage
// passes to the reader as a zero scale (an Image reads 0 as "natural size"),
// so a tile not yet laid out stays static too.
//
// QMovie inside AnimatedImage also holds the preview file descriptor open and
// keeps decoded frames allocated for its entire lifetime — even when paused,
// hidden behind another tab, hosted in a hidden config window, or loaded with
// a single-frame preview.jpg. Unloading the Loader destroys QMovie so the FD
// and frame memory are released immediately while `probe` keeps the static
// thumbnail ready with no open FD.
Item {
    id: root

    property url source
    property int fillMode: Image.PreserveAspectCrop
    property bool cache: false
    property bool paused: false
    property real sourceWidth: width

    readonly property int probeStatus: probe.status
    // The source whose first frame last decoded. AnimatedImage binds to this,
    // never to `source` directly: when `source` changes, the new file must
    // not reach AnimatedImage before the probe has decoded it.
    property url decodedSource
    // The source last confirmed to be non-animated (frameCount <= 1, e.g.
    // preview.jpg/preview.png or a 1-frame GIF) or unreadable by QMovie.
    property url staticSource
    onSourceChanged: staticSource = ""

    readonly property bool firstFrameDecoded: probe.status === Image.Ready
                                              && decodedSource === source
    // Whole pixels, as the image reader takes it; 0 until laid out.
    readonly property int decodeWidth: Math.floor(sourceWidth)
    // A hidden QQuickWindow leaves child Item.visible true, and a detached
    // subtree awaiting GC has Window.window === null. Require an attached,
    // visible window so closed dialogs cannot retain open preview FDs.
    readonly property bool windowVisible: Boolean(Window.window && Window.window.visible)
    readonly property bool canAnimate: root.visible
                                       && root.windowVisible
                                       && !root.paused
                                       && root.firstFrameDecoded
                                       && root.decodeWidth >= 1
                                       && root.decodedSource !== root.staticSource
    // The AnimatedImage, or null while (or because) animation is inactive.
    // Tests read it; nothing else needs to.
    readonly property var animation: animated.item

    Image {
        id: probe
        anchors.fill: parent
        source: root.source
        sourceSize.width: root.decodeWidth
        fillMode: root.fillMode
        clip: true
        cache: false
        asynchronous: true
        smooth: true
        // Shown until the animation draws, and in its place for a file that
        // never animates or while paused/hidden.
        visible: !animated.item || animated.item.status !== Image.Ready
        onStatusChanged: if (status === Image.Ready) root.decodedSource = source
    }

    Loader {
        id: animated
        anchors.fill: parent
        active: root.canAnimate
        sourceComponent: AnimatedImage {
            source: root.decodedSource
            sourceSize.width: root.decodeWidth
            fillMode: root.fillMode
            clip: true
            cache: root.cache
            asynchronous: true
            smooth: true
            paused: root.paused
            // Defer unloading until after QQuickAnimatedImage finishes its
            // movieRequestFinished handler so Loader.clear() never re-enters it.
            onStatusChanged: {
                if ((status === Image.Ready && frameCount <= 1)
                    || status === Image.Error) {
                    const src = source;
                    Qt.callLater(function() {
                        if (typeof root !== "undefined" && root && root.decodedSource === src)
                            root.staticSource = src;
                    });
                }
            }
        }
    }
}
