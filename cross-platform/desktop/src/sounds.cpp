#include "sounds.h"

#include "prefs.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QHash>
#include <QPointer>
#include <QSoundEffect>
#include <QUrl>

namespace sounds {

namespace {

constexpr int kFlagVariants = 5;

const char *cueFile(Cue cue, int flagVariant)
{
    static const char *const flags[kFlagVariants] = {"flag-1", "flag-2", "flag-3", "flag-4", "flag-5"};
    switch (cue) {
    case Cue::RecStart: return "rec-start";
    case Cue::RecStop: return "rec-stop";
    case Cue::Flag: return flags[flagVariant % kFlagVariants];
    case Cue::BriefReady: return "brief-ready";
    case Cue::Problem: return "problem";
    }
    return "problem";
}

// One effect per file, created on first use and kept for the life of the app (they are owned by it).
QSoundEffect *effect(const QString &file)
{
    static QHash<QString, QPointer<QSoundEffect>> effects;
    QPointer<QSoundEffect> &slot = effects[file];
    if (!slot) {
        slot = new QSoundEffect(QCoreApplication::instance());
        slot->setSource(QUrl(QStringLiteral("qrc:/sounds/%1.wav").arg(file)));
        slot->setLoopCount(1);
        slot->setVolume(1.0f);
    }
    return slot;
}

} // namespace

void play(Cue cue)
{
    // Tests and screenshots run offscreen: they stay silent.
    if (!QCoreApplication::instance() || QGuiApplication::platformName() == QLatin1String("offscreen"))
        return;
    if (!Prefs::instance()->soundsEnabled())
        return;
    // The five flag sounds take turns, so a run of flags never sounds mechanical.
    static int nextFlag = 0;
    const int variant = cue == Cue::Flag ? nextFlag++ : 0;
    if (QSoundEffect *e = effect(QString::fromLatin1(cueFile(cue, variant))))
        e->play();
}

} // namespace sounds
