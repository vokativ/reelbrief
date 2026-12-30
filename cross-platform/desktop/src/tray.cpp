#include "tray.h"
#include "controller.h"
#include "prefs.h"
#include "fonts.h"

#include <QAction>
#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QFont>
#include <QGuiApplication>
#include <QIcon>
#include <QPainter>
#include <QPainterPath>
#include <QPixmap>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QSettings>
#include <QStandardPaths>
#include <QStyleHints>
#include <QTimer>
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

#ifdef Q_OS_WIN
// The taskbar's own theme (Settings > Personalization > Colors > "Choose your default Windows mode"), which is not the
// apps' theme: the tray icon has to read on the taskbar it sits on.
bool taskbarIsLight()
{
    const QSettings personalize(u"HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"_s,
                                QSettings::NativeFormat);
    return personalize.value(u"SystemUsesLightTheme"_s, 0).toInt() != 0;
}
#else
bool taskbarIsLight()
{
    return false; // panels of the Linux desktops this runs on are dark (the icon was light before, too)
}
#endif

// The macOS menu bar glyph (Sources/FeedbackRecorderApp/MenuBarIcon.swift): twin film reels, a boxy camera body, a
// flared lens hood, the eyepiece and a tripod. Its numbers are those of the 18 x 18 template, y pointing up there and
// down here. `badge` is a dot in the corner: red while recording, orange while a recording starts or is made into notes.
enum class Badge { None, Recording, Busy };

QPixmap cameraPixmap(int size, const QColor &ink, Badge badge)
{
    QPixmap px(size, size);
    px.fill(Qt::transparent);
    QPainter p(&px);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(Qt::NoPen);
    p.setBrush(ink);
    p.scale(size / 18.0, size / 18.0);
    const auto box = [](qreal x, qreal yUp, qreal w, qreal h) { return QRectF(x, 18.0 - yUp - h, w, h); };
    const auto up = [](qreal x, qreal yUp) { return QPointF(x, 18.0 - yUp); };

    // 1. Twin film reels with their hubs cut out.
    for (const qreal x : {4.0, 9.2}) {
        QPainterPath reel;
        reel.setFillRule(Qt::OddEvenFill);
        reel.addEllipse(box(x, 10.6, 5.0, 5.0));
        reel.addEllipse(box(x + 1.7, 12.3, 1.6, 1.6));
        p.drawPath(reel);
    }
    // 2. The body.
    p.drawRoundedRect(box(4.5, 4.3, 9.2, 6.2), 1.3, 1.3);
    // 3. The flared lens hood on the left.
    QPolygonF lens;
    lens << up(4.6, 8.8) << up(1.3, 9.9) << up(1.3, 4.9) << up(4.6, 6.0);
    p.drawPolygon(lens);
    // 4. The eyepiece on the right.
    p.drawRoundedRect(box(13.7, 6.6, 2.5, 2.2), 0.5, 0.5);
    // 5. The tripod head and its three legs.
    p.drawRoundedRect(box(7.4, 3.1, 3.4, 1.3), 0.4, 0.4);
    QPen legs(ink, 1.25);
    legs.setCapStyle(Qt::RoundCap);
    p.setPen(legs);
    p.drawLine(up(8.3, 3.2), up(6.2, 1.2));
    p.drawLine(up(9.9, 3.2), up(12.0, 1.2));
    p.drawLine(up(9.1, 3.2), up(9.1, 1.1));

    if (badge != Badge::None) {
        p.resetTransform();
        const QPointF centre(size * 0.79, size * 0.79);
        const qreal radius = size * 0.2;
        // A clear ring around the dot keeps it apart from the glyph on any taskbar colour.
        p.setCompositionMode(QPainter::CompositionMode_Clear);
        p.setPen(Qt::NoPen);
        p.setBrush(Qt::black);
        p.drawEllipse(centre, radius + size * 0.07, radius + size * 0.07);
        p.setCompositionMode(QPainter::CompositionMode_SourceOver);
        p.setBrush(badge == Badge::Recording ? QColor(0xFF, 0x45, 0x3A) : QColor(0xFF, 0x9F, 0x0A)); // Theme.rec / Theme.flag
        p.drawEllipse(centre, radius, radius);
    }
    return px;
}

// The tray icon is painted, not shipped: tray hosts take raw pixmaps, so there is no icon-theme lookup to get wrong.
QIcon trayIcon(bool lightTaskbar, Badge badge)
{
    const QColor ink = lightTaskbar ? QColor(0x1C, 0x1C, 0x1E) : QColor(0xF2, 0xF2, 0xF7);
    QIcon icon;
    for (int size : {16, 20, 24, 32, 40, 48, 64})
        icon.addPixmap(cameraPixmap(size, ink, badge));
    return icon;
}
} // namespace

