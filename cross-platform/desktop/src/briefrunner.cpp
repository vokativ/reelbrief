#include "briefrunner.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcessEnvironment>
#include <QStandardPaths>
#include <QSet>
#include <QUuid>

#include <algorithm>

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
    if (!job.receiptFile.isEmpty())
        args << u"--receipt"_s << job.receiptFile;
    if (!job.jobId.isEmpty())
        args << u"--job"_s << job.jobId;
    if (!job.audio.isEmpty())
        args << u"--audio"_s << job.audio;
    if (!job.logs.isEmpty())
        args << u"--logs"_s << job.logs;
    if (!job.logFormat.isEmpty())
        args << u"--log-format"_s << job.logFormat;
    if (!job.sourceLabel.isEmpty())
        args << u"--source-label"_s << job.sourceLabel;
    if (!job.language.isEmpty())
        args << u"--language"_s << job.language;
    if (!job.sensitivity.isEmpty())
        args << u"--sensitivity"_s << job.sensitivity;
    if (job.noSubtitles)
        args << u"--no-subtitles"_s;
    if (job.progressJson)
        args << u"--progress-json"_s;
    if (job.keepVideo)
        args << u"--keep-video"_s << u"--keep-copy"_s;
    return args;
}

std::optional<Progress> parseProgressLine(const QByteArray &line)
{
    constexpr QByteArrayView kPrefix = "REELBRIEF_PROGRESS:";
    const QByteArray trimmed = line.trimmed();
    if (!trimmed.startsWith(kPrefix))
        return std::nullopt;
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(trimmed.mid(kPrefix.size()), &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject())
        return std::nullopt;
    const QJsonObject obj = doc.object();
    const int step = obj.value(u"step"_s).toInt(0);
    const int total = obj.value(u"total"_s).toInt(4);
    const QString title = obj.value(u"title"_s).toString();
    const QString detail = obj.value(u"detail"_s).toString();
    if (step <= 0 || total <= 0 || title.isEmpty())
        return std::nullopt;
    return Progress{step, total, title, detail};
}

QByteArray eventsJson(const QList<Flag> &flags, int videoWidth, int videoHeight, const QJsonArray &inputEvents,
                      bool accessibilityLabels)
{
    QList<QJsonObject> all;
    all.reserve(flags.size() + inputEvents.size());
    for (const Flag &flag : flags) {
        all.append(QJsonObject{
            {u"timeSec"_s, qRound64(flag.timeSec * 1000.0) / 1000.0},
            {u"kind"_s, u"flag"_s},
            {u"flagSource"_s, flag.viaKeys ? u"hotkey"_s : u"button"_s},
        });
    }
    for (const QJsonValue &event : inputEvents)
        if (event.isObject())
            all.append(event.toObject());
    // Stable: at the same time a flag stays before the click that came with it.
    std::stable_sort(all.begin(), all.end(), [](const QJsonObject &a, const QJsonObject &b) {
        return a.value(u"timeSec"_s).toDouble() < b.value(u"timeSec"_s).toDouble();
    });
    QJsonArray events;
    for (const QJsonObject &event : std::as_const(all))
        events.append(event);
    QJsonObject log{{u"version"_s, 1}, {u"events"_s, events}};
    if (videoWidth > 0 && videoHeight > 0) {
        log.insert(u"videoWidth"_s, videoWidth);
        log.insert(u"videoHeight"_s, videoHeight);
    }
    if (accessibilityLabels)
        log.insert(u"accessibilityLabels"_s, true);
    return QJsonDocument(log).toJson(QJsonDocument::Compact);
}

QStringList phoneMuxArguments(const QString &video, const QString &micWav, const QString &output)
{
    return {u"-hide_banner"_s, u"-nostdin"_s, u"-loglevel"_s, u"error"_s, u"-y"_s,
            u"-i"_s, video, u"-i"_s, micWav,
            u"-map"_s, u"0:v"_s, u"-map"_s, u"1:a"_s,
            u"-c:v"_s, u"copy"_s, u"-c:a"_s, u"aac"_s,
            u"-metadata:s:a:0"_s, u"title=Microphone"_s,
            u"-metadata:s:a:0"_s, u"handler_name=Microphone"_s,
            output};
}

