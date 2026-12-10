#include "inputlog.h"

#include <QDateTime>
#include <QHash>
#include <QJsonValue>
#include <QtGlobal>

#include <algorithm>
#include <utility>

#ifdef Q_OS_WIN
#include <atomic>
#include <condition_variable>
#include <deque>
#include <iterator>
#include <future>
#include <mutex>
#include <thread>
#include <utility>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <winver.h>
#include <uiautomation.h>

#ifdef _MSC_VER
#pragma comment(lib, "version.lib") // FileDescription of the clicked app's exe
#endif
#endif

using namespace Qt::StringLiterals;

namespace inputlog {

QPoint toVideoPixels(QPoint screen, QRect captureRect, QSize video)
{
    if (captureRect.isEmpty() || video.isEmpty())
        return screen;
    const double x = double(screen.x() - captureRect.x()) * video.width() / captureRect.width();
    const double y = double(screen.y() - captureRect.y()) * video.height() / captureRect.height();
    return {std::clamp(qRound(x), 0, video.width() - 1), std::clamp(qRound(y), 0, video.height() - 1)};
}

std::optional<QString> elementLabelFor(const QString &name, const QString &controlType, bool isPassword,
                                       bool isTextInput)
{
    if (isPassword)
        return std::nullopt;
    if (isTextInput)
        return u"text field"_s; // what kind of control it is; never its name, never what is in it
    QString shown = name.simplified();
    if (shown.isEmpty())
        return std::nullopt;
    constexpr int kMaxName = 60;
    if (shown.size() > kMaxName) {
        shown.truncate(kMaxName - 3);
        if (shown.back().isHighSurrogate())
            shown.chop(1);
        shown += QChar(0x2026);
    }
    const QString type = controlType.simplified();
    return type.isEmpty() ? u"\"%1\""_s.arg(shown) : u"\"%1\" %2"_s.arg(shown, type);
}

QJsonObject toJson(const InputEvent &event)
{
    QJsonObject object{
        {u"timeSec"_s, qRound64(event.timeSec * 1000.0) / 1000.0},
        {u"kind"_s, event.kind},
    };
    if (event.kind == u"click"_s) {
        object.insert(u"x"_s, event.x);
        object.insert(u"y"_s, event.y);
        if (!event.button.isEmpty())
            object.insert(u"button"_s, event.button);
    }
    if (!event.appName.isEmpty())
        object.insert(u"appName"_s, event.appName);
    if (!event.windowTitle.isEmpty())
        object.insert(u"windowTitle"_s, event.windowTitle);
    if (!event.elementLabel.isEmpty())
        object.insert(u"elementLabel"_s, event.elementLabel);
    return object;
}

QJsonArray toJsonArray(const QList<InputEvent> &events)
{
    QList<InputEvent> sorted = events;
    std::stable_sort(sorted.begin(), sorted.end(),
                     [](const InputEvent &a, const InputEvent &b) { return a.timeSec < b.timeSec; });
    QJsonArray array;
    for (const InputEvent &event : std::as_const(sorted))
        array.append(toJson(event));
    return array;
}

#ifdef Q_OS_WIN

namespace {

// The few COM calls here need nothing more than release-on-scope-exit.
template <class T> class ComPtr {
public:
    ComPtr() = default;
    ComPtr(const ComPtr &) = delete;
    ComPtr &operator=(const ComPtr &) = delete;
    ~ComPtr() { reset(); }
    void reset(T *p = nullptr)
    {
        if (m_p)
            m_p->Release();
        m_p = p;
    }
    T **put()
    {
        reset();
        return &m_p;
    }
    T *release() { return std::exchange(m_p, nullptr); }
    T *get() const { return m_p; }
    T *operator->() const { return m_p; }
    explicit operator bool() const { return m_p != nullptr; }

private:
    T *m_p = nullptr;
};

QString takeBstr(BSTR text)
{
    if (!text)
        return {};
    const QString result = QString::fromWCharArray(text, int(SysStringLen(text)));
    SysFreeString(text);
    return result;
}

constexpr const char *kButtonNames[] = {"left", "right", "middle"};

// What a hook callback notes about an event; everything else is looked up later on the worker thread.
struct Raw {
    bool click = true; // false: the foreground window changed
    POINT point{};
    int button = 0;    // index into kButtonNames
    HWND window = nullptr;
    qint64 epochMs = 0;
};

QString imagePath(DWORD pid)
{
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process)
        return {}; // an elevated app or one that is gone
    wchar_t buffer[MAX_PATH * 4];
    DWORD size = DWORD(std::size(buffer));
    if (!QueryFullProcessImageNameW(process, 0, buffer, &size))
        size = 0;
    CloseHandle(process);
    return QString::fromWCharArray(buffer, int(size));
}

QString fileDescription(const QString &exe)
{
    const std::wstring path = exe.toStdWString();
    DWORD ignored = 0;
    const DWORD size = GetFileVersionInfoSizeW(path.c_str(), &ignored);
    if (!size)
        return {};
    QByteArray data(int(size), 0);
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data()))
        return {};

    struct LangAndCodePage {
        WORD language, codePage;
    };
    QStringList keys;
    LangAndCodePage *translations = nullptr;
    UINT length = 0;
    if (VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation", reinterpret_cast<LPVOID *>(&translations), &length)
        && translations) {
        const UINT count = std::min<UINT>(UINT(length / sizeof(LangAndCodePage)), 4u);
        for (UINT i = 0; i < count; ++i)
            keys << u"%1%2"_s.arg(translations[i].language, 4, 16, QLatin1Char('0'))
                        .arg(translations[i].codePage, 4, 16, QLatin1Char('0'));
    }
    keys << u"040904B0"_s << u"040904E4"_s << u"000004B0"_s;

    for (const QString &key : std::as_const(keys)) {
        const std::wstring query = (u"\\StringFileInfo\\"_s + key + u"\\FileDescription"_s).toStdWString();
        wchar_t *value = nullptr;
        UINT valueLength = 0;
        if (VerQueryValueW(data.data(), query.c_str(), reinterpret_cast<LPVOID *>(&value), &valueLength) && value
            && valueLength > 1) {
            const QString description = QString::fromWCharArray(value).trimmed();
            if (!description.isEmpty())
                return description;
        }
    }
    return {};
}

