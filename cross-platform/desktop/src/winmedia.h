#pragma once
// Windows capture plumbing behind WinRecorder: Desktop Duplication + Media Foundation for the picture, WASAPI for the
// microphone and the computer's sound, one clock (QueryPerformanceCounter) for all of them. No Windows header is
// included here: the pure helpers (time conversion, silence placement, WAV header, colour conversion) can be called
// from tests, and everything that touches the system lives in winmedia.cpp.
#include <QByteArray>
#include <QList>
#include <QRect>
#include <QSize>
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

// --- Which screen, how it is turned, what is shown --------------------------------------------------------------------

// How Desktop Duplication delivers the image of a monitor that is turned (a portrait monitor): the image is the
// monitor's own landscape picture, and `Rotate90` means it has to be turned a quarter turn clockwise to stand upright
// (`Rotate270`: counterclockwise).
enum class Rotation { None, Rotate90, Rotate180, Rotate270 };

// DXGI_MODE_ROTATION (unspecified 0, identity 1, 90 = 2, 180 = 3, 270 = 4) as a Rotation.
Rotation rotationFromDxgi(int mode);
// The turn to apply to an `image` of a monitor whose desktop rectangle is `monitor` (both sizes in pixels). A
// quarter turn is only applied when the image really lies on its side (landscape image, portrait monitor or the
// other way round): a driver that already delivers it upright is left alone. A square image trusts `reported`.
Rotation imageRotation(Rotation reported, QSize image, QSize monitor);
// The size of `image` after the turn.
QSize uprightSize(QSize image, Rotation rotation);
// Where a picture of size `source` goes in a video of size `target`: as large as fits, keeping its proportions,
// centred. Empty when either is empty.
QRect letterboxRect(QSize source, QSize target);
// Draws `src` (BGRA, `image` pixels, `srcStride` bytes per row) turned upright into the rectangle `dest` of `dst`
// (BGRA, `dstStride` bytes per row): copied pixel by pixel when `dest` has the upright size, else scaled smoothly.
// Nothing outside `dest` is touched, and `dest` must lie inside `dst`.
void drawUpright(const quint8 *src, int srcStride, QSize image, Rotation rotation, quint8 *dst, int dstStride, const QRect &dest);

// A top-level window for the "only this app" region: its frame in desktop pixels and whether it is one of the app's.
struct ZWindow {
    QRect rect;
    bool app = false;
};
// The parts of `monitor` where the app's windows are really visible. `windows` run from the top of the z-order down.
// Another program's window hides what lies under it; the app's own windows never hide each other.
QList<QRect> visibleAppRects(const QList<ZWindow> &windows, const QRect &monitor);
// What the video must show black when only `visible` (desktop pixels, on `monitor`) may be seen: the rectangles of
// the video (`video` pixels, the monitor's picture sitting in `image`) outside the visible parts. Every edge is even,
// so they can be cut out of NV12; the visible parts are widened to even edges, never narrowed.
QList<QRect> blackRects(const QList<QRect> &visible, const QRect &monitor, const QRect &image, QSize video);
// Black (limited range luma 16, neutral chroma) in the given even-edged rectangles of an NV12 picture.
void blackOutNv12(quint8 *nv12, int width, int height, const QList<QRect> &rects);

inline const QString kScreenGoneMessage = QStringLiteral("That screen isn't connected anymore. Choose another one in the panel.");
// Whether a monitor with this GDI device name (QScreen::name(), "\\.\DISPLAY2") is on the desktop right now.
bool screenExists(const QString &name);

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
    QString screen;          // GDI device name of the monitor to record; empty = the primary monitor
    QString onlyAppPath;     // program path: only that app's windows are shown, the rest is black; empty = everything
};

// What the first frame told.
struct SessionStart {
    qint64 epochMs = 0;      // wall clock of the first video frame
    int width = 0;           // size of the video (even)
    int height = 0;
    QRect rect;              // the recorded monitor in virtual-desktop pixels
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
