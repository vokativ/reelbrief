#pragma once
// Windows capture plumbing behind WinRecorder: Desktop Duplication + Media Foundation for the picture, WASAPI for the
// microphone and the computer's sound, one clock (QueryPerformanceCounter) for all of them. No Windows header is
// included here: the pure helpers (time conversion, silence placement, WAV header, colour conversion) can be called
// from tests, and everything that touches the system lives in winmedia.cpp.
#include <QByteArray>
#include <QRect>
#include <QString>

#include <atomic>
#include <functional>
#include <thread>

namespace winmedia {

inline constexpr int kFramesPerSecond = 30;
inline constexpr qint64 kHundredNsPerSecond = 10'000'000;

// --- Pure helpers ---------------------------------------------------------------------------------------------------

// Performance-counter ticks to 100 ns units (the unit of Media Foundation sample times and WASAPI positions),
// rounded toward zero, without overflowing for any realistic uptime.
qint64 ticksTo100ns(qint64 ticks, qint64 frequency);
// A FILETIME (100 ns units since 1601) as microseconds since the Unix epoch.
qint64 fileTimeToEpochUs(quint64 fileTime);
// The wall clock (ms since the Unix epoch, rounded) of a counter reading, from one (counter, wall clock) pair that was
// read together: `anchorQpc` and `anchorEpochUs`.
qint64 qpcToEpochMs(qint64 qpc, qint64 anchorQpc, qint64 anchorEpochUs, qint64 frequency);

// H.264 bitrate for a picture size: about 10 Mbit/s at 1080p at 30 fps, scaling with the pixels, never below 4 or
// above 40 Mbit/s.
int videoBitrate(int width, int height);

// BGRA (what Desktop Duplication delivers; alpha is ignored) to NV12: full-range RGB to BT.709 limited range, chroma
// averaged over each 2x2 block. `nv12` takes width*height bytes of Y followed by width*height/2 bytes of interleaved
// U,V. `width` and `height` are even; `stride` is the byte length of a BGRA row.
void bgraToNv12(const quint8 *bgra, int stride, int width, int height, quint8 *nv12);

// The audio format a WAV intermediate is written in: the device's own mix format, unchanged.
struct WavFormat {
    bool floatingPoint = true;     // IEEE float, else integer PCM
    quint16 channels = 2;
    quint32 sampleRate = 48000;
    quint16 bitsPerSample = 32;    // size of one sample in the file
    quint16 validBits = 32;
    quint32 channelMask = 0;       // speaker positions; 0 = unspecified
    quint32 blockAlign() const { return quint32(channels) * bitsPerSample / 8; }
};
inline constexpr int kWavHeaderBytes = 68;
// RIFF/WAVE header with a WAVE_FORMAT_EXTENSIBLE `fmt ` chunk (kWavHeaderBytes long) for `dataBytes` of samples.
// Sizes that do not fit 32 bits (and 0xFFFFFFFF itself) are written as 0xFFFFFFFF, "until the end of the file":
// ffmpeg reads that, and it is what a file that was never closed should say.
QByteArray wavHeader(const WavFormat &format, quint64 dataBytes);

// Puts the packets of one audio stream on the video's timeline. The video starts at `origin100ns` (the counter at the
// first frame, in 100 ns); a packet carries the counter reading of its first frame. For each packet the timeline
// says how many frames of silence to write first (the stream started late or delivered nothing for a while: loopback
// delivers no packets while nothing plays) and how many leading frames of the packet to drop (they predate the first
// video frame, or overlap what was already written).
class AudioTimeline {
public:
    struct Placement {
        qint64 silenceFrames = 0;
        qint64 skipFrames = 0;
    };
    // Device clocks and the counter drift apart and packet times jitter: a packet that lands within this of where
    // the written frames end is just appended. Anything beyond is a real gap or overlap and is corrected.
    static constexpr qint64 kToleranceMs = 50;

    AudioTimeline(quint32 sampleRate, qint64 origin100ns) : m_rate(sampleRate), m_origin(origin100ns) {}

    // `exact`: the device flagged a discontinuity, so the packet's time is trusted down to the frame. The first
    // frames of a stream are always placed exactly: that is what aligns the stream with the first video frame.
    Placement place(qint64 start100ns, qint64 frames, bool exact);
    // Silence needed after the last packet for the stream to last until `end100ns`.
    qint64 tailFrames(qint64 end100ns) const;
    // The time a packet that follows the written frames directly starts at (for packets without a usable time).
    qint64 nextStart100ns() const;
    qint64 writtenFrames() const { return m_written; }
    // Length of `frames` frames in 100 ns.
    static qint64 duration100ns(qint64 frames, quint32 sampleRate);

private:
    qint64 framesAt(qint64 offset100ns) const;

    quint32 m_rate;
    qint64 m_origin;
    qint64 m_written = 0;
};

// Empty when Desktop Duplication can be created for the primary monitor, else the plain sentence to show. A
// working result is cached for the life of the process, a failing one for a few seconds (a locked screen or a
// switching resolution passes).
QString screenCaptureProblem();

// --- One capture ----------------------------------------------------------------------------------------------------

struct SessionConfig {
    QString videoPath;       // intermediate H.264 .mp4
    QString micPath;         // intermediate WAV, used when `microphone`
    QString soundPath;       // intermediate WAV, used when `computerSound`
    bool microphone = true;
    bool computerSound = true;
};

// What the first frame told.
struct SessionStart {
    qint64 epochMs = 0;      // wall clock of the first video frame
    int width = 0;           // size of the video (even)
    int height = 0;
    QRect rect;              // the primary monitor in virtual-desktop pixels
};

struct SessionOutcome {
    bool gotFrame = false;   // at least one video frame was written; otherwise nothing worth keeping exists
    QString error;           // plain sentence when the capture could not start or died; empty after a requested stop
    SessionStart start;      // valid when gotFrame
};

// One recording: a thread that opens the devices, captures until requestStop(), and finalizes the files. Both
// callbacks run on that thread; `started` once at the first video frame, `done` exactly once at the very end (also
// when nothing was captured or the capture failed). The thread keeps the computer awake (display and system) from
// begin() until `done`. The destructor asks the thread to stop and waits for it, so the files are complete.
class Session {
public:
    struct Callbacks {
        std::function<void(const SessionStart &)> started;
        std::function<void(const SessionOutcome &)> done;
    };
    Session(const SessionConfig &config, Callbacks callbacks);
    ~Session();
    Session(const Session &) = delete;
    Session &operator=(const Session &) = delete;

    void begin();          // returns at once
    void requestStop();    // returns at once; also valid before the first frame

private:
    void run();
    SessionOutcome capture();

    SessionConfig m_config;
    Callbacks m_callbacks;
    std::atomic<bool> m_stop{false};
    std::thread m_thread;
};

} // namespace winmedia
