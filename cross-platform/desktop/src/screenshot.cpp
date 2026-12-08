#include "screenshot.h"
#include "controller.h"
#include "platform.h"

#include <QDir>
#include <QEventLoop>
#include <QImage>
#include <QPainter>
#include <QQuickWindow>
#include <QTimer>

using namespace Qt::StringLiterals;

namespace {
void settle(QQuickWindow *window)
{
    // Wait for a frame after the last change; the timeout covers a window that never renders.
    QEventLoop loop;
    QTimer timeout;
    timeout.setSingleShot(true);
    QObject::connect(&timeout, &QTimer::timeout, &loop, &QEventLoop::quit);
    QObject::connect(window, &QQuickWindow::frameSwapped, &loop, &QEventLoop::quit, Qt::SingleShotConnection);
    timeout.start(2000);
    loop.exec();
}
} // namespace

QImage grabOnBackdrop(QQuickWindow *window)
{
    window->show();
    settle(window);
    const QImage shot = window->grabWindow();
    QImage out(shot.size(), QImage::Format_ARGB32_Premultiplied);
    out.setDevicePixelRatio(shot.devicePixelRatio());
    out.fill(QColor(0x8E, 0x8E, 0x93));
    QPainter p(&out);
    p.drawImage(0, 0, shot);
    return out;
}

QStringList renderScreenshots(Controller &controller, Platform &platform, const QString &dir)
{
    QDir().mkpath(dir);
    QStringList written;
    const auto save = [&](QQuickWindow *window, const QString &name) {
        const QString path = QDir(dir).absoluteFilePath(name);
        if (!grabOnBackdrop(window).save(path))
            qFatal("cannot write %s", qPrintable(path));
        written << path;
    };

    controller.preview(true, 42, 0, false);
    save(controller.pillWindow(), u"pill-recording.png"_s);
    controller.preview(true, 12 * 60 + 34, 3, true);
    save(controller.pillWindow(), u"pill-flagged.png"_s);
    controller.preview(false, 0, 0, false);

    for (const bool recording : {false, true}) {
        for (const bool dark : {false, true}) {
            platform.forceDark(dark);
            controller.preview(recording, recording ? 754 : 0, 0, false);
            if (recording)
                controller.pillWindow()->hide();
            save(controller.panelWindow(),
                 u"panel-%1-%2.png"_s.arg(recording ? u"recording"_s : u"idle"_s, dark ? u"dark"_s : u"light"_s));
            controller.panelWindow()->hide();
        }
    }
    controller.preview(false, 0, 0, false);
    return written;
}