SessionStats sessionStats(const QString &sessionDir)
{
    SessionStats stats;
    QFile file(QDir(sessionDir).filePath(u"session.json"_s));
    if (!file.open(QIODevice::ReadOnly))
        return stats;
    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject() || !doc.object().value(u"notes"_s).isArray())
        return stats;
    QSet<QString> images;
    for (const QJsonValue &value : doc.object().value(u"notes"_s).toArray()) {
        const QJsonObject note = value.toObject();
        if (note.value(u"isRemoved"_s).toBool())
            continue;
        ++stats.notes;
        if (note.value(u"isFlagged"_s).toBool())
            ++stats.flagged;
        for (const QJsonValue &shotValue : note.value(u"shots"_s).toArray()) {
            const QJsonObject shot = shotValue.toObject();
            for (const QString &key : {u"imagePath"_s, u"beforeImagePath"_s, u"contextImagePath"_s}) {
                const QString path = shot.value(key).toString();
                if (!path.isEmpty())
                    images.insert(path);
            }
        }
    }
    stats.images = int(images.size());
    stats.valid = true;
    return stats;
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

QString uniqueVideoFilePath(const QString &dir, const QString &name)
{
    const QDir d(dir);
    const QFileInfo info(name);
    const QString stem = info.completeBaseName();
    const QString suffix = info.suffix().isEmpty() ? QString() : u"."_s + info.suffix();
    const auto free = [&](const QString &candidateStem) {
        return !QFileInfo::exists(d.filePath(candidateStem + suffix))
               && !QFileInfo::exists(d.filePath(candidateStem + u".srt"_s));
    };
    if (free(stem))
        return d.filePath(name);
    for (int n = 2;; ++n) {
        const QString candidateStem = u"%1_%2"_s.arg(stem).arg(n);
        if (free(candidateStem))
            return d.filePath(candidateStem + suffix);
    }
}

QString cliPath(const QString &path)
{
    QString p = QDir::fromNativeSeparators(path);
    if (p.startsWith(u"//?/UNC/"))
        p = u"//"_s + p.mid(8);
    else if (p.startsWith(u"//?/"))
        p = p.mid(4);
    return QDir::cleanPath(p);
}

QString newJobId()
{
    return QUuid::createUuid().toString(QUuid::WithoutBraces);
}

QStringList sessionFolders(const QString &projectDir)
{
    return QDir(QDir(projectDir).filePath(u"feedback"_s))
        .entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System);
}

