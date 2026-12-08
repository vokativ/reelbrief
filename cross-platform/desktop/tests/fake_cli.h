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
// On success it prints the lines the real CLI prints: `Report: <project>/feedback/fake/FEEDBACK.md` and, with
// --keep-video, `Video:  <dir>/kept.mp4` (a copy: like the real CLI across drives, the original stays).
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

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

    int code = 0;
    if (std::ifstream in(dir / "exit"); in)
        in >> code;
    if (code != 0) {
        std::cerr << "reelbrief-cli error: fake failure\n";
        return code;
    }
    const fs::path report = fs::path(valueOf("--project")) / "feedback" / "fake" / "FEEDBACK.md";
    std::error_code ec;
    fs::create_directories(report.parent_path(), ec);
    std::ofstream(report) << "# fake brief\n";
    std::cout << "Session ID: fake\nReport: " << report.string() << "\n";
    if (has("--keep-video")) {
        const fs::path kept = dir / "kept.mp4";
        fs::copy_file(args.empty() ? fs::path() : fs::path(args[0]), kept, fs::copy_options::overwrite_existing, ec);
        std::cout << "Video:  " << kept.string() << "\n";
    }
    return 0;
}

} // namespace fakecli