struct ChildOwner {
    DWORD hostPid;
    DWORD found;
};

BOOL CALLBACK findChildOwner(HWND child, LPARAM param)
{
    auto *search = reinterpret_cast<ChildOwner *>(param);
    DWORD pid = 0;
    GetWindowThreadProcessId(child, &pid);
    if (pid && pid != search->hostPid) {
        search->found = pid;
        return FALSE;
    }
    return TRUE;
}

QString windowTitle(HWND window)
{
    if (!window)
        return {};
    wchar_t buffer[512];
    const int length = GetWindowTextW(window, buffer, int(std::size(buffer)));
    return QString::fromWCharArray(buffer, std::max(length, 0)).trimmed();
}

constexpr bool isTextInputType(CONTROLTYPEID type)
{
    return type == UIA_EditControlTypeId || type == UIA_ComboBoxControlTypeId;
}

} // namespace

// The hooks' callbacks run on the hook thread and find their collector here.
thread_local Collector *t_collector = nullptr;

class Collector {
public:
    ~Collector() { stop(); }

    bool start(qint64 startEpochMs, const QRect &rect, const QSize &video, bool nameClicks)
    {
        stop();
        m_startMs = startEpochMs;
        m_rect = rect;
        m_video = video;
        m_nameClicks = nameClicks;
        m_lastApp.clear();
        {
            std::lock_guard lock(m_eventsMutex);
            m_events.clear();
        }
        {
            std::lock_guard lock(m_queueMutex);
            m_queue.clear();
            m_closing = false;
        }

        std::promise<bool> installed;
        std::future<bool> result = installed.get_future();
        m_worker = std::thread([this] { workerMain(); });
        // The promise moves into the thread: it must outlive start().
        m_hook = std::thread([this, p = std::move(installed)]() mutable { hookMain(p); });
        if (!result.get()) {
            m_hook.join(); // it ends by itself when the hooks were refused
            endWorker();
            return false;
        }
        m_running = true;

        Raw first;
        first.click = false;
        first.window = GetForegroundWindow();
        first.epochMs = startEpochMs;
        if (first.window)
            push(first);
        return true;
    }

