#include "winjob.h"

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

WinJob::~WinJob()
{
    close();
}

bool WinJob::create()
{
    close();
    HANDLE job = ::CreateJobObjectW(nullptr, nullptr);
    if (!job)
        return false;

    JOBOBJECT_EXTENDED_LIMIT_INFORMATION info = {};
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!::SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, sizeof(info))) {
        ::CloseHandle(job);
        return false;
    }
    m_handle = job;
    return true;
}

bool WinJob::assign(qint64 pid)
{
    if (!m_handle || pid <= 0)
        return false;
    HANDLE proc = ::OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE, static_cast<DWORD>(pid));
    if (!proc)
        return false;
    const BOOL ok = ::AssignProcessToJobObject(static_cast<HANDLE>(m_handle), proc);
    ::CloseHandle(proc);
    return ok != 0;
}

void WinJob::terminateAndClose(quint32 exitCode)
{
    if (!m_handle)
        return;
    ::TerminateJobObject(static_cast<HANDLE>(m_handle), static_cast<UINT>(exitCode));
    ::CloseHandle(static_cast<HANDLE>(m_handle));
    m_handle = nullptr;
}

void WinJob::close()
{
    if (!m_handle)
        return;
    ::CloseHandle(static_cast<HANDLE>(m_handle));
    m_handle = nullptr;
}

bool WinJob::isValid() const
{
    return m_handle != nullptr;
}

#else

WinJob::~WinJob() = default;
bool WinJob::create() { return false; }
bool WinJob::assign(qint64) { return false; }
void WinJob::terminateAndClose(quint32) {}
void WinJob::close() {}
bool WinJob::isValid() const { return false; }

#endif
