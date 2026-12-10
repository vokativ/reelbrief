#include "winmedia.h"

#include "appwindows.h"

#include <QDebug>
#include <QDir>
#include <QFile>
#include <QHash>
#include <QRegion>

#include <algorithm>
#include <cmath>
#include <chrono>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <dwmapi.h>

#include <audioclient.h>
#include <codecapi.h>
#include <d3d11.h>
#include <dxgi1_5.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mmdeviceapi.h>
#include <mmreg.h>
#include <wrl/client.h>

#ifdef _MSC_VER
#pragma comment(lib, "dwmapi.lib") // cloaked windows and frames of the windows "only this app" looks at
#endif

using Microsoft::WRL::ComPtr;
using namespace Qt::StringLiterals;
using namespace winmedia;

namespace {

constexpr qint64 kHns = kHundredNsPerSecond;
// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT written out: the system's copy needs ksguid.lib.
constexpr GUID kSubtypeFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

const QString kScreenUnavailable = u"Recording can't capture this computer's screen right now."_s;
const QString kNoMicrophone = u"No microphone was found. Connect one or turn off Microphone."_s;
const QString kMicrophoneDenied = u"ReelBrief can't use the microphone. Turn on microphone access in Windows Settings "
                                  u"\u2192 Privacy & security \u2192 Microphone."_s;
const QString kMicrophoneFailed = u"Recording couldn't open the microphone."_s;
const QString kNoSpeakers = u"No speakers or headphones were found. Connect some or turn off Computer sound."_s;
const QString kSoundFailed = u"Recording couldn't capture this computer's sound."_s;
const QString kEncoderFailed = u"Recording couldn't start the video encoder."_s;
const QString kDiskFailed = u"The recording couldn't be written to disk."_s;

qint64 floorDiv(qint64 a, qint64 b)
{
    qint64 q = a / b;
    if ((a % b != 0) && ((a < 0) != (b < 0)))
        --q;
    return q;
}

void logFailure(const char *what, HRESULT hr)
{
    qWarning().noquote() << "recorder:" << what << "failed:" << u"0x%1"_s.arg(quint32(hr), 8, 16, QLatin1Char('0'));
}

qint64 qpcFrequency()
{
    static const qint64 frequency = [] {
        LARGE_INTEGER value;
        QueryPerformanceFrequency(&value);
        return qint64(value.QuadPart);
    }();
    return frequency;
}

qint64 qpcNow()
{
    LARGE_INTEGER value;
    QueryPerformanceCounter(&value);
    return qint64(value.QuadPart);
}

qint64 qpcNow100ns() { return ticksTo100ns(qpcNow(), qpcFrequency()); }

// CoInitializeEx on this thread for as long as the scope lives. Every thread of a capture is in the MTA, so the
// COM objects made on one thread can be used on another without marshalling.
class ComScope {
public:
    ComScope() : m_hr(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {}
    ~ComScope()
    {
        if (SUCCEEDED(m_hr))
            CoUninitialize();
    }
    ComScope(const ComScope &) = delete;
    ComScope &operator=(const ComScope &) = delete;

private:
    HRESULT m_hr;
};

// MFStartup/MFShutdown, balanced.
class MediaFoundationScope {
public:
    MediaFoundationScope() : m_ok(SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_FULL))) {}
    ~MediaFoundationScope()
    {
        if (m_ok)
            MFShutdown();
    }
    MediaFoundationScope(const MediaFoundationScope &) = delete;
    MediaFoundationScope &operator=(const MediaFoundationScope &) = delete;
    bool ok() const { return m_ok; }

private:
    bool m_ok;
};

// What the capture threads share. Everything is an atomic or behind the mutex.
struct Shared {
    std::atomic<qint64> origin100ns{0};   // counter at the first video frame (100 ns); 0 until there is one
    std::atomic<qint64> end100ns{0};      // when the video ends; valid once `stop` is set
    std::atomic<bool> stop{false};        // the audio threads finish: drain, pad to `end100ns`, close the file
    std::atomic<bool> failed{false};
    std::mutex mutex;
    QString failure;

    void fail(const QString &message)
    {
        std::lock_guard lock(mutex);
        if (failure.isEmpty())
            failure = message;
        failed.store(true, std::memory_order_release);
    }
    QString failureText()
    {
        std::lock_guard lock(mutex);
        return failure;
    }
};

// A WAV file that is written as samples arrive. The header says "length unknown" until close() writes the real sizes,
// so a file of a recording that died is still readable.
class WavWriter {
public:
    bool open(const QString &path, const WavFormat &format)
    {
        m_format = format;
        m_file.setFileName(path);
        if (!m_file.open(QIODevice::WriteOnly | QIODevice::Truncate))
            return false;
        return m_file.write(wavHeader(m_format, 0xFFFFFFFFull)) == kWavHeaderBytes;
    }
    bool write(const char *data, qint64 bytes)
    {
        if (m_file.write(data, bytes) != bytes)
            return false;
        m_data += quint64(bytes);
        return true;
    }
    bool writeSilence(qint64 frames)
    {
        static const QByteArray zeros(1 << 16, '\0');
        qint64 left = frames * qint64(m_format.blockAlign());
        while (left > 0) {
            const qint64 chunk = std::min<qint64>(left, zeros.size());
            if (!write(zeros.constData(), chunk))
                return false;
            left -= chunk;
        }
        return true;
    }
    bool close()
    {
        if (!m_file.isOpen())
            return true;
        const bool ok = m_file.seek(0) && m_file.write(wavHeader(m_format, m_data)) == kWavHeaderBytes && m_file.flush();
        m_file.close();
        return ok;
    }

private:
    QFile m_file;
    WavFormat m_format;
    quint64 m_data = 0;
};

WavFormat formatFromMix(const WAVEFORMATEX &mix)
{
    WavFormat format;
    format.channels = mix.nChannels;
    format.sampleRate = mix.nSamplesPerSec;
    format.bitsPerSample = mix.wBitsPerSample;
    format.validBits = mix.wBitsPerSample;
    if (mix.wFormatTag == WAVE_FORMAT_EXTENSIBLE && mix.cbSize >= 22) {
        const auto *ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE *>(&mix);
        format.floatingPoint = IsEqualGUID(ext->SubFormat, kSubtypeFloat) != FALSE;
        if (ext->Samples.wValidBitsPerSample != 0)
            format.validBits = ext->Samples.wValidBitsPerSample;
        format.channelMask = ext->dwChannelMask;
    } else {
        format.floatingPoint = mix.wFormatTag == WAVE_FORMAT_IEEE_FLOAT;
    }
    if (format.channelMask == 0)
        format.channelMask = format.channels == 1 ? 0x4u : format.channels == 2 ? 0x3u : 0u;
    return format;
}

// The default microphone or the loopback of the default speakers (WASAPI shared mode, event driven), written to a
// WAV in the device's mix format on a thread of its own. The packets are placed on the video's timeline (see
// AudioTimeline): what was captured before the first video frame is dropped, a late start or a stretch without
// packets becomes silence, and a stream shorter than the video is padded at the end.
class WasapiCapture {
public:
    enum class Kind { Microphone, ComputerSound };

    WasapiCapture(Kind kind, const QString &wavPath, Shared &shared) : m_kind(kind), m_path(wavPath), m_shared(shared) {}
    ~WasapiCapture()
    {
        m_shared.stop.store(true, std::memory_order_release);
        join();
        if (m_event)
            CloseHandle(m_event);
    }
    WasapiCapture(const WasapiCapture &) = delete;
    WasapiCapture &operator=(const WasapiCapture &) = delete;