Tray::Tray(Controller *controller, QObject *parent) : QObject(parent), m_controller(controller)
{
    // A normal window on Windows: its tray menu starts with the way to bring it back.
    if (m_controller->panelIsWindow()) {
        QAction *open = m_menu.addAction(tr("Open ReelBrief"), m_controller, &Controller::showPanel);
        QFont bold = open->font();
        bold.setBold(true);
        open->setFont(bold);
        m_menu.addSeparator();
    }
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
    connect(&m_menu, &QMenu::aboutToShow, this, [this] { m_controller->markTrayConfirmed(); });
    connect(&m_tray, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger) {
            m_controller->markTrayConfirmed();
            m_controller->togglePanel();
        }
    });
    connect(m_controller, &Controller::recordingChanged, this, &Tray::update);
    connect(m_controller, &Controller::phaseChanged, this, &Tray::update);
    connect(m_controller, &Controller::sourceLabelChanged, this, &Tray::update);
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, this, &Tray::update);
#endif
#ifdef Q_OS_WIN
    // The taskbar's colours change without a word to the apps: look again now and then.
    auto *themeWatch = new QTimer(this);
    themeWatch->setInterval(10000);
    connect(themeWatch, &QTimer::timeout, this, &Tray::update);
    themeWatch->start();
#endif
    connect(m_controller, &Controller::lastSessionChanged, this, &Tray::update);
    // Something went wrong with Record/Stop: say it where people look, even with the panel closed.
    connect(m_controller, &Controller::noticeChanged, this, [this] {
        // With the panel open the notice is in front of the user already (and has its button); only a closed or
        // minimized one needs the message. While recording the panel is behind the program being recorded: Windows
        // turning the microphone off is said in a message too.
        const bool seen = m_controller->panelIsWindow() && m_controller->panelShowing() && !m_controller->recording();
        if (!m_controller->notice().isEmpty() && !seen) {
            m_messageOpensNotes = false;
            // A microphone sentence: clicking the message opens Windows' microphone settings.
            setProperty("messageOpensMicrophone", m_controller->noticeAction() == u"microphone");
            m_tray.showMessage(tr("ReelBrief"), m_controller->notice(), QSystemTrayIcon::Warning);
        }
    });
    // "Brief Ready": clicking the message opens the notes.
    connect(m_controller, &Controller::briefReady, this, [this](const QString &title, const QString &body) {
        m_messageOpensNotes = true;
        setProperty("messageOpensMicrophone", false);
        m_tray.showMessage(title, body, QSystemTrayIcon::Information);
    });
    connect(&m_tray, &QSystemTrayIcon::messageClicked, this, [this] {
        if (m_messageOpensNotes)
            m_controller->openNotes();
        else if (property("messageOpensMicrophone").toBool())
            m_controller->runNoticeAction();
    });
    update();
    m_tray.show();
#ifdef Q_OS_WIN
    // The tray overflow hides the icon on a fresh install: say once where it is and how to keep it in view.
    QSettings settings = Prefs::openSettings();
    if (!settings.value(u"trayTipShown"_s, false).toBool()) {
        settings.setValue(u"trayTipShown"_s, true);
        QTimer::singleShot(1500, this, [this] {
            m_messageOpensNotes = false;
            setProperty("messageOpensMicrophone", false);
            m_tray.showMessage(tr("ReelBrief"),
                               tr("ReelBrief runs in the system tray. Drag its icon from the ^ menu onto the taskbar to keep it in view."),
                               QSystemTrayIcon::Information, 10000);
        });
    }
#endif
}

void Tray::update()
{
    const bool recording = m_controller->recording();
    const Badge badge = recording ? Badge::Recording : m_controller->busy() ? Badge::Busy : Badge::None;
    const bool light = taskbarIsLight();
    const int key = int(badge) * 2 + (light ? 1 : 0);
    if (key != m_iconKey) {
        m_iconKey = key;
        m_tray.setIcon(trayIcon(light, badge));
    }
    const QString state = recording ? tr("Recording %1").arg(m_controller->sourceLabel())
                          : m_controller->starting() ? tr("Starting the recording")
                          : m_controller->processing() ? tr("Creating your notes")
                          : m_controller->busy() ? tr("Saving the recording")
                          : tr("Ready");
    const QString tip = tr("ReelBrief \u2014 %1").arg(state);
    if (tip != m_tray.toolTip())
        m_tray.setToolTip(tip);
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
