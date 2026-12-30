// Test stub — see tests/qml/_stubs/README.md for contract.
// Real source: src/GameModeVrMonitor.hpp + src/GameModeVrMonitor.cpp
// Last contract review: 2026-12-30

import QtQuick
QtObject {
    property bool gameModeActive: false
    property bool vrActive: false
    property bool active: gameModeActive || vrActive
    property bool enabled: false
}