    // Opens the device and the WAV. Empty = ready; else the plain sentence for the user.
    QString open()
    {
        const bool mic = m_kind == Kind::Microphone;
        ComPtr<IMMDeviceEnumerator> enumerator;
        HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
        if (FAILED(hr))
            return openFailed(hr);
        ComPtr<IMMDevice> device;
        // eConsole: the device the Sound settings call the default (eCommunications is the calls device, not what
        // the Mac app records).
        hr = enumerator->GetDefaultAudioEndpoint(mic ? eCapture : eRender, eConsole, &device);
        if (hr == HRESULT_FROM_WIN32(ERROR_NOT_FOUND))
            return mic ? kNoMicrophone : kNoSpeakers;
        if (FAILED(hr))
            return openFailed(hr);
        hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void **>(m_client.GetAddressOf()));
        if (FAILED(hr))
            return openFailed(hr);

        WAVEFORMATEX *mix = nullptr;
        hr = m_client->GetMixFormat(&mix);
        if (FAILED(hr) || !mix)
            return openFailed(FAILED(hr) ? hr : E_FAIL);
        const WavFormat format = formatFromMix(*mix);
        m_blockAlign = mix->nBlockAlign;
        m_rate = mix->nSamplesPerSec;
        const DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | (mic ? 0 : AUDCLNT_STREAMFLAGS_LOOPBACK);
        // A second of buffer: a thread that is starved for a moment loses nothing.
        hr = m_client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 10'000'000, 0, mix, nullptr);
        CoTaskMemFree(mix);
        if (FAILED(hr))
            return openFailed(hr);

        m_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!m_event)
            return openFailed(HRESULT_FROM_WIN32(GetLastError()));
        hr = m_client->SetEventHandle(m_event);
        if (SUCCEEDED(hr))
            hr = m_client->GetService(IID_PPV_ARGS(&m_capture));
        if (FAILED(hr))
            return openFailed(hr);
        if (!m_wav.open(m_path, format))
            return kDiskFailed;
        return {};
    }

    // Starts the device and the thread. Empty = running.
    QString start()
    {
        const HRESULT hr = m_client->Start();
        if (FAILED(hr))
            return openFailed(hr);
        m_thread = std::thread([this] { run(); });
        return {};
    }

    void join()
    {
        if (m_thread.joinable())
            m_thread.join();
    }

private:
    struct Pending {
        qint64 start100ns = 0;
        qint64 frames = 0;
        bool exact = false;
        bool silent = false;
        QByteArray data;
    };

    QString openFailed(HRESULT hr) const
    {
        logFailure(m_kind == Kind::Microphone ? "opening the microphone" : "opening the loopback", hr);
        if (m_kind == Kind::Microphone)
            return hr == E_ACCESSDENIED ? kMicrophoneDenied : kMicrophoneFailed;
        return kSoundFailed;
    }

    bool writePacket(AudioTimeline &timeline, qint64 start100ns, qint64 frames, bool exact, bool silent, const char *data)
    {
        const AudioTimeline::Placement placement = timeline.place(start100ns, frames, exact);
        if (placement.silenceFrames > 0 && !m_wav.writeSilence(placement.silenceFrames))
            return false;
        const qint64 keep = frames - placement.skipFrames;
        if (keep <= 0)
            return true;
        if (silent)
            return m_wav.writeSilence(keep);
        return m_wav.write(data + placement.skipFrames * qint64(m_blockAlign), keep * qint64(m_blockAlign));
    }

    // Reads every packet that is ready. False when the device is gone (unplugged, or the default changed): the rest
    // of the recording is silence on this track.
    bool drain(std::optional<AudioTimeline> &timeline, std::deque<Pending> &pending, qint64 &pendingBytes)
    {
        constexpr qint64 kMaxPendingBytes = 32 << 20;
        for (;;) {
            UINT32 available = 0;
            HRESULT hr = m_capture->GetNextPacketSize(&available);
            if (FAILED(hr)) {
                logFailure("reading the audio packet size", hr);
                return false;
            }
            if (available == 0)
                return true;
            BYTE *data = nullptr;
            UINT32 frames = 0;
            DWORD flags = 0;
            UINT64 devicePosition = 0;
            UINT64 qpc100ns = 0;
            hr = m_capture->GetBuffer(&data, &frames, &flags, &devicePosition, &qpc100ns);
            if (FAILED(hr)) {
                logFailure("reading audio", hr);
                return false;
            }
            if (hr == AUDCLNT_S_BUFFER_EMPTY || frames == 0)
                return true;
            const bool silent = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0;
            const bool exact = (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) != 0;
            qint64 startTime = qint64(qpc100ns);
            if ((flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) != 0 || startTime == 0) {
                // No usable time: the packet follows what was written (the first one ends now).
                startTime = timeline ? timeline->nextStart100ns() : qpcNow100ns() - AudioTimeline::duration100ns(frames, m_rate);
            }
            bool written = true;
            if (timeline) {
                written = writePacket(*timeline, startTime, frames, exact, silent, reinterpret_cast<const char *>(data));
            } else {
                // The first video frame is not known yet: keep the packets, place them once it is.
                Pending packet;
                packet.start100ns = startTime;
                packet.frames = frames;
                packet.exact = exact;
                packet.silent = silent;
                if (!silent)
                    packet.data = QByteArray(reinterpret_cast<const char *>(data), qsizetype(frames) * qsizetype(m_blockAlign));
                pendingBytes += packet.data.size();
                pending.push_back(std::move(packet));
                while (pendingBytes > kMaxPendingBytes && !pending.empty()) {
                    pendingBytes -= pending.front().data.size();
                    pending.pop_front();
                }
            }
            m_capture->ReleaseBuffer(frames);
            if (!written) {
                m_shared.fail(kDiskFailed);
                return false;
            }
        }
    }

    void run()
    {
        ComScope com;
        std::optional<AudioTimeline> timeline;
        std::deque<Pending> pending;
        qint64 pendingBytes = 0;
        bool deviceAlive = true;
        for (;;) {
            WaitForSingleObject(m_event, 100);
            // Read before draining: whatever was captured before the stop is in the drain below.
            const bool stopping = m_shared.stop.load(std::memory_order_acquire);
            if (deviceAlive && !drain(timeline, pending, pendingBytes))
                deviceAlive = false;
            if (!timeline) {
                if (const qint64 origin = m_shared.origin100ns.load(std::memory_order_acquire); origin != 0) {
                    timeline.emplace(m_rate, origin);
                    for (const Pending &packet : pending)
                        if (!writePacket(*timeline, packet.start100ns, packet.frames, packet.exact, packet.silent,
                                         packet.data.constData()))
                            m_shared.fail(kDiskFailed);
                    pending.clear();
                    pendingBytes = 0;
                }
            }
            if (stopping || m_shared.failed.load(std::memory_order_acquire))
                break;
        }
        m_client->Stop();
        // A stream that ended before the video did (a device that fell silent or went away) is padded to its length.
        if (timeline && !m_shared.failed.load(std::memory_order_acquire)) {
            const qint64 tail = timeline->tailFrames(m_shared.end100ns.load(std::memory_order_acquire));
            if (tail > 0 && !m_wav.writeSilence(tail))
                m_shared.fail(kDiskFailed);
        }
        if (!m_wav.close())
            m_shared.fail(kDiskFailed);
    }

    Kind m_kind;
    QString m_path;
    Shared &m_shared;
    ComPtr<IAudioClient> m_client;
    ComPtr<IAudioCaptureClient> m_capture;
    HANDLE m_event = nullptr;
    UINT32 m_blockAlign = 0;
    quint32 m_rate = 48000;
    WavWriter m_wav;
    std::thread m_thread;
};

struct OutputPick {
    ComPtr<IDXGIAdapter1> adapter;
    ComPtr<IDXGIOutput> output;
    DXGI_OUTPUT_DESC desc{};
};

