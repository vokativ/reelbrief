#pragma once

#include <QByteArray>
#include <QCryptographicHash>
#include <QNetworkAccessManager>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QTemporaryDir>
#include <QUrl>

#include <memory>

class QFile;
class QNetworkReply;

namespace androidtools {

struct Archive {
    QString version;
    QUrl url;
    QByteArray sha256; // 32 raw bytes
    qint64 bytes = 0;  // exact expected byte size; 0 skips exact check (capped at kMaxBytes)
    int approxMB = 0;
};

inline constexpr qint64 kMaxBytes = 64 * 1024 * 1024;
inline constexpr auto kPinnedVersion = "v5.2";

// The pinned Genymobile/scrcpy archive for this Windows architecture (x64 or arm64).
Archive pinnedArchive();

// True when `dir` holds adb(.exe), scrcpy(.exe), and a non-empty scrcpy-server.
bool isInstalled(const QString &dir);

// Verifies size and SHA-256 of `filePath` against `archive`. Returns "" on success or a plain error sentence.
QString verifyArchive(const QString &filePath, const Archive &archive);

// Checks that `stagingDir` contains adb(.exe), scrcpy(.exe), and a non-empty scrcpy-server.
QString verifyExtractedDir(const QString &stagingDir);

// Atomically swaps `stagingDir` into `targetDir` using a sibling backup folder (rolls back on failure).
QString swapIntoPlace(const QString &stagingDir, const QString &targetDir);

// Returns the system tar executable used to extract the zip archive (Windows: System32\tar.exe).
QString tarExecutable();

// Returns arguments for extracting `zipPath` into `stagingDir` stripping the top-level directory.
QStringList tarExtractArguments(const QString &zipPath, const QString &stagingDir);

} // namespace androidtools

// Downloads, verifies (exact size + SHA-256), extracts, and atomically installs the pinned
// self-contained scrcpy + adb helper archive into `targetDir`. Never touches an existing install
// if download, checksum, extraction, or validation fails.
class AndroidToolsDownload : public QObject {
    Q_OBJECT
public:
    AndroidToolsDownload(const androidtools::Archive &archive, const QString &targetDir, QObject *parent = nullptr);
    ~AndroidToolsDownload() override;

    void start();
    void cancel();

signals:
    void progress(int percent);
    void finished(const QString &error);

private:
    void onReadyRead();
    void onDownloadFinished();
    void startExtract();
    void onExtractFinished(int exitCode, QProcess::ExitStatus status);
    void complete(const QString &error);
    void cleanupTemp();

    androidtools::Archive m_archive;
    QString m_targetDir;
    QString m_stagingDir;
    QString m_zipPath;
    std::unique_ptr<QTemporaryDir> m_tempDir;
    std::unique_ptr<QFile> m_zipFile;
    QNetworkAccessManager m_network;
    QNetworkReply *m_reply = nullptr;
    QProcess *m_tar = nullptr;
    QCryptographicHash m_hash{QCryptographicHash::Sha256};
    qint64 m_bytesWritten = 0;
    int m_percent = -1;
    QString m_error;
    bool m_cancelled = false;
    bool m_finished = false;
};
