#include "prefs.h"

#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QQmlEngine>

using namespace Qt::StringLiterals;

namespace {
constexpr int kMaxRecentProjects = 8;
Prefs *s_prefs = nullptr;
} // namespace

Prefs::Prefs(QObject *parent) : QObject(parent), m_settings(openSettings()) {}

Prefs *Prefs::instance()
{
    if (!s_prefs)
        s_prefs = new Prefs(QCoreApplication::instance());
    return s_prefs;
}

Prefs *Prefs::create(QQmlEngine *, QJSEngine *)
{
    Prefs *prefs = instance();
    QQmlEngine::setObjectOwnership(prefs, QQmlEngine::CppOwnership);
    return prefs;
}

QSettings Prefs::openSettings()
{
    if (const QString dir = qEnvironmentVariable("REELBRIEF_CONFIG_DIR"); !dir.isEmpty())
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, dir);
    return QSettings(QSettings::IniFormat, QSettings::UserScope, u"ReelBrief"_s, u"ReelBrief"_s);
}

bool Prefs::flag(const char *key, bool fallback) const
{
    return m_settings.value(QLatin1StringView(key), fallback).toBool();
}

void Prefs::setFlag(const char *key, bool on, void (Prefs::*changed)())
{
    const QString name = QLatin1StringView(key);
    if (m_settings.contains(name) && m_settings.value(name).toBool() == on)
        return;
    m_settings.setValue(name, on);
    emit(this->*changed)();
}

QString Prefs::text(const char *key, const QString &fallback) const
{
    return m_settings.value(QLatin1StringView(key), fallback).toString();
}

void Prefs::setText(const char *key, const QString &value, void (Prefs::*changed)())
{
    const QString name = QLatin1StringView(key);
    if (m_settings.contains(name) && m_settings.value(name).toString() == value)
        return;
    m_settings.setValue(name, value);
    emit(this->*changed)();
}

bool Prefs::saveSubtitles() const { return flag("saveSubtitles", true); }
void Prefs::setSaveSubtitles(bool on) { setFlag("saveSubtitles", on, &Prefs::saveSubtitlesChanged); }

QString Prefs::sensitivity() const
{
    const QString value = text("sensitivity", u"medium"_s);
    return value == u"low"_s || value == u"high"_s ? value : u"medium"_s;
}
void Prefs::setSensitivity(const QString &value)
{
    if (value != u"low"_s && value != u"medium"_s && value != u"high"_s)
        return;
    setText("sensitivity", value, &Prefs::sensitivityChanged);
}

QString Prefs::speechLanguage() const { return text("speechLanguage"); }
void Prefs::setSpeechLanguage(const QString &value) { setText("speechLanguage", value.trimmed(), &Prefs::speechLanguageChanged); }

bool Prefs::reviewAfterRecording() const { return flag("reviewAfterRecording", true); }
void Prefs::setReviewAfterRecording(bool on) { setFlag("reviewAfterRecording", on, &Prefs::reviewAfterRecordingChanged); }

bool Prefs::sortNotesIntoTypes() const { return flag("sortNotesIntoTypes", false); }
void Prefs::setSortNotesIntoTypes(bool on) { setFlag("sortNotesIntoTypes", on, &Prefs::sortNotesIntoTypesChanged); }

bool Prefs::soundsEnabled() const { return flag("soundsEnabled", true); }
void Prefs::setSoundsEnabled(bool on) { setFlag("soundsEnabled", on, &Prefs::soundsEnabledChanged); }

bool Prefs::askBeforeRecording() const { return flag("askBeforeRecording", false); }
void Prefs::setAskBeforeRecording(bool on) { setFlag("askBeforeRecording", on, &Prefs::askBeforeRecordingChanged); }

bool Prefs::hidePillWhileRecording() const { return flag("hidePillWhileRecording", false); }
void Prefs::setHidePillWhileRecording(bool on) { setFlag("hidePillWhileRecording", on, &Prefs::hidePillWhileRecordingChanged); }

QString Prefs::shortcutsMode() const { return text("shortcutsMode"); }
void Prefs::setShortcutsMode(const QString &mode) { setText("shortcutsMode", mode, &Prefs::shortcutsModeChanged); }

QString Prefs::verifiedShortcutsSig() const { return text("verifiedShortcutsSig"); }
void Prefs::setVerifiedShortcutsSig(const QString &sig) { setText("verifiedShortcutsSig", sig, &Prefs::verifiedShortcutsSigChanged); }

QString Prefs::verifiedShortcutSource() const { return text("verifiedShortcutSource"); }
void Prefs::setVerifiedShortcutSource(const QString &source) { setText("verifiedShortcutSource", source, &Prefs::shortcutsVerifiedChanged); }

bool Prefs::recordShortcutVerified() const { return flag("recordShortcutVerified", false); }
void Prefs::setRecordShortcutVerified(bool on) { setFlag("recordShortcutVerified", on, &Prefs::shortcutsVerifiedChanged); }

bool Prefs::flagShortcutVerified() const { return flag("flagShortcutVerified", false); }
void Prefs::setFlagShortcutVerified(bool on) { setFlag("flagShortcutVerified", on, &Prefs::shortcutsVerifiedChanged); }

bool Prefs::logClicks() const { return flag("logClicks", false); }
void Prefs::setLogClicks(bool on) { setFlag("logClicks", on, &Prefs::logClicksChanged); }

bool Prefs::nameClicks() const { return flag("nameClicks", false); }
void Prefs::setNameClicks(bool on) { setFlag("nameClicks", on, &Prefs::nameClicksChanged); }

QString Prefs::onlyAppId() const { return text("onlyAppBundleID"); }
void Prefs::setOnlyAppId(const QString &id) { setText("onlyAppBundleID", id, &Prefs::onlyAppChanged); }

QString Prefs::onlyAppName() const { return text("onlyAppName"); }
void Prefs::setOnlyAppName(const QString &name) { setText("onlyAppName", name, &Prefs::onlyAppChanged); }

bool Prefs::hasCompletedOnboarding() const { return flag("hasCompletedOnboarding", false); }
void Prefs::setHasCompletedOnboarding(bool done)
{
    setFlag("hasCompletedOnboarding", done, &Prefs::hasCompletedOnboardingChanged);
}

QStringList Prefs::recentProjects() const
{
    QStringList kept;
    const QStringList stored = m_settings.value(u"recentProjectPaths"_s).toStringList();
    for (const QString &path : stored) {
        if (QFileInfo(path).isDir() && !kept.contains(path))
            kept << path;
    }
    return kept.mid(0, kMaxRecentProjects);
}

void Prefs::rememberProject(const QString &folder)
{
    const QString clean = QDir::cleanPath(folder);
    if (clean.isEmpty() || !QFileInfo(clean).isDir())
        return;
    QStringList paths = recentProjects();
    paths.removeAll(clean);
    paths.prepend(clean);
    paths = paths.mid(0, kMaxRecentProjects);
    if (paths == m_settings.value(u"recentProjectPaths"_s).toStringList())
        return;
    m_settings.setValue(u"recentProjectPaths"_s, paths);
    emit recentProjectsChanged();
}
