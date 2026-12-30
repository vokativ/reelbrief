#pragma once
#include "winjob.h"
#include <QByteArray>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>
#include <QTemporaryDir>
#include <QTimer>

#include <memory>

// Standalone Video-mode subtitle job runner (`reelbrief-cli subtitles`).
// Keeps one job active at a time, isolates temporary voice files in a private per-job folder,
// and stops the CLI together with any child processes on cancel() or destruction.
namespace subtitles {

struct Job {
    QString cli;      // path to reelbrief-cli
    QString video;    // saved final MP4 path
    QString audio;    // optional separate microphone WAV path (phone fallback)
    QString language; // optional BCP-47 language code
    bool operator==(const Job &) const = default;
};

enum class Outcome {
    Written,
    NoSpeech,
    NoMicrophone,
    ToolsMissing,
    AlreadyExists,
    Failed,
    Cancelled,
};

struct Result {
    Outcome outcome = Outcome::Failed;
    QString path;
    QString tool;
    QString error;
    bool operator==(const Result &) const = default;
};

// Arguments passed to `reelbrief-cli` (without the executable path).
QStringList cliArguments(const Job &job);

// Parses `reelbrief-cli subtitles` JSON stdout / exit state into a typed Result.
Result parseResult(const QByteArray &stdoutBytes, const QByteArray &stderrBytes,
                   int exitCode, bool crashed, bool cancelled);

} // namespace subtitles

class SubtitleRunner : public QObject {
    Q_OBJECT
public:
    explicit SubtitleRunner(QObject *parent = nullptr);
    ~SubtitleRunner() override;

    bool running() const { return m_process.state() != QProcess::NotRunning; }
    subtitles::Job currentJob() const { return m_job; }
    bool wasCancelled() const { return m_cancelled; }

    void start(const subtitles::Job &job);
    void cancel();

    static constexpr int kGraceMs = 3000;

signals:
    void finished(const subtitles::Job &job, const subtitles::Result &result);

private:
    void complete(const subtitles::Result &result);
    void killGroup();

    QProcess m_process;
    QTimer m_escalate;
    std::unique_ptr<QTemporaryDir> m_workTmp;
    subtitles::Job m_job;
    QByteArray m_stdout;
    QByteArray m_stderr;
    WinJob m_winJob;
    qint64 m_group = 0;
    bool m_cancelled = false;
    bool m_finishing = false;
};
