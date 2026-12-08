#pragma once
// Stands in for reelbrief-cli in the tests. The test binary itself is the "CLI": the app is pointed at it with
// REELBRIEF_CLI=<this test binary> and REELBRIEF_FAKE_CLI_DIR=<dir>, and the test's main() calls run() first
// when active(). Plain C++ (no Qt) so it works the same on every platform.
//
// Files in <dir>:
//   args.txt     written: the arguments, one per line
//   events.json  written: a copy of the --events file (the app deletes its own after a brief)
//   hold         read: while it exists the fake waits (the app shows "processing")
//   exit         read: the exit code (default 0)
//   mode         read: one word, what an exit code 0 means: "" the real thing; "noreport" exits 0 and prints no
//                report; "stale" prints the report path in the file `stale-report` and makes nothing;
//                "keptsame" reports the recording itself as the kept video; "hang" ignores SIGTERM, starts a
//                child that ignores it too (its pid in child.pid, its own in cli.pid) and never finishes
// On success it prints the lines the real CLI prints: `Report: <project>/feedback/fake[-N]/FEEDBACK.md` (a new
// session folder every time), with --keep-video `Video:  <dir>/kept.mp4` (a copy: like the real CLI across
// drives, the original stays), and `AI Prompt:` with a prompt that names the session.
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
#endif

namespace fakecli {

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
        std::ofstream out(dir / "args.txt", std::ios::trunc);
        for (const std::string &a : args)
            out << a << '\n';
    }
    if (const std::string events = valueOf("--events"); !events.empty()) {
        std::ifstream in(events, std::ios::binary);
        std::ofstream out(dir / "events.json", std::ios::binary | std::ios::trunc);
        out << in.rdbuf();
    }
    for (int i = 0; i < 1000 && fs::exists(dir / "hold"); ++i) // at most 20 s
        std::this_thread::sleep_for(std::chrono::milliseconds(20));

    std::string mode;
    if (std::ifstream in(dir / "mode"); in)
        in >> mode;
#ifndef _WIN32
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
    std::error_code ec;
    fs::path report;
    if (mode == "stale") {
        std::ifstream in(dir / "stale-report");
        std::string path;
        std::getline(in, path);
        std::cout << "Session ID: stale\nReport: " << path << "\n";
        return 0;
    }
    if (mode == "noreport") {
        std::cout << "Session ID: none\n";
        return 0;
    }
    const fs::path feedback = fs::path(valueOf("--project")) / "feedback";
    std::string session = "fake";
    for (int n = 2; fs::exists(feedback / session, ec); ++n)
        session = "fake-" + std::to_string(n);
    report = feedback / session / "FEEDBACK.md";
    fs::create_directories(report.parent_path(), ec);
    std::ofstream(report) << "# fake brief\n";
    std::cout << "Session ID: " << session << "\nReport: " << report.string() << "\n";
    if (has("--keep-video")) {
        const fs::path source = args.empty() ? fs::path() : fs::path(args[0]);
        const fs::path kept = mode == "keptsame" ? source : dir / "kept.mp4";
        if (mode != "keptsame")
            fs::copy_file(source, kept, fs::copy_options::overwrite_existing, ec);
        std::cout << "Video:  " << kept.string() << "\n";
    }
    std::cout << "\nAI Prompt:\nPrompt for session " << session << ".\nSecond line.\n";
    return 0;
}

} // namespace fakecli
