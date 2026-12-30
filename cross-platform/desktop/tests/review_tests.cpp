// "Check Your Notes" and Setup: the pure parts (session.json -> notes, edits.json, the engine's suggestions and receipt,
// `doctor --json`), the model and SetupCheck against a stand-in for reelbrief-cli (this very binary, see
// fakeReviewCli), and the four windows loaded against the real singletons: any QML warning fails.
#include "controller.h"
#include "fonts.h"
#include "platform.h"
#include "prefs.h"
#include "reviewmodel.h"
#include "setupcheck.h"

#include <QClipboard>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

using namespace Qt::StringLiterals;

namespace {

// What `reelbrief-cli doctor --json` prints (shortened): the voice model is there but incomplete, no phone tools.
constexpr const char *kDoctorJson = R"({"version":1,"os":"windows","ready":false,"androidReady":false,)"
    R"("missing":["voiceModel"],"backend":"vulkan","backendName":"Vulkan","tools":[)"
    R"({"name":"ffmpeg","found":true,"path":"C:/App/tools/ffmpeg.exe","required":true,"hint":null},)"
    R"({"name":"ffprobe","found":true,"path":"C:/App/tools/ffprobe.exe","required":true,"hint":null},)"
    R"({"name":"whisper-cli","found":true,"path":"C:/App/tools/whisper-cli.exe","required":true,"hint":null},)"
    R"({"name":"adb","found":false,"path":null,"required":false,"hint":"winget install Google.PlatformTools"},)"
    R"({"name":"scrcpy","found":false,"path":null,"required":false,"hint":"winget install Genymobile.scrcpy"}],)"
    R"("videoDecoders":{"found":true,"required":true,"hint":null},)"
    R"("voiceModel":{"found":true,"path":"C:/App/models/ggml-base.en.bin","valid":false,"required":true,)"
    R"("hint":"reelbrief-cli download-model"},)"
    R"("vadModel":{"found":false,"path":null,"valid":false,"required":false,"hint":null}})";

constexpr const char *kSuggestJson = R"({"version":1,"sessionId":"s1","notes":[)"
    R"({"index":1,"startSec":0.0,"text":"The save button does nothing.","removed":false,"kind":null,"kindSource":null,"suggestedKind":"bug"},)"
    R"({"index":2,"startSec":2.4,"text":"maybe add a dark mode.","removed":false,"kind":null,"kindSource":null,"suggestedKind":"idea"}]})";

std::string jsonEscape(const std::string &text)
{
    std::string out;
    for (const char c : text) {
        if (c == '"' || c == '\\')
            out += '\\';
        out += c;
    }
    return out;
}

// The test binary as `reelbrief-cli`: `doctor --json`, `review <dir> --suggest`, `review <dir> --notes <f> --receipt <f>`.
// REELBRIEF_FAKE_REVIEW_DIR: where it leaves a copy of the edits it was given (edits-seen.json).
// REELBRIEF_FAKE_REVIEW_MODE: "" the real thing | "fail" exit 2 with a message | "noreceipt" exit 0, writes no receipt.
int fakeReviewCli(int argc, char **argv)
{
    namespace fs = std::filesystem;
    const std::vector<std::string> args(argv + 1, argv + argc);
    const auto valueOf = [&](const std::string &name) -> std::string {
        for (size_t i = 0; i + 1 < args.size(); ++i) {
            if (args[i] == name)
                return args[i + 1];
        }
        return {};
    };
    const std::string mode = std::getenv("REELBRIEF_FAKE_REVIEW_MODE") ? std::getenv("REELBRIEF_FAKE_REVIEW_MODE") : "";
    if (args.size() >= 2 && args[0] == "doctor" && args[1] == "--json") {
        std::cout << kDoctorJson << std::endl;
        return 0;
    }
    if (args.size() < 3 || args[0] != "review")
        return 64;
    const std::string session = args[1];
    if (args[2] == "--suggest") {
        std::cout << kSuggestJson << std::endl;
        return 0;
    }
    if (mode == "fail") {
        std::cerr << "Error: the edits do not fit this session" << std::endl;
        return 2;
    }
    const std::string edits = valueOf("--notes");
    const std::string receipt = valueOf("--receipt");
    if (const char *copyTo = std::getenv("REELBRIEF_FAKE_REVIEW_DIR")) {
        std::ifstream in(edits, std::ios::binary);
        std::ostringstream text;
        text << in.rdbuf();
        std::ofstream(fs::path(copyTo) / "edits-seen.json", std::ios::binary) << text.str();
        std::ofstream(fs::path(copyTo) / "args-seen.txt", std::ios::binary)
            << args[0] << '\n' << args[1] << '\n' << args[2] << '\n' << args[4] << '\n';
    }
    const std::string report = session + "/FEEDBACK.md";
    std::ofstream(report, std::ios::binary) << "# Feedback\n";
    if (mode != "noreceipt" && !receipt.empty()) {
        std::ofstream(receipt, std::ios::binary) << "{\"version\":1,\"session\":\"" << jsonEscape(session)
                                                 << "\",\"report\":\"" << jsonEscape(report)
                                                 << "\",\"prompt\":\"Paste this into your AI.\"}";
    }
    return 0;
}

QStringList g_warnings;
QtMessageHandler g_previousHandler = nullptr;

void collectWarnings(QtMsgType type, const QMessageLogContext &context, const QString &message)
{
    if (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg)
        g_warnings << message;
    if (g_previousHandler)
        g_previousHandler(type, context, message);
}

QQuickItem *findItem(QQuickItem *root, const QString &name)
{
    if (root->objectName() == name)
        return root;
    for (QQuickItem *child : root->childItems())
        if (QQuickItem *found = findItem(child, name))
            return found;
    return nullptr;
}

QString fixturePath()
{
    if (const QString dir = qEnvironmentVariable("REELBRIEF_FIXTURES_DIR"); !dir.isEmpty())
        return QDir(dir).filePath(u"macos-session.json"_s);
    // tests/ -> desktop/ -> cross-platform/fixtures
    return QDir(QFileInfo(QStringLiteral(__FILE__)).absolutePath()).filePath(u"../../fixtures/macos-session.json"_s);
}

QByteArray readFile(const QString &path)
{
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
}

review::Note note(int index, const QString &text)
{
    review::Note n;
    n.index = index;
    n.text = text;
    return n;
}

} // namespace

class ReviewTests : public QObject {
    Q_OBJECT

private:
    std::unique_ptr<QTemporaryDir> m_work;
    QString m_session; // <work>/feedback/s1: the fixture's session.json and its one picture

    void useFakeCli(const QString &mode = {})
    {
        qputenv("REELBRIEF_CLI", QCoreApplication::applicationFilePath().toLocal8Bit());
        qputenv("REELBRIEF_FAKE_REVIEW_CLI", "1");
        qputenv("REELBRIEF_FAKE_REVIEW_DIR", m_work->path().toLocal8Bit());
        qputenv("REELBRIEF_FAKE_REVIEW_MODE", mode.toLocal8Bit());
    }
    QString seenEdits() const { return m_work->filePath(u"edits-seen.json"_s); }

private slots:
    void initTestCase()
    {
        // The one settings file of this run (Prefs reads it once).
        static QTemporaryDir config;
        qputenv("REELBRIEF_CONFIG_DIR", config.path().toLocal8Bit());
    }

