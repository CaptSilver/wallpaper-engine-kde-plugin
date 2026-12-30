// PreviewAnimatedImage only hands a file to AnimatedImage once its first frame
// decodes. Qt 6.12's AnimatedImage restarts a finished movie from inside the
// movie's finished signal; a multi-frame GIF whose first frame fails to decode
// then recurses until the stack overflows, which took down System Settings or
// plasmashell when a library held one broken preview.gif. On Qt 6.12 the
// broken-file case below crashes the test runner if the guard is missing.
import QtQuick
import QtQuick.Window
import QtTest

import "../../plugin/contents/ui/components" as Components

TestCase {
    id: tc
    name: "PreviewAnimatedImage"
    // QtTest's TestCase defaults to visible: false, which forces every child's
    // effective visibility to false. Keep it visible so visibility-gated
    // unloading tests exercise the real visible -> hidden -> visible path.
    visible: true
    width: 200; height: 200
    when: windowShown

    readonly property url staticPngDataUrl: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    Component {
        id: previewComp
        Components.PreviewAnimatedImage { width: 64; height: 64 }
    }

    Component {
        id: windowComp
        Window {
            id: hostWin
            property url previewSource
            property alias preview: innerPreview
            width: 100
            height: 100
            visible: true
            Components.PreviewAnimatedImage {
                id: innerPreview
                anchors.fill: parent
                source: hostWin.previewSource
            }
        }
    }

    function fixture(name) {
        return Qt.resolvedUrl("../fixtures/previews/" + name);
    }

    function test_a_decodable_gif_animates() {
        const p = createTemporaryObject(previewComp, tc, { source: fixture("animated.gif") });
        verify(p);
        tryCompare(p, "firstFrameDecoded", true);
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);
    }

    function test_a_gif_whose_first_frame_fails_never_reaches_AnimatedImage() {
        const p = createTemporaryObject(previewComp, tc, { source: fixture("bad_first_frame.gif") });
        verify(p);
        tryVerify(() => p.probeStatus === Image.Error);
        wait(200);
        compare(p.animation, null);
    }

    function test_changing_the_source_to_a_broken_gif_drops_the_animation() {
        const p = createTemporaryObject(previewComp, tc, { source: fixture("animated.gif") });
        tryVerify(() => p.animation !== null);
        p.source = fixture("bad_first_frame.gif");
        tryVerify(() => p.probeStatus === Image.Error);
        compare(p.animation, null);
    }

    // AnimatedImage reads sourceSize.width 0 as a scale size of zero, decodes
    // nothing and recurses on Qt 6.12 just like a broken file; Image reads the
    // same 0 as "natural size" and decodes fine. A tile laid out at zero width
    // (before layout, or in a hidden page instance) must stay static.
    function test_a_zero_width_preview_never_reaches_AnimatedImage() {
        const p = createTemporaryObject(previewComp, tc,
                                        { source: fixture("animated.gif"), width: 0 });
        verify(p);
        wait(300);
        compare(p.animation, null);
    }

    function test_a_zero_width_preview_animates_once_it_has_a_width() {
        const p = createTemporaryObject(previewComp, tc,
                                        { source: fixture("animated.gif"), width: 0 });
        wait(200);
        compare(p.animation, null);
        p.width = 64;
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);
    }

    // QMovie inside AnimatedImage holds the preview file descriptor open and
    // keeps decoded frames allocated for as long as the item lives. Hiding
    // the preview (e.g. switching tabs) must destroy AnimatedImage immediately
    // while keeping the static probe decoded so showing it again resumes cleanly.
    function test_hiding_unloads_AnimatedImage_and_showing_reloads_it() {
        const p = createTemporaryObject(previewComp, tc, { source: fixture("animated.gif") });
        verify(p);
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);

        p.visible = false;
        compare(p.animation, null);
        compare(p.firstFrameDecoded, true);

        p.visible = true;
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);
    }

    function test_hidden_preview_never_loads_AnimatedImage() {
        const p = createTemporaryObject(previewComp, tc,
                                        { source: fixture("animated.gif"), visible: false });
        verify(p);
        tryCompare(p, "firstFrameDecoded", true);
        wait(200);
        compare(p.animation, null);
    }

    function test_pausing_unloads_AnimatedImage_and_unpausing_reloads_it() {
        const p = createTemporaryObject(previewComp, tc, { source: fixture("animated.gif") });
        verify(p);
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);

        p.paused = true;
        compare(p.animation, null);
        compare(p.firstFrameDecoded, true);

        p.paused = false;
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready);
    }

    // Hiding a QQuickWindow (e.g. Plasma hiding its config dialog) leaves
    // child Item.visible === true. PreviewAnimatedImage must watch the window's
    // visibility directly so closed dialogs don't hold preview FDs open.
    function test_hiding_window_unloads_AnimatedImage_and_showing_reloads_it() {
        const win = createTemporaryObject(windowComp, null,
                                          { previewSource: fixture("animated.gif") });
        verify(win);
        tryVerify(() => win.preview.animation !== null
                        && win.preview.animation.status === Image.Ready);

        win.visible = false;
        compare(win.preview.visible, true);
        compare(win.preview.animation, null);

        win.visible = true;
        tryVerify(() => win.preview.animation !== null
                        && win.preview.animation.status === Image.Ready);
    }

    // A detached preview (Window.window === null, e.g. popped off a StackView
    // awaiting GC) cannot be displayed and must not keep QMovie open.
    function test_unattached_preview_never_loads_AnimatedImage() {
        const p = createTemporaryObject(previewComp, null, { source: fixture("animated.gif") });
        verify(p);
        tryCompare(p, "firstFrameDecoded", true);
        wait(200);
        compare(p.animation, null);
    }

    // Static single-frame images (preview.jpg / preview.png / 1-frame GIF)
    // still hold a QMovie file descriptor open if left in AnimatedImage.
    // Once confirmed non-animated (frameCount <= 1), AnimatedImage must unload
    // while probe keeps rendering the static image; switching to a real GIF
    // afterwards must still animate.
    function test_static_single_frame_image_drops_AnimatedImage() {
        const p = createTemporaryObject(previewComp, tc, { source: tc.staticPngDataUrl });
        verify(p);
        tryCompare(p, "firstFrameDecoded", true);
        tryVerify(() => p.animation === null, 2000,
                  "static single-frame image must not retain an AnimatedImage");
        wait(150);
        compare(p.animation, null);
        compare(p.probeStatus, Image.Ready);

        p.source = fixture("animated.gif");
        tryVerify(() => p.animation !== null && p.animation.status === Image.Ready, 2000,
                  "switching from a static image to an animated GIF must animate");
    }

}
