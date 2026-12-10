#include "control.h"
#include "controller.h"
#include "fonts.h"
#include "hotkeys.h"
#include "platform.h"
#include "prefs.h"
#include "screenshot.h"
#include "tray.h"

#include <QApplication>
#include <QCoreApplication>
#include <QDir>
#include <QQuickWindow>
#include <QSocketNotifier>
#include <QThread>
#include <QTextStream>

#include <optional>

#ifdef Q_OS_LINUX
#include <csignal>
#include <fcntl.h>
#include <unistd.h>
#endif
#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <cstdio>
#endif

using namespace Qt::StringLiterals;

namespace {
const char kUsage[] =
    "Usage: reelbrief-desktop [command]\n"
    "\n"
    "  (no command)       start the tray app; when one is already running, open its panel\n"
    "  --panel            open/close the panel of the running instance\n"
    "  --toggle           start/stop recording            (exit 2: not running, 1: cannot record)\n"
    "  --flag             add a flag while recording      (exit 1: not recording)\n"
    "  --status           `ok idle`, `ok starting`, `ok recording MM:SS flags=N`, `ok saving` or `ok processing`\n"
    "  --last             `ok <path>` of the last finished recording (exit 1: none yet)\n"
    "  --copy             copy the AI prompt to the clipboard\n"
    "  --quit             quit the running instance\n"
    "  --screenshot DIR   render the pill and panel offscreen into DIR/pill-*.png, DIR/panel-*.png\n"
    "  --version, --help\n";

#ifdef Q_OS_LINUX
int g_signalPipe[2];
#endif

QString commandFromArgs(const QStringList &args)
{
    for (const char *name : {"toggle", "flag", "status", "last", "panel", "copy", "quit"})
        if (args.contains(u"--%1"_s.arg(QLatin1StringView(name))))
            return QString::fromLatin1(name);
    return {};
}

// Qt's offscreen platform looks for fonts in <Qt>/lib/fonts and complains on stderr when that is missing,
// which it is on Windows. Point it at the system fonts instead (only used by the offscreen platform).
void useSystemFontsForOffscreen()
{
#ifdef Q_OS_WIN
    if (!qEnvironmentVariableIsSet("QT_QPA_FONTDIR"))
        qputenv("QT_QPA_FONTDIR", (qEnvironmentVariable("WINDIR") + u"/Fonts"_s).toLocal8Bit());
#endif
}

// Offscreen + software scene graph + fixed scale: the output depends on neither the machine's GPU,
// display, scale factor nor installed fonts.
void forceOffscreenRendering()
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    useSystemFontsForOffscreen();
    qputenv("QT_QUICK_BACKEND", "software");
    qputenv("QT_SCALE_FACTOR", "2");
    qputenv("QT_ENABLE_HIGHDPI_SCALING", "1");
    // The same defaults everywhere: not the settings of whoever renders the images.
    if (!qEnvironmentVariableIsSet("REELBRIEF_CONFIG_DIR"))
        qputenv("REELBRIEF_CONFIG_DIR", (QDir::tempPath() + u"/reelbrief-no-settings"_s).toLocal8Bit());
    // Pictures never record anything.
    if (!qEnvironmentVariableIsSet("REELBRIEF_FAKE_RECORDER"))
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
}

int runScreenshots(int argc, char *argv[], const QString &dir)
{
    forceOffscreenRendering();
    QGuiApplication app(argc, argv);
    app.setApplicationName(u"reelbrief-desktop"_s);
    loadEmbeddedFonts();

    Platform platform(false);
    // Embedded fonts only: the real app takes the body font from the desktop.
    platform.forceBodyFamily(u"JetBrains Mono"_s);
    platform.forceReducedMotion(true);
    Controller controller(&platform);
    for (const QString &path : renderScreenshots(controller, platform, dir))
        QTextStream(stdout) << path << '\n';
    return 0;
}
} // namespace

