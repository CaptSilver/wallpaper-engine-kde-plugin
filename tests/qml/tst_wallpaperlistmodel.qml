import QtQuick
import QtTest

import "../../plugin/contents/ui" as Plugin
import "../../plugin/contents/ui/js/utils.mjs" as Utils

TestCase {
    id: tc
    name: "WallpaperListModel.genSortCmp"

    Plugin.WallpaperListModel {
        id: wpModel
        loadEnabled: false
    }

    Component {
        id: refreshModelComp
        Plugin.WallpaperListModel {
            loadEnabled: false
            globalConfigPath: "/no/global.json"
            initItemOp: function(item) {}
            readfile: function(path) { return Utils.syncThenable('{"general":{"playlists":[]}}'); }
        }
    }

    Component {
        id: fakePyextComp
        QtObject {
            property var handler: function(dir, opts) { return Utils.syncThenable({}); }
            function watch_wallpaper_dir(path) {}
            function unwatch_all_wallpaper_dirs() {}
            function get_folder_list(dir, opts) { return handler(dir, opts); }
        }
    }

    function test_sortById_lexicographicAscending() {
        const data = [
            { workshopid: "300", title: "C", modified: 3 },
            { workshopid: "100", title: "A", modified: 1 },
            { workshopid: "200", title: "B", modified: 2 },
        ];
        data.sort(wpModel.genSortCmp(Plugin.Common.SortMode.Id));
        compare(data[0].workshopid, "100");
        compare(data[1].workshopid, "200");
        compare(data[2].workshopid, "300");
    }

    function test_sortByName_caseSensitiveAscending() {
        const data = [
            { workshopid: "1", title: "Charlie", modified: 1 },
            { workshopid: "2", title: "Alpha",   modified: 2 },
            { workshopid: "3", title: "Bravo",   modified: 3 },
        ];
        data.sort(wpModel.genSortCmp(Plugin.Common.SortMode.Name));
        compare(data[0].title, "Alpha");
        compare(data[1].title, "Bravo");
        compare(data[2].title, "Charlie");
    }

    function test_sortByModified_descending() {
        // Newest first.
        const data = [
            { workshopid: "1", title: "A", modified: 100 },
            { workshopid: "2", title: "B", modified: 300 },
            { workshopid: "3", title: "C", modified: 200 },
        ];
        data.sort(wpModel.genSortCmp(Plugin.Common.SortMode.Modified));
        compare(data[0].modified, 300);
        compare(data[1].modified, 200);
        compare(data[2].modified, 100);
    }

    function test_sortDefault_fallsBackToId() {
        const data = [
            { workshopid: "B" },
            { workshopid: "A" },
        ];
        data.sort(wpModel.genSortCmp(99999)); // unknown mode → id comparator
        compare(data[0].workshopid, "A");
        compare(data[1].workshopid, "B");
    }

    // FileHelper::getFolderList returns an empty QVariantMap ({} in QML) when
    // neither the primary directory nor any fallback exists. Refresh must log
    // one warning naming the directories it tried while leaving the model
    // empty and settling scanning back to false without throwing.
    function test_refresh_warnsOnceWhenAllFoldersMissing() {
        const fakePyext = fakePyextComp.createObject(tc);
        const m = refreshModelComp.createObject(tc, { pyext: fakePyext });
        verify(fakePyext !== null);
        verify(m !== null);
        try {
            m.workshopDirs = [
                ["/missing/workshop", "/missing/Workshop"],
                "/missing/defaultprojects",
                "/missing/myprojects",
            ];
            ignoreWarning(/WallpaperListModel: folder not found; tried: \/missing\/workshop, \/missing\/defaultprojects, \/missing\/myprojects/);
            failOnWarning(/folder not found/);
            m.loadEnabled = true;
            let settled = false;
            m.refresh().then(() => { settled = true; });
            tryVerify(() => settled && !m.scanning, 2000,
                      "refresh() did not settle when every folder was missing");
            compare(m.model.count, 0);
            compare(m.countNoFilter, 0);
        } finally {
            m.destroy();
            fakePyext.destroy();
        }
    }

    // defaultprojects and myprojects are routinely absent on real Steam
    // installs. As long as at least one configured folder resolves (even with
    // zero wallpapers inside it), refresh must not spam a missing-folder warning.
    function test_refresh_doesNotWarnWhenAnyFolderFound() {
        const fakePyext = fakePyextComp.createObject(tc, {
            handler: function(dir, opts) {
                if (dir === "/ok/workshop")
                    return Utils.syncThenable({ folder: dir, items: [] });
                return Utils.syncThenable({});
            },
        });
        const m = refreshModelComp.createObject(tc, { pyext: fakePyext });
        verify(fakePyext !== null);
        verify(m !== null);
        try {
            m.workshopDirs = [
                ["/ok/workshop", "/ok/Workshop"],
                "/ok/defaultprojects",
                "/ok/myprojects",
            ];
            failOnWarning(/folder not found/);
            m.loadEnabled = true;
            let settled = false;
            m.refresh().then(() => { settled = true; });
            tryVerify(() => settled && !m.scanning, 2000,
                      "refresh() did not settle when workshop resolved and optional dirs were missing");
            compare(m.model.count, 0);
            compare(m.countNoFilter, 0);
        } finally {
            m.destroy();
            fakePyext.destroy();
        }
    }
}
