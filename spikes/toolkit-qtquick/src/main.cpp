#include "control.h"
#include "controller.h"
#include "platform.h"

#include <QApplication>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QTextStream>
#include <QSocketNotifier>
#include <csignal>
#include <fcntl.h>
#include <unistd.h>

using namespace Qt::StringLiterals;

static int g_signalPipe[2];

static QString commandFromArgs(const QStringList &args)
{
    for (const char *name : {"toggle", "flag", "panel", "copy", "quit"})
        if (args.contains(u"--%1"_s.arg(QLatin1StringView(name))))
            return QString::fromLatin1(name);
    return {};
}

int main(int argc, char *argv[])
{
    QElapsedTimer startup;
    startup.start();

    // Client mode: no display, no GUI classes; just talk to the running instance.
    {
        QStringList args;
        for (int i = 1; i < argc; ++i)
            args << QString::fromLocal8Bit(argv[i]);
        const QString command = commandFromArgs(args);
        if (!command.isEmpty() && command != u"panel") {
            QCoreApplication client(argc, argv);
            return sendControlCommand(command);
        }
        // A plain launch or `--panel` while an instance runs just opens its panel (single instance);
        // otherwise fall through and become the instance.
        QCoreApplication client(argc, argv);
        if (sendControlCommand(u"panel"_s, true) != 2)
            return 0;
    }

    QApplication app(argc, argv);
    app.setApplicationName(u"reelbrief-qtquick"_s);
    app.setApplicationDisplayName(u"ReelBrief"_s);
    app.setDesktopFileName(u"reelbrief-spike-qtquick"_s);
    app.setQuitOnLastWindowClosed(false);

    Platform platform;
    Controller controller(&platform);

    ControlServer server([&](const QString &cmd) { return controller.handleCommand(cmd); });
    if (!server.listen())
        qWarning("cannot listen on %s", qPrintable(controlSocketPath()));

    platform.hidePillFromCapture(true);
    QObject::connect(&app, &QCoreApplication::aboutToQuit, [&] {
        platform.hidePillFromCapture(false);
        QLocalServer::removeServer(controlSocketPath());
    });
    // Compositor shutdown / `kill` / Ctrl+C must still run aboutToQuit so the rule is undone.
    // The handler only writes a byte to a pipe; a QSocketNotifier turns it into a normal quit().
    if (::pipe2(g_signalPipe, O_CLOEXEC | O_NONBLOCK) == 0) {
        auto *notifier = new QSocketNotifier(g_signalPipe[0], QSocketNotifier::Read, &app);
        QObject::connect(notifier, &QSocketNotifier::activated, &app, &QCoreApplication::quit);
        for (int sig : {SIGINT, SIGTERM})
            std::signal(sig, [](int) { const char b = 0; (void)!::write(g_signalPipe[1], &b, 1); });
    }

    if (commandFromArgs(app.arguments()) == u"panel")
        controller.showPanel();

    QTextStream(stderr) << "ready in " << startup.elapsed() << " ms\n";
    return app.exec();
}