// The output of the monitor whose GDI device name is `screen` ("\\.\DISPLAY2"; QScreen::name() on Windows), or of the
// primary monitor when `screen` is empty, with the adapter it hangs on (the device must be made on that adapter).
bool findOutput(const QString &screen, OutputPick &pick)
{
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))))
        return false;
    for (UINT a = 0;; ++a) {
        ComPtr<IDXGIAdapter1> adapter;
        if (FAILED(factory->EnumAdapters1(a, &adapter)))
            return false;
        for (UINT o = 0;; ++o) {
            ComPtr<IDXGIOutput> output;
            if (FAILED(adapter->EnumOutputs(o, &output)))
                break;
            DXGI_OUTPUT_DESC desc{};
            if (FAILED(output->GetDesc(&desc)) || !desc.AttachedToDesktop)
                continue;
            bool wanted = false;
            if (screen.isEmpty()) {
                MONITORINFO info{};
                info.cbSize = sizeof(info);
                wanted = GetMonitorInfoW(desc.Monitor, &info) && (info.dwFlags & MONITORINFOF_PRIMARY) != 0;
            } else {
                wanted = QString::fromWCharArray(desc.DeviceName).compare(screen, Qt::CaseInsensitive) == 0;
            }
            if (wanted) {
                pick.adapter = adapter;
                pick.output = output;
                pick.desc = desc;
                return true;
            }
        }
    }
}

// The windows that decide what "only this app" shows: every visible top-level window on the monitor in z-order, told
// apart as the app's, ReelBrief's own (left out: the pill and the panel are not in the capture anyway) and the others'.
class AppTracker {
public:
    explicit AppTracker(const QString &appPath) : m_app(appwindows::normalizedPath(appPath)), m_ownPid(GetCurrentProcessId()) {}

    // Where the app's windows can be seen on `monitor` right now.
    QList<QRect> visible(const QRect &monitor)
    {
        m_windows.clear();
        m_monitor = monitor;
        EnumWindows(&AppTracker::collect, reinterpret_cast<LPARAM>(this)); // top of the z-order first
        return visibleAppRects(m_windows, monitor);
    }

private:
    enum class Kind { Target, Own, Other, Hosted };

    static BOOL CALLBACK collect(HWND window, LPARAM param)
    {
        reinterpret_cast<AppTracker *>(param)->consider(window);
        return TRUE;
    }

    void consider(HWND window)
    {
        if (!IsWindowVisible(window) || IsIconic(window) || appwindows::isCloaked(window))
            return;
        const QRect frame = appwindows::frameRect(window);
        if (!frame.intersects(m_monitor))
            return;
        DWORD pid = 0;
        GetWindowThreadProcessId(window, &pid);
        const Kind kind = kindOf(window, pid);
        if (kind == Kind::Own)
            return;
        if (kind != Kind::Target && !hidesWhatIsBelow(window))
            return;
        m_windows.append(ZWindow{frame, kind == Kind::Target});
    }

    // Click-through and fully transparent overlays of other programs hide nothing.
    static bool hidesWhatIsBelow(HWND window)
    {
        const LONG_PTR ex = GetWindowLongPtrW(window, GWL_EXSTYLE);
        if ((ex & WS_EX_TRANSPARENT) != 0)
            return false;
        if ((ex & WS_EX_LAYERED) != 0) {
            BYTE alpha = 255;
            DWORD flags = 0;
            if (GetLayeredWindowAttributes(window, nullptr, &alpha, &flags) && (flags & LWA_ALPHA) != 0 && alpha == 0)
                return false;
        }
        return true;
    }

    Kind kindOf(HWND window, DWORD pid)
    {
        auto found = m_kinds.find(quint32(pid));
        if (found == m_kinds.end()) {
            if (m_kinds.size() > 512)
                m_kinds.clear();
            const QString path = appwindows::imagePath(quint32(pid));
            Kind kind = Kind::Other;
            if (!path.isEmpty() && path.section(u'\\', -1).compare(u"ApplicationFrameHost.exe"_s, Qt::CaseInsensitive) == 0)
                kind = Kind::Hosted; // a Store app: its program is found through the window itself
            else if (!path.isEmpty() && appwindows::normalizedPath(path) == m_app)
                kind = Kind::Target;
            else if (pid == m_ownPid)
                kind = Kind::Own;
            found = m_kinds.insert(quint32(pid), kind);
        }
        if (found.value() != Kind::Hosted)
            return found.value();
        return appwindows::normalizedPath(appwindows::appPathOfWindow(window)) == m_app ? Kind::Target : Kind::Other;
    }

    QString m_app;
    DWORD m_ownPid;
    QRect m_monitor;
    QList<ZWindow> m_windows;
    QHash<quint32, Kind> m_kinds;
};

// A monitor through Desktop Duplication: the latest desktop image (kept on the GPU, so it can be repeated), the mouse
// pointer drawn over it, and the result as NV12 for the encoder. A monitor that is turned stands upright in the
// video, a picture of another size (the resolution changed) is scaled into the video with bars, and with an app
// chosen everything but that app's windows is black.
// All calls come from one thread.
class ScreenSource {
public:
    ScreenSource() = default;
    ~ScreenSource() { releaseUpright(); }
    ScreenSource(const ScreenSource &) = delete;
    ScreenSource &operator=(const ScreenSource &) = delete;

    // Device and duplication only; what the availability check needs. Empty = works.
    QString connect(const QString &screen = {})
    {
        m_screen = screen;
        OutputPick pick;
        if (!findOutput(screen, pick))
            return screen.isEmpty() ? kScreenUnavailable : kScreenGoneMessage;
        const HRESULT hr = D3D11CreateDevice(pick.adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                             nullptr, 0, D3D11_SDK_VERSION, &m_device, nullptr, &m_context);
        if (FAILED(hr)) {
            logFailure("creating the Direct3D device", hr);
            return kScreenUnavailable;
        }
        if (!duplicate(pick))
            return kScreenUnavailable;
        return {};
    }

    // connect(), then what the picture needs. `screen` is the GDI device name of the monitor (empty = primary),
    // `onlyAppPath` the program whose windows are shown (empty = everything). Empty result = ready.
    QString open(const QString &screen, const QString &onlyAppPath)
    {
        if (const QString problem = connect(screen); !problem.isEmpty())
            return problem;
        // The video is the monitor as the user sees it: upright, even sizes. The textures follow the first image.
        m_width = m_rect.width() & ~1;
        m_height = m_rect.height() & ~1;
        if (m_width < 2 || m_height < 2)
            return kScreenUnavailable;
        m_nv12.assign(size_t(m_width) * size_t(m_height) * 3 / 2, 0);
        if (!onlyAppPath.isEmpty())
            m_tracker.emplace(onlyAppPath);
        return {};
    }

    int width() const { return m_width; }
    int height() const { return m_height; }
    QRect rect() const { return m_rect; }
    bool hasImage() const { return m_haveImage; }
    const std::vector<quint8> &nv12() const { return m_nv12; }
    const QString &error() const { return m_error; }

