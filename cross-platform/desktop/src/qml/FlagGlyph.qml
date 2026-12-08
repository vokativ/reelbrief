import QtQuick
import QtQuick.Shapes
import ReelBrief

// The flag symbol, drawn so it does not depend on any icon font.
Item {
    id: glyph

    property color color: Theme.flag
    property real size: 11

    width: size
    height: size
    Accessible.ignored: true

    Shape {
        transformOrigin: Item.TopLeft
        scale: glyph.size / 11
        antialiasing: true
        ShapePath {
            fillColor: glyph.color
            strokeColor: "transparent"
            PathSvg { path: "M1 0 L2.5 0 L2.5 11 L1 11 Z M2.5 0.8 L10.2 0.8 L7.7 3.9 L10.2 7 L2.5 7 Z" }
        }
    }
}
