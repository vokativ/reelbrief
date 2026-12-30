#pragma once
// Stands in for reelbrief-cli in the tests. The test binary itself is the "CLI": the app is pointed at it with
// REELBRIEF_CLI=<this test binary> and REELBRIEF_FAKE_CLI_DIR=<dir>, and the test's main() calls run() first
// when active(). Plain C++ (no Qt) so it works the same on every platform.
//
// Files in <dir>:
//   args.txt     written: the arguments, one per line
//   events.json  written: a copy of the --events file (the app deletes its own after a brief)
//   receipt-existed   written when the --receipt path was there before the CLI wrote anything
//   receipt-dir-perms written: the permission bits (octal) of the folder the receipt goes into
//   keep-reached written (mode keephang) once the kept copy is in the session folder
//   hold         read: while it exists the fake waits (the app shows "processing")
//   exit         read: the exit code (default 0)
//   mode         read: one word, what an exit code 0 means:
//                ""            the real thing: a new session folder fake[-N] under <project>/feedback with a FEEDBACK.md,
//                              stamped with the --job id in .reelbrief-job, with --keep-video a copy of the recording
//                              inside it, then the receipt (the contract: version 2 with "job", atomically, last).
//                              The recording itself is never moved or deleted.
//                "noreceipt"   everything the real thing makes and prints (Report:/Video:/AI Prompt: lines), but no receipt
//                "badjson"     the receipt is not JSON
//                "version1"    the receipt is an old one: version 1, no "job"
//                "wrongjob"    the receipt names another job than the one given (the session is stamped right)
//                "nojobfile"   the session folder has no .reelbrief-job
//                "otherjob"    the receipt echoes this run's job and the right recording but names ANOTHER run's fresh
//                              session (its .reelbrief-job holds that run's id); that session's files exist too
//                "stale"       the receipt names the report in the file `stale-report` (an old session) and makes nothing
//                "emptyreport" the FEEDBACK.md is empty
//                "otherinput"  the receipt is about another recording
//                "keptsame"    the receipt names the recording itself as the kept video
//                "keptshort"   the kept video has the recording's length but other bytes
//                "keptoutside" the kept video is a copy next to the fake's files, outside the session folder
//                "keptempty"   the kept video is empty
//                "keephang"    reaches the keep step (the copy is made), then waits for ever without a receipt
//                "hang"        ignores SIGTERM, starts a child that ignores it too (its pid in child.pid, its own in
//                              cli.pid) and never finishes
// The stdout carries a prompt that is NOT the receipt's: the app must take the receipt's.
#include <chrono>
#include <csignal>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>
#ifndef _WIN32
#include <unistd.h>
#else
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace fakecli {

inline std::string jsonString(const std::string &text)
{
    std::string out = "\"";
    for (const char c : text) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        default: out += c;
        }
    }
    return out + "\"";
}

inline bool active()
{
    return std::getenv("REELBRIEF_FAKE_CLI_DIR") != nullptr;
}