    void stop()
    {
        if (m_hook.joinable()) {
            PostThreadMessageW(m_hookThreadId, WM_QUIT, 0, 0);
            m_hook.join();
        }
        endWorker();
        m_running = false;
    }

    bool running() const { return m_running; }

    QList<InputEvent> events() const
    {
        std::lock_guard lock(m_eventsMutex);
        QList<InputEvent> sorted = m_events;
        std::stable_sort(sorted.begin(), sorted.end(),
                         [](const InputEvent &a, const InputEvent &b) { return a.timeSec < b.timeSec; });
        return sorted;
    }

    // Hook thread: must be quick. Takes a lock held only for a push or a pop, never while looking anything up.
    void push(const Raw &raw)
    {
        {
            std::lock_guard lock(m_queueMutex);
            m_queue.push_back(raw);
        }
        m_cv.notify_one();
    }

private:
    // --- hook thread ----------------------------------------------------------------------------

    static LRESULT CALLBACK mouseProc(int code, WPARAM wParam, LPARAM lParam)
    {
        if (code == HC_ACTION && t_collector) {
            int button = -1;
            switch (wParam) {
            case WM_LBUTTONDOWN: button = 0; break;
            case WM_RBUTTONDOWN: button = 1; break;
            case WM_MBUTTONDOWN: button = 2; break;
            default: break;
            }
            if (button >= 0) {
                Raw raw;
                raw.point = reinterpret_cast<const MSLLHOOKSTRUCT *>(lParam)->pt;
                raw.button = button;
                raw.epochMs = QDateTime::currentMSecsSinceEpoch();
                t_collector->push(raw);
            }
        }
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }

    static void CALLBACK foregroundProc(HWINEVENTHOOK, DWORD event, HWND window, LONG idObject, LONG, DWORD, DWORD)
    {
        if (event != EVENT_SYSTEM_FOREGROUND || idObject != OBJID_WINDOW || !window || !t_collector)
            return;
        Raw raw;
        raw.click = false;
        raw.window = window;
        raw.epochMs = QDateTime::currentMSecsSinceEpoch();
        t_collector->push(raw);
    }