    void init()
    {
        g_warnings.clear();
        m_work = std::make_unique<QTemporaryDir>();
        m_session = m_work->filePath(u"feedback/s1"_s);
        QVERIFY(QDir().mkpath(m_session + u"/screenshots"_s));
        QVERIFY(QFile::copy(fixturePath(), m_session + u"/session.json"_s));
        QImage image(16, 9, QImage::Format_RGB32);
        image.fill(Qt::darkGray);
        QVERIFY(image.save(m_session + u"/screenshots/01a.png"_s));
        Prefs *prefs = Prefs::instance();
        prefs->setSortNotesIntoTypes(false);
        prefs->setReviewAfterRecording(true);
        prefs->setHasCompletedOnboarding(false);
        prefs->setSoundsEnabled(true);
    }

    void cleanup()
    {
        qunsetenv("REELBRIEF_CLI");
        qunsetenv("REELBRIEF_FAKE_REVIEW_CLI");
        qunsetenv("REELBRIEF_FAKE_REVIEW_DIR");
        qunsetenv("REELBRIEF_FAKE_REVIEW_MODE");
        m_work.reset();
        QVERIFY2(g_warnings.isEmpty(), qPrintable(u"QML/Qt warnings:\n"_s + g_warnings.join(u'\n')));
    }

    // --- Pure parts -------------------------------------------------------------------------------------------

    void sessionJsonOfTheMacApp()
    {
        QString error;
        const auto session = review::parseSession(readFile(fixturePath()), &error);
        QVERIFY2(session, qPrintable(error));
        QCOMPARE(session->id, u"2026-12-07_18-48-40"_s);
        QCOMPARE(session->durationSec, 4.0);
        QCOMPARE(session->notes.size(), 2);
        const review::Note &first = session->notes[0];
        QCOMPARE(first.index, 1);
        QCOMPARE(first.text, u"The save button does nothing."_s);
        QVERIFY(first.flagged);
        QVERIFY(!first.removed);
        QVERIFY(!first.hasEditedText);
        QCOMPARE(first.kind, QString());
        QCOMPARE(first.shotCount, 1);
        QCOMPARE(first.thumbnail, u"screenshots/01a.png"_s);
        QVERIFY(!session->notes[1].flagged);
        QCOMPARE(session->notes[1].startSec, 2.4);
    }

