#include "screenshot.h"
#include "androidrecorder.h"
#include "controller.h"
#include "platform.h"

#include <QColor>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QQuickWindow>
#include <QTemporaryDir>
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

QQuickWindow *findWindowByTitle(Controller &controller, const QString &title)
{
    for (QQuickWindow *w : controller.findChildren<QQuickWindow *>()) {
        if (w->title() == title)
            return w;
    }
    return nullptr;
}

void writeSampleShot(const QString &path, const QColor &bg, const QString &label)
{
    QImage img(320, 200, QImage::Format_ARGB32_Premultiplied);
    img.fill(bg);
    QPainter p(&img);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(Qt::NoPen);
    p.setBrush(QColor(255, 255, 255, 36));
    p.drawRoundedRect(20, 20, 280, 160, 12, 12);
    p.setPen(Qt::white);
    p.drawText(QRect(20, 20, 280, 160), Qt::AlignCenter, label);
    img.save(path);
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

QStringList renderAllScreenshots(Controller &controller, Platform &platform, const QString &dir)
{
    QStringList written = renderScreenshots(controller, platform, dir);
    const auto save = [&](QQuickWindow *window, const QString &name) {
        if (!window)
            qFatal("missing window for %s", qPrintable(name));
        const QString path = QDir(dir).absoluteFilePath(name);
        if (!grabOnBackdrop(window).save(path))
            qFatal("cannot write %s", qPrintable(path));
        written << path;
    };

    platform.forceDark(true);

    // 1–2. 4-step segmented processing pill.
    controller.previewProcessing(2, 4, u"Scanning recording"_s, u"Looking for screen changes\u2026"_s);
    save(controller.pillWindow(), u"pill-processing-step2.png"_s);
    controller.previewProcessing(3, 4, u"Capturing screenshots"_s, u"Note 1 of 2"_s);
    save(controller.pillWindow(), u"pill-processing-step3.png"_s);
    controller.pillWindow()->hide();
    controller.preview(false, 0, 0, false);

    // 3. Multi-device panel (Wi-Fi + USB + unauthorized).
    const AndroidDevice pixelWifi{u"adb-p7._adb-tls-connect._tcp"_s, u"Pixel 7"_s, u"device"_s,
                                  AndroidTransport::Wifi, u"6"_s};
    const AndroidDevice pixelUsb{u"R5CT123"_s, u"Pixel 8"_s, u"device"_s,
                                 AndroidTransport::Usb, u"1"_s};
    const AndroidDevice unauth{u"ABC999"_s, u"Galaxy S24"_s, u"unauthorized"_s,
                               AndroidTransport::Usb, u"2"_s};
    controller.previewSources({pixelWifi, pixelUsb, unauth});
    controller.selectSource(u"phone:adb-p7._adb-tls-connect._tcp"_s);
    save(controller.panelWindow(), u"panel-multi-device-dark.png"_s);
    controller.panelWindow()->hide();

    // 4. Missing-phone banner inside panel (never silently falls back to desktop).
    controller.previewSources({});
    save(controller.panelWindow(), u"panel-missing-phone-dark.png"_s);
    controller.panelWindow()->hide();
    controller.switchToScreen();

    // 5. Setup window.
    controller.showSetup();
    if (QQuickWindow *setup = findWindowByTitle(controller, u"Welcome to ReelBrief"_s)) {
        save(setup, u"setup-dark.png"_s);
        setup->hide();
    }

    // 6. Settings window.
    controller.showSettings();
    if (QQuickWindow *settings = findWindowByTitle(controller, u"ReelBrief Settings"_s)) {
        save(settings, u"settings-dark.png"_s);
        settings->hide();
    }

    // 7. Android connect dialog.
    controller.showConnectAndroid();
    if (QQuickWindow *connectWin = findWindowByTitle(controller, u"Connect Android phone"_s)) {
        save(connectWin, u"android-connect-dark.png"_s);
        connectWin->hide();
    }

    // 8. Check Your Notes multi-shot review viewer.
    QTemporaryDir sessionDir;
    if (sessionDir.isValid()) {
        writeSampleShot(sessionDir.filePath(u"shot1.png"_s), QColor(0x28, 0x45, 0x7A), u"FLAGGED 00:08"_s);
        writeSampleShot(sessionDir.filePath(u"shot2.png"_s), QColor(0x2B, 0x62, 0x56), u"AFTER 00:10"_s);
        writeSampleShot(sessionDir.filePath(u"shot3.png"_s), QColor(0x5E, 0x3A, 0x6B), u"SCREEN 00:14"_s);
        QJsonArray shots;
        shots.append(QJsonObject{{u"imagePath"_s, u"shot1.png"_s}, {u"timeSec"_s, 8.0}, {u"reason"_s, u"flag"_s}, {u"kind"_s, u"flag"_s}});
        shots.append(QJsonObject{{u"imagePath"_s, u"shot2.png"_s}, {u"timeSec"_s, 10.0}, {u"reason"_s, u"change"_s}, {u"kind"_s, u"change"_s}});
        shots.append(QJsonObject{{u"imagePath"_s, u"shot3.png"_s}, {u"timeSec"_s, 14.0}, {u"reason"_s, u"context"_s}, {u"kind"_s, u"context"_s}});
        QJsonObject note{
            {u"index"_s, 1},
            {u"startSec"_s, 8.0},
            {u"text"_s, u"The save button freezes right after switching tabs."_s},
            {u"isFlagged"_s, true},
            {u"kind"_s, u"bug"_s},
            {u"kindSource"_s, u"model"_s},
            {u"shots"_s, shots},
        };
        QJsonObject session{
            {u"sessionId"_s, u"snapshot-demo"_s},
            {u"durationSec"_s, 42.0},
            {u"notes"_s, QJsonArray{note}},
        };
        QFile f(sessionDir.filePath(u"session.json"_s));
        if (f.open(QIODevice::WriteOnly)) {
            f.write(QJsonDocument(session).toJson(QJsonDocument::Compact));
            f.close();
        }
        controller.showReview(sessionDir.path());
        if (QQuickWindow *review = findWindowByTitle(controller, u"ReelBrief \u2014 Check Your Notes"_s)) {
            save(review, u"review-multishot-dark.png"_s);
            review->hide();
        }
    }

    controller.preview(false, 0, 0, false);
    return written;
}