    // Waits up to `timeoutMs` for a desktop update and keeps it. Returns after the timeout when nothing changed.
    // While the duplication is lost (secure desktop, UAC, a resolution change) it waits here and looks again twice
    // a second; the last image stays. False only when the device itself is gone.
    bool acquire(DWORD timeoutMs)
    {
        if (!m_dup) {
            if (qpcNow() >= m_nextReopen) {
                OutputPick pick;
                if (findOutput(m_screen, pick))
                    duplicate(pick);
                m_nextReopen = qpcNow() + qpcFrequency() / 2;
            }
            if (!m_dup) {
                Sleep(timeoutMs);
                return true;
            }
        }
        DXGI_OUTDUPL_FRAME_INFO info{};
        ComPtr<IDXGIResource> resource;
        const HRESULT hr = m_dup->AcquireNextFrame(timeoutMs, &info, &resource);
        if (hr == DXGI_ERROR_WAIT_TIMEOUT)
            return true;
        if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) {
            logFailure("capturing the screen", hr);
            m_error = u"The screen capture stopped working."_s;
            return false;
        }
        if (FAILED(hr)) { // DXGI_ERROR_ACCESS_LOST and anything else: start over
            m_dup.Reset();
            m_nextReopen = qpcNow() + qpcFrequency() / 4;
            return true;
        }
        // A frame that only moved the pointer has no new desktop image.
        bool ok = true;
        if (resource && (info.LastPresentTime.QuadPart != 0 || !m_haveImage)) {
            ComPtr<ID3D11Texture2D> image;
            D3D11_TEXTURE2D_DESC desc{};
            if (SUCCEEDED(resource.As(&image))) {
                image->GetDesc(&desc);
                if (desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM || !ensureTextures(desc.Width, desc.Height)) {
                    m_error = u"The screen capture stopped working."_s;
                    ok = false;
                } else {
                    // A picture of another size (a resolution change) is scaled into the video when it is composed.
                    m_context->CopyResource(m_desktop.Get(), image.Get());
                    m_rotation = imageRotation(rotationFromDxgi(int(m_dupDesc.Rotation)), QSize(int(desc.Width), int(desc.Height)),
                                               m_rect.size());
                    m_haveImage = true;
                    m_imageDirty = true;
                }
            }
        }
        m_dup->ReleaseFrame();
        return ok;
    }

    // The latest image with the pointer on it as NV12 in nv12(). Nothing is done when neither the image, the
    // pointer nor the visible part of the app changed since the last call. False when reading the picture back failed.
    bool compose()
    {
        const Cursor cursor = currentCursor();
        const bool maskChanged = updateMask();
        if (!m_imageDirty && !maskChanged && cursor == m_lastCursor && m_composedOnce)
            return true;
        if (!(needsTransform() ? composeTransformed(cursor) : composeDirect(cursor)))
            return false;
        if (m_tracker)
            blackOutNv12(m_nv12.data(), m_width, m_height, m_black);
        m_imageDirty = false;
        m_composedOnce = true;
        m_lastCursor = cursor;
        return true;
    }

private:
    struct Cursor {
        bool visible = false;
        HCURSOR handle = nullptr;
        POINT position{0, 0};
        bool operator==(const Cursor &o) const
        {
            return visible == o.visible && handle == o.handle && position.x == o.position.x && position.y == o.position.y;
        }
    };

    bool duplicate(const OutputPick &pick)
    {
        m_dup.Reset();
        HRESULT hr = E_FAIL;
        ComPtr<IDXGIOutput5> output5;
        if (SUCCEEDED(pick.output.As(&output5))) {
            // Asking for BGRA only keeps an HDR desktop in a format the converter understands.
            const DXGI_FORMAT formats[] = {DXGI_FORMAT_B8G8R8A8_UNORM};
            hr = output5->DuplicateOutput1(m_device.Get(), 0, 1, formats, &m_dup);
        }
        if (FAILED(hr)) {
            ComPtr<IDXGIOutput1> output1;
            hr = pick.output.As(&output1);
            if (SUCCEEDED(hr))
                hr = output1->DuplicateOutput(m_device.Get(), &m_dup);
        }
        if (FAILED(hr)) {
            m_dup.Reset();
            logFailure("duplicating the output", hr);
            return false;
        }
        m_dup->GetDesc(&m_dupDesc);
        const RECT &r = pick.desc.DesktopCoordinates;
        m_rect = QRect(r.left, r.top, r.right - r.left, r.bottom - r.top);
        m_origin = POINT{r.left, r.top};
        return true;
    }

    // The three textures for images of `w` x `h` (the desktop image, the one the pointer is drawn on with GDI, and
    // the CPU readable copy). Made again when the size of the image changes.
    bool ensureTextures(UINT w, UINT h)
    {
        if (m_desktop && w == m_texW && h == m_texH)
            return true;
        m_desktop.Reset();
        m_composed.Reset();
        m_staging.Reset();
        m_texW = m_texH = 0;
        if (w < 2 || h < 2)
            return false;
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width = w;
        desc.Height = h;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.Usage = D3D11_USAGE_DEFAULT;
        HRESULT hr = m_device->CreateTexture2D(&desc, nullptr, &m_desktop);
        if (SUCCEEDED(hr)) {
            // The pointer is drawn with GDI onto this one.
            desc.BindFlags = D3D11_BIND_RENDER_TARGET;
            desc.MiscFlags = D3D11_RESOURCE_MISC_GDI_COMPATIBLE;
            hr = m_device->CreateTexture2D(&desc, nullptr, &m_composed);
        }
        if (SUCCEEDED(hr)) {
            desc.BindFlags = 0;
            desc.MiscFlags = 0;
            desc.Usage = D3D11_USAGE_STAGING;
            desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            hr = m_device->CreateTexture2D(&desc, nullptr, &m_staging);
        }
        if (FAILED(hr)) {
            logFailure("creating the capture textures", hr);
            m_desktop.Reset();
            m_composed.Reset();
            m_staging.Reset();
            return false;
        }
        m_texW = w;
        m_texH = h;
        m_composedOnce = false;
        return true;
    }

    // The image goes through the CPU (turned, scaled, with bars) unless it already is the video's picture.
    bool needsTransform() const
    {
        return m_rotation != Rotation::None || int(m_texW & ~1u) != m_width || int(m_texH & ~1u) != m_height;
    }

    // Where the monitor's picture sits in the video.
    QRect imageRect() const
    {
        if (!needsTransform())
            return QRect(0, 0, m_width, m_height);
        return letterboxRect(uprightSize(QSize(int(m_texW), int(m_texH)), m_rotation), QSize(m_width, m_height));
    }

    // Looks at the windows again at most every 100 ms. True when the black parts of the video changed.
    bool updateMask()
    {
        if (!m_tracker)
            return false;
        const qint64 now = qpcNow();
        if (m_maskReady && now - m_maskAt < qpcFrequency() / 10)
            return false;
        m_maskAt = now;
        QList<QRect> black = blackRects(m_tracker->visible(m_rect), m_rect, imageRect(), QSize(m_width, m_height));
        if (m_maskReady && black == m_black)
            return false;
        m_maskReady = true;
        m_black = std::move(black);
        return true;
    }

    bool readFailed(HRESULT hr)
    {
        logFailure("reading the screen image", hr);
        m_error = u"The screen capture stopped working."_s;
        return false;
    }

    // The common case, all on the GPU: image + pointer, read back, converted.
    bool composeDirect(const Cursor &cursor)
    {
        m_context->CopyResource(m_composed.Get(), m_desktop.Get());
        if (cursor.visible)
            drawCursor(cursor);
        m_context->CopyResource(m_staging.Get(), m_composed.Get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        const HRESULT hr = m_context->Map(m_staging.Get(), 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr))
            return readFailed(hr);
        bgraToNv12(static_cast<const quint8 *>(mapped.pData), int(mapped.RowPitch), m_width, m_height, m_nv12.data());
        m_context->Unmap(m_staging.Get(), 0);
        return true;
    }

    // A turned monitor or a picture of another size: read back, stood upright and scaled into the video's picture, the
    // pointer drawn on that, converted.
    bool composeTransformed(const Cursor &cursor)
    {
        if (!ensureUpright()) {
            m_error = u"The screen capture stopped working."_s;
            return false;
        }
        m_context->CopyResource(m_staging.Get(), m_desktop.Get());
        D3D11_MAPPED_SUBRESOURCE mapped{};
        const HRESULT hr = m_context->Map(m_staging.Get(), 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr))
            return readFailed(hr);
        const QSize image{int(m_texW), int(m_texH)};
        const QSize upright = uprightSize(image, m_rotation);
        const QRect dest = letterboxRect(upright, QSize(m_width, m_height));
        if (dest != m_lastDest) {
            std::memset(m_uprightBits, 0, size_t(m_width) * size_t(m_height) * 4); // the bars
            m_lastDest = dest;
        }
        drawUpright(static_cast<const quint8 *>(mapped.pData), int(mapped.RowPitch), image, m_rotation, m_uprightBits,
                    m_width * 4, dest);
        m_context->Unmap(m_staging.Get(), 0);
        if (cursor.visible && !dest.isEmpty()) {
            loadHotspot(cursor);
            const int x = dest.x() + int(std::lround(double(cursor.position.x - m_origin.x) * dest.width() / upright.width()));
            const int y = dest.y() + int(std::lround(double(cursor.position.y - m_origin.y) * dest.height() / upright.height()));
            DrawIconEx(m_uprightDc, x - m_hotspot.x, y - m_hotspot.y, cursor.handle, 0, 0, 0, nullptr, DI_NORMAL);
            GdiFlush();
        }
        bgraToNv12(m_uprightBits, m_width * 4, m_width, m_height, m_nv12.data());
        return true;
    }

    // The video-sized BGRA picture of the CPU path, as a DIB section so that GDI can draw the pointer on it.
    bool ensureUpright()
    {
        if (m_uprightBits)
            return true;
        m_uprightDc = CreateCompatibleDC(nullptr);
        if (!m_uprightDc)
            return false;
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = m_width;
        info.bmiHeader.biHeight = -m_height; // top-down
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        void *bits = nullptr;
        m_uprightDib = CreateDIBSection(m_uprightDc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
        if (!m_uprightDib || !bits) {
            releaseUpright();
            return false;
        }
        m_uprightOld = SelectObject(m_uprightDc, m_uprightDib);
        m_uprightBits = static_cast<quint8 *>(bits);
        return true;
    }

    void releaseUpright()
    {
        if (m_uprightDc && m_uprightOld)
            SelectObject(m_uprightDc, m_uprightOld);
        if (m_uprightDib)
            DeleteObject(m_uprightDib);
        if (m_uprightDc)
            DeleteDC(m_uprightDc);
        m_uprightDc = nullptr;
        m_uprightDib = nullptr;
        m_uprightOld = nullptr;
        m_uprightBits = nullptr;
    }

    Cursor currentCursor() const
    {
        Cursor cursor;
        CURSORINFO info{};
        info.cbSize = sizeof(info);
        if (GetCursorInfo(&info) && (info.flags & CURSOR_SHOWING) != 0 && info.hCursor) {
            cursor.visible = true;
            cursor.handle = info.hCursor;
            cursor.position = info.ptScreenPos;
        }
        return cursor;
    }

    void loadHotspot(const Cursor &cursor)
    {
        if (cursor.handle == m_hotspotOf)
            return;
        m_hotspot = POINT{0, 0};
        ICONINFO icon{};
        if (GetIconInfo(cursor.handle, &icon)) {
            m_hotspot = POINT{LONG(icon.xHotspot), LONG(icon.yHotspot)};
            if (icon.hbmMask)
                DeleteObject(icon.hbmMask);
            if (icon.hbmColor)
                DeleteObject(icon.hbmColor);
        }
        m_hotspotOf = cursor.handle;
    }

    void drawCursor(const Cursor &cursor)
    {
        loadHotspot(cursor);
        ComPtr<IDXGISurface1> surface;
        HDC dc = nullptr;
        if (FAILED(m_composed.As(&surface)) || FAILED(surface->GetDC(FALSE, &dc)) || !dc)
            return; // no pointer in the picture rather than no picture
        DrawIconEx(dc, cursor.position.x - m_hotspot.x - m_origin.x, cursor.position.y - m_hotspot.y - m_origin.y,
                   cursor.handle, 0, 0, 0, nullptr, DI_NORMAL);
        surface->ReleaseDC(nullptr);
    }

    ComPtr<ID3D11Device> m_device;
    ComPtr<ID3D11DeviceContext> m_context;
    ComPtr<IDXGIOutputDuplication> m_dup;
    DXGI_OUTDUPL_DESC m_dupDesc{};
    ComPtr<ID3D11Texture2D> m_desktop;  // the latest desktop image, without the pointer
    ComPtr<ID3D11Texture2D> m_composed; // desktop + pointer (GDI compatible)
    ComPtr<ID3D11Texture2D> m_staging;  // CPU readable copy of m_composed (or of m_desktop on the CPU path)
    UINT m_texW = 0, m_texH = 0;        // size of the images being delivered now
    int m_width = 0, m_height = 0;      // the video: the monitor's size, even
    QString m_screen;                   // GDI device name; empty = primary
    Rotation m_rotation = Rotation::None;
    QRect m_rect;                       // the monitor in virtual-desktop pixels
    POINT m_origin{0, 0};
    std::vector<quint8> m_nv12;
    qint64 m_nextReopen = 0;
    bool m_haveImage = false;
    bool m_imageDirty = false;
    bool m_composedOnce = false;
    Cursor m_lastCursor;
    HCURSOR m_hotspotOf = nullptr;
    POINT m_hotspot{0, 0};
    QString m_error;
    // The CPU path's picture.
    HDC m_uprightDc = nullptr;
    HBITMAP m_uprightDib = nullptr;
    HGDIOBJ m_uprightOld = nullptr;
    quint8 *m_uprightBits = nullptr;
    QRect m_lastDest;
    // Only this app.
    std::optional<AppTracker> m_tracker;
    QList<QRect> m_black;               // the parts of the video that are black
    qint64 m_maskAt = 0;
    bool m_maskReady = false;
};