    void reviewEditsAlreadyInTheSessionFile()
    {
        const QByteArray json = R"({"sessionId":"x","durationSec":70,"notes":[
            {"index":3,"startSec":61.5,"text":"original","editedText":"fixed","kind":"praise","kindSource":"model",
             "isRemoved":true,"shots":[{"imagePath":"a.png","contextImagePath":"a-wide.png"},{"imagePath":"b.png"}]},
            {"index":4,"startSec":2,"text":"t","kind":"nonsense","shots":[]}]})";
        const auto session = review::parseSession(json);
        QVERIFY(session);
        const review::Note &a = session->notes[0];
        QCOMPARE(a.displayText(), u"fixed"_s);
        QCOMPARE(a.text, u"original"_s);
        QCOMPARE(a.kind, u"praise"_s);
        QCOMPARE(a.kindSource, u"model"_s);
        QVERIFY(a.removed);
        QCOMPARE(a.shotCount, 2);
        QCOMPARE(a.thumbnail, u"a-wide.png"_s); // the wider view first
        QCOMPARE(session->notes[1].kind, QString()); // not one of the four types
        QCOMPARE(session->notes[1].kindSource, QString());
        QCOMPARE(session->notes[1].thumbnail, QString());
    }

    void sessionFileThatIsNoSessionFile()
    {
        QString error;
        QVERIFY(!review::parseSession("not json", &error));
        QVERIFY(!error.isEmpty());
        error.clear();
        QVERIFY(!review::parseSession(R"({"sessionId":"x"})", &error));
        QVERIFY(!error.isEmpty());
    }

    void timeFormat()
    {
        QCOMPARE(review::formatTime(0), u"00:00"_s);
        QCOMPARE(review::formatTime(2.4), u"00:02"_s);
        QCOMPARE(review::formatTime(61.9), u"01:01"_s);
        QCOMPARE(review::formatTime(3600 + 62), u"61:02"_s);
        QCOMPARE(review::formatTime(-3), u"00:00"_s);
        QCOMPARE(review::kindTitle(u"praise"_s), u"Works well"_s);
        QCOMPARE(review::kindTitle(u"bug"_s), u"Bug"_s);
        QCOMPARE(review::kindTitle(u"none"_s), QString());
    }

    void onlyWhatChangedGoesToTheEngine()
    {
        QList<review::Note> loaded{note(1, u"one"_s), note(2, u"two"_s), note(3, u"three"_s), note(4, u"four"_s)};
        QList<review::Note> now = loaded;
        QVERIFY(review::changes(loaded, now).isEmpty());

        now[0].hasEditedText = true; // the user fixed a word
        now[0].editedText = u"ONE"_s;
        now[1].removed = true;
        now[2].kind = u"bug"_s;      // a type the user picked
        now[2].kindSource = u"reviewer"_s;
        now[3].kind = u"idea"_s;     // a suggested type the user kept
        now[3].kindSource = u"model"_s;
        const QList<review::Edit> edits = review::changes(loaded, now);
        QCOMPARE(edits.size(), 4);
        QCOMPARE(edits[0].index, 1);
        QCOMPARE(edits[0].text.value_or(QString()), u"ONE"_s);
        QVERIFY(!edits[0].removed && !edits[0].kind);
        QCOMPARE(edits[1].removed.value_or(false), true);
        QVERIFY(!edits[1].text && !edits[1].kind);
        QCOMPARE(edits[2].kind.value_or(QString()), u"bug"_s);
        QCOMPARE(edits[2].kindSource, u"reviewer"_s);
        QCOMPARE(edits[3].kind.value_or(QString()), u"idea"_s);
        QCOMPARE(edits[3].kindSource, u"model"_s);
    }

    void clearingATypeAndTypingTheTranscriptBack()
    {
        review::Note typed = note(1, u"one"_s);
        typed.hasEditedText = true;
        typed.editedText = u"uno"_s;
        typed.kind = u"bug"_s;
        typed.kindSource = u"reviewer"_s;
        QList<review::Note> now{typed};
        now[0].hasEditedText = false; // typed back what the transcript said
        now[0].editedText.clear();
        now[0].kind.clear();          // and took the type away
        now[0].kindSource.clear();
        const QList<review::Edit> edits = review::changes({typed}, now);
        QCOMPARE(edits.size(), 1);
        QCOMPARE(edits[0].text.value_or(QString()), u"one"_s); // the engine drops the edit when it equals the transcript
        QCOMPARE(edits[0].kind.value_or(QString()), u"none"_s);
        QCOMPARE(edits[0].kindSource, QString());
    }

    void editsFileShape()
    {
        review::Edit a;
        a.index = 2;
        a.removed = true;
        review::Edit b;
        b.index = 5;
        b.text = u"say \"hi\""_s;
        b.kind = u"question"_s;
        b.kindSource = u"model"_s;
        review::Edit c;
        c.index = 6;
        c.kind = u"none"_s;
        const QJsonObject json = QJsonDocument::fromJson(review::editsJson({a, b, c}, true)).object();
        QCOMPARE(json.value("version"_L1).toInt(), 1);
        QCOMPARE(json.value("sortIntoTypes"_L1).toBool(), true);
        const QJsonArray notes = json.value("notes"_L1).toArray();
        QCOMPARE(notes.size(), 3);
        QCOMPARE(notes[0].toObject(), (QJsonObject{{"index", 2}, {"removed", true}}));
        QCOMPARE(notes[1].toObject(),
                 (QJsonObject{{"index", 5}, {"text", "say \"hi\""}, {"kind", "question"}, {"kindSource", "model"}}));
        QCOMPARE(notes[2].toObject(), (QJsonObject{{"index", 6}, {"kind", "none"}}));
        const QJsonObject stripping = QJsonDocument::fromJson(review::editsJson({}, false)).object();
        QVERIFY(stripping.contains("sortIntoTypes"_L1));
        QCOMPARE(stripping.value("sortIntoTypes"_L1).toBool(), false);
    }

    void suggestionsAndReceipt()
    {
        const QHash<int, QString> suggestions = review::parseSuggestions(kSuggestJson);
        QCOMPARE(suggestions.size(), 2);
        QCOMPARE(suggestions.value(1), u"bug"_s);
        QCOMPARE(suggestions.value(2), u"idea"_s);
        QVERIFY(review::parseSuggestions(R"({"version":2,"notes":[{"index":1,"suggestedKind":"bug"}]})").isEmpty());
        QVERIFY(review::parseSuggestions(R"({"version":1,"notes":[{"index":1,"suggestedKind":null},{"index":2,"suggestedKind":"x"}]})").isEmpty());

        const auto receipt = review::parseReceipt(R"({"version":1,"session":"/s","report":"/s/FEEDBACK.md","prompt":"P"})");
        QVERIFY(receipt);
        QCOMPARE(receipt->report, u"/s/FEEDBACK.md"_s);
        QCOMPARE(receipt->prompt, u"P"_s);
        QVERIFY(!review::parseReceipt(R"({"version":2,"session":"/s","report":"/r","prompt":"P"})"));
        QVERIFY(!review::parseReceipt(R"({"version":1,"session":"/s","report":"","prompt":"P"})"));
        QVERIFY(!review::parseReceipt("garbage"));
    }

    void doctorReport()
    {
        const auto report = setupcheck::parseDoctor(kDoctorJson);
        QVERIFY(report);
        QVERIFY(!report->ready);
        QVERIFY(!report->androidReady);
        QCOMPARE(report->backendName, u"Vulkan"_s);
        QCOMPARE(report->items.size(), 8);
        QCOMPARE(report->items[0].name, u"ffmpeg"_s);
        QVERIFY(report->items[0].found && report->items[0].required);
        QCOMPARE(report->items[0].path, u"C:/App/tools/ffmpeg.exe"_s);
        QVERIFY(report->items[0].hint.isEmpty());
        QCOMPARE(report->items[3].name, u"adb"_s);
        QVERIFY(!report->items[3].found && !report->items[3].required);
        QCOMPARE(report->items[3].hint, u"winget install Google.PlatformTools"_s);
        QCOMPARE(report->items[5].name, u"videoDecoders"_s);
        // The voice model counts only when it is complete: the file is there but `valid` is false.
        QCOMPARE(report->items[6].name, u"voiceModel"_s);
        QVERIFY(!report->items[6].found && report->items[6].required);
        QCOMPARE(report->items[6].hint, u"reelbrief-cli download-model"_s);
        QCOMPARE(report->items[7].name, u"vadModel"_s);
        QVERIFY(!report->items[7].required);
    }

    void doctorOutputWithNoiseAndOtherVersions()
    {
        QVERIFY(setupcheck::parseDoctor(QByteArray("warming up...\n") + kDoctorJson + "\n"));
        QVERIFY(!setupcheck::parseDoctor(""));
        QVERIFY(!setupcheck::parseDoctor("ffmpeg: found\nwhisper-cli: missing\n"));
        QVERIFY(!setupcheck::parseDoctor(R"({"version":2,"ready":true,"tools":[]})"));
        QVERIFY(!setupcheck::parseDoctor(R"({"version":1,"tools":[]})"));
        const auto ready = setupcheck::parseDoctor(R"({"version":1,"ready":true,"androidReady":true,"tools":[]})");
        QVERIFY(ready && ready->ready && ready->androidReady && ready->items.isEmpty());
    }

    // --- SetupCheck against the stand-in ------------------------------------------------------------------------

    void downloadPublishesOnlyVerifiedFiles()
    {
        const QString source = m_work->filePath(u"source"_s);
        const QString target = m_work->filePath(u"models/voice.bin"_s);
        const QByteArray data("test model");
        QFile input(source);
        QVERIFY(input.open(QIODevice::WriteOnly));
        QCOMPARE(input.write(data), data.size());
        input.close();
        VoiceModel model{QUrl::fromLocalFile(source), target,
                         QCryptographicHash::hash(data, QCryptographicHash::Sha256), data.size()};
        VoiceDownload success(model, this);
        QSignalSpy done(&success, &VoiceDownload::finished);
        success.start();
        QTRY_COMPARE(done.size(), 1);
        QVERIFY(done.first().first().toString().isEmpty());

        QVERIFY(input.open(QIODevice::WriteOnly));
        QCOMPARE(input.write("bad model!"), data.size());
        input.close();
        VoiceDownload damaged(model, this);
        QSignalSpy failed(&damaged, &VoiceDownload::finished);
        damaged.start();
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(!failed.first().first().toString().isEmpty());
        QFile saved(target);
        QVERIFY(saved.open(QIODevice::ReadOnly));
        QCOMPARE(saved.readAll(), data);
    }

    void setupCheckAsksTheEngine()
    {
        useFakeCli();
        SetupCheck check(nullptr);
        QSignalSpy changed(&check, &SetupCheck::changed);
        check.refresh();
        QVERIFY(check.checking());
        QTRY_VERIFY_WITH_TIMEOUT(!check.checking(), 20000);
        QVERIFY(check.cliFound());
        QCOMPARE(check.error(), QString());
        QVERIFY(!check.ready());
        QCOMPARE(check.backendName(), u"Vulkan"_s);
        QCOMPARE(check.items().size(), 8);
        const QVariantList problems = check.problems();
        QCOMPARE(problems.size(), 1); // only the voice model is required and not there
        QCOMPARE(problems[0].toMap().value(u"name"_s).toString(), u"voiceModel"_s);
        QVERIFY(!check.voiceModelReady());
        QCOMPARE(check.voiceModelHint(), u"reelbrief-cli download-model"_s);
        QCOMPARE(check.phoneItems().size(), 2);
        QVERIFY(!check.androidReady());
        QVERIFY(changed.count() >= 2); // when it started and when it ended
    }

    void setupCheckWithoutTheEngine()
    {
        qputenv("REELBRIEF_CLI", m_work->filePath(u"no-such-cli"_s).toLocal8Bit());
        SetupCheck check(nullptr);
        check.refresh();
        QVERIFY(!check.checking());
        QVERIFY(!check.cliFound());
        QVERIFY(!check.ready());
        QVERIFY(check.error().contains(u"reelbrief-cli"_s));
        QVERIFY(check.items().isEmpty());
    }

    // --- Microphone access (the consent store's values, read as plain strings) ----------------------------------

    void microphoneAccessFromTheConsentStore()
    {
        using setupcheck::MicAccess;
        using setupcheck::MicrophoneConsent;
        const auto access = [](const QString &policy, const QString &global, const QString &app, const QString &desktop,
                               bool device = true, bool packaged = false) {
            return setupcheck::microphoneAccessFrom(MicrophoneConsent{policy, global, app, desktop, packaged}, device);
        };
        // Packaged: its own value decides. Nothing recorded yet means Windows has not been asked: never "allowed".
        QCOMPARE(access({}, u"Allow"_s, u"Allow"_s, {}, true, true), MicAccess::Allowed);
        QCOMPARE(access({}, u"Allow"_s, u"Deny"_s, {}, true, true), MicAccess::BlockedForApp);
        QCOMPARE(access({}, u"Allow"_s, {}, {}, true, true), MicAccess::PromptRequired);
        QCOMPARE(access({}, {}, {}, {}, true, true), MicAccess::PromptRequired);
        QCOMPARE(access({}, u"Allow"_s, u"Prompt"_s, {}, true, true), MicAccess::PromptRequired);
        // The switch for all apps wins over everything, a policy wins over the user.
        QCOMPARE(access({}, u"Deny"_s, u"Allow"_s, {}, true, true), MicAccess::BlockedForAll);
        QCOMPARE(access(u"Deny"_s, u"Allow"_s, u"Allow"_s, {}, true, true), MicAccess::BlockedForAll);
        QCOMPARE(access(u"Allow"_s, u"Allow"_s, u"Allow"_s, {}, true, true), MicAccess::Allowed);
        // Unpackaged: "Let desktop apps access your microphone" (on unless denied) covers a program Windows has not
        // listed yet, but the program's own value is stronger.
        QCOMPARE(access({}, u"Allow"_s, {}, {}), MicAccess::Allowed);
        QCOMPARE(access({}, {}, {}, {}), MicAccess::Allowed);
        QCOMPARE(access({}, u"Allow"_s, {}, u"Allow"_s), MicAccess::Allowed);
        QCOMPARE(access({}, u"Allow"_s, {}, u"Deny"_s), MicAccess::BlockedForApp);
        QCOMPARE(access({}, u"Allow"_s, u"Allow"_s, u"Deny"_s), MicAccess::BlockedForApp);
        QCOMPARE(access({}, u"Allow"_s, u"Deny"_s, u"Allow"_s), MicAccess::BlockedForApp);
        // Case and spaces do not matter.
        QCOMPARE(access({}, u" deny "_s, {}, {}), MicAccess::BlockedForAll);
        // No microphone: said so unless access is off (that is the thing to fix first).
        QCOMPARE(access({}, u"Allow"_s, u"Allow"_s, {}, false), MicAccess::NoDevice);
        QCOMPARE(access({}, u"Deny"_s, u"Allow"_s, {}, false), MicAccess::BlockedForAll);

        QVERIFY(setupcheck::microphoneProblem(MicAccess::Allowed).isEmpty());
        QVERIFY(setupcheck::microphoneProblem(MicAccess::PromptRequired).contains(u"permission"_s));
        QVERIFY(setupcheck::microphoneProblem(MicAccess::BlockedForApp).contains(u"ReelBrief"_s));
        QVERIFY(setupcheck::microphoneProblem(MicAccess::BlockedForAll).contains(u"all apps"_s));
        QVERIFY(!setupcheck::microphoneProblem(MicAccess::NoDevice).isEmpty());
    }

    // --- The microphone gate against the fake Windows (REELBRIEF_FAKE_MICROPHONE) --------------------------------

    void gateLadder_data()
    {
        using setupcheck::MicAccess;
        QTest::addColumn<QString>("fake");
        QTest::addColumn<int>("before");
        QTest::addColumn<int>("after");
        QTest::addColumn<int>("firstRequests");
        QTest::addColumn<int>("secondRequests");
        QTest::addColumn<int>("settingsOpened");
        const auto row = [](const char *name, const char *fake, MicAccess before, MicAccess after, int first, int second,
                            int settings) {
            QTest::newRow(name) << QString::fromLatin1(fake) << int(before) << int(after) << first << second << settings;
        };
        row("allowed: nothing to do", "", MicAccess::Allowed, MicAccess::Allowed, 0, 0, 0);
        row("a person says yes to the first request", "prompt:allow", MicAccess::PromptRequired, MicAccess::Allowed, 1, 0, 0);
        row("a person says no: that is the end of it", "prompt:deny", MicAccess::PromptRequired, MicAccess::BlockedForApp, 1, 0, 0);
        row("the first request does nothing, the second is answered", "prompt:allow2", MicAccess::PromptRequired,
            MicAccess::Allowed, 1, 1, 0);
        row("neither request does anything: Settings", "prompt", MicAccess::PromptRequired, MicAccess::PromptRequired, 1, 1, 1);
        row("off for the app: Settings, no request", "user", MicAccess::BlockedForApp, MicAccess::BlockedForApp, 0, 0, 1);
        row("off for all apps: Settings, no request", "system", MicAccess::BlockedForAll, MicAccess::BlockedForAll, 0, 0, 1);
        row("no microphone: nothing to ask or open", "none", MicAccess::NoDevice, MicAccess::NoDevice, 0, 0, 0);
    }

    void gateLadder()
    {
        QFETCH(QString, fake);
        QFETCH(int, before);
        QFETCH(int, after);
        QFETCH(int, firstRequests);
        QFETCH(int, secondRequests);
        QFETCH(int, settingsOpened);
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        qputenv("REELBRIEF_FAKE_MICROPHONE", fake.toLocal8Bit());
        MicrophoneGate *gate = MicrophoneGate::instance();
        gate->reset();
        QSignalSpy finished(gate, &MicrophoneGate::requestFinished);
        QCOMPARE(int(gate->check()), before);
        gate->request();
        QTRY_COMPARE(finished.count(), 1);
        QCOMPARE(int(finished.at(0).at(0).value<setupcheck::MicAccess>()), after);
        QCOMPARE(int(gate->check()), after);
        QVERIFY(!gate->asking());
        QCOMPARE(gate->requestsMade(1), firstRequests);
        QCOMPARE(gate->requestsMade(2), secondRequests);
        QCOMPARE(gate->settingsOpened(), settingsOpened);
        QCOMPARE(gate->watching(), settingsOpened > 0);
        gate->reset();
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        qunsetenv("REELBRIEF_FAKE_RECORDER");
    }

    // A request nobody answers (no prompt was drawn) can be given up; while it waits, a second click asks nothing more
    // and a late answer is ignored.
    void gateAskingIsEscapable()
    {
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        qputenv("REELBRIEF_FAKE_MICROPHONE", "prompt:hang");
        MicrophoneGate *gate = MicrophoneGate::instance();
        gate->reset();
        QSignalSpy finished(gate, &MicrophoneGate::requestFinished);
        QSignalSpy askingChanged(gate, &MicrophoneGate::askingChanged);
        gate->request();
        QVERIFY(gate->asking());
        gate->request(); // ignored
        QCOMPARE(gate->requestsMade(1), 1);
        QCOMPARE(finished.count(), 0);
        gate->cancel();
        QVERIFY(!gate->asking());
        QCOMPARE(finished.count(), 1);
        QCOMPARE(int(finished.at(0).at(0).value<setupcheck::MicAccess>()), int(setupcheck::MicAccess::PromptRequired));
        QCOMPARE(askingChanged.count(), 2); // on, off
        gate->request(); // asks again after giving up
        QVERIFY(gate->asking());
        QCOMPARE(gate->requestsMade(1), 2);
        gate->reset();
        QVERIFY(!gate->asking());
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        qunsetenv("REELBRIEF_FAKE_RECORDER");
    }

    // After Settings was opened the setting is watched: a change ends the watch (and is announced); so does time.
    void gateWatchesSettingsUntilTheyChange()
    {
        using setupcheck::MicAccess;
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        qputenv("REELBRIEF_FAKE_MICROPHONE", "user");
        MicrophoneGate *gate = MicrophoneGate::instance();
        gate->reset();
        QSignalSpy changed(gate, &MicrophoneGate::accessChanged);
        QCOMPARE(gate->check(), MicAccess::BlockedForApp);
        gate->openSettingsAndWatch();
        QVERIFY(gate->watching());
        QCOMPARE(gate->settingsOpened(), 1);
        qputenv("REELBRIEF_FAKE_MICROPHONE", ""); // the user turned the switch on
        QTRY_VERIFY(changed.count() == 1);
        QCOMPARE(changed.at(0).at(0).value<MicAccess>(), MicAccess::Allowed);
        QCOMPARE(changed.at(0).at(1).value<MicAccess>(), MicAccess::BlockedForApp);
        QTRY_VERIFY(!gate->watching());

        // Nothing changes: the watch gives up on its own.
        qputenv("REELBRIEF_FAKE_MICROPHONE", "system");
        QCOMPARE(gate->check(), MicAccess::BlockedForAll);
        gate->openSettingsAndWatch();
        QVERIFY(gate->watching());
        QTRY_VERIFY_WITH_TIMEOUT(!gate->watching(), 4000);
        gate->reset();
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        qunsetenv("REELBRIEF_FAKE_RECORDER");
    }

    // Windows tells by itself when the switch is turned (here: after 150 ms), with nobody asking.
    void gateHearsFromWindows()
    {
        using setupcheck::MicAccess;
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        qputenv("REELBRIEF_FAKE_MICROPHONE", "flip:150:user");
        MicrophoneGate *gate = MicrophoneGate::instance();
        gate->reset();
        QSignalSpy changed(gate, &MicrophoneGate::accessChanged);
        QCOMPARE(gate->check(), MicAccess::Allowed);
        QTRY_COMPARE(changed.count(), 1);
        QCOMPARE(changed.at(0).at(0).value<MicAccess>(), MicAccess::BlockedForApp);
        QCOMPARE(gate->access(), MicAccess::BlockedForApp);
        gate->reset();
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        qunsetenv("REELBRIEF_FAKE_RECORDER");
    }

    // `--mic-probe` prints one JSON object whatever the platform.
    void micProbeIsOneJsonObject()
    {
        const QJsonDocument doc = QJsonDocument::fromJson(setupcheck::microphoneProbeJson());
        QVERIFY(doc.isObject());
        QVERIFY(doc.object().contains(u"supported"_s));
#ifdef Q_OS_WIN
        QVERIFY(doc.object().value(u"supported"_s).toBool());
        for (const char *key : {"packaged", "appCapability", "deviceAccessInformation", "consentStore", "wasapi"})
            QVERIFY2(doc.object().contains(QLatin1StringView(key)), key);
#endif
    }

    void consentKeyOfAProgram()
    {
        QCOMPARE(setupcheck::consentKeyForExe(u"C:\\Program Files\\ReelBrief\\reelbrief-desktop.exe"_s),
                 u"C:#Program Files#ReelBrief#reelbrief-desktop.exe"_s);
        QCOMPARE(setupcheck::consentKeyForExe(u"C:/Users/me/app.exe"_s), u"C:#Users#me#app.exe"_s);
    }

    void folderChooserPaths()
    {
        SetupCheck check(nullptr);
        const QString folder = m_work->filePath(u"Documents/ReelBrief"_s);
        QCOMPARE(check.pathOf(check.urlOf(folder)), QDir::cleanPath(folder));
#ifdef Q_OS_WIN
        QVERIFY(check.displayPath(u"C:/Users/me/Documents/ReelBrief"_s).contains(u'\\'));
#else
        QCOMPARE(check.displayPath(QDir::homePath() + u"/Documents/ReelBrief"_s), u"~/Documents/ReelBrief"_s);
#endif
    }

    // --- The model against the stand-in -------------------------------------------------------------------------

    void modelLoadsTheNotes()
    {
        ReviewModel model;
        QSignalSpy dirChanged(&model, &ReviewModel::sessionDirChanged);
        model.setSessionDir(m_session);
        QCOMPARE(dirChanged.count(), 1);
        QVERIFY(model.loaded());
        QCOMPARE(model.error(), QString());
        QCOMPARE(model.rowCount(), 2);
        QCOMPARE(model.activeCount(), 2);
        QCOMPARE(model.flaggedCount(), 1);
        QCOMPARE(model.duration(), u"00:04"_s);
        QVERIFY(!model.edited());
        const QModelIndex first = model.index(0);
        QCOMPARE(model.data(first, ReviewModel::NumberRole).toInt(), 1);
        QCOMPARE(model.data(first, ReviewModel::TextRole).toString(), u"The save button does nothing."_s);
        QCOMPARE(model.data(first, ReviewModel::TimeRole).toString(), u"00:00"_s);
        QCOMPARE(model.data(first, ReviewModel::FlaggedRole).toBool(), true);
        QCOMPARE(model.data(first, ReviewModel::ShotCountRole).toInt(), 1);
        QCOMPARE(model.data(first, ReviewModel::ThumbnailRole).toUrl(),
                 QUrl::fromLocalFile(m_session + u"/screenshots/01a.png"_s));
        QCOMPARE(model.data(model.index(1), ReviewModel::TimeRole).toString(), u"00:02"_s);
        QCOMPARE(model.roleNames().value(ReviewModel::SuggestedRole), QByteArray("suggestedKind"));
    }

    void modelWithoutASessionFile()
    {
        ReviewModel model;
        model.setSessionDir(m_work->filePath(u"feedback/gone"_s));
        QVERIFY(!model.loaded());
        QVERIFY(!model.error().isEmpty());
        QCOMPARE(model.rowCount(), 0);
        QCOMPARE(model.sessionDir(), m_work->filePath(u"feedback/gone"_s));
    }

    void modelKeepsOnlyPicturesInsideTheSession()
    {
        QFile file(m_session + u"/session.json"_s);
        QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
        file.write(R"({"sessionId":"s1","durationSec":3,"notes":[
            {"index":1,"startSec":0,"text":"a","shots":[{"imagePath":"../../outside.png"}]},
            {"index":2,"startSec":1,"text":"b","shots":[{"imagePath":"screenshots/missing.png"}]}]})");
        file.close();
        ReviewModel model;
        model.setSessionDir(m_session);
        QCOMPARE(model.rowCount(), 2);
        QCOMPARE(model.data(model.index(0), ReviewModel::ThumbnailRole).toUrl(), QUrl());
        QCOMPARE(model.data(model.index(1), ReviewModel::ThumbnailRole).toUrl(), QUrl());
        QCOMPARE(model.data(model.index(1), ReviewModel::ShotCountRole).toInt(), 1);
    }

    void modelEditsTheNotes()
    {
        ReviewModel model;
        model.setSessionDir(m_session);
        QSignalSpy summary(&model, &ReviewModel::summaryChanged);

        model.setText(0, u"The save button is broken."_s);
        QCOMPARE(model.data(model.index(0), ReviewModel::TextRole).toString(), u"The save button is broken."_s);
        QCOMPARE(model.data(model.index(0), ReviewModel::EditedRole).toBool(), true);
        QVERIFY(model.edited());
        // Typing the transcript back is no edit at all.
        model.setText(0, u"The save button does nothing."_s);
        QCOMPARE(model.data(model.index(0), ReviewModel::EditedRole).toBool(), false);
        QVERIFY(!model.edited());

        model.setKind(1, u"idea"_s);
        QCOMPARE(model.data(model.index(1), ReviewModel::KindRole).toString(), u"idea"_s);
        QCOMPARE(model.data(model.index(1), ReviewModel::KindSourceRole).toString(), u"reviewer"_s);
        model.setKind(1, u"nonsense"_s); // not a type: ignored
        QCOMPARE(model.data(model.index(1), ReviewModel::KindRole).toString(), u"idea"_s);
        model.setKind(1, QString());
        QCOMPARE(model.data(model.index(1), ReviewModel::KindRole).toString(), QString());
        QCOMPARE(model.data(model.index(1), ReviewModel::KindSourceRole).toString(), QString());

        model.setRemoved(0, true);
        QCOMPARE(model.activeCount(), 1);
        QCOMPARE(model.flaggedCount(), 0); // the flagged note is out
        QCOMPARE(model.data(model.index(0), ReviewModel::RemovedRole).toBool(), true);
        model.restore(0);
        QCOMPARE(model.activeCount(), 2);
        QCOMPARE(model.flaggedCount(), 1);
        QVERIFY(!model.edited());
        QVERIFY(summary.count() > 0);

        // Out of range rows are ignored.
        model.setText(7, u"x"_s);
        model.setRemoved(-1, true);
        model.acceptSuggestion(9);
    }

    void modelSuggestsTypesOnlyWhileSortingIsOn()
    {
        useFakeCli();
        ReviewModel model;
        model.setSessionDir(m_session);
        QVERIFY(!model.suggesting()); // sorting is off: nobody asks the engine
        QCOMPARE(model.data(model.index(0), ReviewModel::SuggestedRole).toString(), QString());
        QCOMPARE(model.suggestionCount(), 0);

        Prefs::instance()->setSortNotesIntoTypes(true);
        QTRY_COMPARE_WITH_TIMEOUT(model.data(model.index(0), ReviewModel::SuggestedRole).toString(), u"bug"_s, 20000);
        QCOMPARE(model.data(model.index(1), ReviewModel::SuggestedRole).toString(), u"idea"_s);
        QCOMPARE(model.suggestionCount(), 2);
        // A suggestion is not a type yet.
        QCOMPARE(model.data(model.index(0), ReviewModel::KindRole).toString(), QString());
        QVERIFY(!model.edited());

        model.acceptSuggestion(0);
        QCOMPARE(model.data(model.index(0), ReviewModel::KindRole).toString(), u"bug"_s);
        QCOMPARE(model.data(model.index(0), ReviewModel::KindSourceRole).toString(), u"model"_s);
        QCOMPARE(model.data(model.index(0), ReviewModel::SuggestedRole).toString(), QString()); // taken
        model.setRemoved(1, true);                       // a removed note shows no suggestion
        QCOMPARE(model.data(model.index(1), ReviewModel::SuggestedRole).toString(), QString());
        model.restore(1);
        model.acceptAllSuggestions();
        QCOMPARE(model.data(model.index(1), ReviewModel::KindRole).toString(), u"idea"_s);
        QCOMPARE(model.suggestionCount(), 0);

        Prefs::instance()->setSortNotesIntoTypes(false); // off again: hidden
        model.setKind(0, QString());
        QCOMPARE(model.data(model.index(0), ReviewModel::SuggestedRole).toString(), QString());
    }

    void modelSavesThroughTheEngine()
    {
        useFakeCli();
        Prefs::instance()->setSortNotesIntoTypes(true);
        ReviewModel model;
        model.setSessionDir(m_session);
        model.setText(0, u"The save button is broken."_s);
        model.setKind(0, u"bug"_s);
        model.setRemoved(1, true);

        QSignalSpy saved(&model, &ReviewModel::saved);
        QSignalSpy failed(&model, &ReviewModel::failed);
        model.save();
        QVERIFY(model.saving());
        QTRY_COMPARE_WITH_TIMEOUT(saved.count(), 1, 20000);
        QCOMPARE(failed.count(), 0);
        QVERIFY(!model.saving());
        QCOMPARE(model.error(), QString());
        QCOMPARE(saved.at(0).at(0).toString(), m_session + u"/FEEDBACK.md"_s);
        QCOMPARE(saved.at(0).at(1).toString(), u"Paste this into your AI."_s);
        QVERIFY(!model.edited()); // what is on disk is the new starting point

        // What the engine was told: the session folder, and only what changed.
        QCOMPARE(QString::fromUtf8(readFile(m_work->filePath(u"args-seen.txt"_s))).split(u'\n').mid(0, 3),
                 (QStringList{u"review"_s, m_session, u"--notes"_s}));
        const QJsonObject edits = QJsonDocument::fromJson(readFile(seenEdits())).object();
        QCOMPARE(edits.value("version"_L1).toInt(), 1);
        QCOMPARE(edits.value("sortIntoTypes"_L1).toBool(), true);
        QCOMPARE(edits.value("notes"_L1).toArray(),
                 (QJsonArray{QJsonObject{{"index", 1}, {"text", "The save button is broken."}, {"kind", "bug"},
                                         {"kindSource", "reviewer"}},
                             QJsonObject{{"index", 2}, {"removed", true}}}));
    }

    void modelSaveWithSortingOffTellsTheEngineToDropTypes()
    {
        useFakeCli();
        ReviewModel model;
        model.setSessionDir(m_session);
        QSignalSpy saved(&model, &ReviewModel::saved);
        model.save(); // nothing changed: the engine still rewrites the report and answers with the prompt
        QTRY_COMPARE_WITH_TIMEOUT(saved.count(), 1, 20000);
        const QJsonObject edits = QJsonDocument::fromJson(readFile(seenEdits())).object();
        QCOMPARE(edits.value("sortIntoTypes"_L1).toBool(), false);
        QVERIFY(edits.value("notes"_L1).toArray().isEmpty());
    }

    void modelSaveFailsInPlainWords()
    {
        useFakeCli(u"fail"_s);
        ReviewModel model;
        model.setSessionDir(m_session);
        model.setRemoved(0, true);
        QSignalSpy saved(&model, &ReviewModel::saved);
        QSignalSpy failed(&model, &ReviewModel::failed);
        model.save();
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 20000);
        QCOMPARE(saved.count(), 0);
        QVERIFY(!model.saving());
        const QString sentence = failed.at(0).at(0).toString();
        QVERIFY(sentence.startsWith(u"Your changes were not saved."_s));
        QVERIFY2(sentence.contains(u"the edits do not fit this session"_s), qPrintable(sentence));
        QCOMPARE(model.error(), sentence);
        QVERIFY(model.edited()); // nothing is lost: the user can try again
    }

    void modelDoesNotBelieveASaveWithoutReceipt()
    {
        useFakeCli(u"noreceipt"_s);
        ReviewModel model;
        model.setSessionDir(m_session);
        QSignalSpy saved(&model, &ReviewModel::saved);
        QSignalSpy failed(&model, &ReviewModel::failed);
        model.save();
        QTRY_COMPARE_WITH_TIMEOUT(failed.count(), 1, 20000);
        QCOMPARE(saved.count(), 0);
    }

    void modelWithoutTheEngine()
    {
        qputenv("REELBRIEF_CLI", m_work->filePath(u"no-such-cli"_s).toLocal8Bit());
        ReviewModel model;
        model.setSessionDir(m_session);
        QSignalSpy failed(&model, &ReviewModel::failed);
        model.save();
        QCOMPARE(failed.count(), 1);
        QVERIFY(failed.at(0).at(0).toString().contains(u"reelbrief-cli"_s));
        QVERIFY(!model.saving());
    }

    // --- The windows, against the real singletons ---------------------------------------------------------------

    void windowsLoadWithoutWarnings_data()
    {
        QTest::addColumn<bool>("dark");
        QTest::newRow("light") << false;
        QTest::newRow("dark") << true;
    }

    void windowsLoadWithoutWarnings()
    {
        QFETCH(bool, dark);
        useFakeCli();
        Platform platform(false);
        platform.forceReducedMotion(true);
        platform.forceDark(dark);
        Controller controller(&platform);
        QQmlEngine engine;

        const auto open = [&](const QString &type, const QVariantMap &properties = {}) -> std::unique_ptr<QQuickWindow> {
            QQmlComponent component(&engine, QUrl(u"qrc:/qt/qml/ReelBrief/%1.qml"_s.arg(type)));
            std::unique_ptr<QObject> object(component.create());
            if (!object)
                qFatal("cannot create %s: %s", qPrintable(type), qPrintable(component.errorString()));
            auto *window = qobject_cast<QQuickWindow *>(object.get());
            if (!window)
                qFatal("%s is not a window", qPrintable(type));
            object.release();
            for (auto it = properties.cbegin(); it != properties.cend(); ++it)
                window->setProperty(qPrintable(it.key()), it.value());
            window->show();
            if (!QTest::qWaitForWindowExposed(window))
                qFatal("%s was never exposed", qPrintable(type));
            return std::unique_ptr<QQuickWindow>(window);
        };
        const auto item = [](QQuickWindow *window, const char *name) {
            QQuickItem *found = findItem(window->contentItem(), QString::fromLatin1(name));
            if (!found)
                qFatal("no item named %s", name);
            return found;
        };

        // Setup: asks the engine; what is missing is shown with its hint; Done marks it as seen.
        {
            auto setup = open(u"SetupWindow"_s);
            QTRY_VERIFY_WITH_TIMEOUT(item(setup.get(), "toolsMissing")->isVisible(), 20000);
            QVERIFY(!item(setup.get(), "toolsReady")->isVisible());
            QVERIFY(item(setup.get(), "doneButton")->isVisible());
            QVERIFY(setup->height() > 0);
            QVERIFY(setup->grabWindow().width() > 0);
            QVERIFY(!Prefs::instance()->hasCompletedOnboarding());
            QMetaObject::invokeMethod(item(setup.get(), "doneButton"), "clicked");
            QVERIFY(Prefs::instance()->hasCompletedOnboarding());
            QTRY_VERIFY(!setup->isVisible());
        }

        // Settings: the switches write straight to Prefs.
        {
            auto settings = open(u"SettingsWindow"_s);
            const bool sounds = Prefs::instance()->soundsEnabled();
            QMetaObject::invokeMethod(item(settings.get(), "soundsSwitch"), "toggled");
            QCOMPARE(Prefs::instance()->soundsEnabled(), !sounds);
            QMetaObject::invokeMethod(item(settings.get(), "soundsSwitch"), "toggled");
            QCOMPARE(Prefs::instance()->soundsEnabled(), sounds);
            const bool sort = Prefs::instance()->sortNotesIntoTypes();
            QMetaObject::invokeMethod(item(settings.get(), "sortSwitch"), "toggled");
            QCOMPARE(Prefs::instance()->sortNotesIntoTypes(), !sort);
            Prefs::instance()->setSortNotesIntoTypes(false);
            QVERIFY(settings->grabWindow().width() > 0);
        }

        // Recording prompt: the three modes, Enter's button confirms with what is picked.
        {
            auto prompt = open(u"RecordingPromptWindow"_s, {{u"initialMode"_s, 1}});
            QSignalSpy confirmed(prompt.get(), SIGNAL(confirmed(int,bool)));
            QSignalSpy cancelled(prompt.get(), SIGNAL(cancelled()));
            QMetaObject::invokeMethod(item(prompt.get(), "recordButton"), "clicked");
            QCOMPARE(confirmed.count(), 1);
            QCOMPARE(confirmed.at(0).at(0).toInt(), 1);
            QCOMPARE(confirmed.at(0).at(1).toBool(), false);
            QCOMPARE(cancelled.count(), 0);
            QTRY_VERIFY(!prompt->isVisible());
        }
        {
            auto prompt = open(u"RecordingPromptWindow"_s, {{u"initialMode"_s, 2}});
            QSignalSpy confirmed(prompt.get(), SIGNAL(confirmed(int,bool)));
            QSignalSpy cancelled(prompt.get(), SIGNAL(cancelled()));
            prompt->close(); // the window's own close button counts as Cancel
            QCOMPARE(cancelled.count(), 1);
            QCOMPARE(confirmed.count(), 0);
        }

        // Check Your Notes: lists the notes, Save & Copy goes through the engine, tells the controller, closes.
        {
            auto review = open(u"ReviewWindow"_s, {{u"sessionDir"_s, m_session}});
            QQuickItem *notes = item(review.get(), "notes");
            QCOMPARE(notes->property("count").toInt(), 2);
            QVERIFY(review->grabWindow().width() > 0);
            QVERIFY(item(review.get(), "saveButton")->isEnabled());
            QMetaObject::invokeMethod(item(review.get(), "saveButton"), "clicked");
            QTRY_VERIFY_WITH_TIMEOUT(!review->isVisible(), 20000);
            QCOMPARE(QGuiApplication::clipboard()->text(), u"Paste this into your AI."_s);
            QVERIFY(QFileInfo(m_session + u"/FEEDBACK.md"_s).isFile());
        }
        {
            // Skip closes without asking the engine anything.
            QFile::remove(m_session + u"/FEEDBACK.md"_s);
            auto review = open(u"ReviewWindow"_s, {{u"sessionDir"_s, m_session}});
            QMetaObject::invokeMethod(item(review.get(), "skipButton"), "clicked");
            QTRY_VERIFY(!review->isVisible());
            QVERIFY(!QFileInfo(m_session + u"/FEEDBACK.md"_s).exists());
        }
    }

    void multiShotReviewBadgesTraversalAndSwitcher()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString shotsDir = dir.filePath(u"screenshots"_s);
        QVERIFY(QDir().mkpath(shotsDir));
        const QString img1 = shotsDir + u"/01a.png"_s;
        const QString img2 = shotsDir + u"/01b.png"_s;
        const QString img3 = shotsDir + u"/01c.png"_s;
        const QString img4 = shotsDir + u"/01d.png"_s;
        QImage px(16, 10, QImage::Format_RGB32);
        px.fill(Qt::darkGray);
        for (const QString &p : {img1, img2, img3, img4})
            QVERIFY(px.save(p));

        const QJsonObject sessionObj{
            {u"sessionId"_s, u"s-multi"_s},
            {u"durationSec"_s, 30.0},
            {u"notes"_s, QJsonArray{
                QJsonObject{
                    {u"index"_s, 1},
                    {u"startSec"_s, 2.0},
                    {u"text"_s, u"Multiple screenshots here."_s},
                    {u"isFlagged"_s, true},
                    {u"shots"_s, QJsonArray{
                        QJsonObject{{u"imagePath"_s, u"screenshots/01a.png"_s}, {u"timeSec"_s, 2.0}, {u"reason"_s, u"flag"_s}, {u"kind"_s, u"still"_s}},
                        QJsonObject{{u"imagePath"_s, u"screenshots/01b.png"_s}, {u"timeSec"_s, 5.0}, {u"reason"_s, u"screenChange"_s}, {u"kind"_s, u"change"_s}},
                        QJsonObject{{u"imagePath"_s, u"screenshots/01c.png"_s}, {u"timeSec"_s, 7.0}, {u"reason"_s, u"screenChange"_s}, {u"kind"_s, u"transient"_s}},
                        QJsonObject{{u"imagePath"_s, u"screenshots/01d.png"_s}, {u"timeSec"_s, 9.0}, {u"reason"_s, u"context"_s}, {u"kind"_s, u"still"_s}},
                        QJsonObject{{u"imagePath"_s, u"../outside.png"_s}, {u"timeSec"_s, 10.0}, {u"reason"_s, u"context"_s}, {u"kind"_s, u"still"_s}},
                    }}
                }
            }}
        };
        const QByteArray raw = QJsonDocument(sessionObj).toJson();
        const auto parsed = review::parseSession(raw);
        QVERIFY(parsed.has_value());
        QCOMPARE(parsed->notes.size(), 1);
        QCOMPARE(parsed->notes[0].shots.size(), 5);
        QCOMPARE(parsed->notes[0].shots[0].badge, u"FLAGGED \u00b7 00:02"_s);
        QCOMPARE(parsed->notes[0].shots[1].badge, u"AFTER \u00b7 00:05"_s);
        QCOMPARE(parsed->notes[0].shots[2].badge, u"BRIEF \u00b7 00:07"_s);
        QCOMPARE(parsed->notes[0].shots[3].badge, u"SCREEN \u00b7 00:09"_s);

        QFile f(dir.filePath(u"session.json"_s));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(raw);
        f.close();

        // Model filters traversal shot out and refuses openShot outside sessionDir.
        ReviewModel model;
        model.setSessionDir(dir.path());
        QCOMPARE(model.rowCount(), 1);
        const QVariantList shots = model.data(model.index(0), ReviewModel::ShotsRole).toList();
        QCOMPARE(shots.size(), 4);
        QVERIFY(!model.openShot(QUrl::fromLocalFile(QDir::cleanPath(dir.filePath(u"../outside.png"_s)))));
        QVERIFY(!model.openShot(QUrl(u"https://example.com/a.png"_s)));

        // QML switcher cycles < 1 / 4 > forward and back.
        Platform platform(false);
        platform.forceReducedMotion(true);
        Controller controller(&platform);
        QQmlEngine engine;
        QQmlComponent component(&engine, QUrl(u"qrc:/qt/qml/ReelBrief/ReviewWindow.qml"_s));
        std::unique_ptr<QObject> obj(component.create());
        QVERIFY2(obj != nullptr, qPrintable(component.errorString()));
        auto *win = qobject_cast<QQuickWindow *>(obj.get());
        QVERIFY(win != nullptr);
        win->setProperty("sessionDir", dir.path());
        win->show();
        QVERIFY(QTest::qWaitForWindowExposed(win));
        QTRY_VERIFY(findItem(win->contentItem(), u"shotSwitcher"_s) != nullptr);
        QQuickItem *switcher = findItem(win->contentItem(), u"shotSwitcher"_s);
        QVERIFY(switcher->isVisible());
        QQuickItem *counter = findItem(win->contentItem(), u"shotCounter"_s);
        QQuickItem *badge = findItem(win->contentItem(), u"shotBadge"_s);
        QQuickItem *next = findItem(win->contentItem(), u"nextShot"_s);
        QQuickItem *prev = findItem(win->contentItem(), u"prevShot"_s);
        QVERIFY(counter && badge && next && prev);
        QCOMPARE(counter->property("text").toString(), u"1 / 4"_s);
        QMetaObject::invokeMethod(next, "forceActiveFocus");
        QTest::keyClick(win, Qt::Key_Space);
        QTRY_COMPARE(counter->property("text").toString(), u"2 / 4"_s);
        QMetaObject::invokeMethod(prev, "forceActiveFocus");
        QTest::keyClick(win, Qt::Key_Space);
        QTRY_COMPARE(counter->property("text").toString(), u"1 / 4"_s);
        QTest::keyClick(win, Qt::Key_Space); // wraps cleanly to 4 / 4
        QTRY_COMPARE(counter->property("text").toString(), u"4 / 4"_s);
        win->close();
    }

