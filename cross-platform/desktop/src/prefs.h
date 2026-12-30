#pragma once
#include <QObject>
#include <QSettings>
#include <QString>
#include <QStringList>
#include <QtQml/qqmlregistration.h>

class QQmlEngine;
class QJSEngine;

// The user's choices that are not recording state, exposed to QML as the singleton `Prefs`. Same keys and defaults
// as the Mac app (Sources/FeedbackRecorderApp/AppSettings.swift), stored in the same .ini as the controller's own
// settings (see openSettings). Every setter writes through at once and emits the matching signal.
class Prefs : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    // Brief output
    Q_PROPERTY(bool saveSubtitles READ saveSubtitles WRITE setSaveSubtitles NOTIFY saveSubtitlesChanged)        // default true
    Q_PROPERTY(QString sensitivity READ sensitivity WRITE setSensitivity NOTIFY sensitivityChanged)             // "low" | "medium" | "high"
    Q_PROPERTY(QString speechLanguage READ speechLanguage WRITE setSpeechLanguage NOTIFY speechLanguageChanged) // "" = detect
    Q_PROPERTY(bool reviewAfterRecording READ reviewAfterRecording WRITE setReviewAfterRecording NOTIFY reviewAfterRecordingChanged) // default true
    Q_PROPERTY(bool sortNotesIntoTypes READ sortNotesIntoTypes WRITE setSortNotesIntoTypes NOTIFY sortNotesIntoTypesChanged)       // default false
    // Recording
    Q_PROPERTY(bool soundsEnabled READ soundsEnabled WRITE setSoundsEnabled NOTIFY soundsEnabledChanged)        // default true
    Q_PROPERTY(bool askBeforeRecording READ askBeforeRecording WRITE setAskBeforeRecording NOTIFY askBeforeRecordingChanged) // default false
    Q_PROPERTY(bool hidePillWhileRecording READ hidePillWhileRecording WRITE setHidePillWhileRecording NOTIFY hidePillWhileRecordingChanged) // default false
    // Linux shortcuts setup & rehearsal persistence
    Q_PROPERTY(QString shortcutsMode READ shortcutsMode WRITE setShortcutsMode NOTIFY shortcutsModeChanged) // "" | "portal" | "manual" | "declined"
    Q_PROPERTY(QString verifiedShortcutsSig READ verifiedShortcutsSig WRITE setVerifiedShortcutsSig NOTIFY verifiedShortcutsSigChanged)
    Q_PROPERTY(QString verifiedShortcutSource READ verifiedShortcutSource WRITE setVerifiedShortcutSource NOTIFY shortcutsVerifiedChanged)
    Q_PROPERTY(bool recordShortcutVerified READ recordShortcutVerified WRITE setRecordShortcutVerified NOTIFY shortcutsVerifiedChanged)
    Q_PROPERTY(bool flagShortcutVerified READ flagShortcutVerified WRITE setFlagShortcutVerified NOTIFY shortcutsVerifiedChanged)
    // Advanced (Windows only; Linux has no click logging): clicks, app switches, names of clicked buttons.
    Q_PROPERTY(bool logClicks READ logClicks WRITE setLogClicks NOTIFY logClicksChanged)   // default false
    Q_PROPERTY(bool nameClicks READ nameClicks WRITE setNameClicks NOTIFY nameClicksChanged) // default false; only with logClicks
    // "Only this app": record just one app's windows. Empty = the whole screen. The id is the app's program path.
    Q_PROPERTY(QString onlyAppId READ onlyAppId WRITE setOnlyAppId NOTIFY onlyAppChanged)
    Q_PROPERTY(QString onlyAppName READ onlyAppName WRITE setOnlyAppName NOTIFY onlyAppChanged)
    // First run
    Q_PROPERTY(bool hasCompletedOnboarding READ hasCompletedOnboarding WRITE setHasCompletedOnboarding NOTIFY hasCompletedOnboardingChanged)
    // Project folders the brief was saved into lately, newest first, at most 8 (the panel's project menu).
    Q_PROPERTY(QStringList recentProjects READ recentProjects NOTIFY recentProjectsChanged)
public:
    // No default on purpose: a default-constructible singleton would be instantiated by the QML engine itself
    // (one per engine) instead of going through create().
    explicit Prefs(QObject *parent);

    // The one instance (created on first use, owned by the application).
    static Prefs *instance();
    static Prefs *create(QQmlEngine *, QJSEngine *);
    // The settings file every part of the app uses: an .ini under the user's config directory (org and app
    // "ReelBrief") on every platform; REELBRIEF_CONFIG_DIR replaces that directory (tests, screenshots).
    static QSettings openSettings();

    bool saveSubtitles() const;
    void setSaveSubtitles(bool on);
    QString sensitivity() const;
    void setSensitivity(const QString &value);
    QString speechLanguage() const;
    void setSpeechLanguage(const QString &value);
    bool reviewAfterRecording() const;
    void setReviewAfterRecording(bool on);
    bool sortNotesIntoTypes() const;
    void setSortNotesIntoTypes(bool on);
    bool soundsEnabled() const;
    void setSoundsEnabled(bool on);
    bool askBeforeRecording() const;
    void setAskBeforeRecording(bool on);
    bool hidePillWhileRecording() const;
    void setHidePillWhileRecording(bool on);
    QString shortcutsMode() const;
    void setShortcutsMode(const QString &mode);
    QString verifiedShortcutsSig() const;
    void setVerifiedShortcutsSig(const QString &sig);
    QString verifiedShortcutSource() const;
    void setVerifiedShortcutSource(const QString &source);
    bool recordShortcutVerified() const;
    void setRecordShortcutVerified(bool on);
    bool flagShortcutVerified() const;
    void setFlagShortcutVerified(bool on);
    bool logClicks() const;
    void setLogClicks(bool on);
    bool nameClicks() const;
    void setNameClicks(bool on);
    QString onlyAppId() const;
    void setOnlyAppId(const QString &id);
    QString onlyAppName() const;
    void setOnlyAppName(const QString &name);
    bool hasCompletedOnboarding() const;
    void setHasCompletedOnboarding(bool done);
    QStringList recentProjects() const;
    // Moves `folder` to the front of recentProjects (dropping duplicates and folders that no longer exist).
    Q_INVOKABLE void rememberProject(const QString &folder);

signals:
    void saveSubtitlesChanged();
    void sensitivityChanged();
    void speechLanguageChanged();
    void reviewAfterRecordingChanged();
    void sortNotesIntoTypesChanged();
    void soundsEnabledChanged();
    void askBeforeRecordingChanged();
    void hidePillWhileRecordingChanged();
    void shortcutsModeChanged();
    void verifiedShortcutsSigChanged();
    void shortcutsVerifiedChanged();
    void logClicksChanged();
    void nameClicksChanged();
    void onlyAppChanged();
    void hasCompletedOnboardingChanged();
    void recentProjectsChanged();

private:
    bool flag(const char *key, bool fallback) const;
    void setFlag(const char *key, bool on, void (Prefs::*changed)());
    QString text(const char *key, const QString &fallback = {}) const;
    void setText(const char *key, const QString &value, void (Prefs::*changed)());

    mutable QSettings m_settings;
};