// H.264 into an .mp4 through the Media Foundation sink writer. NV12 in, a Media Foundation encoder (a hardware one
// when the machine has it) behind it.
class H264Writer {
public:
    ~H264Writer()
    {
        if (m_writer && m_samples > 0 && !m_finalized)
            m_writer->Finalize();
    }

    // Empty = ready; else the plain sentence for the user.
    QString open(const QString &path, int width, int height)
    {
        m_bytes = size_t(width) * size_t(height) * 3 / 2;
        // First the best the machine offers (hardware encoder, High profile, colour tagged), then the plainest.
        for (int attempt = 0; attempt < 2; ++attempt) {
            if (tryOpen(path, width, height, attempt == 0))
                return {};
            m_writer.Reset();
            QFile::remove(path);
        }
        return kEncoderFailed;
    }

    // One frame; `index` is its place on the 30 fps grid.
    bool write(const std::vector<quint8> &nv12, qint64 index)
    {
        ComPtr<IMFMediaBuffer> buffer;
        if (FAILED(MFCreateMemoryBuffer(DWORD(m_bytes), &buffer)))
            return false;
        BYTE *target = nullptr;
        if (FAILED(buffer->Lock(&target, nullptr, nullptr)))
            return false;
        std::memcpy(target, nv12.data(), m_bytes);
        buffer->Unlock();
        buffer->SetCurrentLength(DWORD(m_bytes));
        ComPtr<IMFSample> sample;
        if (FAILED(MFCreateSample(&sample)) || FAILED(sample->AddBuffer(buffer.Get())))
            return false;
        const qint64 time = index * kHns / kFramesPerSecond;
        const qint64 next = (index + 1) * kHns / kFramesPerSecond;
        sample->SetSampleTime(time);
        sample->SetSampleDuration(next - time);
        const HRESULT hr = m_writer->WriteSample(m_stream, sample.Get());
        if (FAILED(hr)) {
            logFailure("encoding a frame", hr);
            return false;
        }
        ++m_samples;
        return true;
    }

