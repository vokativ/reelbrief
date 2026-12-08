// `reelbrief-desktop --screenshot DIR`: writes the pill and panel PNGs, exits 0, and renders the
// same bytes every time (the point of embedded fonts + offscreen software rendering).
#include "process_helpers.h"

#include <QDir>
#include <QImage>
#include <QTemporaryDir>

using namespace Qt::StringLiterals;

namespace {
const QStringList kFiles = {u"pill-recording.png"_s, u"pill-flagged.png"_s, u"panel-idle-light.png"_s,
                            u"panel-idle-dark.png"_s, u"panel-recording-light.png"_s, u"panel-recording-dark.png"_s};

int countColor(const QImage &image, QRgb color)
{
    int n = 0;
    for (int y = 0; y < image.height(); ++y)
        for (int x = 0; x < image.width(); ++x)
            n += image.pixel(x, y) == color;
    return n;
}
} // namespace

class ScreenshotTests : public QObject {
    Q_OBJECT

private slots:
    void writesEveryImageAndPrintsThePaths()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        // The environment of the caller must not matter: even a GUI-less one works.
        QProcessEnvironment env = isolatedEnvironment(testSocketName(dir.path()));
        env.remove(u"QT_QPA_PLATFORM"_s);
        env.remove(u"DISPLAY"_s);
        env.remove(u"WAYLAND_DISPLAY"_s);
        env.insert(u"QT_SCALE_FACTOR"_s, u"1"_s); // overridden by the binary
        const RunResult r = runBinary({u"--screenshot"_s, dir.path()}, env, 60000);
        QCOMPARE(r.exitCode, 0);
        QStringList printed = r.out.split(u'\n', Qt::SkipEmptyParts);
        for (const QString &file : kFiles)
            QVERIFY2(printed.contains(QDir(dir.path()).absoluteFilePath(file)), qPrintable(file + u" not printed:\n"_s + r.out));
        QCOMPARE(printed.size(), kFiles.size());
        QCOMPARE(r.err.trimmed(), u"pill-surface: window"_s);

        QHash<QString, QImage> images;
        for (const QString &file : kFiles) {
            QImage image(QDir(dir.path()).filePath(file));
            QVERIFY2(!image.isNull(), qPrintable(file));
            images.insert(file, image);
        }
        // Fixed layout: the pill has the same size with 00:42 and no flags as with 12:34 and 3 flags,
        // and every panel state has the same size.
        QCOMPARE(images[u"pill-recording.png"_s].size(), images[u"pill-flagged.png"_s].size());
        const QSize panelSize = images[u"panel-idle-light.png"_s].size();
        for (const QString &file : kFiles.mid(2))
            QCOMPARE(images[file].size(), panelSize);
        // Rendered at 2x so docs stay sharp.
        QVERIFY(images[u"pill-recording.png"_s].width() > 600);

        // The key caps are orange only in the flagged pill (Theme.flag = rgb(1.00, 0.58, 0.00)).
        const QRgb flag = qRgb(255, 148, 0);
        const int lit = countColor(images[u"pill-flagged.png"_s], flag);
        const int unlit = countColor(images[u"pill-recording.png"_s], flag);
        QVERIFY2(lit > 3 * unlit && lit > 1500, qPrintable(u"orange pixels lit=%1 unlit=%2"_s.arg(lit).arg(unlit)));

        // Light and dark panels differ; the pill does not care about the theme.
        QVERIFY(images[u"panel-idle-light.png"_s] != images[u"panel-idle-dark.png"_s]);

        // Same bytes on a second run.
        QTemporaryDir again;
        QVERIFY(again.isValid());
        QCOMPARE(runBinary({u"--screenshot"_s, again.path()}, env, 60000).exitCode, 0);
        for (const QString &file : kFiles) {
            QFile a(QDir(dir.path()).filePath(file)), b(QDir(again.path()).filePath(file));
            QVERIFY(a.open(QIODevice::ReadOnly) && b.open(QIODevice::ReadOnly));
            QVERIFY2(a.readAll() == b.readAll(), qPrintable(file + u" differs between runs"_s));
        }
    }

    void needsADirectory()
    {
        const RunResult r = runBinary({u"--screenshot"_s}, isolatedEnvironment(u"unused"_s));
        QCOMPARE(r.exitCode, 1);
    }
};

QTEST_GUILESS_MAIN(ScreenshotTests)
#include "screenshot_tests.moc"
