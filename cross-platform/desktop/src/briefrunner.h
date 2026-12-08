#pragma once
#include <QByteArray>
#include <QDateTime>
#include <QList>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>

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
    QString cli;        // the reelbrief-cli program
    QString video;      // the finished recording
    QString projectDir; // the save folder: FEEDBACK.md lands in <projectDir>/feedback/<session>/
    QString eventsFile; // events.json; empty = none
    qint64 startEpochMs = 0; // wall clock of the first video frame; 0 = unknown
    bool keepVideo = false;
};

// What reelbrief-cli printed on success.
struct Output {
    QString reportPath; // the FEEDBACK.md
    QString videoPath;  // the kept recording (--keep-video only)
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
// Parses the "Report: <path>" and "Video:  <path>" lines of the CLI's stdout.
Output parseCliOutput(const QString &stdoutText);
// REELBRIEF_CLI (when set it is the only candidate), else next to the app binary, else PATH. Empty when absent.
QString findCli(const QString &appDir);
// ~/Documents/ReelBrief and ~/Videos/ReelBrief (the XDG directories of this user).
QString defaultSaveFolder();
QString defaultVideosFolder();

} // namespace brief

// Runs one reelbrief-cli job at a time. finished() arrives once: ok = the CLI exited with 0.
class BriefRunner : public QObject {
    Q_OBJECT
public:
    explicit BriefRunner(QObject *parent = nullptr);
    ~BriefRunner() override;

    void start(const brief::Job &job);

signals:
    void finished(bool ok, const brief::Output &output);

private:
    void done(bool ok);

    QProcess m_process;
};
