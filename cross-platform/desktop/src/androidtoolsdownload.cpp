#include "androidtoolsdownload.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QStandardPaths>
#include <QUuid>

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

using namespace Qt::StringLiterals;

namespace androidtools {

namespace {
QString exeName(const QString &base)
{
#ifdef Q_OS_WIN
    return base + u".exe"_s;
#else
    return base;
#endif
}

QString hashFileSha256Hex(const QString &filePath, qint64 *outSize)
{
    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    if (outSize)
        *outSize = file.size();
    QCryptographicHash hasher(QCryptographicHash::Sha256);
    if (!hasher.addData(&file))
        return {};
    return QString::fromLatin1(hasher.result().toHex());
}
} // namespace

Archive pinnedArchive()
{
#if defined(Q_PROCESSOR_ARM_64)
    return Archive{
        QLatin1StringView(kPinnedVersion),
        QUrl(u"https://github.com/Genymobile/scrcpy/releases/download/v5.2/scrcpy-winarm64-v5.2.zip"_s),
        QByteArray::fromHex("c29af4472dc33d1258188de00f576f8237b654a14e32593b04552bfa3b6c97d4"),
        10030034,
        10,
    };
#else
    return Archive{
        QLatin1StringView(kPinnedVersion),
        QUrl(u"https://github.com/Genymobile/scrcpy/releases/download/v5.2/scrcpy-win64-v5.2.zip"_s),
        QByteArray::fromHex("f5f70ed1f7fa09577f1b6d79743623bfd52f325c5e4d3c37eec6771d8234e0fa"),
        11573683,
        11,
    };
#endif
}

bool isInstalled(const QString &dir)
{
    if (dir.isEmpty())
        return false;
    const QDir d(dir);
    const QFileInfo adb(d.filePath(exeName(u"adb"_s)));
    const QFileInfo scrcpy(d.filePath(exeName(u"scrcpy"_s)));
    const QFileInfo server(d.filePath(u"scrcpy-server"_s));
    return adb.isFile() && adb.size() > 0
           && scrcpy.isFile() && scrcpy.size() > 0
           && server.isFile() && server.size() > 0;
}

QString verifyArchive(const QString &filePath, const Archive &archive)
{
    if (archive.sha256.size() != 32)
        return QObject::tr("The Android helper download configuration is invalid.");
    qint64 size = 0;
    const QString actualHex = hashFileSha256Hex(filePath, &size);
    if (actualHex.isEmpty())
        return QObject::tr("Could not read the downloaded Android helper archive.");
    if (archive.bytes > 0 && size != archive.bytes) {
        return QObject::tr("The downloaded Android helper was incomplete or unexpected in size. It was discarded.");
    }
    const QString expectedHex = QString::fromLatin1(archive.sha256.toHex());
    if (actualHex.compare(expectedHex, Qt::CaseInsensitive) != 0) {
        return QObject::tr("The downloaded Android helper did not match its safety checksum (%1\u2026 vs %2\u2026). It was discarded.")
            .arg(actualHex.left(12), expectedHex.left(12));
    }
    return {};
}

QString verifyExtractedDir(const QString &stagingDir)
{
    const QDir d(stagingDir);
    for (const QString &bin : {exeName(u"adb"_s), exeName(u"scrcpy"_s)}) {
        const QFileInfo info(d.filePath(bin));
        if (!info.isFile() || info.size() <= 0)
            return QObject::tr("The Android helper archive was missing '%1'.").arg(bin);
    }
    const QFileInfo server(d.filePath(u"scrcpy-server"_s));
    if (!server.isFile() || server.size() <= 0)
        return QObject::tr("The Android helper archive was missing 'scrcpy-server'.");
    return {};
}

QString swapIntoPlace(const QString &stagingDir, const QString &targetDir)
{
    const QString cleanTarget = QDir::cleanPath(targetDir);
    const QString cleanStaging = QDir::cleanPath(stagingDir);
    const QFileInfo targetInfo(cleanTarget);
    const QDir parent = targetInfo.dir();
    if (!parent.exists() && !parent.mkpath(u"."_s))
        return QObject::tr("Could not create the Android helper folder.");

    QDir dir;
    const QString backupDir = parent.filePath(u".android-backup-%1"_s.arg(QUuid::createUuid().toString(QUuid::Id128)));
    const bool hadExisting = QFileInfo::exists(cleanTarget);
    if (hadExisting) {
        if (!dir.rename(cleanTarget, backupDir))
            return QObject::tr("Could not replace the existing Android helper folder. Close any running phone recording and try again.");
    }
    if (!dir.rename(cleanStaging, cleanTarget)) {
        if (hadExisting && !QFileInfo::exists(cleanTarget))
            dir.rename(backupDir, cleanTarget);
        return QObject::tr("Could not move the Android helper into place.");
    }
    if (hadExisting)
        QDir(backupDir).removeRecursively();
    return {};
}

QString tarExecutable()
{
#ifdef Q_OS_WIN
    const QString winDir = qEnvironmentVariable("SystemRoot", u"C:\\Windows"_s);
    const QString sysTar = QDir(winDir).filePath(u"System32/tar.exe"_s);
    if (QFileInfo::exists(sysTar))
        return sysTar;
#endif
    return QStandardPaths::findExecutable(u"tar"_s);
}

QStringList tarExtractArguments(const QString &zipPath, const QString &stagingDir)
{
    return {u"-xf"_s, zipPath, u"--strip-components=1"_s, u"-C"_s, stagingDir};
}

} // namespace androidtools

