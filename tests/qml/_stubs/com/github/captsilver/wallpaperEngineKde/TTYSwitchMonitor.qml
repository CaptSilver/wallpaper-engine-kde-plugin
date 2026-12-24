// Test stub — see tests/qml/_stubs/README.md for contract.
// Real source: src/TTYSwitchMonitor.hpp + src/TTYSwitchMonitor.cpp
// Last contract review: 2026-05-27

import QtQuick
QtObject {
    // Mirrors Q_PROPERTY(bool sleeping READ isSleeping NOTIFY ttySwitch).
    property bool sleeping: false
    // main.qml connects via onTtySwitch: function(sleep) { ... }.
    signal ttySwitch(bool sleep)
    onTtySwitch: function(sleep) { sleeping = sleep; }
}