    bool finalize()
    {
        if (!m_writer)
            return false;
        const HRESULT hr = m_writer->Finalize();
        m_finalized = true;
        if (FAILED(hr))
            logFailure("finishing the video", hr);
        return SUCCEEDED(hr);
    }

private:
    static void describe(IMFMediaType *type, int width, int height, bool tagged)
    {
        type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
        MFSetAttributeSize(type, MF_MT_FRAME_SIZE, UINT32(width), UINT32(height));
        MFSetAttributeRatio(type, MF_MT_FRAME_RATE, kFramesPerSecond, 1);
        MFSetAttributeRatio(type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
        if (tagged) {
            // What bgraToNv12 produces: BT.709, limited range.
            type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
            type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
            type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709);
            type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709);
        }
    }

    bool tryOpen(const QString &path, int width, int height, bool best)
    {
        ComPtr<IMFAttributes> attributes;
        if (FAILED(MFCreateAttributes(&attributes, 1)))
            return false;
        if (best)
            attributes->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, TRUE);
        const std::wstring file = QDir::toNativeSeparators(path).toStdWString();
        HRESULT hr = MFCreateSinkWriterFromURL(file.c_str(), nullptr, attributes.Get(), &m_writer);
        if (FAILED(hr))
            return false;

        ComPtr<IMFMediaType> output;
        if (FAILED(MFCreateMediaType(&output)))
            return false;
        output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        output->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
        output->SetUINT32(MF_MT_AVG_BITRATE, UINT32(videoBitrate(width, height)));
        describe(output.Get(), width, height, best);
        if (best)
            output->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_High);
        hr = m_writer->AddStream(output.Get(), &m_stream);
        if (FAILED(hr))
            return false;

        ComPtr<IMFMediaType> input;
        if (FAILED(MFCreateMediaType(&input)))
            return false;
        input->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
        input->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
        input->SetUINT32(MF_MT_DEFAULT_STRIDE, UINT32(width));
        describe(input.Get(), width, height, best);
        hr = m_writer->SetInputMediaType(m_stream, input.Get(), nullptr);
        if (FAILED(hr))
            return false;
        hr = m_writer->BeginWriting();
        if (FAILED(hr)) {
            logFailure("starting the video encoder", hr);
            return false;
        }
        return true;
    }

    ComPtr<IMFSinkWriter> m_writer;
    DWORD m_stream = 0;
    size_t m_bytes = 0;
    qint64 m_samples = 0;
    bool m_finalized = false;
};

} // namespace

// --- Pure helpers ---------------------------------------------------------------------------------------------------

