import QtQuick

// Test-only backend component with an unset required property so
// Qt.createComponent() reaches Component.Ready while createObject() returns
// null at instantiation time.
Item {
    required property string requiredForTest
}
