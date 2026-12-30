#include "subtitlerunner.h"

#include <QJsonDocument>
#include <QJsonObject>
#include <QProcessEnvironment>

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <csignal>
#include <sys/types.h>
#include <unistd.h>
#endif

using namespace Qt::StringLiterals;

namespace subtitles {

namespace {
QString lastLine(const QByteArray &bytes)
{
    const QList<QByteArray> lines = bytes.trimmed().split('\n');
    const QString line = lines.isEmpty() ? QString() : QString::fromUtf8(lines.last()).trimmed();
    return line.size() > 240 ? line.left(240) + u"\u2026"_s : line;
}
} // namespace

QStringList cliArguments(const Job &job)
{
    QStringList args{u"subtitles"_s, job.video};
    if (!job.audio.isEmpty())
        args << u"--audio"_s << job.audio;
    if (!job.language.isEmpty())
        args << u"--language"_s << job.language;
    return args;
}

Result parseResult(const QByteArray &stdoutBytes, const QByteArray &stderrBytes,
                   int exitCode, bool crashed, bool cancelled)
{
    Result res;
    if (cancelled) {
        res.outcome = Outcome::Cancelled;
        return res;
    }
    if (crashed || exitCode != 0) {
        res.outcome = Outcome::Failed;
        res.error = lastLine(stderrBytes);
        return res;
    }
    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(stdoutBytes.trimmed(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        res.outcome = Outcome::Failed;
        res.error = u"The subtitle tool returned an unreadable reply."_s;
        return res;
    }
    const QJsonObject obj = doc.object();
    const QString outcome = obj.value(u"outcome"_s).toString();
    if (outcome == u"written") {
        res.outcome = Outcome::Written;
        res.path = obj.value(u"path"_s).toString();
    } else if (outcome == u"noSpeech") {
        res.outcome = Outcome::NoSpeech;
    } else if (outcome == u"noMicrophone") {
        res.outcome = Outcome::NoMicrophone;
    } else if (outcome == u"toolsMissing") {
        res.outcome = Outcome::ToolsMissing;
        res.tool = obj.value(u"tool"_s).toString();
    } else if (outcome == u"alreadyExists") {
        res.outcome = Outcome::AlreadyExists;
        res.path = obj.value(u"path"_s).toString();
    } else {
        res.outcome = Outcome::Failed;
        res.error = u"The subtitle tool returned an unknown reply."_s;
    }
    return res;
}

} // namespace subtitles

SubtitleRunner::SubtitleRunner(QObject *parent) : QObject(parent)
{
    m_process.setStandardInputFile(QProcess::nullDevice());
#ifdef Q_OS_WIN
    m_process.setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NO_WINDOW;
    });
#else
    m_process.setChildProcessModifier([] { ::setpgid(0, 0); });
#endif
    m_escalate.setSingleShot(true);
    connect(&m_escalate, &QTimer::timeout, this, [this] {
        killGroup();
        m_process.kill();
    });
    connect(&m_process, &QProcess::started, this, [this] {
        m_group = m_process.processId();
#ifdef Q_OS_WIN
        m_winJob.assign(m_group);
#endif
    });
    connect(&m_process, &QProcess::readyReadStandardOutput, this, [this] {
        m_stdout += m_process.readAllStandardOutput();
    });
    connect(&m_process, &QProcess::readyReadStandardError, this, [this] {
        m_stderr += m_process.readAllStandardError();
        if (m_stderr.size() > 65536)
            m_stderr.remove(0, m_stderr.size() - 65536);
    });
    connect(&m_process, &QProcess::finished, this, [this](int exitCode, QProcess::ExitStatus status) {
        m_escalate.stop();
        m_stdout += m_process.readAllStandardOutput();
        m_stderr += m_process.readAllStandardError();
        if (m_cancelled || status != QProcess::NormalExit || exitCode != 0)
            killGroup();
        else
            m_winJob.close();
        m_group = 0;
        complete(subtitles::parseResult(m_stdout, m_stderr, exitCode,
                                        status != QProcess::NormalExit, m_cancelled));
    });
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && !m_finishing) {
            m_escalate.stop();
            m_winJob.close();
            m_group = 0;
            subtitles::Result res;
            res.outcome = m_cancelled ? subtitles::Outcome::Cancelled : subtitles::Outcome::Failed;
            res.error = m_cancelled ? QString() : u"The subtitle tool could not be started."_s;
            complete(res);
        }
    });
}

SubtitleRunner::~SubtitleRunner()
{
    if (m_process.state() != QProcess::NotRunning) {
        m_process.disconnect(this);
        m_group = m_process.processId();
        killGroup();
        m_process.kill();
        m_process.waitForFinished(2000);
    }
    m_winJob.close();
    m_workTmp.reset();
}

void SubtitleRunner::start(const subtitles::Job &job)
{
    if (running())
        return;
    m_job = job;
    m_stdout.clear();
    m_stderr.clear();
    m_cancelled = false;
    m_finishing = false;
    m_group = 0;
#ifdef Q_OS_WIN
    m_winJob.create();
#endif

    m_workTmp = std::make_unique<QTemporaryDir>();
    if (!m_workTmp->isValid()) {
        m_winJob.close();
        m_workTmp.reset();
        QTimer::singleShot(0, this, [this] {
            subtitles::Result res;
            res.outcome = subtitles::Outcome::Failed;
            res.error = u"Could not create a private temporary folder for subtitles."_s;
            complete(res);
        });
        return;
    }
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
#ifdef Q_OS_WIN
    env.insert(u"TMP"_s, m_workTmp->path());
    env.insert(u"TEMP"_s, m_workTmp->path());
#else
    env.insert(u"TMPDIR"_s, m_workTmp->path());
#endif
    m_process.setProcessEnvironment(env);
    m_process.setProgram(job.cli);
    m_process.setArguments(subtitles::cliArguments(job));
    m_process.start();
}

void SubtitleRunner::cancel()
{
    if (m_process.state() == QProcess::NotRunning || m_cancelled)
        return;
    m_cancelled = true;
#ifdef Q_OS_WIN
    if (m_winJob.isValid())
        m_winJob.terminateAndClose();
    else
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

void SubtitleRunner::killGroup()
{
#ifdef Q_OS_WIN
    m_winJob.terminateAndClose();
#else
    if (m_group > 0)
        ::kill(-pid_t(m_group), SIGKILL);
#endif
}

void SubtitleRunner::complete(const subtitles::Result &result)
{
    if (m_finishing)
        return;
    m_finishing = true;
    const subtitles::Job finishedJob = m_job;
    m_job = {};
    if (m_workTmp) {
#ifdef Q_OS_WIN
        for (int i = 0; i < 10 && !m_workTmp->remove(); ++i)
            Sleep(20);
#endif
        m_workTmp.reset();
    }
    m_finishing = false;
    emit finished(finishedJob, result);
}