int main(int argc, char *argv[])
{
#ifdef Q_OS_WIN
    // A GUI-subsystem exe has no console; print command replies into the one that launched it.
    // When stdout/stderr already go somewhere (a pipe or file: QProcess, ctest, `> out.txt`) leave them alone.
    // Whether a stream already goes somewhere has to be read BEFORE attaching: AttachConsole hands the process
    // console handles, which would then look like a redirection.
    const auto redirected = [](DWORD handleId) {
        const HANDLE h = GetStdHandle(handleId);
        return h && h != INVALID_HANDLE_VALUE && GetFileType(h) != FILE_TYPE_UNKNOWN;
    };
    const bool stdoutRedirected = redirected(STD_OUTPUT_HANDLE);
    const bool stderrRedirected = redirected(STD_ERROR_HANDLE);
    if ((!stdoutRedirected || !stderrRedirected) && AttachConsole(ATTACH_PARENT_PROCESS)) {
        if (!stdoutRedirected)
            (void)freopen("CONOUT$", "w", stdout);
        if (!stderrRedirected)
            (void)freopen("CONOUT$", "w", stderr);
    }
#endif
    QStringList args;
    for (int i = 1; i < argc; ++i)
        args << QString::fromLocal8Bit(argv[i]);

    if (args.contains(u"--help"_s) || args.contains(u"-h"_s)) {
        QTextStream(stdout) << kUsage;
        return 0;
    }
    if (args.contains(u"--version"_s)) {
        QTextStream(stdout) << "reelbrief-desktop " << REELBRIEF_VERSION << '\n';
        return 0;
    }
    if (const int i = int(args.indexOf(u"--screenshot"_s)); i >= 0) {
        if (i + 1 >= args.size()) {
            QTextStream(stderr) << "--screenshot needs a directory\n";
            return 1;
        }
        return runScreenshots(argc, argv, args.at(i + 1));
    }
    // `omarchy agent look app -- <bin>`: save the panel to that path and quit.
    if (const QString look = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT"); !look.isEmpty()) {
        forceOffscreenRendering();
        QGuiApplication app(argc, argv);
        loadEmbeddedFonts();
        Platform platform(false);
        Controller controller(&platform);
        if (!grabOnBackdrop(controller.panelWindow()).save(look))
            return 1;
        return 0;
    }

    // Client mode: no display, no GUI classes; just talk to the running instance.
    {
        const QString command = commandFromArgs(args);
        QCoreApplication client(argc, argv);
        if (!command.isEmpty() && command != u"panel")
            return sendControlCommand(command);
        // A plain launch or `--panel` while an instance runs just opens its panel (single instance);
        // otherwise fall through and become the instance.
        if (sendControlCommand(u"panel"_s, true) != 2)
            return 0;
    }

    if (qEnvironmentVariable("QT_QPA_PLATFORM") == u"offscreen")
        useSystemFontsForOffscreen();
    QApplication app(argc, argv);
    app.setApplicationName(u"reelbrief-desktop"_s);
    app.setApplicationDisplayName(u"ReelBrief"_s);
    app.setDesktopFileName(u"com.reelbrief.app"_s);
    app.setQuitOnLastWindowClosed(false);

    // Take the control endpoint before anything else: a second launch that lost the race to a first one hands
    // over to it right here without ever touching the tray or the compositor.
    Controller *controllerPtr = nullptr;
    ControlServer server([&](const QString &cmd) {
        return controllerPtr ? controllerPtr->handleCommand(cmd) : u"error: starting"_s;
    });
    if (server.listen() == ControlServer::ListenResult::AlreadyRunning) {
        // Another instance holds the endpoint: still starting, or running. Open its panel like a plain second launch.
        for (int attempt = 0; attempt < 20; ++attempt) {
            if (sendControlCommand(u"panel"_s, true) != 2)
                return 0;
            QThread::msleep(150);
        }
        QTextStream(stderr) << "reelbrief-desktop is already starting\n";
        return 1;
    }
    // (A failed listen has already said why; the app still runs, just without a command line.)

    Platform platform(true);
    Controller controller(&platform);
    controllerPtr = &controller;
    // The offscreen platform (tests) has no tray host and Qt complains when asked for one; it also must not take the
    // user's real shortcut keys.
    const bool offscreen = QGuiApplication::platformName() == u"offscreen";
    std::optional<Tray> tray;
    if (!offscreen)
        tray.emplace(&controller);
    // Ctrl+Shift+9 / Ctrl+Shift+8 (Windows; elsewhere GlobalHotkeys does nothing and the compositor binds --toggle / --flag).
    // Made after the controller, so it goes first.
    std::optional<GlobalHotkeys> hotkeys;
    if (!offscreen) {
        hotkeys.emplace();
        controller.attachHotkeys(&*hotkeys);
    }

    platform.hidePillFromCapture(true);
    QObject::connect(&app, &QCoreApplication::aboutToQuit, [&] {
        platform.hidePillFromCapture(false);
        server.close();
    });
#ifdef Q_OS_LINUX
    // Compositor shutdown / `kill` / Ctrl+C must still run aboutToQuit so the capture rule is undone.
    // The handler only writes a byte to a pipe; a QSocketNotifier turns it into a normal quit().
    if (::pipe2(g_signalPipe, O_CLOEXEC | O_NONBLOCK) == 0) {
        auto *notifier = new QSocketNotifier(g_signalPipe[0], QSocketNotifier::Read, &app);
        // Through Controller::quit(): a recording in progress is saved before the app leaves. A second signal
        // does not wait for that.
        QObject::connect(notifier, &QSocketNotifier::activated, &app, [&controller, asked = false]() mutable {
            char drain[16];
            while (::read(g_signalPipe[0], drain, sizeof drain) > 0) {
            }
            if (asked) {
                QCoreApplication::quit();
                return;
            }
            asked = true;
            controller.quit();
        });
        for (int sig : {SIGINT, SIGTERM})
            std::signal(sig, [](int) { const char b = 0; (void)!::write(g_signalPipe[1], &b, 1); });
    }
#endif

    // First launch: walk through the setup (never on the offscreen platform, so tests and screenshots stay quiet).
    if (!offscreen && !Prefs::instance()->hasCompletedOnboarding())
        controller.showSetup();
    if (commandFromArgs(args) == u"panel")
        controller.showPanel();

    return app.exec();
}