AndroidToolsDownload::AndroidToolsDownload(const androidtools::Archive &archive, const QString &targetDir,
                                           QObject *parent)
    : QObject(parent), m_archive(archive), m_targetDir(QDir::cleanPath(targetDir))
{
}

AndroidToolsDownload::~AndroidToolsDownload()
{
    cancel();
    cleanupTemp();
}

void AndroidToolsDownload::start()
{
    if (m_reply || m_tar || m_finished)
        return;

    const QFileInfo targetInfo(m_targetDir);
    if (!targetInfo.dir().mkpath(u"."_s)) {
        complete(tr("Could not create the folder for the Android helper."));
        return;
    }

    m_tempDir = std::make_unique<QTemporaryDir>();
    if (!m_tempDir->isValid()) {
        complete(tr("Could not create a temporary folder for the Android helper download."));
        return;
    }

    m_zipPath = m_tempDir->filePath(u"scrcpy.zip"_s);
    m_zipFile = std::make_unique<QFile>(m_zipPath);
    if (!m_zipFile->open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        complete(tr("Could not save the Android helper download. Check folder permissions and free space."));
        return;
    }

    m_bytesWritten = 0;
    m_hash.reset();
    m_error.clear();
    m_percent = 0;
    emit progress(0);

    QNetworkRequest request(m_archive.url);
    request.setTransferTimeout(60000);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setRawHeader("User-Agent", "ReelBrief-Desktop");
    m_reply = m_network.get(request);
    m_reply->setReadBufferSize(1024 * 1024);
    connect(m_reply, &QNetworkReply::readyRead, this, &AndroidToolsDownload::onReadyRead);
    connect(m_reply, &QNetworkReply::finished, this, &AndroidToolsDownload::onDownloadFinished);
}

void AndroidToolsDownload::cancel()
{
    if (m_finished || m_cancelled)
        return;
    m_cancelled = true;
    if (m_reply)
        m_reply->abort();
    if (m_tar && m_tar->state() != QProcess::NotRunning) {
        m_tar->kill();
        m_tar->waitForFinished(1000);
    }
    if (!m_reply && !m_tar)
        complete({});
}

void AndroidToolsDownload::onReadyRead()
{
    if (!m_reply || !m_zipFile || m_cancelled)
        return;
    const QByteArray chunk = m_reply->readAll();
    if (chunk.isEmpty())
        return;

    const qint64 limit = m_archive.bytes > 0 ? m_archive.bytes : androidtools::kMaxBytes;
    if (chunk.size() > limit - m_bytesWritten) {
        m_error = tr("The Android helper download is larger than expected. Please try again.");
        m_reply->abort();
        return;
    }
    if (m_zipFile->write(chunk) != chunk.size()) {
        m_error = tr("Could not save the Android helper download. Check available disk space.");
        m_reply->abort();
        return;
    }
    m_hash.addData(chunk);
    m_bytesWritten += chunk.size();

    if (limit > 0) {
        // Reserve 90..100% for checksum check & extraction.
        const int percent = qBound(0, int(90 * m_bytesWritten / limit), 90);
        if (percent != m_percent) {
            m_percent = percent;
            emit progress(percent);
        }
    }
}