namespace winmedia {

qint64 ticksTo100ns(qint64 ticks, qint64 frequency)
{
    const qint64 seconds = ticks / frequency;
    const qint64 rest = ticks % frequency;
    return seconds * kHns + rest * kHns / frequency;
}

qint64 fileTimeToEpochUs(quint64 fileTime)
{
    constexpr qint64 kEpochDifferenceUs = 11'644'473'600'000'000; // 1601-01-01 to 1970-01-01
    return qint64(fileTime / 10) - kEpochDifferenceUs;
}

qint64 qpcToEpochMs(qint64 qpc, qint64 anchorQpc, qint64 anchorEpochUs, qint64 frequency)
{
    const qint64 epoch100ns = anchorEpochUs * 10 + ticksTo100ns(qpc - anchorQpc, frequency);
    return floorDiv(epoch100ns + 5000, 10000);
}

int videoBitrate(int width, int height)
{
    const qint64 bits = qint64(width) * qint64(height) * 24 / 5; // 4.8 bit per pixel and second: 9.95 Mbit/s at 1080p
    return int(std::clamp<qint64>(bits, 4'000'000, 40'000'000));
}

void bgraToNv12(const quint8 *bgra, int stride, int width, int height, quint8 *nv12)
{
    quint8 *yPlane = nv12;
    quint8 *uvPlane = nv12 + ptrdiff_t(width) * height;
    for (int y = 0; y < height; y += 2) {
        const quint8 *row0 = bgra + ptrdiff_t(y) * stride;
        const quint8 *row1 = row0 + stride;
        quint8 *y0 = yPlane + ptrdiff_t(y) * width;
        quint8 *y1 = y0 + width;
        quint8 *uv = uvPlane + ptrdiff_t(y / 2) * width;
        for (int x = 0; x < width; x += 2) {
            const quint8 *p00 = row0 + x * 4;
            const quint8 *p01 = p00 + 4;
            const quint8 *p10 = row1 + x * 4;
            const quint8 *p11 = p10 + 4;
            const auto luma = [](const quint8 *p) {
                return static_cast<quint8>(((47 * p[2] + 157 * p[1] + 16 * p[0] + 128) >> 8) + 16);
            };
            y0[x] = luma(p00);
            y0[x + 1] = luma(p01);
            y1[x] = luma(p10);
            y1[x + 1] = luma(p11);
            const int b = p00[0] + p01[0] + p10[0] + p11[0];
            const int g = p00[1] + p01[1] + p10[1] + p11[1];
            const int r = p00[2] + p01[2] + p10[2] + p11[2];
            uv[x] = static_cast<quint8>(((-26 * r - 86 * g + 112 * b + 512) >> 10) + 128);
            uv[x + 1] = static_cast<quint8>(((112 * r - 102 * g - 10 * b + 512) >> 10) + 128);
        }
    }
}

Rotation rotationFromDxgi(int mode)
{
    switch (mode) {
    case 2:
        return Rotation::Rotate90;
    case 3:
        return Rotation::Rotate180;
    case 4:
        return Rotation::Rotate270;
    default:
        return Rotation::None; // unspecified or identity
    }
}

Rotation imageRotation(Rotation reported, QSize image, QSize monitor)
{
    if (reported == Rotation::Rotate90 || reported == Rotation::Rotate270) {
        const bool imageSquare = image.width() == image.height();
        const bool monitorSquare = monitor.width() == monitor.height();
        if (!imageSquare && !monitorSquare && (image.width() > image.height()) == (monitor.width() > monitor.height()))
            return Rotation::None; // already upright
    }
    return reported;
}

QSize uprightSize(QSize image, Rotation rotation)
{
    return (rotation == Rotation::Rotate90 || rotation == Rotation::Rotate270) ? image.transposed() : image;
}

QRect letterboxRect(QSize source, QSize target)
{
    if (source.isEmpty() || target.isEmpty())
        return {};
    if (source == target)
        return QRect(QPoint(0, 0), target);
    const double scale = std::min(double(target.width()) / source.width(), double(target.height()) / source.height());
    const int w = std::clamp(int(std::lround(source.width() * scale)), 1, target.width());
    const int h = std::clamp(int(std::lround(source.height() * scale)), 1, target.height());
    return QRect((target.width() - w) / 2, (target.height() - h) / 2, w, h);
}

void drawUpright(const quint8 *src, int srcStride, QSize image, Rotation rotation, quint8 *dst, int dstStride, const QRect &dest)
{
    const QSize up = uprightSize(image, rotation);
    if (dest.isEmpty() || up.isEmpty() || image.isEmpty())
        return;
    const int uw = up.width();
    const int uh = up.height();
    // The pixel of the image that stands at (u, v) of the upright picture.
    const auto rawAt = [&](int u, int v) -> const quint8 * {
        int x = u;
        int y = v;
        switch (rotation) {
        case Rotation::None:
            break;
        case Rotation::Rotate90: // the image is turned a quarter clockwise to stand upright
            x = v;
            y = uw - 1 - u;
            break;
        case Rotation::Rotate180:
            x = uw - 1 - u;
            y = uh - 1 - v;
            break;
        case Rotation::Rotate270:
            x = uh - 1 - v;
            y = u;
            break;
        }
        return src + ptrdiff_t(y) * srcStride + ptrdiff_t(x) * 4;
    };

    if (dest.size() == up) {
        // One to one. In tiles, so that a quarter turn does not walk down a whole column for every pixel.
        constexpr int kTile = 32;
        for (int ty = 0; ty < uh; ty += kTile) {
            const int yEnd = std::min(ty + kTile, uh);
            for (int tx = 0; tx < uw; tx += kTile) {
                const int xEnd = std::min(tx + kTile, uw);
                for (int v = ty; v < yEnd; ++v) {
                    quint8 *out = dst + ptrdiff_t(dest.y() + v) * dstStride + ptrdiff_t(dest.x()) * 4;
                    if (rotation == Rotation::None) {
                        std::memcpy(out + ptrdiff_t(tx) * 4, rawAt(tx, v), size_t(xEnd - tx) * 4);
                        continue;
                    }
                    for (int u = tx; u < xEnd; ++u)
                        std::memcpy(out + ptrdiff_t(u) * 4, rawAt(u, v), 4);
                }
            }
        }
        return;
    }

    // Scaled: each destination pixel looks at the image where its centre falls, mixing the four pixels around.
    const int srcW = image.width();
    const int srcH = image.height();
    for (int dy = 0; dy < dest.height(); ++dy) {
        const double fv = (dy + 0.5) * uh / dest.height();
        quint8 *out = dst + ptrdiff_t(dest.y() + dy) * dstStride + ptrdiff_t(dest.x()) * 4;
        for (int dx = 0; dx < dest.width(); ++dx) {
            const double fu = (dx + 0.5) * uw / dest.width();
            double fx = fu;
            double fy = fv;
            switch (rotation) {
            case Rotation::None:
                break;
            case Rotation::Rotate90:
                fx = fv;
                fy = uw - fu;
                break;
            case Rotation::Rotate180:
                fx = uw - fu;
                fy = uh - fv;
                break;
            case Rotation::Rotate270:
                fx = uh - fv;
                fy = fu;
                break;
            }
            fx -= 0.5;
            fy -= 0.5;
            const double flx = std::floor(fx);
            const double fly = std::floor(fy);
            const double tx = fx - flx;
            const double ty = fy - fly;
            const int x0 = std::clamp(int(flx), 0, srcW - 1);
            const int x1 = std::clamp(int(flx) + 1, 0, srcW - 1);
            const int y0 = std::clamp(int(fly), 0, srcH - 1);
            const int y1 = std::clamp(int(fly) + 1, 0, srcH - 1);
            const quint8 *p00 = src + ptrdiff_t(y0) * srcStride + ptrdiff_t(x0) * 4;
            const quint8 *p01 = src + ptrdiff_t(y0) * srcStride + ptrdiff_t(x1) * 4;
            const quint8 *p10 = src + ptrdiff_t(y1) * srcStride + ptrdiff_t(x0) * 4;
            const quint8 *p11 = src + ptrdiff_t(y1) * srcStride + ptrdiff_t(x1) * 4;
            for (int c = 0; c < 4; ++c) {
                const double top = p00[c] + (p01[c] - p00[c]) * tx;
                const double bottom = p10[c] + (p11[c] - p10[c]) * tx;
                out[dx * 4 + c] = static_cast<quint8>(std::clamp(top + (bottom - top) * ty + 0.5, 0.0, 255.0));
            }
        }
    }
}

namespace {
QList<QRect> rectsOf(const QRegion &region)
{
    return QList<QRect>(region.begin(), region.end());
}
} // namespace

QList<QRect> visibleAppRects(const QList<ZWindow> &windows, const QRect &monitor)
{
    QRegion covered; // what the windows above hide
    QRegion visible;
    for (const ZWindow &window : windows) {
        const QRect rect = window.rect.intersected(monitor);
        if (rect.isEmpty())
            continue;
        if (window.app)
            visible = visible.united(QRegion(rect).subtracted(covered));
        else
            covered = covered.united(rect);
    }
    return rectsOf(visible);
}

QList<QRect> blackRects(const QList<QRect> &visible, const QRect &monitor, const QRect &image, QSize video)
{
    QRegion shown;
    if (!monitor.isEmpty() && !image.isEmpty()) {
        const double sx = double(image.width()) / monitor.width();
        const double sy = double(image.height()) / monitor.height();
        for (const QRect &rect : visible) {
            const QRect local = rect.intersected(monitor);
            if (local.isEmpty())
                continue;
            // Desktop pixels to video pixels, outward, then to even edges (NV12 chroma covers 2x2 pixels).
            int x1 = image.x() + int(std::floor((local.left() - monitor.left()) * sx));
            int y1 = image.y() + int(std::floor((local.top() - monitor.top()) * sy));
            int x2 = image.x() + int(std::ceil((local.left() + local.width() - monitor.left()) * sx));
            int y2 = image.y() + int(std::ceil((local.top() + local.height() - monitor.top()) * sy));
            x1 &= ~1;
            y1 &= ~1;
            x2 = (x2 + 1) & ~1;
            y2 = (y2 + 1) & ~1;
            shown = shown.united(QRect(x1, y1, x2 - x1, y2 - y1));
        }
    }
    return rectsOf(QRegion(0, 0, video.width(), video.height()).subtracted(shown));
}

void blackOutNv12(quint8 *nv12, int width, int height, const QList<QRect> &rects)
{
    quint8 *yPlane = nv12;
    quint8 *uvPlane = nv12 + ptrdiff_t(width) * height;
    for (const QRect &rect : rects) {
        const QRect r = rect.intersected(QRect(0, 0, width, height));
        if (r.isEmpty())
            continue;
        for (int y = r.top(); y <= r.bottom(); ++y)
            std::memset(yPlane + ptrdiff_t(y) * width + r.left(), 16, size_t(r.width()));
        // One chroma row serves two picture rows; the byte pairs follow the pixel columns.
        for (int row = r.top() / 2; row < (r.top() + r.height()) / 2; ++row)
            std::memset(uvPlane + ptrdiff_t(row) * width + r.left(), 128, size_t(r.width()));
    }
}

QByteArray wavHeader(const WavFormat &format, quint64 dataBytes)
{
    // The RIFF size is the file minus its first 8 bytes: 60 bytes of header plus the samples.
    const bool unknown = dataBytes >= 0xFFFFFFFFull - 60;
    const quint32 dataSize = unknown ? 0xFFFFFFFFu : quint32(dataBytes);
    const quint32 riffSize = unknown ? 0xFFFFFFFFu : quint32(dataBytes + 60);

    QByteArray header;
    header.reserve(kWavHeaderBytes);
    const auto put16 = [&header](quint16 v) {
        header.append(static_cast<char>(v & 0xFF));
        header.append(static_cast<char>(v >> 8));
    };
    const auto put32 = [&header, &put16](quint32 v) {
        put16(quint16(v & 0xFFFF));
        put16(quint16(v >> 16));
    };
    header.append("RIFF", 4);
    put32(riffSize);
    header.append("WAVE", 4);
    header.append("fmt ", 4);
    put32(40);
    put16(0xFFFE); // WAVE_FORMAT_EXTENSIBLE
    put16(format.channels);
    put32(format.sampleRate);
    put32(format.sampleRate * format.blockAlign());
    put16(quint16(format.blockAlign()));
    put16(format.bitsPerSample);
    put16(22); // size of what follows in this chunk
    put16(format.validBits);
    put32(format.channelMask);
    // SubFormat: KSDATAFORMAT_SUBTYPE_IEEE_FLOAT or _PCM (the format code in the first field, then the fixed tail).
    put32(format.floatingPoint ? 3 : 1);
    put16(0x0000);
    put16(0x0010);
    const unsigned char tail[8] = {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71};
    header.append(reinterpret_cast<const char *>(tail), 8);
    header.append("data", 4);
    put32(dataSize);
    return header;
}

qint64 AudioTimeline::framesAt(qint64 offset100ns) const
{
    return floorDiv(offset100ns * qint64(m_rate) + kHns / 2, kHns);
}

qint64 AudioTimeline::duration100ns(qint64 frames, quint32 sampleRate)
{
    return (frames * kHns + qint64(sampleRate) / 2) / qint64(sampleRate);
}

AudioTimeline::Placement AudioTimeline::place(qint64 start100ns, qint64 frames, bool exact)
{
    Placement placement;
    const qint64 target = framesAt(start100ns - m_origin);
    const qint64 delta = target - m_written;
    const qint64 slack = (exact || m_written == 0) ? 0 : qint64(m_rate) * kToleranceMs / 1000;
    if (delta > slack)
        placement.silenceFrames = delta;
    else if (delta < -slack)
        placement.skipFrames = std::min(frames, -delta);
    m_written += placement.silenceFrames + (frames - placement.skipFrames);
    return placement;
}

qint64 AudioTimeline::tailFrames(qint64 end100ns) const
{
    return std::max<qint64>(0, framesAt(end100ns - m_origin) - m_written);
}

qint64 AudioTimeline::nextStart100ns() const
{
    return m_origin + duration100ns(m_written, m_rate);
}

QString screenCaptureProblem()
{
    static std::mutex mutex;
    static bool works = false;
    static std::optional<std::chrono::steady_clock::time_point> failedAt;
    std::lock_guard lock(mutex);
    if (works)
        return {};
    const auto now = std::chrono::steady_clock::now();
    if (failedAt && now - *failedAt < std::chrono::seconds(3))
        return kScreenUnavailable;
    ScreenSource probe;
    if (probe.connect().isEmpty()) {
        works = true;
        return {};
    }
    failedAt = now;
    return kScreenUnavailable;
}

bool screenExists(const QString &name)
{
    OutputPick pick;
    return findOutput(name, pick);
}

// --- One capture ----------------------------------------------------------------------------------------------------

Session::Session(const SessionConfig &config, Callbacks callbacks) : m_config(config), m_callbacks(std::move(callbacks)) {}

Session::~Session()
{
    requestStop();
    if (m_thread.joinable())
        m_thread.join();
}

void Session::begin()
{
    m_thread = std::thread([this] { run(); });
}

void Session::requestStop()
{
    m_stop.store(true, std::memory_order_release);
}

void Session::run()
{
    ComScope com;
    // Pointer positions come in physical pixels like the monitor's rectangle, whatever the process was declared as.
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    // Per thread: this thread lives as long as the recording, so the computer and its display stay awake exactly that long.
    SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED);
    const SessionOutcome outcome = capture();
    SetThreadExecutionState(ES_CONTINUOUS);
    if (m_callbacks.done)
        m_callbacks.done(outcome);
}