namespace {
struct FileIdentity {
    quint64 volume = 0;
    quint8 id[16] = {};
};

#ifdef Q_OS_WIN
// Who a file is, independent of how it is spelled: the volume and the file's id (not a path: the packaged app's
// virtualized view of a folder and its real location are two paths of one file).
bool fileIdentity(const QString &path, FileIdentity *out)
{
    if (path.isEmpty())
        return false;
    const std::wstring native = QDir::toNativeSeparators(path).toStdWString();
    const HANDLE h = ::CreateFileW(native.c_str(), FILE_READ_ATTRIBUTES,
                                   FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
                                   FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    if (h == INVALID_HANDLE_VALUE)
        return false;
    bool ok = false;
    FILE_ID_INFO info;
    if (::GetFileInformationByHandleEx(h, FileIdInfo, &info, sizeof(info))) {
        out->volume = info.VolumeSerialNumber;
        static_assert(sizeof(info.FileId.Identifier) == sizeof(out->id));
        std::copy(std::begin(info.FileId.Identifier), std::end(info.FileId.Identifier), out->id);
        ok = true;
    } else {
        BY_HANDLE_FILE_INFORMATION old;
        if (::GetFileInformationByHandle(h, &old)) {
            out->volume = old.dwVolumeSerialNumber;
            const quint64 index = (quint64(old.nFileIndexHigh) << 32) | old.nFileIndexLow;
            for (int i = 0; i < 8; ++i)
                out->id[i] = quint8(index >> (8 * i));
            ok = true;
        }
    }
    ::CloseHandle(h);
    return ok;
}
#else
bool fileIdentity(const QString &path, FileIdentity *out)
{
    if (path.isEmpty())
        return false;
    struct stat st;
    if (::stat(QFile::encodeName(path).constData(), &st) != 0)
        return false;
    out->volume = quint64(st.st_dev);
    const quint64 inode = quint64(st.st_ino);
    for (int i = 0; i < 8; ++i)
        out->id[i] = quint8(inode >> (8 * i));
    return true;
}
#endif

bool sameIdentity(const FileIdentity &a, const FileIdentity &b)
{
    return a.volume == b.volume && std::equal(std::begin(a.id), std::end(a.id), std::begin(b.id));
}

// `file` lies inside the folder `folder` (at any depth), by the identity of the folders on its way up.
bool isInsideFolder(const QString &file, const QString &folder)
{
    FileIdentity target;
    if (!fileIdentity(folder, &target))
        return false;
    QString dir = QFileInfo(file).canonicalFilePath();
    for (int depth = 0; !dir.isEmpty() && depth < 64; ++depth) {
        const QString parent = QFileInfo(dir).absolutePath();
        if (parent.isEmpty() || parent == dir)
            return false;
        FileIdentity other;
        if (fileIdentity(parent, &other) && sameIdentity(other, target))
            return true;
        dir = parent;
    }
    return false;
}
} // namespace

bool sameFile(const QString &a, const QString &b)
{
    FileIdentity ia, ib;
    return fileIdentity(a, &ia) && fileIdentity(b, &ib) && sameIdentity(ia, ib);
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
    // The session folder sits directly in <projectDir>/feedback: the same folder, whatever the spelling or a
    // virtualized view of it.
    if (!sameFile(session.absolutePath(), QDir(projectDir).filePath(u"feedback"_s)))
        return false;
    const QDateTime earliest = jobStart.addSecs(-2);
    return report.lastModified() >= earliest && report.metadataChangeTime() >= earliest;
}


namespace {
// Both files hold the same bytes. Reads them in chunks, so a long recording is never in memory at once. `stop`
// (any thread) ends it at the next chunk, with "not the same".
bool sameContents(const QString &a, const QString &b, const std::atomic_bool *stop)
{
    QFile fa(a), fb(b);
    if (!fa.open(QIODevice::ReadOnly) || !fb.open(QIODevice::ReadOnly) || fa.size() != fb.size())
        return false;
    constexpr qint64 kChunk = 1 << 20;
    QByteArray bufA(kChunk, Qt::Uninitialized), bufB(kChunk, Qt::Uninitialized);
    const auto fill = [](QFile &file, QByteArray &buf) -> qint64 {
        qint64 got = 0;
        while (got < buf.size()) {
            const qint64 n = file.read(buf.data() + got, buf.size() - got);
            if (n < 0)
                return -1;
            if (n == 0)
                break;
            got += n;
        }
        return got;
    };
    for (;;) {
        if (stop && stop->load(std::memory_order_relaxed))
            return false;
        const qint64 na = fill(fa, bufA), nb = fill(fb, bufB);
        if (na < 0 || na != nb || QByteArrayView(bufA.constData(), na) != QByteArrayView(bufB.constData(), nb))
            return false;
        if (na < kChunk)
            return true;
    }
}

constexpr qint64 kMaxReceiptBytes = 4 << 20; // a receipt is a few lines and the prompt

// `<session>/.reelbrief-job` holds exactly the job id: no link, no newline, no other byte.
bool sessionIsClaimedFor(const QString &session, const QString &jobId)
{
    const QFileInfo marker(session + u'/' + QLatin1StringView(kJobMarker));
    const QByteArray want = jobId.toUtf8();
    if (want.isEmpty() || marker.isSymLink() || !marker.isFile() || marker.size() != want.size())
        return false;
    QFile file(marker.filePath());
    return file.open(QIODevice::ReadOnly) && file.readAll() == want;
}
} // namespace

Verdict verifyReceipt(const ReceiptCheck &check)
{
    Verdict v;
    const auto reject = [&v](const QString &why) {
        v.why = why;
        return v;
    };

    const auto stopped = [&check] { return check.stop && check.stop->load(std::memory_order_relaxed); };
    if (stopped())
        return reject(u"it was stopped"_s);
    if (check.jobId.isEmpty())
        return reject(u"no job id was given to the notes tool"_s);

    // The receipt itself: a regular file the CLI wrote, in version 2.
    const QFileInfo receiptInfo(check.receiptFile);
    if (check.receiptFile.isEmpty() || !receiptInfo.isFile() || receiptInfo.isSymLink() || receiptInfo.size() <= 0
        || receiptInfo.size() > kMaxReceiptBytes)
        return reject(u"there is no receipt"_s);
    QFile receiptFile(check.receiptFile);
    if (!receiptFile.open(QIODevice::ReadOnly))
        return reject(u"the receipt cannot be read"_s);
    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(receiptFile.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject())
        return reject(u"the receipt is not JSON"_s);
    const QJsonObject obj = doc.object();
    const QJsonValue version = obj.value(u"version"_s);
    if (!version.isDouble() || version.toInt(-1) != 2)
        return reject(u"the receipt is not version 2"_s);
    for (const QString &key : {u"input"_s, u"session"_s, u"report"_s, u"prompt"_s, u"job"_s})
        if (!obj.value(key).isString())
            return reject(u"the receipt has no %1"_s.arg(key));
    const QJsonValue videoValue = obj.value(u"video"_s); // a path, or null; anything else names no video

    Receipt &r = v.receipt;
    r.input = cliPath(obj.value(u"input"_s).toString());
    r.session = cliPath(obj.value(u"session"_s).toString());
    r.report = cliPath(obj.value(u"report"_s).toString());
    r.video = videoValue.isString() ? cliPath(videoValue.toString()) : QString();
    r.prompt = obj.value(u"prompt"_s).toString().trimmed();
    r.job = obj.value(u"job"_s).toString();
    if (const QJsonValue subErr = obj.value(u"subtitleError"_s); subErr.isString())
        r.subtitleError = subErr.toString();
    if (r.job != check.jobId)
        return reject(u"the receipt is about another job"_s);
    if (r.prompt.isEmpty())
        return reject(u"the receipt has no prompt"_s);

    // It is about this recording ...
    if (!QDir::isAbsolutePath(r.input))
        return reject(u"the receipt's recording is not an absolute path"_s);
    if (!sameFile(r.input, check.source))
        return reject(u"the receipt is about another recording"_s);

    // ... and its report is the FEEDBACK.md of a session folder this job made.
    if (!QDir::isAbsolutePath(r.session) || !QDir::isAbsolutePath(r.report) || r.report != r.session + u"/FEEDBACK.md"_s)
        return reject(u"the receipt's report is not the FEEDBACK.md of its session"_s);
    if (!reportIsFromThisJob(check.projectDir, r.report, check.sessionsBefore, check.jobStart))
        return reject(u"the report is not a new session's FEEDBACK.md"_s);
    // The session folder itself says which run claimed it: a receipt can name its own job and still point at the
    // folder another run made.
    if (!sessionIsClaimedFor(r.session, check.jobId))
        return reject(u"the session folder was not made for this job"_s);
    QFile report(r.report);
    if (QFileInfo(r.report).size() <= 0 || !report.open(QIODevice::ReadOnly) || report.read(1).isEmpty())
        return reject(u"the report is empty or cannot be read"_s);
    v.notes = true;

    if (!check.wantVideo) {
        v.complete = true;
        return v;
    }

    // Brief + Video: a copy of the recording inside the session.
    if (r.video.isEmpty() || !QDir::isAbsolutePath(r.video))
        return reject(u"the receipt names no kept video"_s);
    const QFileInfo kept(r.video);
    if (kept.isSymLink() || !kept.isFile() || kept.size() <= 0)
        return reject(u"the kept video is not a file"_s);
    if (!isInsideFolder(r.video, r.session))
        return reject(u"the kept video is not inside the session folder"_s);
    const QFileInfo original(check.source);
    if (!original.isFile() || sameFile(r.video, check.source))
        return reject(u"the kept video is the recording itself"_s);
    // With a separate audio file the kept video is the CLI's combined .mov (a new file): there are no bytes to compare.
    // Otherwise it is the recording's own copy, and holds exactly its bytes.
    if (!check.separateAudio && (kept.size() != original.size() || !sameContents(r.video, check.source, check.stop)))
        return reject(stopped() ? u"it was stopped"_s : u"the kept video differs from the recording"_s);
    if (stopped())
        return reject(u"it was stopped"_s);
    v.video = true;
    v.complete = true;
    return v;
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
    m_process.setStandardOutputFile(QProcess::nullDevice()); // the receipt is the answer: nobody reads (or buffers) stdout
#ifdef Q_OS_WIN
    m_process.setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NO_WINDOW;
    });
