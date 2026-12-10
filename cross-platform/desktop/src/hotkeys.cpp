#include "hotkeys.h"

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

#ifdef Q_OS_WIN

namespace {
constexpr int kToggleId = 1;
constexpr int kFlagId = 2;
constexpr UINT kModifiers = MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT; // no repeats while the keys are held
constexpr wchar_t kClassName[] = L"ReelBriefHotkeyWindow";

QString combination(int id)
{
    return id == kToggleId ? u"Ctrl \u21E7 9"_s : u"Ctrl \u21E7 8"_s;
}

QString refusal(int id, DWORD error)
{
    if (error == ERROR_HOTKEY_ALREADY_REGISTERED)
        return combination(id) + u" is used by another app, so the shortcut won't work. Use the tray or the panel instead."_s;
    return combination(id) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
}
} // namespace

// Global scope: it is a friend of GlobalHotkeys.
struct HotkeyWindow {
    static LRESULT CALLBACK proc(HWND window, UINT message, WPARAM wParam, LPARAM lParam)
    {
        if (message == WM_HOTKEY) {
            auto *self = reinterpret_cast<GlobalHotkeys *>(GetWindowLongPtrW(window, GWLP_USERDATA));
            if (self) {
                // A press that was queued before the key was released is dropped, not delivered late.
                const int id = static_cast<int>(wParam);
                if (id == kToggleId && self->m_toggleRegistered)
                    emit self->toggleRequested();
                else if (id == kFlagId && self->m_flagRegistered)
                    emit self->flagRequested();
            }
            return 0;
        }
        return DefWindowProcW(window, message, wParam, lParam);
    }
};

GlobalHotkeys::GlobalHotkeys(QObject *parent) : QObject(parent)
{
    const HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW cls{};
    cls.cbSize = sizeof(cls);
    cls.lpfnWndProc = &HotkeyWindow::proc;
    cls.hInstance = instance;
    cls.lpszClassName = kClassName;
    if (!RegisterClassExW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        m_toggleProblem = combination(kToggleId) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
        return;
    }
    HWND window = CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, instance, nullptr);
    if (!window) {
        m_toggleProblem = combination(kToggleId) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
        return;
    }
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    m_window = window;

    if (RegisterHotKey(window, kToggleId, kModifiers, '9'))
        m_toggleRegistered = true;
    else
        m_toggleProblem = refusal(kToggleId, GetLastError());
}

GlobalHotkeys::~GlobalHotkeys()
{
    auto window = static_cast<HWND>(m_window);
    if (!window)
        return;
    if (m_toggleRegistered)
        UnregisterHotKey(window, kToggleId);
    if (m_flagRegistered)
        UnregisterHotKey(window, kFlagId);
    m_toggleRegistered = m_flagRegistered = false;
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    DestroyWindow(window);
    // Fails while another instance still has its window; the class then goes away with the process.
    UnregisterClassW(kClassName, GetModuleHandleW(nullptr));
    m_window = nullptr;
}

void GlobalHotkeys::setFlagEnabled(bool enabled)
{
    auto window = static_cast<HWND>(m_window);
    if (!window)
        return;
    if (!enabled) {
        if (m_flagRegistered)
            UnregisterHotKey(window, kFlagId);
        m_flagRegistered = false;
        setProblem(m_flagProblem, {});
        return;
    }
    if (m_flagRegistered)
        return;
    if (RegisterHotKey(window, kFlagId, kModifiers, '8')) {
        m_flagRegistered = true;
        setProblem(m_flagProblem, {});
    } else {
        setProblem(m_flagProblem, refusal(kFlagId, GetLastError()));
    }
}

#else // not Windows: no global shortcuts

GlobalHotkeys::GlobalHotkeys(QObject *parent) : QObject(parent) {}
GlobalHotkeys::~GlobalHotkeys() = default;

void GlobalHotkeys::setFlagEnabled(bool)
{
}

#endif

bool GlobalHotkeys::available() const
{
    return m_toggleRegistered;
}

QString GlobalHotkeys::problem() const
{
    return m_toggleProblem.isEmpty() ? m_flagProblem : m_toggleProblem;
}

void GlobalHotkeys::setProblem(QString &slot, const QString &text)
{
    if (slot == text)
        return;
    slot = text;
    emit problemChanged();
}