void AndroidToolsDownload::onDownloadFinished()
{
    QNetworkReply *reply = m_reply;
    m_reply = nullptr;
    if (!reply)
        return;

    if (m_cancelled) {
        reply->deleteLater();
        complete({});
        return;
    }

    if (m_error.isEmpty() && reply->bytesAvailable() > 0)
        onReadyRead();

    const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const QNetworkReply::NetworkError netErr = reply->error();
    reply->deleteLater();

    if (m_zipFile) {
        m_zipFile->flush();
        m_zipFile->close();
        m_zipFile.reset();
    }

    if (m_error.isEmpty() && status > 0 && (status < 200 || status >= 300))
        m_error = tr("Android helper download failed (HTTP %1).").arg(status);
    if (m_error.isEmpty() && netErr != QNetworkReply::NoError)
        m_error = tr("Download interrupted. Check your internet connection and try again.");
    if (m_error.isEmpty() && m_archive.bytes > 0 && m_bytesWritten != m_archive.bytes)
        m_error = tr("The Android helper download was incomplete. Please try again.");
    if (m_error.isEmpty() && m_hash.result() != m_archive.sha256)
        m_error = tr("The downloaded Android helper did not match its safety checksum. It was discarded.");

    if (!m_error.isEmpty()) {
        complete(m_error);
        return;
    }

    m_percent = 92;
    emit progress(92);
    startExtract();
}

void AndroidToolsDownload::startExtract()
{
    const QString tar = androidtools::tarExecutable();
    if (tar.isEmpty()) {
        complete(tr("Could not unpack the Android helper archive (tar was not found)."));
        return;
    }

    const QFileInfo targetInfo(m_targetDir);
    m_stagingDir = targetInfo.dir().filePath(u".android-staging-%1"_s.arg(QUuid::createUuid().toString(QUuid::Id128)));
    if (!QDir().mkpath(m_stagingDir)) {
        m_stagingDir.clear();
        complete(tr("Could not create a staging folder for the Android helper."));
        return;
    }

    m_tar = new QProcess(this);
    m_tar->setStandardInputFile(QProcess::nullDevice());
    m_tar->setStandardOutputFile(QProcess::nullDevice());
#ifdef Q_OS_WIN
    m_tar->setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NO_WINDOW;
    });
#endif
    connect(m_tar, &QProcess::finished, this, &AndroidToolsDownload::onExtractFinished);
    connect(m_tar, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            if (m_tar) {
                m_tar->deleteLater();
                m_tar = nullptr;
            }
            complete(tr("Could not start the archive extractor for the Android helper."));
        }
    });
    m_tar->start(tar, androidtools::tarExtractArguments(m_zipPath, m_stagingDir));
}

void AndroidToolsDownload::onExtractFinished(int exitCode, QProcess::ExitStatus status)
{
    QProcess *tar = m_tar;
    m_tar = nullptr;
    const QByteArray errBytes = tar ? tar->readAllStandardError() : QByteArray();
    if (tar)
        tar->deleteLater();

    if (m_cancelled) {
        complete({});
        return;
    }
    if (status != QProcess::NormalExit || exitCode != 0) {
        const QString errText = QString::fromLocal8Bit(errBytes).trimmed();
        complete(errText.isEmpty()
                     ? tr("Could not unpack the Android helper archive.")
                     : tr("Could not unpack the Android helper archive: %1").arg(errText.left(200)));
        return;
    }

    if (const QString checkErr = androidtools::verifyExtractedDir(m_stagingDir); !checkErr.isEmpty()) {
        complete(checkErr);
        return;
    }

    if (const QString swapErr = androidtools::swapIntoPlace(m_stagingDir, m_targetDir); !swapErr.isEmpty()) {
        complete(swapErr);
        return;
    }
    m_stagingDir.clear(); // moved into m_targetDir

    m_percent = 100;
    emit progress(100);
    complete({});
}

void AndroidToolsDownload::complete(const QString &error)
{
    if (m_finished)
        return;
    m_finished = true;
    cleanupTemp();
    emit finished(error);
}

void AndroidToolsDownload::cleanupTemp()
{
    if (m_zipFile) {
        m_zipFile->close();
        m_zipFile.reset();
    }
    m_tempDir.reset();
    if (!m_stagingDir.isEmpty()) {
        QDir(m_stagingDir).removeRecursively();
        m_stagingDir.clear();
    }
}
