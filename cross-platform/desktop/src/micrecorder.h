#pragma once
#include <QAudioFormat>
#include <QFile>
#include <QObject>
#include <QString>

#include <memory>

class QAudioSource;
class QIODevice;

// The WAV file header (RIFF, "fmt ", and for float samples a "fact" chunk, then the "data" chunk header) for
// uncompressed audio: Int16/Int32/UInt8 as PCM, Float as IEEE float. `dataBytes` is the size of the sample data
// that follows; kWavUnknownSize writes "unknown" into both sizes, which ffmpeg reads to the end of the file (what a
// recording that was never finalised leaves behind). Empty for a sample format WAV cannot carry.
inline constexpr quint32 kWavUnknownSize = 0xFFFFFFFFu;
QByteArray wavHeader(int sampleRate, int channels, QAudioFormat::SampleFormat sampleFormat, quint32 dataBytes);

// Records the default microphone to a WAV file: 16 kHz mono Int16 when the device takes it (that is all the speech
// recognition wants), else the device's own preferred format. Used next to a phone recording, where the sound is
// the computer's microphone and not the phone's.
//   start(path, &error)   opens the device and the file; false (plain sentence in `error`) when that fails
//   stop()                ends the capture and finalises the file (sizes patched into the header); safe to repeat
// start(..., holdAudio = true) opens the device right away (so a refused microphone shows up at once) but throws
// the sound away until beginWriting(): the caller aligns the start of the sound with the first video frame.
class MicRecorder : public QObject {
    Q_OBJECT
public:
    explicit MicRecorder(QObject *parent = nullptr);
    ~MicRecorder() override;

    bool start(const QString &wavPath, QString *error, bool holdAudio = false);
    // Start keeping what is captured. No-op when not holding.
    void beginWriting();
    void stop();
    bool isRecording() const { return m_source != nullptr; }
    // Bytes of sample data in the file so far (without the header).
    qint64 bytesWritten() const { return m_bytes; }

signals:
    // The device stopped by itself while recording (unplugged, access taken away). The file so far is kept.
    void failed(const QString &message);

private:
    void drain();

    std::unique_ptr<QAudioSource> m_source;
    QIODevice *m_io = nullptr; // owned by m_source
    QFile m_file;
    QAudioFormat m_format;
    qint64 m_bytes = 0;
    bool m_writing = true;
};
