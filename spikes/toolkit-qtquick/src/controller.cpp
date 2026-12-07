#include "controller.h"
#include "platform.h"

#include <QAction>
#include <QClipboard>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QIcon>
#include <QMenu>
#include <QPainter>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QTextStream>

using namespace Qt::StringLiterals;

namespace {
const QString kSamplePrompt = QStringLiteral(
    "You are reviewing a ReelBrief recording. The user narrated a bug while using their screen. "
    "Read the transcript and the flagged moments, then list the problems, the likely cause of each, "
    "and the smallest fix.");

// The tray icon is painted, not shipped: SNI hosts take raw pixmaps, so there is no icon-theme
// lookup to get wrong. Idle: a light ring with a centre dot. Recording: a solid red dot.
QIcon trayIcon(bool recording)
{
    QIcon icon;
    for (int size : {22, 24, 32, 48, 64}) {
        QPixmap px(size, size);
        px.fill(Qt::transparent);
        QPainter p(&px);
        p.setRenderHint(QPainter::Antialiasing);
        const qreal c = size / 2.0;
        if (recording) {
            p.setBrush(QColor(0xFF, 0x3B, 0x30));
            p.setPen(Qt::NoPen);
            p.drawEllipse(QPointF(c, c), size * 0.36, size * 0.36);
        } else {
            p.setBrush(Qt::NoBrush);
            p.setPen(QPen(QColor(0xE8, 0xE8, 0xE8), size * 0.1));
            p.drawEllipse(QPointF(c, c), size * 0.36, size * 0.36);
            p.setBrush(QColor(0xE8, 0xE8, 0xE8));
            p.setPen(Qt::NoPen);
            p.drawEllipse(QPointF(c, c), size * 0.14, size * 0.14);
        }
        icon.addPixmap(px);
    }
    return icon;
}
} // namespace

Controller::Controller(Platform *platform, QObject *parent) : QObject(parent), m_platform(platform)
{
    m_ticker.setSingleShot(true);
    m_ticker.setTimerType(Qt::PreciseTimer);
    connect(&m_ticker, &QTimer::timeout, this, &Controller::tick);
    setupTray();
}

Controller::~Controller()
{
    // Windows first, then the engine: bindings must not outlive the `app` context property.
    delete m_pill;
    delete m_panel;
    delete m_engine;
}

QString Controller::elapsed() const
{
    return QStringLiteral("%1:%2").arg(m_seconds / 60, 2, 10, QLatin1Char('0')).arg(m_seconds % 60, 2, 10, QLatin1Char('0'));
}

void Controller::setMode(int mode)
{
    if (m_recording || mode == m_mode || mode < 0 || mode > 2)
        return;
    m_mode = mode;
    emit modeChanged();
}

QString Controller::handleCommand(const QString &command)
{
    if (command == u"toggle") {
        toggle();
        return m_recording ? u"ok recording"_s : u"ok stopped"_s;
    }
    if (command == u"flag") {
        if (!m_recording)
            return u"error: not recording"_s;
        flag();
        return u"ok flags=%1"_s.arg(m_flags);
    }
    if (command == u"copy") {
        copyPrompt();
        return u"ok"_s;
    }
    if (command == u"panel") {
        togglePanel();
        return u"ok"_s;
    }
    if (command == u"quit") {
        QTimer::singleShot(0, this, &Controller::quit);
        return u"ok"_s;
    }
    return u"error: unknown command '%1'"_s.arg(command);
}

void Controller::toggle()
{
    m_recording ? stop() : start();
}

void Controller::start()
{
    m_recording = true;
    m_seconds = 0;
    m_flags = 0;
    m_clock.start();
    m_ticker.start(1000);
    ensureEngine();
    if (!m_pill) {
        m_pill = createWindow(u"PillWindow"_s);
        m_platform->configurePill(m_pill);
    }
    m_pill->show();
    updateTray();
    emit recordingChanged();
    emit elapsedChanged();
    emit flagsChanged();
}

void Controller::stop()
{
    m_recording = false;
    m_ticker.stop();
    if (m_pill)
        m_pill->hide();
    updateTray();
    emit recordingChanged();
}

void Controller::tick()
{
    const qint64 ms = m_clock.elapsed();
    const int seconds = int(ms / 1000);
    if (seconds != m_seconds) {
        m_seconds = seconds;
        emit elapsedChanged();
    }
    // Wake exactly at the next second boundary: no polling, no drift.
    m_ticker.start(int(1000 - ms % 1000) + 2);
}

void Controller::flag()
{
    if (!m_recording)
        return;
    ++m_flags;
    emit flagsChanged();
}

void Controller::copyPrompt()
{
    QGuiApplication::clipboard()->setText(kSamplePrompt);
}

void Controller::showPanel()
{
    ensureEngine();
    if (!m_panel) {
        m_panel = createWindow(u"PanelWindow"_s);
        m_platform->configurePanel(m_panel);
    }
    m_panel->show();
    m_panel->requestActivate();
}

void Controller::hidePanel()
{
    if (m_panel)
        m_panel->hide();
}

void Controller::togglePanel()
{
    (m_panel && m_panel->isVisible()) ? hidePanel() : showPanel();
}

void Controller::quit()
{
    QGuiApplication::quit();
}

void Controller::setupTray()
{
    m_menu = new QMenu;
    m_toggleAction = m_menu->addAction(tr("Start Recording"), this, &Controller::toggle);
    m_flagAction = m_menu->addAction(tr("Flag"), this, &Controller::flag);
    m_flagAction->setEnabled(false);
    m_menu->addAction(tr("Copy AI Prompt"), this, &Controller::copyPrompt);
    m_menu->addSeparator();
    m_menu->addAction(tr("Quit"), this, &Controller::quit);
    m_tray.setContextMenu(m_menu);
    connect(&m_tray, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger)
            togglePanel();
    });
    updateTray();
    m_tray.show();
}

void Controller::updateTray()
{
    m_tray.setIcon(trayIcon(m_recording));
    m_tray.setToolTip(m_recording ? tr("ReelBrief: recording") : tr("ReelBrief"));
    m_toggleAction->setText(m_recording ? tr("Stop Recording") : tr("Start Recording"));
    m_flagAction->setEnabled(m_recording);
}

void Controller::ensureEngine()
{
    if (m_engine)
        return;
    // The QML engine, the fonts and the scene graph only exist once a surface is first needed,
    // so the tray-only idle state stays small.
    for (const char *font : {"BarlowCondensed-Bold", "BarlowCondensed-ExtraBold", "JetBrainsMono"})
        if (QFontDatabase::addApplicationFont(u":/fonts/%1.ttf"_s.arg(QLatin1StringView(font))) < 0)
            qWarning("could not load font %s", font);
    m_engine = new QQmlEngine(this);
    m_engine->rootContext()->setContextProperty(u"app"_s, this);
    m_engine->rootContext()->setContextProperty(u"platform"_s, m_platform);
    connect(m_engine, &QQmlEngine::warnings, this, [](const QList<QQmlError> &w) {
        for (const auto &e : w)
            QTextStream(stderr) << e.toString() << '\n';
    });
}

QQuickWindow *Controller::createWindow(const QString &type)
{
    QQmlComponent component(m_engine, u"ReelBrief"_s, type);
    QObject *obj = component.create();
    if (!obj) {
        qFatal("cannot create %s: %s", qPrintable(type), qPrintable(component.errorString()));
    }
    obj->setParent(this);
    return qobject_cast<QQuickWindow *>(obj);
}
