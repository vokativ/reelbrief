#include "tray.h"
#include "controller.h"
#include "fonts.h"

#include <QAction>
#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QIcon>
#include <QPainter>
#include <QPixmap>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QStandardPaths>
#include <QUrl>

using namespace Qt::StringLiterals;

namespace {
const QString kRepoUrl = u"https://github.com/vokativ/reelbrief"_s;

// Where to open a licence file (`LICENSE`, `NOTICE`) from, in this order:
//  1. installed: <prefix>/share/licenses/reelbrief-desktop/ (CMakeLists.txt install()), next to bin/ or in a data directory
//  2. next to the executable (the Windows folder; the files there end in .txt so they open in an editor)
//  3. the page on GitHub, when none of those exists
QUrl licenseFileUrl(const QString &name)
{
    const QString dir = QCoreApplication::applicationDirPath();
    const QString relative = u"licenses/reelbrief-desktop/"_s + name;
    QStringList candidates = {QDir::cleanPath(dir + u"/../share/"_s + relative)};
    const QString shared = QStandardPaths::locate(QStandardPaths::GenericDataLocation, relative);
    if (!shared.isEmpty())
        candidates << shared;
    candidates << dir + u'/' + name + u".txt"_s << dir + u'/' + name;
    for (const QString &path : std::as_const(candidates))
        if (QFileInfo(path).isFile())
            return QUrl::fromLocalFile(path);
    return QUrl(kRepoUrl + u"/blob/main/"_s + name);
}

// The tray icon is painted, not shipped: tray hosts take raw pixmaps, so there is no icon-theme
// lookup to get wrong. Idle: a light ring with a centre dot. Recording: a solid red dot.
QIcon trayIcon(bool recording)
{
    QIcon icon;
    for (int size : {16, 22, 24, 32, 48, 64}) {
        QPixmap px(size, size);
        px.fill(Qt::transparent);
        QPainter p(&px);
        p.setRenderHint(QPainter::Antialiasing);
        const qreal c = size / 2.0;
        if (recording) {
            p.setBrush(QColor::fromRgbF(1.00, 0.23, 0.19)); // Theme.rec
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

Tray::Tray(Controller *controller, QObject *parent) : QObject(parent), m_controller(controller)
{
    m_toggleAction = m_menu.addAction(tr("Start Recording"), m_controller, &Controller::toggle);
    m_flagAction = m_menu.addAction(tr("Flag"), m_controller, &Controller::flagClick);
    m_menu.addAction(tr("Copy AI Prompt"), m_controller, &Controller::copyPrompt);
    m_cancelAction = m_menu.addAction(tr("Stop Making Notes"), m_controller, &Controller::cancelNotes);
    // The last brief: only offered once there is one.
    m_reviewAction = m_menu.addAction(tr("Check Your Notes"), m_controller, &Controller::reviewLatest);
    m_openNotesAction = m_menu.addAction(tr("Open Latest Notes"), m_controller, &Controller::openNotes);
    m_menu.addSeparator();
    m_menu.addAction(tr("Settings…"), m_controller, &Controller::showSettings);
    m_menu.addAction(tr("Setup…"), m_controller, &Controller::showSetup);
    m_menu.addAction(tr("About ReelBrief"), this, &Tray::showAbout);
    m_menu.addAction(tr("Quit"), m_controller, &Controller::quit);
    m_tray.setContextMenu(&m_menu);
    connect(&m_tray, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger)
            m_controller->togglePanel();
    });
    connect(m_controller, &Controller::recordingChanged, this, &Tray::update);
    connect(m_controller, &Controller::phaseChanged, this, &Tray::update);
    connect(m_controller, &Controller::lastSessionChanged, this, &Tray::update);
    // Something went wrong with Record/Stop: say it where people look, even with the panel closed.
    connect(m_controller, &Controller::noticeChanged, this, [this] {
        if (!m_controller->notice().isEmpty()) {
            m_messageOpensNotes = false;
            m_tray.showMessage(tr("ReelBrief"), m_controller->notice(), QSystemTrayIcon::Warning);
        }
    });
    // "Brief Ready": clicking the message opens the notes.
    connect(m_controller, &Controller::briefReady, this, [this](const QString &title, const QString &body) {
        m_messageOpensNotes = true;
        m_tray.showMessage(title, body, QSystemTrayIcon::Information);
    });
    connect(&m_tray, &QSystemTrayIcon::messageClicked, this, [this] {
        if (m_messageOpensNotes)
            m_controller->openNotes();
    });
    update();
    m_tray.show();
}

void Tray::update()
{
    const bool recording = m_controller->recording();
    m_tray.setIcon(trayIcon(recording));
    m_tray.setToolTip(recording ? tr("ReelBrief: recording") : tr("ReelBrief"));
    m_toggleAction->setText(m_controller->locked() ? tr("Stop Recording") : tr("Start Recording"));
    m_flagAction->setEnabled(recording);
    m_cancelAction->setEnabled(m_controller->processing());
    const bool hasBrief = !m_controller->lastSession().isEmpty();
    m_reviewAction->setVisible(hasBrief);
    m_openNotesAction->setVisible(hasBrief);
}

void Tray::showAbout()
{
    if (!m_about) {
        // The same fonts and Theme as the panel; the engine only exists once someone opens this.
        loadEmbeddedFonts();
        if (!m_engine)
            m_engine = new QQmlEngine(this);
        QQmlComponent component(m_engine, QUrl(u"qrc:/qt/qml/ReelBrief/AboutWindow.qml"_s));
        QObject *obj = component.createWithInitialProperties({
            {u"version"_s, QStringLiteral(REELBRIEF_VERSION)},
            {u"licenseUrl"_s, licenseFileUrl(u"LICENSE"_s)},
            {u"noticeUrl"_s, licenseFileUrl(u"NOTICE"_s)},
            {u"repoUrl"_s, QUrl(kRepoUrl)},
        });
        if (!obj) {
            qWarning("cannot create AboutWindow: %s", qPrintable(component.errorString()));
            return;
        }
        obj->setParent(this);
        m_about = qobject_cast<QQuickWindow *>(obj);
    }
    m_about->show();
    m_about->raise();
    m_about->requestActivate();
}