#else
    // Its own process group: cancel() can then stop the CLI together with everything it started.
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
        m_job.assign(m_group);
#endif
    });
    connect(&m_process, &QProcess::readyReadStandardError, this, &BriefRunner::consumeStderr);
    connect(&m_process, &QProcess::finished, this, [this](int exitCode, QProcess::ExitStatus status) {
        m_escalate.stop();
        consumeStderr();
        if (m_cancelled || status != QProcess::NormalExit || exitCode != 0)
            killGroup(); // clean up lingering workers on cancel or crash/error before removing work dir
        else
            m_job.close();
        m_group = 0;
        if (m_workTmp) {
#ifdef Q_OS_WIN
            for (int i = 0; i < 10 && !m_workTmp->remove(); ++i)
                Sleep(20);
#endif
            m_workTmp.reset();
        }
        done(!m_cancelled && status == QProcess::NormalExit && exitCode == 0);
    });
    connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) { // no finished() follows
            m_escalate.stop();
            m_job.close();
            m_group = 0;
            m_workTmp.reset();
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
    m_job.close();
    m_workTmp.reset();
}

void BriefRunner::start(const brief::Job &job)
{
    m_cancelled = false;
    m_group = 0;
    m_errBuf.clear();
#ifdef Q_OS_WIN
    m_job.create();
#endif
    m_workTmp = std::make_unique<QTemporaryDir>();
    if (!m_workTmp->isValid()) {
        m_job.close();
        m_workTmp.reset();
        QTimer::singleShot(0, this, [this] { done(false); });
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
    m_process.setArguments(brief::cliArguments(job));
    m_process.start();
}

void BriefRunner::consumeStderr()
{
    m_errBuf += m_process.readAllStandardError();
    for (;;) {
        const qsizetype nl = m_errBuf.indexOf('\n');
        if (nl < 0)
            break;
        const QByteArray line = m_errBuf.left(nl);
        m_errBuf.remove(0, nl + 1);
        if (const auto progress = brief::parseProgressLine(line))
            emit progressChanged(progress->step, progress->total, progress->title, progress->detail);
    }
    if (m_errBuf.size() > 65536)
        m_errBuf.remove(0, m_errBuf.size() - 65536);
}

void BriefRunner::cancel()
{
    if (m_process.state() == QProcess::NotRunning || m_cancelled)
        return;
    m_cancelled = true;
#ifdef Q_OS_WIN
    if (m_job.isValid())
        m_job.terminateAndClose();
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

void BriefRunner::killGroup()
{
#ifdef Q_OS_WIN
    m_job.terminateAndClose();
#else
    if (m_group > 0)
        ::kill(-pid_t(m_group), SIGKILL); // nobody left: harmless
#endif
}

void BriefRunner::done(bool ok)
{
    emit finished(ok);
}
