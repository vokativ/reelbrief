#include "voicedownload.h"

#include <QDir>
#include <QFileInfo>
#include <QNetworkReply>

VoiceDownload::VoiceDownload(const VoiceModel &model, QObject *parent)
    : QObject(parent), m_model(model), m_file(model.path)
{
}

void VoiceDownload::start()
{
    const QFileInfo target(m_model.path);
    if (!target.dir().mkpath(QStringLiteral(".")) || target.isSymLink() || !m_file.open(QIODevice::WriteOnly)) {
        emit finished(tr("Can't save the speech file. Check the folder permissions and free space."));
        return;
    }
    QNetworkRequest request(m_model.url);
    request.setTransferTimeout(60000);
    m_reply = m_network.get(request);
    m_reply->setReadBufferSize(1024 * 1024);
    connect(m_reply, &QNetworkReply::readyRead, this, &VoiceDownload::readData);
    connect(m_reply, &QNetworkReply::finished, this, &VoiceDownload::finish);
}

void VoiceDownload::cancel()
{
    m_cancelled = true;
    if (m_reply)
        m_reply->abort();
}

void VoiceDownload::readData()
{
    const QByteArray chunk = m_reply->readAll();
    if (chunk.size() > m_model.bytes - m_file.pos())
        m_error = tr("The speech file is larger than expected. Please try again.");
    else if (m_file.write(chunk) != chunk.size())
        m_error = tr("Can't save the speech file. Check the available disk space.");
    if (!m_error.isEmpty()) {
        m_reply->abort();
        return;
    }
    m_hash.addData(chunk);
    const int percent = int(100 * m_file.pos() / m_model.bytes);
    if (percent != m_percent) {
        m_percent = percent;
        emit progress(percent);
    }
}

void VoiceDownload::finish()
{
    if (m_cancelled) {
        emit finished({});
        return;
    }
    if (m_error.isEmpty() && m_reply->bytesAvailable() > 0)
        readData();
    if (m_error.isEmpty() && m_reply->error() != QNetworkReply::NoError)
        m_error = tr("Download interrupted. Check your connection and try again.");
    if (m_error.isEmpty() && (m_file.pos() != m_model.bytes || m_hash.result() != m_model.sha256))
        m_error = tr("The speech file failed verification. Please try again.");
    if (m_error.isEmpty() && !m_file.commit())
        m_error = tr("Can't save the speech file. Check the folder permissions and free space.");
    emit finished(m_error);
}
