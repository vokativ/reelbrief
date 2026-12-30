#pragma once

#include <QtGlobal>

#ifdef Q_OS_WIN
using WinJobHandle = void *;
#endif

// Small RAII wrapper around a Win32 Job Object configured with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE.
// Assigning a child process ensures that cancelling the runner or exiting/crashing the app also
// terminates any grandchildren (ffmpeg, whisper-cli) so temp files like audio_16k.wav can be deleted.
// On non-Windows platforms this class is an inert no-op.
class WinJob {
public:
    WinJob() = default;
    ~WinJob();

    WinJob(const WinJob &) = delete;
    WinJob &operator=(const WinJob &) = delete;

    // Creates a fresh job object (closing any previous one first). Returns true on success.
    bool create();
    // Assigns `pid` to this job object. Returns false if unavailable or denied (e.g. disallowed nesting).
    bool assign(qint64 pid);
    // Terminates every process in the job and closes the handle.
    void terminateAndClose(quint32 exitCode = 1);
    // Closes the job handle without calling TerminateJobObject directly.
    void close();

    bool isValid() const;

private:
#ifdef Q_OS_WIN
    WinJobHandle m_handle = nullptr;
#endif
};