inline int run(int argc, char **argv)
{
    namespace fs = std::filesystem;
    const fs::path dir = std::getenv("REELBRIEF_FAKE_CLI_DIR");
    const std::vector<std::string> args(argv + 1, argv + argc);
    const auto valueOf = [&](const std::string &name) -> std::string {
        for (size_t i = 0; i + 1 < args.size(); ++i)
            if (args[i] == name)
                return args[i + 1];
        return {};
    };
    const auto has = [&](const std::string &name) {
        for (const std::string &a : args)
            if (a == name)
                return true;
        return false;
    };
    {
        std::ofstream out(dir / "args.txt", std::ios::binary | std::ios::trunc); // "\n" must stay "\n" on Windows
        for (const std::string &a : args)
            out << a << '\n';
    }
    std::error_code ec;
    if (!args.empty() && args[0] == "subtitles") {
        // Standalone Video-mode subtitles fake handler.
        const char *tmpEnv = std::getenv("TMPDIR");
#ifdef _WIN32
        if (!tmpEnv)
            tmpEnv = std::getenv("TEMP");
#endif
        if (tmpEnv)
            std::ofstream(dir / "subtitles-tmpdir.txt", std::ios::trunc) << tmpEnv << '\n';
        for (int i = 0; i < 1000 && fs::exists(dir / "hold"); ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        std::string outcome = "written";
        if (std::ifstream in(dir / "subtitles-outcome"); in)
            in >> outcome;
        if (outcome == "winjob_child") {
#ifdef _WIN32
            // Grandchild holding an exclusive open handle to a file in %TEMP%.
            if (tmpEnv) {
                const fs::path held = fs::path(tmpEnv) / "audio_16k.wav";
                HANDLE h = ::CreateFileW(held.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
                std::ofstream(dir / "subtitles-child.pid", std::ios::trunc) << ::GetCurrentProcessId() << std::endl;
                for (int i = 0; i < 600; ++i)
                    std::this_thread::sleep_for(std::chrono::milliseconds(100));
                if (h != INVALID_HANDLE_VALUE)
                    ::CloseHandle(h);
            }
#endif
            return 0;
        }
#ifdef _WIN32
        if (outcome == "hang") {
            std::ofstream(dir / "subtitles-cli.pid", std::ios::trunc) << ::GetCurrentProcessId() << std::endl;
            wchar_t exePath[MAX_PATH] = {};
            ::GetModuleFileNameW(nullptr, exePath, MAX_PATH);
            std::wstring cmd = std::wstring(L"\"") + exePath + L"\" subtitles winjob_dummy";
            std::ofstream(dir / "subtitles-outcome", std::ios::trunc) << "winjob_child\n";
            STARTUPINFOW si = {};
            si.cb = sizeof(si);
            PROCESS_INFORMATION pi = {};
            if (::CreateProcessW(exePath, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
                ::CloseHandle(pi.hThread);
                ::CloseHandle(pi.hProcess);
            }
            for (int i = 0; i < 600; ++i)
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            return 0;
        }
#else
        if (outcome == "hang") {
            std::signal(SIGTERM, SIG_IGN);
            std::ofstream(dir / "subtitles-cli.pid") << getpid() << std::endl;
            if (fork() == 0) {
                std::signal(SIGTERM, SIG_IGN);
                std::ofstream(dir / "subtitles-child.pid") << getpid() << std::endl;
                for (int i = 0; i < 600; ++i)
                    std::this_thread::sleep_for(std::chrono::milliseconds(100));
                _exit(0);
            }
            for (int i = 0; i < 600; ++i)
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            return 0;
        }
#endif
        if (outcome == "fail") {
            std::cerr << "reelbrief-cli error: fake subtitle failure\n";
            return 1;
        }
        const fs::path video = args.size() > 1 ? fs::path(args[1]) : fs::path();
        fs::path srt = video;
        srt.replace_extension(".srt");
        if (outcome == "written") {
            std::ofstream(srt, std::ios::binary | std::ios::trunc)
                << "1\n00:00:00,000 --> 00:00:01,000\nFake subtitle line.\n\n";
            std::cout << "{\"version\":1,\"outcome\":\"written\",\"path\":"
                      << jsonString(srt.string()) << "}\n";
        } else if (outcome == "noSpeech") {
            std::cout << "{\"version\":1,\"outcome\":\"noSpeech\"}\n";
        } else if (outcome == "noMicrophone") {
            std::cout << "{\"version\":1,\"outcome\":\"noMicrophone\"}\n";
        } else if (outcome == "toolsMissing") {
            std::cout << "{\"version\":1,\"outcome\":\"toolsMissing\",\"tool\":\"whisper-cli\"}\n";
        } else if (outcome == "alreadyExists") {
            std::cout << "{\"version\":1,\"outcome\":\"alreadyExists\",\"path\":"
                      << jsonString(srt.string()) << "}\n";
        } else {
            std::cout << "{\"version\":1,\"outcome\":\"bad\"}\n";
        }
        return 0;
    }
    const std::string receiptPath = valueOf("--receipt");
    if (!receiptPath.empty() && fs::exists(receiptPath, ec))
        std::ofstream(dir / "receipt-existed") << "yes\n";
    if (const std::string events = valueOf("--events"); !events.empty()) {
        std::ifstream in(events, std::ios::binary);
        std::ofstream out(dir / "events.json", std::ios::binary | std::ios::trunc);
        out << in.rdbuf();
    }
    for (int i = 0; i < 1000 && fs::exists(dir / "hold"); ++i) // at most 20 s
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    if (!receiptPath.empty()) {
        const auto perms = fs::status(fs::path(receiptPath).parent_path(), ec).permissions();
        std::ofstream(dir / "receipt-dir-perms") << std::oct << static_cast<unsigned>(perms) << "\n";
    }

    std::string mode;
    if (std::ifstream in(dir / "mode"); in)
        in >> mode;
    if (mode == "winjob_child") {
#ifdef _WIN32
        if (const char *tmpEnv = std::getenv("TEMP")) {
            const fs::path held = fs::path(tmpEnv) / "audio_16k.wav";
            HANDLE h = ::CreateFileW(held.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
            std::ofstream(dir / "child.pid", std::ios::trunc) << ::GetCurrentProcessId() << std::endl;
            for (int i = 0; i < 600; ++i)
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            if (h != INVALID_HANDLE_VALUE)
                ::CloseHandle(h);
        }
#endif
        return 0;
    }
#ifdef _WIN32
    if (mode == "hang") {
        std::ofstream(dir / "cli.pid", std::ios::trunc) << ::GetCurrentProcessId() << std::endl;
        if (const char *tmpEnv = std::getenv("TEMP"))
            std::ofstream(dir / "brief-tmpdir.txt", std::ios::trunc) << tmpEnv << '\n';
        wchar_t exePath[MAX_PATH] = {};
        ::GetModuleFileNameW(nullptr, exePath, MAX_PATH);
        std::wstring cmd = std::wstring(L"\"") + exePath + L"\" dummy.mp4 --project dummy";
        std::ofstream(dir / "mode", std::ios::trunc) << "winjob_child\n";
        STARTUPINFOW si = {};
        si.cb = sizeof(si);
        PROCESS_INFORMATION pi = {};
        if (::CreateProcessW(exePath, cmd.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
            ::CloseHandle(pi.hThread);
            ::CloseHandle(pi.hProcess);
        }
        for (int i = 0; i < 600; ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        return 0;
    }
#else
    if (mode == "hang") {
        std::signal(SIGTERM, SIG_IGN);
        std::ofstream(dir / "cli.pid") << getpid() << std::endl;
        if (fork() == 0) { // the child: same group, deaf to SIGTERM, outlives the CLI unless the group is killed
            std::signal(SIGTERM, SIG_IGN);
            std::ofstream(dir / "child.pid") << getpid() << std::endl;
            for (int i = 0; i < 600; ++i)
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            _exit(0);
        }
        for (int i = 0; i < 600; ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        return 0;
    }
#endif

    int code = 0;
    if (std::ifstream in(dir / "exit"); in)
        in >> code;
    if (code != 0) {
        std::cerr << "reelbrief-cli error: fake failure\n";
        return code;
    }

    const fs::path source = args.empty() ? fs::path() : fs::path(args[0]);
    const auto absolute = [&](const fs::path &p) { return fs::weakly_canonical(fs::absolute(p), ec).string(); };
    const auto writeFile = [](const fs::path &path, const std::string &text) {
        std::ofstream(path, std::ios::binary | std::ios::trunc) << text;
    };
    const auto readFile = [](const fs::path &path) {
        std::ifstream in(path, std::ios::binary);
        return std::string(std::istreambuf_iterator<char>(in), {});
    };
    // The job the app gave this run (--job); empty when it gave none. With one the receipt is version 2 and carries
    // it, and the session folder is stamped with it in `.reelbrief-job` (the contract).
    const std::string job = valueOf("--job");
    // The receipt, the contract's last step: written beside its final name, then renamed over it.
    const auto writeReceipt = [&](int version, const std::string &receiptJob, const std::string &input,
                                  const std::string &session, const std::string &report, const std::string &video,
                                  const std::string &prompt) {
        if (receiptPath.empty())
            return;
        const std::string body = "{\"version\":" + std::to_string(version)
                                 + (receiptJob.empty() ? std::string() : ",\"job\":" + jsonString(receiptJob))
                                 + ",\"input\":" + jsonString(input) + ",\"session\":" + jsonString(session)
                                 + ",\"report\":" + jsonString(report)
                                 + ",\"video\":" + (video.empty() ? std::string("null") : jsonString(video))
                                 + ",\"prompt\":" + jsonString(prompt) + "}";
        writeFile(receiptPath + ".tmp", body);
        fs::rename(receiptPath + ".tmp", receiptPath, ec);
    };
    const int version = job.empty() ? 1 : 2;

    if (mode == "stale") {
        std::ifstream in(dir / "stale-report");
        std::string path;
        std::getline(in, path);
        writeReceipt(version, job, absolute(source), absolute(fs::path(path).parent_path()), path, {}, "Prompt for the old session.");
        std::cout << "Session ID: stale\nReport: " << path << "\n";
        return 0;
    }

    const fs::path feedback = fs::path(valueOf("--project")) / "feedback";
    struct Session {
        std::string name;
        fs::path dir, report;
        std::string kept; // the kept video the receipt will name
    };
    // A new session folder fake[-N]: stamped with `stamp` (empty = no `.reelbrief-job`), with its report and, with
    // --keep-video, the kept video (which the modes below spoil).
    const auto makeSession = [&](const std::string &stamp) {
        Session s;
        s.name = "fake";
        for (int n = 2; fs::exists(feedback / s.name, ec); ++n)
            s.name = "fake-" + std::to_string(n);
        s.dir = feedback / s.name;
        fs::create_directories(s.dir, ec);
        if (!stamp.empty())
            writeFile(s.dir / ".reelbrief-job", stamp);
        s.report = s.dir / "FEEDBACK.md";
        writeFile(s.report, mode == "emptyreport" ? "" : "# fake brief\n");
        if (has("--keep-video")) {
            fs::path copy = s.dir / source.filename();
            if (mode == "keptoutside")
                copy = dir / "kept.mp4";
            if (mode == "keptsame") {
                copy = source;
            } else if (mode == "keptshort") {
                writeFile(copy, std::string(readFile(source).size(), 'X'));
            } else if (mode == "keptempty") {
                writeFile(copy, "");
            } else {
                // Like the real CLI with --keep-copy: copy, never replace, never touch the recording.
                fs::copy_file(source, copy, fs::copy_options::none, ec);
            }
            s.kept = absolute(copy);
        }
        return s;
    };

    Session session = makeSession(mode == "nojobfile" ? std::string() : job);
    std::string receiptJob = job;
    if (mode == "version1")
        receiptJob.clear();
    if (mode == "wrongjob")
        receiptJob = "another-job-id";
    if (mode == "otherjob") {
        // Another run's session, made meanwhile, stamped with ITS job: this run's receipt echoes its own job and the
        // right recording, but names that other session. Both sessions stay on disk.
        session = makeSession("another-job-id");
    }
    if (mode == "keephang") {
        std::ofstream(dir / "keep-reached") << "yes\n" << std::flush;
        for (int i = 0; i < 1200; ++i) // 60 s: the test cancels long before
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        return 0;
    }

    const std::string sessionPath = absolute(session.dir);
    const std::string reportPath = absolute(session.report);
    const std::string prompt = "Prompt for session " + session.name + ".\nSecond line.";
    std::string input = absolute(source);
    if (mode == "otherinput") {
        const fs::path other = dir / "other.mp4";
        writeFile(other, "another recording");
        input = absolute(other);
    }
    if (mode == "noreceipt") {
        // nothing
    } else if (mode == "badjson") {
        writeFile(receiptPath, "this is not json");
    } else {
        writeReceipt(mode == "version1" ? 1 : version, receiptJob, input, sessionPath, reportPath, session.kept, prompt);
    }
    // What the older CLI printed; the app does not read it.
    std::cout << "Session ID: " << session.name << "\nReport: " << reportPath << "\n";
    if (!session.kept.empty())
        std::cout << "Video:  " << session.kept << "\n";
    std::cout << "\nAI Prompt:\nThis prompt is from stdout and must not be used.\n";
    return 0;
}

} // namespace fakecli
