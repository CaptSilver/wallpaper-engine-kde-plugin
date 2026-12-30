import QtQuick 2.6
import QtQuick.Controls 2.3
import QtQuick.Dialogs
import QtQuick.Layouts 1.5

import ".."
import "../components"

import "../js/utils.mjs" as Utils
import "../js/bbcode.mjs" as BBCode

import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.kirigami 2.6 as Kirigami

RowLayout {
    id: wallpaperPageRoot
    Layout.fillWidth: true

    // Наследуем тему от родителя
    Kirigami.Theme.inherit: true

    // Set by config.qml — used by AddToPlaylistMenu and the active-playlist banner.
    property var playlistManager: null
    property string cfg_ActivePlaylistId: ""
    property int    cfg_CurrentItemIndex: 0

    // ── Lifted config-read state (was duplicated across right_opts +
    // user_props_group, each issuing its own pyext.read_wallpaper_config
    // per selection change). One read per selection, shared. read_active_
    // bindings stays in user_props_group (user-props-specific).
    readonly property string activeWorkshopid:
        (right_content && right_content.wpmodel) ? (right_content.wpmodel.workshopid || "") : ""
    property var activeConfig: ({})
    onActiveWorkshopidChanged: {
        if (activeWorkshopid) {
            pyext.read_wallpaper_config(activeWorkshopid).then(res => {
                activeConfig = res || {};
            });
        } else {
            activeConfig = {};
        }
    }
    Component.onCompleted: activeWorkshopidChanged()

    AddToPlaylistMenu {
        id: addToPlaylistMenu
        manager: wallpaperPageRoot.playlistManager
    }

    // Reset confirmation dialogs live at page root — they're Popups, not
    // QQuickItems, so they can't sit inside OptionGroup's `content` list.
    Dialog {
        id: resetSceneOptsConfirm
        objectName: "resetSceneOptsConfirm"
        title: i18nc("@title:window reset scene options confirmation", "Reset scene options")
        modal: true
        implicitWidth: Kirigami.Units.gridUnit * 20
        anchors.centerIn: Overlay.overlay
        contentItem: Label {
            text: i18nc("@info confirmation message for resetting scene options", "Reset all per-wallpaper scene options to defaults? This cannot be undone.")
            wrapMode: Text.WordWrap
        }
        standardButtons: Dialog.Yes | Dialog.No
        onOpened: {
            const noBtn = standardButton(Dialog.No);
            if (noBtn) noBtn.forceActiveFocus();
        }
        onAccepted: { if (right_opts) right_opts.reset_config(); }
    }
    Dialog {
        id: resetUserPropsConfirm
        objectName: "resetUserPropsConfirm"
        title: i18nc("@title:window reset wallpaper properties confirmation", "Reset wallpaper properties")
        modal: true
        implicitWidth: Kirigami.Units.gridUnit * 20
        anchors.centerIn: Overlay.overlay
        contentItem: Label {
            text: i18nc("@info confirmation message for resetting user properties", "Reset this wallpaper's user properties to defaults? Any tuning you've done will be lost.")
            wrapMode: Text.WordWrap
        }
        standardButtons: Dialog.Yes | Dialog.No
        onOpened: {
            const noBtn = standardButton(Dialog.No);
            if (noBtn) noBtn.forceActiveFocus();
        }
        onAccepted: { if (user_props_group) user_props_group.resetUserProps(); }
    }

    function saveConfig() {
        right_opts.save_changes();
    }
    
    Control {
        id: left_content
        Layout.fillWidth: true
        Layout.fillHeight: true
        topPadding: 8
        leftPadding: Kirigami.Units.largeSpacing
        rightPadding: 0
        bottomPadding: 0

        contentItem: ColumnLayout {
            id: wpselsect
            anchors.left: parent.left
            anchors.right: parent.right

            RowLayout {
                id: infoRow
                Layout.alignment: Qt.AlignHCenter
                spacing: 5

                Label {
                    visible: cfg_WallpaperWorkShopId
                    text: i18nc("@info active wallpaper info banner, %1=workshop id, %2=type",
                                "Shopid: %1  Type: %2",
                                cfg_WallpaperWorkShopId,
                                Common.unpackWallpaperSource(cfg_WallpaperSource).type)
                    //${cfg_WallpaperType}
                }

                Kirigami.ActionToolBar {
                    Layout.fillWidth: true
                    alignment: Qt.AlignRight
                    flat: false

                    ActionGroup {
                        id: group_sort
                        exclusive: true
                    }
                    Component {
                        id: comp_action_sort
                        Kirigami.Action {
                            ActionGroup.group: group_sort

                            property int act_value;
                            checkable: true
                            checked: {
                                checked = cfg_SortMode == act_value;
                            }
                            onTriggered: cfg_SortMode = act_value

                            Component.onCompleted: comp_action_sort.Component.destruction.connect(this.destroy)
                        }
                    }

                    actions: [
                        Kirigami.Action {
                            icon.name: "folder-symbolic"
                            text: i18nc("@action:button steam library picker", "Library")
                            tooltip: cfg_SteamLibraryPath ? cfg_SteamLibraryPath : i18nc("@info:tooltip steam library picker default text", "Select steam library dir")
                            onTriggered: wpDialog.open()
                        },
                        Kirigami.Action {
                            id: action_cb_filter
                            text: i18nc("@action:button filter wallpapers", "Filter")
                            icon.name: "view-filter"
                            readonly property var model: Common.filterModel
                            readonly property var modelValues: Common.filterModel.getValueArray(cfg_FilterStr)
                            // Open the Popup instead of populating a Menu via
                            // `children:`. A Menu auto-closes on each
                            // MenuItem activation, which made multi-toggle
                            // painful: the user had to reopen the menu for
                            // every chip. The Popup stays open until
                            // click-outside or Escape.
                            onTriggered: (source) => {
                                if (filterPopup.visible) {
                                    filterPopup.close()
                                    return
                                }
                            
                                filterPopup.parent = source
                                filterPopup.x = (source.width - filterPopup.width) / 2
                                filterPopup.y = source.height
                                filterPopup.open()
                            }
                        },
                        Kirigami.Action {
                            id: action_cb_sort
                            text: model[currentIndex].short
                            icon.name: "view-sort-descending-symbolic"
                            property int currentIndex: Common.modelIndexOfValue(model, cfg_SortMode)
                            readonly property var model: [
                                {
                                    text: i18nc("@item:inmenu sort wallpapers by workshop id", "Sort By Workshop Id"),
                                    short: i18nc("@action:button short sort label, workshop id", "Id"),
                                    value: Common.SortMode.Id
                                },
                                {
                                    text: i18nc("@item:inmenu sort wallpapers alphabetically", "Sort Alphabetically By Name"),
                                    short: i18nc("@action:button short sort label, alphabetical", "Alphabetical"),
                                    value: Common.SortMode.Name
                                },
                                {
                                    text: i18nc("@item:inmenu sort newest modified first", "Show Newest Modified First"),
                                    short: i18nc("@action:button short sort label, modified", "Modified"),
                                    value: Common.SortMode.Modified
                                }
                            ]
                            children: model.map((el, index) => comp_action_sort.createObject(null, {text: el.text, act_value: el.value}))
                        },
                        Kirigami.Action {
                            // Show a spinning busy variant while a scan is
                            // in flight — parity with the VideoPage Rescan
                            // button. Mid-scan re-clicks are blocked to
                            // avoid overlapping refreshes.
                            icon.name: wpListModel.scanning
                                ? "view-refresh"
                                : "view-refresh-symbolic"
                            text: wpListModel.scanning ? i18nc("@action:button refresh in progress", "Refreshing…") : i18nc("@action:button refresh wallpaper list", "Refresh")
                            enabled: ! wpListModel.scanning
                            onTriggered: wpListModel.refresh()
                        },
                        Kirigami.Action {
                            icon.name: "list-add-symbolic"
                            text: i18nc("@action:button save filter as playlist", "Save filter as playlist…")
                            // Enable when filtered list is non-empty AND narrows
                            // the full library (otherwise duplicates "select all").
                            enabled: wallpaperPageRoot.playlistManager
                                  && wpListModel.model.count > 0
                                  && wpListModel.model.count < wpListModel.countNoFilter
                            onTriggered: saveFilterPrompt.open()
                        }
                    ]
                }
            }

            // Filter Popup — replaces the toolbar dropdown menu. Toggling
            // a CheckBox doesn't close the Popup, so users can flip multiple
            // chips in one trip. Click-outside / Escape / explicit Close
            // dismisses. Section labels (TYPE, AGE, GENRE, PLAYLIST) come
            // from filterModel rows with type === "_nocheck".
            Popup {
                id: filterPopup
                objectName: "filterPopup"
                modal: false
                focus: true
                // Anchor near the top-right where the toolbar button is.
                // Width adapts so the popup never overflows a narrow side-
                // panel layout (Plasma allows the wallpaper config dialog
                // to be quite slim on some setups). x is clamped so the
                // popup stays inside the parent.
                readonly property int _maxW: 280
                readonly property int _minW: 200
                readonly property int _avail: left_content
                    ? Math.max(0, left_content.width - 32) : _maxW
                width: Math.max(_minW, Math.min(_maxW, _avail))
                x: left_content
                    ? Math.max(8, left_content.width - width - 16) : 0
                y: infoRow ? infoRow.height + 8 : 48
                height: Math.min(
                    (left_content ? left_content.height : 600) - 80,
                    520)
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent

                contentItem: ColumnLayout {
                    spacing: 4
                    RowLayout {
                        Layout.fillWidth: true
                        Label {
                            Layout.fillWidth: true
                            text: i18nc("@title:group filters popup", "Filters")
                            font.bold: true
                        }
                        ToolButton {
                            text: i18nc("@action:button reset filters", "Reset")
                            ToolTip.text: i18nc("@info:tooltip reset filters", "Reset to default filters")
                            ToolTip.visible: hovered
                            ToolTip.delay: 500
                            onClicked: {
                                // "" → getValueArray falls back to defaults.
                                cfg_FilterStr = "";
                            }
                        }
                        ToolButton {
                            text: i18nc("@action:button close filters popup", "Close")
                            onClicked: filterPopup.close()
                        }
                    }
                    ScrollView {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        ColumnLayout {
                            width: filterPopup.width - 24
                            spacing: 2
                            Repeater {
                                model: Common.filterModel
                                delegate: Item {
                                    Layout.fillWidth: true
                                    implicitHeight: model.type === "_nocheck"
                                        ? sectionLabel.implicitHeight + 8
                                        : chipBox.implicitHeight
                                    Label {
                                        id: sectionLabel
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.topMargin: 6
                                        visible: model.type === "_nocheck"
                                        text: model.text
                                        font.bold: true
                                        color: Kirigami.Theme.disabledTextColor
                                    }
                                    CheckBox {
                                        id: chipBox
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        visible: model.type !== "_nocheck"
                                        text: model.text
                                        checked: action_cb_filter.modelValues[index]
                                        onToggled: {
                                            const vals = action_cb_filter.modelValues;
                                            vals[index] = checked ? 1 : 0;
                                            cfg_FilterStr = Utils.intArrayToStr(vals);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Active-playlist banner
            Rectangle {
                Layout.fillWidth: true
                height: 32
                visible: wallpaperPageRoot.cfg_ActivePlaylistId !== ""
                color: Kirigami.Theme.activeBackgroundColor
                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 4
                    Label {
                        objectName: "activePlaylistBannerLabel"
                        Layout.fillWidth: true
                        verticalAlignment: Text.AlignVCenter
                        text: wallpaperPageRoot.cfg_ActivePlaylistId === Common.filteredLibraryId
                            ? i18nc("@info:status filtered library active, %1=1-based item index", "Filtered Library is active · Item %1", wallpaperPageRoot.cfg_CurrentItemIndex + 1)
                            : i18nc("@info:status playlist active, %1=1-based item index", "Playlist is active · Item %1", wallpaperPageRoot.cfg_CurrentItemIndex + 1)
                    }
                    Button {
                        text: i18nc("@action:button stop active playlist", "Stop")
                        onClicked: {
                            if (wallpaperPageRoot.playlistManager)
                                wallpaperPageRoot.playlistManager.deactivate();
                        }
                    }
                }
            }

            Loader {
                id: picViewLoader
                Layout.fillWidth: true
                Layout.fillHeight: true
                
                // over wite the implicitWidth to 0
                Layout.preferredHeight: 0

                asynchronous: false
                sourceComponent: picViewCom
                visible: status == Loader.Ready

                Component.onCompleted: {
                    const refreshIndex = () => {
                        this.item.view.model = wpListModel.model; 
                        if(this.status == Loader.Ready) {
                            this.item.setCurIndex(wpListModel.model);
                        }
                    }
                    wpListModel.modelStartSync.connect(this.item.backtoBegin);
                    wpListModel.modelRefreshed.connect(refreshIndex.bind(this));
                }

                Kirigami.Heading {
                    anchors.fill: parent
                    anchors.margins: Kirigami.Units.largeSpacing
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    wrapMode: Text.WordWrap
                    visible: picViewLoader.item && picViewLoader.item.view.count === 0
                    level: 2
                    text: {
                        if(!pyext.ok) {
                            return i18nc("@info:status python helper failure, %1=log output", "Python helper run failed: %1", pyext.log);
                        }
                        if(!cfg_SteamLibraryPath)
                            return i18nc("@info:status no steam library selected", "Select your steam library through the folder selecting button above");
                        if(wpListModel.countNoFilter > 0)
                            return i18nc("@info:status filter excludes all wallpapers, %1=total count", "Found %1 wallpapers, but none of them matched filters", wpListModel.countNoFilter);
                        return i18nc("@info:status no wallpapers found in steam library", "There are no wallpapers in steam library");
                    }
                    opacity: 0.5
                }
            }
            Component {
                id: picViewCom
                WallpaperGrid {
                    id: picViewGrid
                    anchors.fill: parent

                    activeWorkshopId: cfg_WallpaperWorkShopId
                    iconSize: Kirigami.Units.iconSizes.large
                    animatedPreviewActive: cfg_AnimatedPreview
                    showFavorites: true
                    showWorkshopLink: true
                    customConf: root.customConf
                    autoCommitOnIndexResolve: !cfg_WallpaperSource
                    accessibleName: "Wallpaper Engine wallpapers"

                    onItemClicked: (item, index) => {
                        cfg_WallpaperSource = Common.packWallpaperSource(item);
                        cfg_WallpaperWorkShopId = item.workshopid;
                    }
                    onItemRightClicked: (item, index, x, y) => {
                        if (!wallpaperPageRoot.playlistManager) return;
                        addToPlaylistMenu.item = item;
                        addToPlaylistMenu.popup();
                    }
                    onSaveCustomConfRequested: root.saveCustomConf()
                }
            }

            FolderDialog {
                id: wpDialog
                title: i18nc("@title:window steam library folder picker", "Select steamlibrary folder")
                onAccepted: {
                    const path = Utils.trimCharR(wpDialog.selectedFolder.toString(), '/');
                    // The new path reaches wpListModel through workshopDirs,
                    // which rescans on its own.
                    cfg_SteamLibraryPath = path;
                }
            }

            // "Save filter as playlist" prompt — snapshots every wallpaper
            // currently in wpListModel.model into a new sequential playlist.
            Dialog {
                id: saveFilterPrompt
                title: i18nc("@title:window save filter as playlist", "Save filter as playlist")
                modal: true
                anchors.centerIn: parent
                contentItem: TextField {
                    id: saveFilterNameField
                    placeholderText: i18nc("@info:placeholder playlist name input", "Playlist name")
                }
                standardButtons: Dialog.Ok | Dialog.Cancel
                onAccepted: {
                    if (!wallpaperPageRoot.playlistManager) return;
                    if (saveFilterNameField.text.trim() === "") return;
                    const id = wallpaperPageRoot.playlistManager.createPlaylist(
                        saveFilterNameField.text.trim());
                    const m = wpListModel.model;
                    for (let i = 0; i < m.count; ++i)
                        wallpaperPageRoot.playlistManager.addItem(id, m.get(i).workshopid);
                    saveFilterNameField.text = "";
                }
            }
        }
    }

    Control {
        id: right_content
        // Plasma opens the wallpaper config dialog around gridUnit*45 wide and
        // never remembers a resize, so a third of it lands well under the
        // preview's natural 300px. Ask for a third but never go below what the
        // options and properties need to stay usable — the preview scales down
        // to whatever is left instead of the pane going away.
        readonly property int min_pane_width: Kirigami.Units.gridUnit * 11
        Layout.minimumWidth: min_pane_width
        Layout.preferredWidth: Math.max(parent.width / 3, min_pane_width)
        Layout.fillHeight: true

        readonly property int image_size: 300
        readonly property int content_margin: 16
        // What the column inside the Flickable actually gets to draw in.
        // The scrollbar width comes off unconditionally: reading its
        // `visible` here would feed the column's height back into the
        // condition that decides whether the scrollbar shows at all.
        readonly property int content_width: Math.max(
            0, width - content_margin * 2 - right_content_scrollbar.width)
        // Source-tracking pair: _wpmodel_src is the bare model reference
        // (cheap identity-tracked binding); wpmodel is the converted JS
        // object the ~10 right-pane consumers read. Separating the source
        // from the converter keeps notify de-dup honest — identical
        // currentModel references collapse to a single eval instead of
        // running wpitemFromQtObject on every dependency flicker. wpmodel
        // stays writable (not `readonly`) — the qmltest harness pins it
        // directly to drive selection-change branches.
        readonly property var _wpmodel_src: picViewLoader.item ? picViewLoader.item.currentModel : null
        property var wpmodel: _wpmodel_src
            ? Common.wpitemFromQtObject(_wpmodel_src)
            : Common.wpitem_template

        // project.json writes the type in mixed case; normalise once here so
        // the panels below all branch on the same spelling.
        readonly property string wallpaperType:
            String(wpmodel?.type ?? '').toLowerCase()

        topPadding: 0
        leftPadding: 0
        rightPadding: 0
        bottomPadding: 0

        background: Rectangle {
            color: Kirigami.Theme.backgroundColor
        }

        contentItem: Flickable {
            anchors.fill: parent

            ScrollBar.vertical: ScrollBar { id: right_content_scrollbar }

            contentWidth: width - (right_content_scrollbar.visible ? right_content_scrollbar.width : 0)
            contentHeight: flick_content.implicitHeight

            clip: true
            boundsBehavior: Flickable.OvershootBounds

            ColumnLayout {
                id: flick_content
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: right_content.content_margin
                anchors.rightMargin: anchors.leftMargin
                spacing: 8

                // Not a bare AnimatedImage: a preview.gif whose first frame
                // fails to decode crashes Qt 6.12's (see PreviewAnimatedImage).
                PreviewAnimatedImage {
                    id: animated_image
                    Layout.topMargin: right_content.content_margin
                    // Ceiling, not a fixed size: a narrow dialog shrinks the
                    // thumbnail rather than pushing the pane out of the layout.
                    Layout.preferredWidth: Math.min(right_content.image_size,
                                                    right_content.content_width)
                    Layout.preferredHeight: Layout.preferredWidth
                    Layout.alignment: Qt.AlignHCenter | Qt.AlignTop

                    source: Common.getWpModelPreviewSource(right_content.wpmodel)
                    sourceWidth: right_content.image_size
                    fillMode: Image.PreserveAspectFit
                    cache: false
                }

                Text {
                    Layout.alignment: Qt.AlignTop
                    Layout.minimumWidth: 0
                    Layout.fillWidth: true
                    Layout.minimumHeight: implicitHeight

                    text: right_content.wpmodel?.title ?? ""
                    color: Kirigami.Theme.textColor
                    font.bold: true
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                }

                // Pre-apply warning for unrenderable wallpaper types. The
                // grid badge surfaces these on the left; this surfaces them
                // again in the right pane so a keyboard-arrow-selecting user
                // gets the same hint before clicking Apply. Loader keeps the
                // Label out of the scene-graph entirely for renderable types
                // (consistent with WallpaperGrid.qml's badge Loader).
                Loader {
                    objectName: "unrenderableTypeWarning"
                    Layout.fillWidth: true
                    active: right_content.wallpaperType === "application"
                         || right_content.wallpaperType === "preset"
                    sourceComponent: Label {
                        text: right_content.wallpaperType === "application"
                            ? i18nc("@info pre-apply warning unsupported application wallpaper", "Application wallpapers ship a native Windows .exe host and cannot be rendered by this plugin. Apply will fail.")
                            : i18nc("@info pre-apply warning unsupported preset wallpaper", "Preset wallpapers reference another workshop entry; they are not standalone and cannot be rendered by this plugin. Apply will fail.")
                        color: Kirigami.Theme.negativeTextColor
                        wrapMode: Text.WordWrap
                        horizontalAlignment: Text.AlignHCenter
                        width: parent ? parent.width : implicitWidth
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                    spacing: 8

                    Control {
                        leftPadding: 8
                        topPadding: 4

                        rightPadding: leftPadding
                        bottomPadding: topPadding

                        background: Rectangle {
                            color: Kirigami.Theme.positiveBackgroundColor
                            radius: 8
                        }
                        contentItem: Text {
                            color: Kirigami.Theme.textColor
                            font.capitalization: Font.Capitalize
                            text: right_content.wpmodel?.type ?? ""
                        }
                    }

                    Control {
                        id: control_dir_size
                        leftPadding: 8
                        topPadding: 4

                        rightPadding: leftPadding
                        bottomPadding: topPadding
                        visible: false

                        background: Rectangle {
                            color: Kirigami.Theme.positiveBackgroundColor
                            radius: 8
                        }
                        contentItem: Text {
                            id: dirSizeText
                            color: Kirigami.Theme.textColor
                            font.capitalization: Font.Capitalize
                        }
                        property int _dirSizeGen: 0
                        function refreshDirSize() {
                            const gen = ++_dirSizeGen;
                            const dir = right_content.wpmodel ? right_content.wpmodel.path : "";
                            if (!dir || !dir.match(Common.regex_path_check)) {
                                control_dir_size.visible = false;
                                return;
                            }
                            pyext.get_dir_size(Common.urlNative(dir)).then(res => {
                                if (gen !== control_dir_size._dirSizeGen) return;
                                dirSizeText.text = Utils.prettyBytes(res);
                                control_dir_size.visible = true;
                            }).catch(reason => {
                                if (gen !== control_dir_size._dirSizeGen) return;
                                console.error(reason);
                            });
                        }
                        Connections {
                            target: right_content
                            function onWpmodelChanged() { control_dir_size.refreshDirSize(); }
                        }
                        Component.onCompleted: refreshDirSize()
                    }

                    Kirigami.ActionToolBar {
                        Layout.fillWidth: false
                        Layout.preferredWidth: implicitWidth
                        flat: true

                        actions: [
                            Kirigami.Action {
                                id: right_act_favor
                                
                                icon.name: right_content.wpmodel.favor 
                                    ? "bookmarks-symbolic"
                                    : "bookmark-add-symbolic"
                                tooltip: right_content.wpmodel.favor
                                    ? i18nc("@info:tooltip remove wallpaper from favorites", "Remove from favorites")
                                    : i18nc("@info:tooltip add wallpaper to favorites", "Add to favorites")
                                onTriggered: picViewLoader.item.toggleFavor(right_content.wpmodel)
                            },
                            Kirigami.Action {
                                icon.name: "emblem-symbolic-link"
                                tooltip: i18nc("@info:tooltip open workshop link in browser", "Open Workshop Link")
                                enabled: right_content.wpmodel.workshopid.match(Common.regex_workshop_online)
                                onTriggered: Qt.openUrlExternally(Common.getWorkshopUrl(right_content.wpmodel.workshopid))
                            },
                            Kirigami.Action {
                                icon.name: "folder-symbolic"
                                tooltip: i18nc("@info:tooltip open wallpaper containing folder", "Open Containing Folder")
                                // Qt.openUrlExternally silently no-ops on
                                // bare paths — needs a scheme. Most
                                // wpmodel.path values are already
                                // "file://..." from QUrl resolution, but
                                // guard the bare-path case anyway.
                                onTriggered: {
                                    const p = right_content.wpmodel.path || "";
                                    const url = p.indexOf("://") > 0 ? p
                                                : (p.startsWith("/") ? ("file://" + p) : p);
                                    Qt.openUrlExternally(url);
                                }
                            }
                        ]
                    }
                }

                ListView {
                    id: tagsListView
                    Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                    implicitWidth: contentItem.childrenRect.width
                    implicitHeight: contentItem.childrenRect.height

                    orientation: ListView.Horizontal
                    model: ListModel {}
                    function rebuildTags() {
                        const wpmodel = right_content.wpmodel;
                        const _model = tagsListView.model;
                        _model.clear();
                        // tags/playlists are ListModels (.count + .get) at runtime
                        // but can be arrays or empty/undefined in transient states.
                        // Resolve length from .count OR .length and append only real
                        // objects — `Array(model.length)` is `[undefined]` for a
                        // ListModel (no .length), which silently dropped all but the
                        // first row and appended a non-object.
                        const _appendAll = (src) => {
                            if (! src) return;
                            const n = (src.count !== undefined) ? src.count
                                    : (src.length !== undefined ? src.length : 0);
                            for (let i = 0; i < n; ++i) {
                                const v = src.get ? src.get(i) : src[i];
                                if (v && typeof v === "object") _model.append(v);
                            }
                        };
                        _appendAll(wpmodel ? wpmodel.tags : null);
                        _appendAll(wpmodel ? wpmodel.playlists : null);
                        if (wpmodel && wpmodel.contentrating !== undefined)
                            _model.append({key: wpmodel.contentrating});
                    }
                    Connections {
                        target: right_content
                        function onWpmodelChanged() { tagsListView.rebuildTags(); }
                    }
                    Component.onCompleted: rebuildTags()
                    clip: false
                    spacing: 8

                    delegate: Control {
                        leftPadding: 8
                        topPadding: 4
                        rightPadding: leftPadding
                        bottomPadding: topPadding

                        background: Rectangle {
                            color: Kirigami.Theme.activeBackgroundColor
                            radius: 8
                        }
                        contentItem: Text {
                            color: Kirigami.Theme.textColor
                            text: model.key
                        }
                    }
                }

                Component {
                    id: right_opt_combox
                    ComboBox {
                        property var def_val

                        textRole: "text"
                        onActivated: {}

                        property var res_val: currentIndex >= 0 ? Common.cbCurrentValue(this) : def_val
                        function finish() {
                            currentIndex = Common.cbIndexOfValue(this, def_val);
                        }
                    }
                }
                Component {
                    id: right_opt_switch
                    Switch {
                        property bool def_val
                        property bool res_val: checked
                        function finish() {
                            checked = def_val;
                        }
                    }
                }
                Component {
                    id: right_opt_spinbox
                    SpinBox {
                        property int def_val
                        property int res_val: value
                        function finish() {
                            value = def_val;
                        }
                    }
                }
                Component {
                    id: right_opt_dspinbox
                    DoubleSpinBox {
                        property real def_val
                        property real res_val: dValue
                        function finish() {
                            dValue = def_val;
                        }
                    }
                }
                Component {
                    id: right_opt_color
                    // Override ColorButton's per-channel-floats res_val with
                    // Qt's color string so the per-wallpaper override
                    // round-trips through the same BackgroundColor format the
                    // global setting uses (and Rectangle.color accepts).
                    ColorButton {
                        res_val: colorValue.toString()
                    }
                }

                OptionGroup {
                    id: right_opts
                    Layout.fillWidth: true

                    readonly property string workshopid: wallpaperPageRoot.activeWorkshopid

                    property var config_changes: ({})
                    // config is sourced from the page-root shared read — one
                    // pyext.read_wallpaper_config per selection across both
                    // OptionGroups (used to be two: right_opts + user_props_
                    // group each issued their own). The downstream
                    // onConfigChanged Repeater notify (line ~919) still fires
                    // because reassigning activeConfig emits a notify here.
                    property var config: wallpaperPageRoot.activeConfig

                    // Opt-in debug traces for the per-wallpaper save flow.
                    // Default OFF — release builds stay quiet (the journal
                    // used to flood with five lines per per-wallpaper option
                    // flip including JSON.stringify(config_changes) dumps).
                    // Enable by toggling this property at runtime from a dev
                    // overlay; debugLogCount is bumped on each emit so tests
                    // can verify the gate without intercepting console.log
                    // (qmltestrunner suppresses it; the binding is native).
                    property bool debugLogs: false
                    property int debugLogCount: 0
                    function _debugLog(...args) {
                        if (!debugLogs) return;
                        debugLogCount++;
                        console.log(...args);
                    }
                    // Reset, set_config, savePropChange and resetUserProps all
                    // write to disk as they happen, and Cancel does not undo
                    // them. Nothing is left to replay on Apply: replaying the
                    // reset deleted the file again and took every user
                    // property written since with it. config_changes only
                    // feeds the option panel's display, so just clear it.
                    function save_changes() {
                        _debugLog("save_changes called, config_changes:", JSON.stringify(config_changes));
                        config_changes = {};
                    }
                    function set_config(key, val) {
                        _debugLog("set_config called, key:", key, "val:", val, "workshopid:", workshopid);
                        if(!key || !workshopid) return;

                        if (!config_changes[workshopid])
                            config_changes[workshopid] = {}
                        config_changes[workshopid][key] = val;

                        this.config_changesChanged();

                        // Write to disk immediately (like savePropChange does)
                        const cfg = {};
                        cfg[key] = val;
                        pyext.write_wallpaper_config(workshopid, cfg);

                        _debugLog("set_config: cfg_PerOptChanged before:", cfg_PerOptChanged);
                        cfg_PerOptChanged++;
                        _debugLog("set_config: cfg_PerOptChanged after:", cfg_PerOptChanged);
                    }
                    function reset_config() {
                        delete config_changes[workshopid];
                        // Clear the page-root config, not our own mirror of
                        // it. Assigning `config` here drops its binding to
                        // activeConfig, and the option Repeater below only
                        // rebuilds on a configChanged notify — the panel would
                        // stay frozen on this wallpaper for the rest of the
                        // dialog session. reset_wallpaper_config deletes the
                        // whole file, so an empty object is the true mirror.
                        wallpaperPageRoot.activeConfig = {};
                        // The file we are about to delete holds the user
                        // properties too, so the sibling panel's pending edits
                        // go with it — left behind they display as saved and
                        // get written back on the next slider nudge.
                        user_props_group.propChanges = {};
                        // Write reset to disk immediately
                        pyext.reset_wallpaper_config(workshopid);
                        cfg_PerOptChanged++;
                    }
                    function in_config_changes(key) {
                        return config_changes.hasOwnProperty(workshopid) && config_changes[workshopid].hasOwnProperty(key);
                    }

                    function get_config_val(key) {
                        if (in_config_changes(key))
                            return config_changes[workshopid][key];
                        if (config.hasOwnProperty(key))
                            return config[key];
                        return null;
                    }
                    function has_change(key) {
                        return config.hasOwnProperty(key) || in_config_changes(key);
                    }

                    header.text: i18nc("@title:group per-wallpaper options panel", "Option")
                    header.text_color: Kirigami.Theme.textColor
                    header.icon: '../../images/cheveron-down.svg'
                    header.color: Kirigami.Theme.activeBackgroundColor

                    header.actor: Kirigami.ActionToolBar {
                        Layout.fillWidth: true
                        alignment: Qt.AlignRight
                        flat: true
                        actions: [
                            Kirigami.Action {
                                text: i18nc("@action:button reset per-wallpaper options", "Reset")
                                onTriggered: resetSceneOptsConfirm.open()
                            }
                        ]
                    }
                    Repeater {
                        objectName: "rightOptsRepeater"
                        property bool markModel: false;
                        // An option is only worth offering when something
                        // downstream reads it. `scene_only` entries reach the
                        // scene renderer and nothing else, so on a video or
                        // web wallpaper they would write to <id>.json, flag
                        // the row as changed, and leave the screen alone.
                        model: allOpts.filter(o => !o.scene_only
                                              || right_content.wallpaperType === 'scene')
                        readonly property var allOpts: [
                            {
                                mark_: markModel,
                                text: i18nc("@label per-wallpaper display option", "Display"),
                                config_key: 'display_mode',
                                comp: right_opt_combox,
                                props: {
                                    model: [
                                        {
                                            text: i18nc("@item:inlistbox display mode", "Keep Aspect Ratio"),
                                            value: Common.DisplayMode.Aspect
                                        },
                                        {
                                            text: i18nc("@item:inlistbox display mode", "Scale and Crop"),
                                            value: Common.DisplayMode.Crop
                                        },
                                        {
                                            text: i18nc("@item:inlistbox display mode", "Scale to Fill"),
                                            value: Common.DisplayMode.Scale
                                        },
                                    ],
                                    def_val: cfg_DisplayMode,
                                }
                            },
                            // Per-wallpaper Background Color override.  Shows
                            // through the letterbox bars in Keep-Aspect-Ratio
                            // mode now that backend/Scene.qml sizes the renderer
                            // to the wallpaper's native aspect (nativeAspectRatio).
                            {
                                mark_: markModel,
                                text: i18nc("@label per-wallpaper background color option", "Background Color"),
                                config_key: 'background_color',
                                comp: right_opt_color,
                                props: {
                                    def_val: cfg_BackgroundColor,
                                },
                            },
                            {
                                text: i18nc("@label per-wallpaper mute audio option", "Mute Audio"),
                                config_key: 'mute_audio',
                                comp: right_opt_switch,
                                props: {
                                    def_val: cfg_MuteAudio
                                },
                            },
                            {
                                text: i18nc("@label per-wallpaper volume option", "Volume"),
                                config_key: 'volume',
                                comp: right_opt_spinbox,
                                props: {
                                    def_val: cfg_Volume,
                                    from: 1,
                                    to: 100,
                                    stepSize: 1,
                                },
                            },
                            {
                                text: i18nc("@label per-wallpaper speed option", "Speed"),
                                config_key: 'speed',
                                comp: right_opt_dspinbox,
                                props: {
                                    def_val: cfg_Speed,
                                    dFrom: 0.1,
                                    dTo: 16,
                                    dStepSize: 0.1,
                                },
                            },
                            // ON → "ultra" (HDR mip-chain bloom), OFF → scene
                            // default. Experimental: Ultra can look too dark on
                            // some scenes (audit open); opt-in per wallpaper.
                            {
                                scene_only: true,
                                text: i18nc("@label per-wallpaper postprocessing option", "Postprocessing (Ultra, experimental)"),
                                config_key: 'postprocessing',
                                comp: right_opt_switch,
                                props: {
                                    def_val: false,
                                },
                            },

                        ]
                        OptionItem {
                            text: modelData.text
                            text_color: Kirigami.Theme.textColor

                            property bool is_changed: right_opts.config &&
                                right_opts.config_changes &&
                                right_opts.has_change(modelData.config_key)

                            icon: is_changed ? Qt.resolvedUrl('../../images/edit-pencil.svg') : ''
                            actor: Loader {
                                sourceComponent: modelData.comp
                                onLoaded: {
                                    Object.entries(modelData.props).forEach(([key, value]) => {
                                        this.item[key] = value;
                                    });
                                    const changed_val = right_opts.get_config_val(modelData.config_key);
                                    if(changed_val !== null) {
                                        this.item['def_val'] = changed_val;
                                    }

                                    this.item.finish();
                                    this.item.onRes_valChanged.connect(() => {
                                        right_opts.set_config(modelData.config_key, this.item.res_val);
                                    });
                                }
                            }
                        }
                        Component.onCompleted: {
                            right_opts.onConfigChanged.connect(() => {
                                markModel = !markModel;
                            });
                        }
                    }
                }
                // User Properties from project.json
                Component {
                    id: user_prop_color
                    ColorButton { }
                }
                // String-valued user property — wallpapers read it as
                // properties.<key>.value with type "textinput".
                Component {
                    id: user_prop_textinput
                    TextField {
                        property string def_val: ""
                        property string res_val: text
                        function finish() { text = def_val; }
                        // Keep the picker compact — most labels are wide
                        // enough that we don't need a sprawling field.
                        Layout.preferredWidth: 220
                    }
                }
                // File picker — wallpapers receive the absolute path string
                // (matching WE Windows behaviour, including the leading
                // "file:///" prefix the wallpaper itself prepends if it
                // wants a URL).  `fileType` (set by onLoaded) drives the
                // FileDialog name-filters; unknown/missing falls back to
                // all-files so users are never blocked.  The video list is
                // FileHelper's, the same one the Videos-tab scan uses.
                Component {
                    id: user_prop_file
                    Row {
                        spacing: 4
                        property string def_val: ""
                        property string fileType: ""
                        property string res_val: pathField.text
                        function finish() {
                            pathField.text = def_val;
                            fileDlg.nameFilters = Utils.fileTypeNameFilters(fileType, pyext.video_extensions());
                        }
                        TextField {
                            id: pathField
                            width: 220
                            placeholderText: i18nc("@info:placeholder no file picked yet", "(no file selected)")
                        }
                        Button {
                            text: i18nc("@action:button browse for file", "Browse…")
                            onClicked: fileDlg.open()
                        }
                        FileDialog {
                            id: fileDlg
                            onAccepted: {
                                pathField.text = Common.urlNative(fileDlg.selectedFile.toString());
                            }
                        }
                    }
                }
                // Directory picker — same shape as user_prop_file but with
                // a FolderDialog so wallpapers can use it for slideshow
                // roots, etc.
                Component {
                    id: user_prop_directory
                    Row {
                        spacing: 4
                        property string def_val: ""
                        property string res_val: pathField.text
                        function finish() { pathField.text = def_val; }
                        TextField {
                            id: pathField
                            width: 220
                            placeholderText: i18nc("@info:placeholder no folder picked yet", "(no folder selected)")
                        }
                        Button {
                            text: i18nc("@action:button browse for folder", "Browse…")
                            onClicked: dirDlg.open()
                        }
                        FolderDialog {
                            id: dirDlg
                            onAccepted: {
                                pathField.text = Utils.trimCharR(
                                    Common.urlNative(dirDlg.selectedFolder.toString()), '/');
                            }
                        }
                    }
                }

                OptionGroup {
                    id: user_props_group
                    Layout.fillWidth: true

                    readonly property string workshopid: wallpaperPageRoot.activeWorkshopid
                    onWorkshopidChanged: {
                        // Load saved config FIRST so it's available when Repeater creates delegates
                        propChanges = {};
                        if (workshopid) {
                            // propConfig is sourced from wallpaperPageRoot.
                            // activeConfig (one read per selection, shared
                            // with right_opts); we only need to fetch the
                            // user-props-specific active bindings here.
                            pyext.read_active_bindings(workshopid).then(res => {
                                activeBindings = Array.isArray(res) ? res : [];
                            });
                        } else {
                            activeBindings = [];
                        }
                        // Clear last — this triggers _loadProps → userProperties → Repeater rebuild
                        userProperties = [];
                    }

                    // Whether the backend that will render this wallpaper
                    // reads project.json properties at all. The scene
                    // renderer binds them to shader uniforms and hands them
                    // to its scripts, and the web view pushes them into the
                    // page; video playback has nowhere to put them — neither
                    // mpv nor the QtMultimedia fallback looks at them. Almost
                    // every video wallpaper in the Workshop declares a
                    // schemecolor, so without this the panel hands out a
                    // colour picker that saves to <id>.json, marks the row
                    // changed, and never reaches the screen. Types we don't
                    // recognise keep their controls: guessing them inert
                    // would hide working ones.
                    readonly property bool backendReadsProps:
                        right_content.wallpaperType !== 'video'

                    // The types the editor switch below can build a control
                    // for. Everything else in project.json — decorative text,
                    // group headers, scene textures, key bindings — has no
                    // editor here, and a row without a control is just a label
                    // the user can't do anything with, so it never gets built.
                    readonly property var editableTypes: ['bool', 'slider', 'color',
                                                          'combo', 'textinput',
                                                          'file', 'directory']

                    property var userProperties: []
                    property var propConfig: wallpaperPageRoot.activeConfig
                    property var propChanges: ({})
                    property var activeBindings: []
                    // key -> that property's project.json default `value`,
                    // for resolving `condition` references to properties
                    // that may not be in userProperties themselves (see
                    // _loadProps). Keyed on the full, unfiltered property set.
                    property var propDefaults: ({})

                    // Stored on a non-notifying JS object so _loadProps can bump
                    // the generation without reading and writing a reactive
                    // property inside its own binding (which causes a loop).
                    property var _loadPropsState: ({ gen: 0 })
                    property bool _loadProps: {
                        const state = user_props_group._loadPropsState;
                        const gen = ++state.gen;
                        // Force re-evaluation when workshopid changes
                        const wid = workshopid;
                        const wpPath = right_content.wpmodel.path;
                        const projectPath = Common.getWpModelProjectPath(right_content.wpmodel);
                        if (wid && wpPath && wpPath.match(Common.regex_path_check)) {
                            pyext.readfile(Common.urlNative(projectPath)).then(value => {
                                if (gen !== state.gen) return;
                                const project = Utils.parseJson(value);
                                if (project && project.general && project.general.properties) {
                                    const props = project.general.properties;
                                    const arr = [];
                                    // Pulled into Utils.formatPropertyLabel so the
                                    // transform is unit-testable. Behavior unchanged.
                                    const formatLabel = Utils.formatPropertyLabel;
                                    for (const key in props) {
                                        const prop = props[key];
                                        if (!prop) continue;
                                        // project.json spells type names in
                                        // mixed case ("Text" and "text" both
                                        // occur in the wild), so normalise here
                                        // and let everything downstream compare
                                        // against the lowercase form.
                                        const type = String(prop.type || '').toLowerCase();
                                        if (user_props_group.editableTypes.indexOf(type) < 0)
                                            continue;
                                        arr.push({
                                            key: key,
                                            text: formatLabel(prop.text, key),
                                            type: type,
                                            value: prop.value,
                                            min: prop.min,
                                            max: prop.max,
                                            // Slider geometry: `fraction` and
                                            // `step` are how a wallpaper says
                                            // its range is continuous.
                                            step: prop.step,
                                            precision: prop.precision,
                                            fraction: prop.fraction,
                                            options: prop.options,
                                            fileType: prop.fileType,  // for file picker name filters
                                            // Raw project.json expression, e.g.
                                            // "mediavisualizer.value == true" —
                                            // evaluated per-row by evaluateRowVisible.
                                            condition: prop.condition
                                        });
                                    }
                                    userProperties = arr;
                                    // A condition can reference ANY property key,
                                    // not just the ones editableTypes let through
                                    // as their own row (e.g. a decorative label
                                    // property gating an editable one) — so this
                                    // default-value lookup is built from the full,
                                    // unfiltered property set.
                                    const defaults = {};
                                    for (const key in props) {
                                        if (props[key]) defaults[key] = props[key].value;
                                    }
                                    propDefaults = defaults;
                                } else {
                                    userProperties = [];
                                    propDefaults = {};
                                }
                            }).catch(reason => {
                                if (gen !== state.gen) return;
                                console.error(`read project.json error: ${reason}`);
                                userProperties = [];
                                propDefaults = {};
                            });
                        } else {
                            userProperties = [];
                            propDefaults = {};
                        }
                        return true;
                    }

                    function savePropChange(key, val) {
                        if (!workshopid) return;

                        // Create new object to trigger QML binding update
                        const newChanges = Object.assign({}, propChanges);
                        newChanges[key] = val;
                        propChanges = newChanges;

                        // Build config to save: merge with existing under 'user_props' key
                        const userPropsConfig = {};
                        userPropsConfig['user_props'] = Object.assign({}, propConfig['user_props'] || {}, propChanges);
                        pyext.write_wallpaper_config(workshopid, userPropsConfig);

                        // Signal main.qml to reload config
                        cfg_PerOptChanged++;
                    }

                    // Slider geometry, answered once. The Loader needs it
                    // twice — to pick the control, then to wire its bounds —
                    // and two copies of the same expression is exactly how the
                    // two answers end up disagreeing.
                    //
                    // Wallpaper Engine marks continuous sliders with
                    // `fraction`; when a wallpaper doesn't say, the numbers
                    // decide. Deciding purely on whether min/max/value happen
                    // to be written whole turns a 0..1 opacity into a
                    // two-position spin box.
                    function sliderShape(prop) {
                        const asNumber = (v, fallback) => {
                            const n = Number(v);
                            return Number.isFinite(n) ? n : fallback;
                        };
                        const bounds = [asNumber(prop.min, 0), asNumber(prop.max, 100)];
                        const from = Math.min(bounds[0], bounds[1]);
                        const to   = Math.max(bounds[0], bounds[1]);
                        const value = asNumber(prop.value, from);
                        const declaredStep = asNumber(prop.step, 0);
                        const step = declaredStep > 0
                            ? declaredStep
                            : (to > from ? (to - from) / 100 : 1);

                        const whole = x => x % 1 === 0;
                        const wholeUnits = { continuous: false, from: Math.floor(from),
                                             to: Math.ceil(to), step: 1, decimals: 0 };
                        // Either the wallpaper flags the range continuous, or
                        // the numbers it wrote can't be walked in whole units.
                        // A range-derived step is not evidence of anything —
                        // span/100 comes out fractional for most whole ranges.
                        if (prop.fraction !== true && whole(from) && whole(to)
                            && whole(value) && (declaredStep <= 0 || whole(declaredStep)))
                            return wholeUnits;

                        // DoubleSpinBox scales its bounds by 10^decimals into
                        // SpinBox's int properties, so a range in the tens of
                        // millions has to give decimals up rather than wrap.
                        let decimals = asNumber(prop.precision, -1);
                        if (!whole(decimals) || decimals < 1 || decimals > 6)
                            decimals = Math.min(6, Math.max(1, Math.ceil(-Math.log10(step))));
                        const reach = Math.max(Math.abs(from), Math.abs(to), 1);
                        while (decimals > 0 && reach * Math.pow(10, decimals) > 2147483647)
                            decimals--;
                        if (decimals === 0)
                            return wholeUnits;

                        // A step smaller than the displayed resolution rounds
                        // to a stepSize of zero, which freezes the control.
                        return { continuous: true, from: from, to: to,
                                 step: Math.max(step, Math.pow(10, -decimals)),
                                 decimals: decimals };
                    }

                    function getPropValue(key, defaultVal) {
                        if (propChanges.hasOwnProperty(key)) return propChanges[key];
                        if (propConfig['user_props'] && propConfig['user_props'].hasOwnProperty(key))
                            return propConfig['user_props'][key];
                        return defaultVal;
                    }

                    // Live value of a property `condition` refers to by name
                    // (project.json's own key, not necessarily this row's
                    // key) — an unsaved in-session edit, then the saved
                    // config, then the wallpaper's own declared default.
                    function resolvePropertyValue(key) {
                        const defaultVal = propDefaults.hasOwnProperty(key) ? propDefaults[key] : undefined;
                        return getPropValue(key, defaultVal);
                    }

                    // Reads propChanges/propConfig (through resolvePropertyValue),
                    // so a `visible:` binding built on this re-evaluates whenever
                    // the controlling property's live value changes — no extra
                    // Connections wiring needed.
                    function evaluateRowVisible(prop) {
                        return !prop || Utils.evaluateCondition(prop.condition, resolvePropertyValue);
                    }

                    function resetUserProps() {
                        propChanges = {};
                        const resetConfig = { 'user_props': {} };
                        pyext.write_wallpaper_config(workshopid, resetConfig);
                        // Mirror the write into the page-root config rather
                        // than assigning propConfig, which would drop its
                        // binding to activeConfig: the next wallpaper's saved
                        // properties would never arrive, and savePropChange
                        // would then merge against the stale object and write
                        // back a user_props holding only the key just edited,
                        // erasing that wallpaper's other saved properties.
                        // The disk write is a top-level merge, so the
                        // wallpaper's non-user_props keys stay put here too.
                        wallpaperPageRoot.activeConfig = Object.assign(
                            {}, wallpaperPageRoot.activeConfig, resetConfig);

                        // Signal main.qml to reload config
                        cfg_PerOptChanged++;
                    }

                    header.text: i18nc("@title:group per-wallpaper user properties panel", "User Properties")
                    header.text_color: Kirigami.Theme.textColor
                    header.icon: '../../images/cheveron-down.svg'
                    header.color: Kirigami.Theme.activeBackgroundColor

                    header.actor: Kirigami.ActionToolBar {
                        Layout.fillWidth: true
                        alignment: Qt.AlignRight
                        flat: true
                        actions: [
                            Kirigami.Action {
                                text: i18nc("@action:button reset user properties", "Reset")
                                onTriggered: resetUserPropsConfirm.open()
                            }
                        ]
                    }

                    // Without this the panel collapses to nothing on a
                    // wallpaper that ships no adjustable properties, which
                    // reads as "this plugin doesn't have that feature".
                    Label {
                        objectName: "userPropsEmptyPlaceholder"
                        Layout.fillWidth: true
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16
                        Layout.topMargin: 4
                        Layout.bottomMargin: 4
                        visible: user_props_repeater.count === 0
                        wrapMode: Text.WordWrap
                        color: Kirigami.Theme.disabledTextColor
                        // Two different silences: the wallpaper ships nothing
                        // to tune, or it ships something its player can't use.
                        // Saying "no properties" in the second case is the
                        // same lie as the control was.
                        text: (!user_props_group.backendReadsProps
                               && user_props_group.userProperties.length > 0)
                            ? i18nc("@info placeholder when the wallpaper's player ignores its declared properties",
                                    "Video playback ignores this wallpaper's properties, so they aren't offered here. "
                                    + "Scaling, speed and volume are in the Option panel above.")
                            : i18nc("@info placeholder when a wallpaper exposes no adjustable properties",
                                    "This wallpaper doesn't expose any adjustable properties.")
                    }

                    Repeater {
                        id: user_props_repeater
                        objectName: "userPropsRepeater"
                        model: user_props_group.backendReadsProps
                               ? user_props_group.userProperties : []

                        OptionItem {
                            text: modelData.text
                            text_color: Kirigami.Theme.textColor

                            // project.json's own "condition" gate, e.g. six
                            // Now Playing sub-options that only make sense
                            // once "Media Visualizer" is switched on. Reads
                            // propChanges/propConfig through evaluateRowVisible,
                            // so flipping the controlling switch re-evaluates
                            // this immediately.
                            visible: user_props_group.evaluateRowVisible(modelData)

                            // Gray out properties not bound to any shader
                            property bool isBound: {
                                const ab = user_props_group.activeBindings;
                                return !Array.isArray(ab) || ab.length === 0
                                    || ab.indexOf(modelData.key) >= 0;
                            }
                            enabled: isBound
                            opacity: isBound ? 1.0 : 0.4

                            property bool is_changed: user_props_group.propChanges.hasOwnProperty(modelData.key)
                            icon: is_changed ? Qt.resolvedUrl('../../images/edit-pencil.svg') : ''

                            actor: Loader {
                                sourceComponent: {
                                    // Normalised at the parse, but the switch
                                    // does it too so a model built any other
                                    // way still lands on a real control.
                                    switch(String(modelData.type || '').toLowerCase()) {
                                        case 'bool':
                                            return right_opt_switch;
                                        case 'slider':
                                            return user_props_group.sliderShape(modelData).continuous
                                                ? right_opt_dspinbox : right_opt_spinbox;
                                        case 'color':
                                            return user_prop_color;
                                        case 'combo':
                                            return right_opt_combox;
                                        case 'textinput':
                                            return user_prop_textinput;
                                        case 'file':
                                            return user_prop_file;
                                        case 'directory':
                                            return user_prop_directory;
                                        default:
                                            return null;
                                    }
                                }

                                onLoaded: {
                                    const savedVal = user_props_group.getPropValue(modelData.key, null);
                                    const defVal = savedVal !== null ? savedVal : modelData.value;

                                    switch(String(modelData.type || '').toLowerCase()) {
                                        case 'bool':
                                            this.item.def_val = Boolean(defVal);
                                            break;
                                        case 'slider': {
                                            const shape = user_props_group.sliderShape(modelData);
                                            const saved = Number(defVal);
                                            const start = Number.isFinite(saved) ? saved : shape.from;
                                            const inRange = Math.min(shape.to,
                                                                     Math.max(shape.from, start));
                                            if (shape.continuous) {
                                                // decimals drives the int scale
                                                // the other three are expressed
                                                // in, so it goes first.
                                                this.item.decimals  = shape.decimals;
                                                this.item.dFrom     = shape.from;
                                                this.item.dTo       = shape.to;
                                                this.item.dStepSize = shape.step;
                                                this.item.def_val   = inRange;
                                            } else {
                                                this.item.from     = shape.from;
                                                this.item.to       = shape.to;
                                                this.item.stepSize = shape.step;
                                                this.item.def_val  = Math.round(inRange);
                                            }
                                            break;
                                        }
                                        case 'color':
                                            // Color can be string "0.1 0.2 0.3" or object {r,g,b}
                                            let colorVal = "#ffffff";
                                            if (typeof defVal === 'string' && defVal.includes(' ')) {
                                                const parts = defVal.split(' ').map(Number);
                                                if (parts.length >= 3) {
                                                    colorVal = Qt.rgba(parts[0], parts[1], parts[2], 1.0);
                                                }
                                            } else if (defVal && typeof defVal === 'string') {
                                                colorVal = defVal;
                                            }
                                            this.item.def_val = colorVal;
                                            this.item.colorValue = colorVal;
                                            break;
                                        case 'combo':
                                            // Build model from options
                                            if (modelData.options) {
                                                const comboModel = [];
                                                for (const opt of modelData.options) {
                                                    // opt.label is normally a
                                                    // string, but treat any
                                                    // other truthy type (WE
                                                    // JSON is inconsistent) as
                                                    // "no label" rather than
                                                    // pass a non-string into
                                                    // formatPropertyLabel.
                                                    const rawLabel = (typeof opt.label === 'string') ? opt.label : '';
                                                    comboModel.push({
                                                        text: Utils.formatPropertyLabel(rawLabel, String(opt.value)),
                                                        value: opt.value
                                                    });
                                                }
                                                this.item.model = comboModel;
                                                this.item.def_val = defVal || 0;
                                            }
                                            break;
                                        case 'textinput':
                                        case 'directory':
                                            this.item.def_val = (typeof defVal === 'string') ? defVal : "";
                                            break;
                                        case 'file':
                                            this.item.def_val = (typeof defVal === 'string') ? defVal : "";
                                            // WE properties carry .fileType (video/image/sound);
                                            // missing → empty → all-files filter
                                            this.item.fileType = modelData.fileType || "";
                                            break;
                                    }

                                    this.item.finish();
                                    this.item.onRes_valChanged.connect(() => {
                                        user_props_group.savePropChange(modelData.key, this.item.res_val);
                                    });
                                }
                            }
                        }
                    }
                }

                PlasmaComponents.TextArea {
                    id: descriptionTextArea
                    Layout.alignment: Qt.AlignTop
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: implicitHeight

                    visible: false
                    text: ''
                    color: Kirigami.Theme.textColor

                    property int _descGen: 0
                    function loadDescription() {
                        const gen = ++_descGen;
                        const path = Common.getWpModelProjectPath(right_content.wpmodel);
                        if (path) {
                            pyext.readfile(Common.urlNative(path)).then(value => {
                                if (gen !== descriptionTextArea._descGen) return;
                                const project = Utils.parseJson(value);
                                const desc = project && project.description ? project.description : '';
                                descriptionTextArea.visible = Boolean(desc);
                                if (descriptionTextArea.visible) {
                                    descriptionTextArea.text = BBCode.parser.parse(desc);
                                }
                            }).catch(reason => {
                                if (gen !== descriptionTextArea._descGen) return;
                                console.error(`read '${path}' error\n`, reason);
                            });
                        } else {
                            descriptionTextArea.visible = false;
                        }
                    }

                    Connections {
                        target: right_content
                        function onWpmodelChanged() {
                            descriptionTextArea.loadDescription();
                        }
                    }
                    Component.onCompleted: loadDescription()

                    font.bold: false
 
                    wrapMode: Text.Wrap
                    textFormat: Text.RichText
                    horizontalAlignment: Text.AlignLeft
                    readOnly: true

                    onLinkActivated: Qt.openUrlExternally(link)
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: parent.hoveredLink ? Qt.PointingHandCursor : Qt.ArrowCursor
                        acceptedButtons: Qt.NoButton
                    }
                }
            }
        }
    }
}
