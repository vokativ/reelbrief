#include "tray.h"
#include "controller.h"

#include <QAction>
#include <QIcon>
#include <QPainter>
#include <QPixmap>

namespace {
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
    m_menu.addSeparator();
    m_menu.addAction(tr("Quit"), m_controller, &Controller::quit);
    m_tray.setContextMenu(&m_menu);
    connect(&m_tray, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger)
            m_controller->togglePanel();
    });
    connect(m_controller, &Controller::recordingChanged, this, &Tray::update);
    connect(m_controller, &Controller::phaseChanged, this, &Tray::update);
    // Something went wrong with Record/Stop: say it where people look, even with the panel closed.
    connect(m_controller, &Controller::noticeChanged, this, [this] {
        if (!m_controller->notice().isEmpty())
            m_tray.showMessage(tr("ReelBrief"), m_controller->notice(), QSystemTrayIcon::Warning);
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
}