#ifndef Q_OS_WIN
    void symlinkShotEscapesAreRejected()
    {
        QTemporaryDir outer, session;
        QVERIFY(outer.isValid() && session.isValid());
        const QString secretPng = outer.filePath(u"secret.png"_s);
        QImage img(16, 16, QImage::Format_RGB32);
        img.fill(Qt::red);
        QVERIFY(img.save(secretPng));
        QVERIFY(QDir().mkpath(session.filePath(u"screenshots"_s)));
        const QString linkShot = session.filePath(u"screenshots/escape.png"_s);
        QVERIFY(QFile::link(secretPng, linkShot));
        const QString linkDir = session.filePath(u"screenshots/extdir"_s);
        QVERIFY(QFile::link(outer.path(), linkDir));

        const QByteArray json = R"({"sessionId":"sym","durationSec":5,"notes":[{"index":1,"startSec":1,"text":"t","shots":[
            {"imagePath":"screenshots/escape.png","timeSec":1,"reason":"flag","kind":"flag"},
            {"imagePath":"screenshots/extdir/secret.png","timeSec":2,"reason":"change","kind":"change"}]}]})";
        QFile sf(session.filePath(u"session.json"_s));
        QVERIFY(sf.open(QIODevice::WriteOnly));
        sf.write(json);
        sf.close();

        ReviewModel model;
        model.setSessionDir(session.path());
        QCOMPARE(model.rowCount(), 1);
        const QModelIndex idx = model.index(0);
        QVERIFY(model.data(idx, ReviewModel::ShotsRole).toList().isEmpty());
        QVERIFY(!model.data(idx, ReviewModel::ThumbnailRole).toUrl().isValid());
        QVERIFY(!model.openShot(QUrl::fromLocalFile(linkShot)));
        QVERIFY(!model.openShot(QUrl::fromLocalFile(linkDir + u"/secret.png"_s)));
    }
#endif
};

int main(int argc, char *argv[])
{
    // The model and SetupCheck run this very binary as their reelbrief-cli (see fakeReviewCli).
    if (std::getenv("REELBRIEF_FAKE_REVIEW_CLI"))
        return fakeReviewCli(argc, argv);
    qputenv("QT_QPA_PLATFORM", "offscreen");
    qputenv("QT_QUICK_BACKEND", "software");
    qunsetenv("QT_SCALE_FACTOR");
    qputenv("REELBRIEF_FAKE_RECORDER", "1"); // no capture in tests
    QGuiApplication app(argc, argv);
    loadEmbeddedFonts();
    g_previousHandler = qInstallMessageHandler(collectWarnings);
    ReviewTests tests;
    return QTest::qExec(&tests, argc, argv);
}

#include "review_tests.moc"
