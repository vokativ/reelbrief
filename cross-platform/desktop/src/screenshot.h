#pragma once
#include <QImage>
#include <QString>
#include <QStringList>

class Controller;
class Platform;
class QQuickWindow;

// Shows `window`, waits until it has been rendered once and returns it as an image on a flat
// backdrop (the windows are transparent; the backdrop is what makes a PNG readable).
QImage grabOnBackdrop(QQuickWindow *window);

// Renders the pill (recording 00:42 with no flags; 12:34 with 3 flags and the key caps lit) and the
// panel (idle/recording, light/dark) into `dir` as pill-*.png and panel-*.png. Needs the offscreen
// platform + software scene graph for byte-identical output. Returns the written paths.
QStringList renderScreenshots(Controller &controller, Platform &platform, const QString &dir);