    void hookMain(std::promise<bool> &installed)
    {
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        t_collector = this;
        // Create this thread's message queue before anybody may post WM_QUIT to it.
        MSG message;
        PeekMessageW(&message, nullptr, WM_USER, WM_USER, PM_NOREMOVE);
        m_hookThreadId = GetCurrentThreadId();

        HHOOK mouse = SetWindowsHookExW(WH_MOUSE_LL, &mouseProc, GetModuleHandleW(nullptr), 0);
        HWINEVENTHOOK foreground = nullptr;
        if (mouse)
            foreground = SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr, &foregroundProc, 0,
                                         0, WINEVENT_OUTOFCONTEXT);
        installed.set_value(mouse != nullptr);
        if (mouse) {
            // The hooks are called from inside this loop; WM_QUIT ends it.
            while (GetMessageW(&message, nullptr, 0, 0) > 0) {
                TranslateMessage(&message);
                DispatchMessageW(&message);
            }
            UnhookWindowsHookEx(mouse);
        }
        if (foreground)
            UnhookWinEvent(foreground);
        t_collector = nullptr;
    }

    // --- worker thread --------------------------------------------------------------------------

    // Whatever is still queued is handled (without asking UI Automation), then the thread ends.
    void endWorker()
    {
        if (!m_worker.joinable())
            return;
        {
            std::lock_guard lock(m_queueMutex);
            m_closing = true;
        }
        m_cv.notify_all();
        m_worker.join();
    }

    void workerMain()
    {
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        for (;;) {
            Raw raw;
            {
                std::unique_lock lock(m_queueMutex);
                m_cv.wait(lock, [this] { return !m_queue.empty() || m_closing; });
                if (m_queue.empty())
                    break;
                raw = m_queue.front();
                m_queue.pop_front();
            }
            if (raw.click)
                handleClick(raw);
            else
                handleSwitch(raw);
        }
        m_walker.reset();
        m_uia.reset();
        if (SUCCEEDED(com))
            CoUninitialize();
    }

    double secondsAt(qint64 epochMs) const { return std::max(0.0, double(epochMs - m_startMs) / 1000.0); }

    void add(const InputEvent &event)
    {
        std::lock_guard lock(m_eventsMutex);
        m_events.append(event);
    }

    void handleClick(const Raw &raw)
    {
        const QPoint screen(raw.point.x, raw.point.y);
        if (!m_rect.isEmpty() && !m_rect.contains(screen))
            return; // on another monitor: not in the video

        HWND hit = WindowFromPoint(raw.point);
        HWND root = hit ? GetAncestor(hit, GA_ROOT) : nullptr;
        DWORD pid = 0;
        if (root)
            GetWindowThreadProcessId(root, &pid);
        if (pid == GetCurrentProcessId())
            return; // ReelBrief's own pill and panel

        InputEvent event;
        event.timeSec = secondsAt(raw.epochMs);
        event.kind = u"click"_s;
        const QPoint video = inputlog::toVideoPixels(screen, m_rect, m_video);
        event.x = video.x();
        event.y = video.y();
        event.button = QString::fromLatin1(kButtonNames[raw.button]);
        event.appName = appNameFor(root, pid);
        if (event.appName.isEmpty())
            event.appName = u"Unknown app"_s;
        event.windowTitle = windowTitle(root);
        if (m_nameClicks && !m_closing)
            event.elementLabel = elementLabelAt(raw.point);
        add(event);
    }

    void handleSwitch(const Raw &raw)
    {
        if (!IsWindow(raw.window))
            return;
        HWND root = GetAncestor(raw.window, GA_ROOT);
        DWORD pid = 0;
        if (root)
            GetWindowThreadProcessId(root, &pid);
        if (!pid || pid == GetCurrentProcessId())
            return;
        const QString app = appNameFor(root, pid);
        // The same app again (a dialog of it, or back from ReelBrief) is not a switch.
        if (app.isEmpty() || (!m_lastApp.isEmpty() && app.compare(m_lastApp, Qt::CaseInsensitive) == 0))
            return;
        m_lastApp = app;

        InputEvent event;
        event.timeSec = secondsAt(raw.epochMs);
        event.kind = u"appSwitch"_s;
        event.appName = app;
        event.windowTitle = windowTitle(root);
        add(event);
    }

    // The name people know the app by: the exe's FileDescription ("Google Chrome"), else its file name.
    QString appNameFor(HWND root, DWORD pid)
    {
        QString exe = imagePath(pid);
        if (exe.isEmpty())
            return {};
        QString base = exe.section(u'\\', -1);
        if (base.compare(u"ApplicationFrameHost.exe"_s, Qt::CaseInsensitive) == 0 && root) {
            // A Store app lives in a frame window of the host; the app itself owns a child window.
            ChildOwner search{pid, 0};
            EnumChildWindows(root, &findChildOwner, reinterpret_cast<LPARAM>(&search));
            const QString inner = search.found ? imagePath(search.found) : QString();
            if (!inner.isEmpty()) {
                exe = inner;
                base = exe.section(u'\\', -1);
            }
        }
        const QString key = exe.toLower();
        auto cached = m_appNames.constFind(key);
        if (cached != m_appNames.constEnd())
            return *cached;
        QString name = fileDescription(exe);
        if (name.isEmpty())
            name = base.endsWith(u".exe"_s, Qt::CaseInsensitive) ? base.chopped(4) : base;
        m_appNames.insert(key, name);
        return name;
    }

    bool ensureAutomation()
    {
        if (m_uia)
            return true;
        if (m_automationFailed)
            return false;
        if (FAILED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, __uuidof(IUIAutomation),
                                    reinterpret_cast<void **>(m_uia.put())))
            || !m_uia || FAILED(m_uia->get_ControlViewWalker(m_walker.put())) || !m_walker) {
            m_walker.reset();
            m_uia.reset();
            m_automationFailed = true;
            return false;
        }
        // An app that does not answer must not hold the worker (and stop()) for the default 20 seconds.
        IUIAutomation6 *newer = nullptr;
        if (SUCCEEDED(m_uia->QueryInterface(__uuidof(IUIAutomation6), reinterpret_cast<void **>(&newer))) && newer) {
            newer->put_ConnectionTimeout(1000);
            newer->put_TransactionTimeout(1000);
            newer->Release();
        }
        return true;
    }

    // The control under the point as `"Name" type`. Only the Name property and the control type are read, never
    // a value or text pattern. The point's own element first, then up to two parents (a label inside a button).
    QString elementLabelAt(POINT point)
    {
        if (!ensureAutomation())
            return {};
        ComPtr<IUIAutomationElement> current;
        if (FAILED(m_uia->ElementFromPoint(point, current.put())) || !current)
            return {};
        for (int depth = 0; depth < 3 && current; ++depth) {
            BOOL isPassword = FALSE;
            current->get_CurrentIsPassword(&isPassword);
            CONTROLTYPEID type = 0;
            current->get_CurrentControlType(&type);
            if (isPassword || type == UIA_DocumentControlTypeId)
                return {}; // no password fields, no page or document contents
            const bool textInput = isTextInputType(type);
            QString name, localizedType;
            if (!textInput) {
                BSTR text = nullptr;
                if (SUCCEEDED(current->get_CurrentName(&text)))
                    name = takeBstr(text);
                text = nullptr;
                if (SUCCEEDED(current->get_CurrentLocalizedControlType(&text)))
                    localizedType = takeBstr(text);
            }
            if (const auto label = inputlog::elementLabelFor(name, localizedType, false, textInput))
                return *label;
            if (textInput)
                break;
            ComPtr<IUIAutomationElement> parent;
            if (FAILED(m_walker->GetParentElement(current.get(), parent.put())) || !parent)
                break;
            current.reset(parent.release());
        }
        return {};
    }

    // Set before the threads start, read by them.
    qint64 m_startMs = 0;
    QRect m_rect;
    QSize m_video;
    bool m_nameClicks = false;

    // Both threads write, anybody reads.
    mutable std::mutex m_eventsMutex;
    QList<InputEvent> m_events;

    std::mutex m_queueMutex;
    std::condition_variable m_cv;
    std::deque<Raw> m_queue;
    std::atomic<bool> m_closing{false};

    std::thread m_hook, m_worker;
    std::atomic<DWORD> m_hookThreadId{0};
    bool m_running = false; // the caller's thread only

    // Worker thread only.
    QString m_lastApp;
    QHash<QString, QString> m_appNames;
    ComPtr<IUIAutomation> m_uia;
    ComPtr<IUIAutomationTreeWalker> m_walker;
    bool m_automationFailed = false;
};

#else // not Windows

class Collector {
public:
    bool start(qint64, const QRect &, const QSize &, bool) { return false; }
    void stop() {}
    bool running() const { return false; }
    QList<InputEvent> events() const { return {}; }
};

#endif

} // namespace inputlog

InputLog::InputLog(QObject *parent) : QObject(parent), d(std::make_unique<inputlog::Collector>()) {}

InputLog::~InputLog()
{
    stop();
}

bool InputLog::available()
{
#ifdef Q_OS_WIN
    return true;
#else
    return false;
#endif
}

void InputLog::start(qint64 startEpochMs, const QRect &captureRect, const QSize &videoSize, bool nameClicks)
{
    m_nameClicks = d->start(startEpochMs, captureRect, videoSize, nameClicks) && nameClicks;
}

void InputLog::stop()
{
    d->stop();
}

bool InputLog::running() const
{
    return d->running();
}

QList<InputEvent> InputLog::events() const
{
    return d->events();
}
