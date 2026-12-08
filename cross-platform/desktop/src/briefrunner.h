#pragma once
#include <atomic>
#include <QByteArray>
#include <QDateTime>
#include <QList>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>
#include <QTimer>

// What happens after a recording: the Rust engine (`reelbrief-cli`) turns the recording into the brief. It runs
// as its own program, never linked, so a crash or a missing tool cannot take the recorder down with it.
namespace brief {

// A flag the app recorded, in seconds from the first video frame.
struct Flag {
    double timeSec = 0;
    bool viaKeys = false; // hotkey / control socket; false = a button
    bool operator==(const Flag &) const = default;
};

struct Job {
    QString cli;         // the reelbrief-cli program
    QString video;       // the finished recording
    QString projectDir;  // the save folder: FEEDBACK.md lands in <projectDir>/feedback/<session>/
    QString eventsFile;  // events.json; empty = none
    QString receiptFile; // where the CLI writes its receipt when, and only when, it succeeded (--receipt); empty = none
    QString jobId;       // --job: this run's own id (see newJobId); the CLI stamps its session folder and receipt with it; empty = none
    qint64 startEpochMs = 0; // wall clock of the first video frame; 0 = unknown
    // Brief + Video: the CLI copies the recording into the session folder (--keep-video --keep-copy). It never moves
    // or deletes the recording itself: that is the app's decision, once the copy is verified.
    bool keepVideo = false;
};

// What the CLI's receipt (version 2) says. Paths are absolute, with forward slashes.
struct Receipt {
    QString input;   // the recording it worked from
    QString session; // <projectDir>/feedback/<session>
    QString report;  // <session>/FEEDBACK.md
    QString video;   // the copy kept inside the session (Brief + Video); empty = none
    QString prompt;  // the AI prompt: where the AI finds the notes and screenshots
    QString job;     // the job id the CLI was given
};

// reelbrief-cli's arguments (without the program name).
QStringList cliArguments(const Job &job);
// The `events.json` the CLI reads (RecordingEventLog in reelbrief-core): the flags with their times. The video
// size is left out when it is 0 (it only matters for click positions).
QByteArray eventsJson(const QList<Flag> &flags, int videoWidth = 0, int videoHeight = 0);
// Mac naming: ReelBrief_<yyyy-MM-dd_HH-mm-ss>.mp4
QString videoFileName(const QDateTime &time);
// `name` in `dir`; when that exists already `name_2.ext`, `name_3.ext`, ...
QString uniqueFilePath(const QString &dir, const QString &name);
// A path as the CLI writes it, in the form the app uses: forward slashes, cleaned, and without the `\\?\` prefix
// that Windows gives canonical paths.
QString cliPath(const QString &path);
// A fresh id for one CLI run: a UUID without braces (letters, digits and dashes only, as `--job` wants).
QString newJobId();
// The file inside a session folder in which the CLI records the job it claimed that folder for.
inline constexpr auto kJobMarker = ".reelbrief-job";
// The names inside <projectDir>/feedback right now: taken before a job, they tell which session folder is new.
QStringList sessionFolders(const QString &projectDir);
// True only when `reportPath` is the FEEDBACK.md of a session folder this job created: a regular file inside a
// folder directly under <projectDir>/feedback that is no link and not `latest`, that was not there before the job
// (`sessionsBefore`), and written at or after `jobStart` (2 s of clock slack for file systems).
bool reportIsFromThisJob(const QString &projectDir, const QString &reportPath, const QStringList &sessionsBefore,
                         const QDateTime &jobStart);
// What the app checks before it believes a CLI run (all of it must hold, otherwise the recording stays).
struct ReceiptCheck {
    QString receiptFile;       // what the CLI was told to write (--receipt)
    QString source;            // the recording the CLI was given
    QString projectDir;        // the save folder
    QStringList sessionsBefore; // sessionFolders(projectDir) from before the job
    QDateTime jobStart;
    QString jobId;             // what the CLI was given (--job): the receipt and the session folder must both carry it
    // Set (from any thread) to give up: the byte comparison stops at its next chunk and the verdict is never complete.
    const std::atomic_bool *stop = nullptr;
    bool wantVideo = false;    // Brief + Video: the receipt must name a kept copy
};
struct Verdict {
    Receipt receipt;
    // The receipt is version 2, names this recording and this job, and its report is the non-empty FEEDBACK.md of a
    // session folder directly under <projectDir>/feedback that this job created and that carries this job's id in
    // `.reelbrief-job`.
    bool notes = false;
    // (wantVideo) the kept video is a regular file inside that session folder, not the recording itself, and holds
    // exactly the recording's bytes.
    bool video = false;
    bool complete = false; // notes && (video || !wantVideo): only then may the recording and its events go
    QString why;           // the first thing that was wrong; for logs and tests
};
// Reads and checks the receipt. Reads the whole kept video once (streamed), so call it off the UI thread.
Verdict verifyReceipt(const ReceiptCheck &check);
// REELBRIEF_CLI (when set it is the only candidate), else next to the app binary, else PATH. Empty when absent.
QString findCli(const QString &appDir);
// ~/Documents/ReelBrief and ~/Videos/ReelBrief (the XDG directories of this user).
QString defaultSaveFolder();
QString defaultVideosFolder();

} // namespace brief

// Runs one reelbrief-cli job at a time. finished() arrives once: ok = the CLI exited with 0. That alone proves
// nothing: what it made is known only from its receipt (brief::verifyReceipt).
// On Unix the CLI runs in its own process group, so cancel() reaches whatever it started too.
class BriefRunner : public QObject {
    Q_OBJECT
public:
    explicit BriefRunner(QObject *parent = nullptr);
    ~BriefRunner() override;

    void start(const brief::Job &job);
    bool running() const { return m_process.state() != QProcess::NotRunning; }
    // Stops the CLI and its children: SIGTERM to the group, SIGKILL after kGraceMs (Windows: the CLI is killed
    // at once). finished(false) follows when it is gone; wasCancelled() is true while that is delivered.
    void cancel();
    bool wasCancelled() const { return m_cancelled; }

    static constexpr int kGraceMs = 3000;

signals:
    void finished(bool ok);

private:
    void done(bool ok);
    void killGroup();

    QProcess m_process;
    QTimer m_escalate;
    qint64 m_group = 0; // process group of a cancelled CLI (Unix)
    bool m_cancelled = false;
};