SessionOutcome Session::capture()
{
    SessionOutcome outcome;
    MediaFoundationScope mediaFoundation;
    if (!mediaFoundation.ok()) {
        outcome.error = kEncoderFailed;
        return outcome;
    }

    // Declared in the order they must go away: the audio threads read `shared`, the writer needs Media Foundation.
    Shared shared;
    std::unique_ptr<WasapiCapture> microphone;
    std::unique_ptr<WasapiCapture> sound;
    ScreenSource screen;
    H264Writer writer;

    // The microphone first: a privacy setting or a missing device is the likeliest reason to fail, and the cheapest to find out.
    if (m_config.microphone) {
        microphone = std::make_unique<WasapiCapture>(WasapiCapture::Kind::Microphone, m_config.micPath, shared);
        outcome.error = microphone->open();
    }
    if (outcome.error.isEmpty() && m_config.computerSound) {
        sound = std::make_unique<WasapiCapture>(WasapiCapture::Kind::ComputerSound, m_config.soundPath, shared);
        outcome.error = sound->open();
    }
    if (outcome.error.isEmpty() && !m_stop.load(std::memory_order_acquire))
        outcome.error = screen.open(m_config.screen, m_config.onlyAppPath);
    if (outcome.error.isEmpty() && !m_stop.load(std::memory_order_acquire))
        outcome.error = writer.open(m_config.videoPath, screen.width(), screen.height());
    if (!outcome.error.isEmpty() || m_stop.load(std::memory_order_acquire))
        return outcome; // nothing was captured

    // The audio threads wait for the first frame to know where the video starts; what they hear before is dropped.
    for (WasapiCapture *stream : {microphone.get(), sound.get()}) {
        if (stream && outcome.error.isEmpty())
            outcome.error = stream->start();
    }

    const qint64 frequency = qpcFrequency();
    qint64 originQpc = 0;
    qint64 index = 0;       // the next slot of the 30 fps grid to fill
    qint64 lastIndex = -1;  // the last slot that was written
    const qint64 giveUp = qpcNow() + 5 * frequency;
    while (outcome.error.isEmpty() && !m_stop.load(std::memory_order_acquire)) {
        if (shared.failed.load(std::memory_order_acquire)) {
            outcome.error = shared.failureText();
            break;
        }
        if (!outcome.gotFrame && lastIndex < 0) {
            if (!screen.acquire(50)) {
                outcome.error = screen.error();
                break;
            }
            if (!screen.hasImage()) {
                if (qpcNow() > giveUp)
                    outcome.error = u"Recording couldn't capture the screen."_s;
                continue;
            }
            // The first frame: its counter reading is the start of the video, for the audio and the wall clock.
            originQpc = qpcNow();
        } else {
            const qint64 due = originQpc + index * frequency / kFramesPerSecond;
            const qint64 now = qpcNow();
            if (now < due) {
                if (!screen.acquire(DWORD(std::max<qint64>(1, (due - now) * 1000 / frequency)))) {
                    outcome.error = screen.error();
                    break;
                }
                continue;
            }
        }

        if (lastIndex < 0) {
            // Publish the origin before the first frame is written so no audio is placed against a stale one.
            shared.origin100ns.store(ticksTo100ns(originQpc, frequency), std::memory_order_release);
        }
        if (!screen.compose()) {
            outcome.error = screen.error();
            break;
        }
        if (!writer.write(screen.nv12(), index)) {
            outcome.error = u"The recording couldn't be encoded."_s;
            break;
        }
        lastIndex = index;
        if (!outcome.gotFrame) {
            outcome.gotFrame = true;
            FILETIME fileTime;
            const qint64 before = qpcNow();
            GetSystemTimePreciseAsFileTime(&fileTime);
            const qint64 after = qpcNow();
            const quint64 ticks = (quint64(fileTime.dwHighDateTime) << 32) | fileTime.dwLowDateTime;
            outcome.start.epochMs = qpcToEpochMs(originQpc, before + (after - before) / 2, fileTimeToEpochUs(ticks), frequency);
            outcome.start.width = screen.width();
            outcome.start.height = screen.height();
            outcome.start.rect = screen.rect();
            if (m_callbacks.started)
                m_callbacks.started(outcome.start);
        }
        // Frames are timed by the clock: when encoding fell behind, the missed slots are skipped, not caught up.
        const qint64 current = (qpcNow() - originQpc) * kFramesPerSecond / frequency;
        index = std::max(index + 1, current);
    }

    // Stop: the audio ends where the video ends, then everything is closed in order.
    if (outcome.gotFrame)
        shared.end100ns.store(ticksTo100ns(originQpc, frequency) + (lastIndex + 1) * kHns / kFramesPerSecond, std::memory_order_release);
    shared.stop.store(true, std::memory_order_release);
    if (microphone)
        microphone->join();
    if (sound)
        sound->join();
    // Without a frame there is nothing to finish (and nothing to keep).
    if (outcome.gotFrame && !writer.finalize() && outcome.error.isEmpty())
        outcome.error = u"The recording couldn't be saved."_s;
    if (outcome.error.isEmpty() && shared.failed.load(std::memory_order_acquire))
        outcome.error = shared.failureText();
    return outcome;
}

} // namespace winmedia
