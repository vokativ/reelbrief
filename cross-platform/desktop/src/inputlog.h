#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QPoint>
#include <QRect>
#include <QSize>
#include <QString>

#include <memory>
#include <optional>

// What the user did on screen during a recording, for the brief's "Steps": clicks and app switches, like the macOS
// app's EventRecorder. Never recorded: keystrokes (no keyboard hook exists here), typed text, the contents of text
// fields, password fields (not even their name), page or document contents, and anything in ReelBrief's own windows.
struct InputEvent {
    double timeSec = 0;  // seconds after the recording's first video frame
    QString kind;        // "click" or "appSwitch"
    int x = 0, y = 0;    // clicks only: video pixels, top-left origin
    QString button;      // clicks only: "left", "right" or "middle"
    QString appName, windowTitle;
    QString elementLabel; // e.g. "Pay" button; empty unless clicks are being named
};

namespace inputlog {
class Collector;

// A screen point (physical pixels of the virtual desktop) in the recorded video: relative to `captureRect`, scaled to
// `video`, rounded and clamped into the picture. An empty rect or video size means there is nothing to map to, and the
// point comes back unchanged.
QPoint toVideoPixels(QPoint screen, QRect captureRect, QSize video);

// How a clicked control is described: `"Name" control type`, e.g. `"Pay" button`. Nothing (no label) for a password
// field or a control without a name; `"Name"` alone when the control type is unknown. Text inputs are only ever
// "text field": their name is never used. Names are trimmed, their white space collapsed and cut at 60 characters.
std::optional<QString> elementLabelFor(const QString &name, const QString &controlType, bool isPassword,
                                       bool isTextInput);

// The events.json entry the engine reads (timeSec, kind, x, y, button, appName, windowTitle, elementLabel): empty
// strings are left out, x/y/button only for clicks, timeSec rounded to milliseconds.
QJsonObject toJson(const InputEvent &event);
// The entries in time order, to be merged into the flags' events array.
QJsonArray toJsonArray(const QList<InputEvent> &events);
} // namespace inputlog

// Collects clicks and app switches. Windows only: a low-level mouse hook and a foreground-window event hook run on a
// thread of their own (their callbacks only note the point, button, window and time), and a second thread looks up the
// window, the app and, if asked, the name of the control under the pointer through UI Automation. Nothing here ever
// blocks the UI thread, except stop() waiting for the two threads to end.
//
// Coordinates are physical pixels of the virtual desktop. Qt 6 makes the process per-monitor DPI aware (v2); both
// threads set that for themselves as well, so the hook points are physical whatever the manifest says.
// Linux and macOS: available() is false and start()/stop() do nothing.
class InputLog : public QObject {
    Q_OBJECT
public:
    explicit InputLog(QObject *parent = nullptr);
    ~InputLog() override; // stops

    static bool available();

    // Starts collecting; a running collection is ended first and the earlier events are dropped. Call it when the
    // first video frame is known: event times are seconds from `startEpochMs` (wall clock, clamped at 0). The app in
    // front now is logged as an app switch at 0. Clicks outside `captureRect` are ignored (an empty rect takes every
    // click as it is); the rest are mapped into the `videoSize` picture. `nameClicks` turns on the control names.
    // Check running() afterwards: the hooks can be refused.
    void start(qint64 startEpochMs, const QRect &captureRect, const QSize &videoSize, bool nameClicks);
    // Ends collecting (the hooks go away and both threads end) and keeps the events for events().
    void stop();

    bool running() const;
    // Whether the last start() asked for control names: the event log's "accessibilityLabels".
    bool namesClicks() const { return m_nameClicks; }
    // Everything collected so far, in time order. Safe to call while running.
    QList<InputEvent> events() const;

private:
    std::unique_ptr<inputlog::Collector> d;
    bool m_nameClicks = false;
};
