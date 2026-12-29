#pragma once

#include <QCryptographicHash>
#include <QNetworkAccessManager>
#include <QSaveFile>

struct VoiceModel {
    QUrl url;
    QString path;
    QByteArray sha256;
    qint64 bytes = 0;
};

// One attempt. A failed or interrupted transfer leaves the previous file intact.
class VoiceDownload : public QObject {
    Q_OBJECT
public:
    explicit VoiceDownload(const VoiceModel &model, QObject *parent);
    void start();
    void cancel();

signals:
    void progress(int percent);
    void finished(const QString &error);

private:
    void readData();
    void finish();

    VoiceModel m_model;
    QNetworkAccessManager m_network;
    QNetworkReply *m_reply = nullptr;
    QSaveFile m_file;
    QCryptographicHash m_hash{QCryptographicHash::Sha256};
    QString m_error;
    int m_percent = 0;
    bool m_cancelled = false;
};
