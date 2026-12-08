#include "briefrunner.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>

using namespace Qt::StringLiterals;

namespace brief {

QStringList cliArguments(const Job &job)
{
    QStringList args{job.video, u"--project"_s, job.projectDir};
    if (job.startEpochMs > 0) // the CLI takes Unix seconds
        args << u"--start-epoch"_s << QString::number(double(job.startEpochMs) / 1000.0, 'f', 3);
    if (!job.eventsFile.isEmpty())
        args << u"--events"_s << job.eventsFile;
    if (job.keepVideo)
        args << u"--keep-video"_s;
    return args;
}

QByteArray eventsJson(const QList<Flag> &flags, int videoWidth, int videoHeight)
{
    QJsonArray events;
    for (const Flag &flag : flags) {
        events.append(QJsonObject{
            {u"timeSec"_s, qRound64(flag.timeSec * 1000.0) / 1000.0},
            {u"kind"_s, u"flag"_s},
            {u"flagSource"_s, flag.viaKeys ? u"hotkey"_s : u"button"_s},
        });
    }
    QJsonObject log{{u"version"_s, 1}, {u"events"_s, events}};
    if (videoWidth > 0 && videoHeight > 0) {
        log.insert(u"videoWidth"_s, videoWidth);
        log.insert(u"videoHeight"_s, videoHeight);
    }
    return QJsonDocument(log).toJson(QJsonDocument::Compact);
}

QString videoFileName(const QDateTime &time)
{
    return u"ReelBrief_%1.mp4"_s.arg(time.toString(u"yyyy-MM-dd_HH-mm-ss"_s));
}

QString uniqueFilePath(const QString &dir, const QString &name)
{
    const QDir d(dir);
    if (!QFileInfo::exists(d.filePath(name)))
        return d.filePath(name);
    const QFileInfo info(name);
    const QString stem = info.completeBaseName();
    const QString suffix = info.suffix().isEmpty() ? QString() : u"."_s + info.suffix();
    for (int n = 2;; ++n) {
        const QString candidate = d.filePath(u"%1_%2%3"_s.arg(stem).arg(n).arg(suffix));
        if (!QFileInfo::exists(candidate))
            return candidate;
    }
}

Output parseCliOutput(const QString &stdoutText)
{
    Output out;
    for (const QString &line : stdoutText.split(u'\n')) {
        // The first of each counts: the AI prompt after them is free text.
        if (line.startsWith(u"Report:") && out.reportPath.isEmpty())
            out.reportPath = line.mid(7).trimmed();
        else if (line.startsWith(u"Video:") && out.videoPath.isEmpty())
            out.videoPath = line.mid(6).trimmed();
    }
    return out;
}

QString findCli(const QString &appDir)
{
    if (const QString override = qEnvironmentVariable("REELBRIEF_CLI"); !override.isEmpty())
        return QFileInfo(override).isFile() ? override : QString();
    const QString name = u"reelbrief-cli"_s;
    if (const QString beside = QStandardPaths::findExecutable(name, {appDir}); !beside.isEmpty())
        return beside;
    return QStandardPaths::findExecutable(name);
}

namespace {
QString xdgFolder(QStandardPaths::StandardLocation location, const QString &fallbackName)
{
    QString base = QStandardPaths::writableLocation(location);
    if (base.isEmpty())
        base = QDir::home().filePath(fallbackName);
    return QDir(base).filePath(u"ReelBrief"_s);
}
} // namespace

QString defaultSaveFolder()
{
    return xdgFolder(QStandardPaths::DocumentsLocation, u"Documents"_s);
}

QString defaultVideosFolder()
{
    return xdgFolder(QStandardPaths::MoviesLocation, u"Videos"_s);
}

} // namespace brief

BriefRunner::BriefRunner(QObject *parent) : QObject(parent)
{
    m_process.setStandardInputFile(QProcess::nullDevice());
    connect(&m_process, &QProcess::finished, this, [this](int exitCode, QProcess::ExitStatus status) {
        done(status == QProcess::NormalExit && exitCode == 0);
    });
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) // no finished() follows
            done(false);
    });
}

BriefRunner::~BriefRunner()
{
    if (m_process.state() != QProcess::NotRunning) {
        m_process.disconnect(this);
        m_process.kill();
        m_process.waitForFinished(2000);
    }
}

void BriefRunner::start(const brief::Job &job)
{
    m_process.setProgram(job.cli);
    m_process.setArguments(brief::cliArguments(job));
    m_process.start();
}

void BriefRunner::done(bool ok)
{
    emit finished(ok, ok ? brief::parseCliOutput(QString::fromUtf8(m_process.readAllStandardOutput())) : brief::Output{});
}
