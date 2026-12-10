#include "micrecorder.h"

#include <QAudioDevice>
#include <QAudioSource>
#include <QMediaDevices>
#include <QtEndian>

using namespace Qt::StringLiterals;

namespace {
void put16(QByteArray &out, quint16 value)
{
    char bytes[2];
    qToLittleEndian(value, bytes);
    out.append(bytes, 2);
}

void put32(QByteArray &out, quint32 value)
{
    char bytes[4];
    qToLittleEndian(value, bytes);
    out.append(bytes, 4);
}

QString accessDenied()
{
#ifdef Q_OS_WIN
    return u"ReelBrief can't use the microphone. Turn on microphone access in Windows Settings \u2192 Privacy & security \u2192 Microphone."_s;
#else
    return u"ReelBrief can't use the microphone."_s;
#endif
}

QString noMicrophone()
{
    return u"No microphone was found. Connect one or turn off Microphone."_s;
}
} // namespace

QByteArray wavHeader(int sampleRate, int channels, QAudioFormat::SampleFormat sampleFormat, quint32 dataBytes)
{
    QAudioFormat probe;
    probe.setSampleFormat(sampleFormat);
    const int bytesPerSample = probe.bytesPerSample();
    if (bytesPerSample <= 0 || sampleRate <= 0 || channels <= 0)
        return {};

    const bool isFloat = sampleFormat == QAudioFormat::Float;
    const quint32 blockAlign = quint32(channels) * quint32(bytesPerSample);
    const quint32 headerSize = isFloat ? 58u : 44u;
    // The RIFF size counts everything after its own 8 bytes; "unknown" stays unknown.
    const quint64 riffSize = quint64(headerSize - 8) + dataBytes;

    QByteArray out;
    out.reserve(int(headerSize));
    out.append("RIFF", 4);
    put32(out, dataBytes == kWavUnknownSize ? kWavUnknownSize : quint32(qMin<quint64>(riffSize, kWavUnknownSize)));
    out.append("WAVE", 4);
    out.append("fmt ", 4);
    put32(out, isFloat ? 18u : 16u);                // float formats carry the (empty) extension size too
    put16(out, quint16(isFloat ? 3 : 1));           // 3 = IEEE float, 1 = integer PCM
    put16(out, quint16(channels));
    put32(out, quint32(sampleRate));
    put32(out, quint32(sampleRate) * blockAlign);   // bytes per second
    put16(out, quint16(blockAlign));
    put16(out, quint16(bytesPerSample * 8));
    if (isFloat) {
        put16(out, 0);                              // extension size
        out.append("fact", 4);                      // required by the format for everything but integer PCM
        put32(out, 4);
        put32(out, dataBytes == kWavUnknownSize ? kWavUnknownSize : dataBytes / blockAlign); // sample frames
    }
    out.append("data", 4);
    put32(out, dataBytes);
    return out;
}

MicRecorder::MicRecorder(QObject *parent) : QObject(parent) {}

MicRecorder::~MicRecorder()
{
    stop();
}

bool MicRecorder::start(const QString &wavPath, QString *error, bool holdAudio)
{
    const auto fail = [error](const QString &message) {
        if (error)
            *error = message;
        return false;
    };
    if (m_source)
        return fail(u"The microphone is already recording."_s);

    const QAudioDevice device = QMediaDevices::defaultAudioInput();
    if (device.isNull())
        return fail(noMicrophone());

    QAudioFormat format;
    format.setSampleRate(16000);
    format.setChannelCount(1);
    format.setSampleFormat(QAudioFormat::Int16);
    if (!device.isFormatSupported(format))
        format = device.preferredFormat();
    const QByteArray header = wavHeader(format.sampleRate(), format.channelCount(), format.sampleFormat(), kWavUnknownSize);
    if (header.isEmpty())
        return fail(u"ReelBrief can't record from this microphone."_s);

    m_file.setFileName(wavPath);
    if (!m_file.open(QIODevice::WriteOnly | QIODevice::Truncate))
        return fail(u"Recording couldn't save a file on this computer."_s);
    m_file.write(header);

    auto source = std::make_unique<QAudioSource>(device, format);
    QIODevice *io = source->start();
    // Windows reports a refused microphone right here; PulseAudio and PipeWire report it through stateChanged.
    if (!io || source->error() != QAudio::NoError || source->state() == QAudio::StoppedState) {
        const QAudio::Error reason = source->error();
        source.reset();
        m_file.close();
        QFile::remove(wavPath);
        return fail(reason == QAudio::NoError || reason == QAudio::OpenError ? accessDenied() : noMicrophone());
    }

    m_format = format;
    m_bytes = 0;
    m_writing = !holdAudio;
    m_io = io;
    m_source = std::move(source);
    connect(io, &QIODevice::readyRead, this, [this] { drain(); });
    connect(m_source.get(), &QAudioSource::stateChanged, this, [this](QAudio::State state) {
        if (state != QAudio::StoppedState || !m_source || m_source->error() == QAudio::NoError)
            return;
        const QString message = m_source->error() == QAudio::OpenError ? accessDenied() : u"The microphone stopped working."_s;
        // stop() deletes the source: not from inside its own signal.
        QMetaObject::invokeMethod(this, [this, message] {
            stop();
            emit failed(message);
        }, Qt::QueuedConnection);
    });
    return true;
}

void MicRecorder::beginWriting()
{
    m_writing = true;
}

void MicRecorder::drain()
{
    if (!m_io)
        return;
    const QByteArray data = m_io->readAll();
    if (!m_writing || data.isEmpty())
        return;
    if (m_file.write(data) == data.size())
        m_bytes += data.size();
}

void MicRecorder::stop()
{
    if (!m_source)
        return;
    m_source->disconnect(this);
    drain(); // what the device still holds
    m_source->stop();
    m_source.reset();
    m_io = nullptr;
    // Now the sizes are known: patch them into the header written with "unknown" sizes.
    const QByteArray header = wavHeader(m_format.sampleRate(), m_format.channelCount(), m_format.sampleFormat(),
                                        quint32(qMin<qint64>(m_bytes, kWavUnknownSize - 1)));
    if (m_file.seek(0))
        m_file.write(header);
    m_file.close();
}
