import QtQuick
import QtQuick.Window

// Fullscreen 4-quadrant color switcher for RDP visual & dynamic-resize testing.
// Alternates between two high-contrast 4-color palettes every 1.5s and
// automatically fills the virtual output whenever KWin resizes it via RDPEDISP.
Window {
    id: root
    visible: true
    visibility: Window.FullScreen
    flags: Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
    color: "#000000"

    property int phase: 0

    Timer {
        interval: 1500
        running: true
        repeat: true
        onTriggered: root.phase = (root.phase + 1) % 2
    }

    // Palette A (phase 0): Red, Green, Blue, Yellow
    // Palette B (phase 1): Cyan, Magenta, Orange, White
    Rectangle {
        x: 0
        y: 0
        width: Math.ceil(root.width / 2)
        height: Math.ceil(root.height / 2)
        color: root.phase === 0 ? "#E62020" : "#20D8E6"
    }

    Rectangle {
        x: Math.floor(root.width / 2)
        y: 0
        width: Math.ceil(root.width / 2)
        height: Math.ceil(root.height / 2)
        color: root.phase === 0 ? "#20C820" : "#DC20DC"
    }

    Rectangle {
        x: 0
        y: Math.floor(root.height / 2)
        width: Math.ceil(root.width / 2)
        height: Math.ceil(root.height / 2)
        color: root.phase === 0 ? "#2040E6" : "#EB8820"
    }

    Rectangle {
        x: Math.floor(root.width / 2)
        y: Math.floor(root.height / 2)
        width: Math.ceil(root.width / 2)
        height: Math.ceil(root.height / 2)
        color: root.phase === 0 ? "#E6D820" : "#ECECEC"
    }
}
