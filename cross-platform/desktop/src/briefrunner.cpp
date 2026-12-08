#include "briefrunner.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>

#ifndef Q_OS_WIN
#include <csignal>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#endif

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
    const QStringList lines = stdoutText.split(u'\n');
    for (qsizetype i = 0; i < lines.size(); ++i) {
        const QString line = lines.at(i).trimmed();
        // The prompt is free text: it ends the lines that count, and nothing in it is a path.
        if (line == u"AI Prompt:") {
            out.prompt = lines.mid(i + 1).join(u'\n').trimmed();
            break;
        }
        // The first of each counts.
        // Paths come back the way the app writes them: forward slashes (the CLI prints native ones on Windows).
        if (line.startsWith(u"Report:") && out.reportPath.isEmpty())
            out.reportPath = QDir::cleanPath(QDir::fromNativeSeparators(line.mid(7).trimmed()));
        else if (line.startsWith(u"Video:") && out.videoPath.isEmpty())
            out.videoPath = QDir::cleanPath(QDir::fromNativeSeparators(line.mid(6).trimmed()));
    }
    return out;
}

QStringList sessionFolders(const QString &projectDir)
{
    return QDir(QDir(projectDir).filePath(u"feedback"_s))
        .entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System);
}

bool reportIsFromThisJob(const QString &projectDir, const QString &reportPath, const QStringList &sessionsBefore,
                         const QDateTime &jobStart)
{
    if (reportPath.isEmpty())
        return false;
    const QFileInfo report(reportPath);
    if (report.fileName() != u"FEEDBACK.md" || report.isSymLink() || !report.isFile())
        return false;
    const QFileInfo session(report.absolutePath());
    const QString name = session.fileName();
    if (name.isEmpty() || name == u"latest" || session.isSymLink() || !session.isDir() || sessionsBefore.contains(name))
        return false;
    const QString root = QDir(QDir(projectDir).filePath(u"feedback"_s)).canonicalPath();
    if (root.isEmpty() || QDir(session.absolutePath()).canonicalPath() != root)
        return false;
    const QDateTime earliest = jobStart.addSecs(-2);
    return report.lastModified() >= earliest && report.metadataChangeTime() >= earliest;
}

namespace {
bool sameFile(const QString &a, const QString &b)
{
#ifndef Q_OS_WIN
    struct stat sa, sb;
    if (::stat(QFile::encodeName(a).constData(), &sa) == 0 && ::stat(QFile::encodeName(b).constData(), &sb) == 0)
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
#endif
    const QString ca = QFileInfo(a).canonicalFilePath();
    return !ca.isEmpty() && ca == QFileInfo(b).canonicalFilePath();
}
} // namespace

bool keptVideoIsValid(const QString &keptPath, const QString &source)
{
    if (keptPath.isEmpty())
        return false;
    const QFileInfo kept(keptPath);
    if (!kept.isFile() || kept.size() <= 0)
        return false;
    const QFileInfo original(source);
    if (!original.exists())
        return true; // moved away by the CLI: the kept file is all there is
    return !sameFile(keptPath, source) && kept.size() == original.size();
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
#ifndef Q_OS_WIN
    // Its own process group: cancel() can then stop the CLI together with everything it started.
    m_process.setChildProcessModifier([] { ::setpgid(0, 0); });
#endif
    m_escalate.setSingleShot(true);
    connect(&m_escalate, &QTimer::timeout, this, [this] {
        killGroup();
        m_process.kill();
    });
    connect(&m_process, &QProcess::finished, this, [this](int exitCode, QProcess::ExitStatus status) {
        m_escalate.stop();
        if (m_cancelled)
            killGroup(); // whatever the CLI left running goes with it
        done(!m_cancelled && status == QProcess::NormalExit && exitCode == 0);
    });
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) { // no finished() follows
            m_escalate.stop();
            done(false);
        }
    });
}

BriefRunner::~BriefRunner()
{
    if (m_process.state() != QProcess::NotRunning) {
        m_process.disconnect(this);
        m_group = m_process.processId();
        killGroup();
        m_process.kill();
        m_process.waitForFinished(2000);
    }
}

void BriefRunner::start(const brief::Job &job)
{
    m_cancelled = false;
    m_group = 0;
    m_process.setProgram(job.cli);
    m_process.setArguments(brief::cliArguments(job));
    m_process.start();
}

void BriefRunner::cancel()
{
    if (m_process.state() == QProcess::NotRunning || m_cancelled)
        return;
    m_cancelled = true;
#ifdef Q_OS_WIN
    m_process.kill();
#else
    m_group = m_process.processId();
    if (m_group > 0)
        ::kill(-pid_t(m_group), SIGTERM);
    else
        m_process.terminate();
    m_escalate.start(kGraceMs);
#endif
}

void BriefRunner::killGroup()
{
#ifndef Q_OS_WIN
    if (m_group > 0)
        ::kill(-pid_t(m_group), SIGKILL); // nobody left: harmless
#endif
}

void BriefRunner::done(bool ok)
{
    emit finished(ok, ok ? brief::parseCliOutput(QString::fromUtf8(m_process.readAllStandardOutput())) : brief::Output{});
}
