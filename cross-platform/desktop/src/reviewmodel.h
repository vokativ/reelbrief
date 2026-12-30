#pragma once
#include <QAbstractListModel>
#include <QHash>
#include <QList>
#include <QProcess>
#include <QString>
#include <QUrl>
#include <QtQml/qqmlregistration.h>

#include <memory>
#include <optional>

class QTemporaryDir;
class QTimer;

// "Check Your Notes": the notes of one finished brief (`<session>/session.json`) that the user may fix, remove or sort
// into types before the AI prompt is copied. The engine does the saving (`reelbrief-cli review`), so FEEDBACK.md and
// session.json are always rewritten by the same code that made them.
namespace review {

struct Shot {
    QString path;  // path inside the session folder (wider context view when present, else imagePath)
    QString badge; // e.g. "FLAGGED · 00:12", "AFTER · 00:08", "BRIEF · 00:05", "SCREEN · 00:03"
    bool operator==(const Shot &) const = default;
};

struct Note {
    int index = 0; // the note's number in session.json (what edits.json names it by)
    double startSec = 0;
    QString text;       // what the transcript said
    QString editedText; // what the user made of it; only meaningful when hasEditedText
    bool hasEditedText = false;
    QString kind;       // bug | idea | question | praise, empty = not set
    QString kindSource; // reviewer | model, empty = not set
    bool removed = false;
    bool flagged = false;
    int shotCount = 0;
    QString thumbnail;  // the first picture's path inside the session folder (its wider view when it has one), empty = none
    QList<Shot> shots;  // every picture of this note (for the < 1 / N > switcher)
    QString displayText() const { return hasEditedText ? editedText : text; }
    bool operator==(const Note &) const = default;
};

struct Session {
    QString id;
    double durationSec = 0;
    QList<Note> notes;
};

// session.json -> the notes. Nothing (and `error` says why, in a sentence) when it is not a brief's session file.
std::optional<Session> parseSession(const QByteArray &json, QString *error = nullptr);
// "MM:SS", like the Mac app (minutes keep counting past an hour: 61:02).
QString formatTime(double seconds);
// bug|idea|question|praise as the words of the buttons: Bug, Idea, Question, Works well; "" for anything else.
QString kindTitle(const QString &kind);

// One note's change, as edits.json says it. A field that is not set stays as it is.
struct Edit {
    int index = 0;
    std::optional<bool> removed;
    std::optional<QString> text;
    std::optional<QString> kind;  // "none" clears the type
    QString kindSource;           // reviewer | model; empty when kind is unset or "none"
    bool operator==(const Edit &) const = default;
};
// What differs between the notes as loaded and as they are now (same notes, same order); only changed notes, only
// changed fields. A type kept from a suggestion goes as `model`, one the user chose as `reviewer`.
QList<Edit> changes(const QList<Note> &loaded, const QList<Note> &now);
// The file `reelbrief-cli review --notes` reads (version 1). sortIntoTypes=false makes the engine drop every type.
QByteArray editsJson(const QList<Edit> &edits, bool sortIntoTypes);
// `review --suggest`: note number -> suggested type, for the notes that got one.
QHash<int, QString> parseSuggestions(const QByteArray &json);

// `review --receipt`: where the rewritten FEEDBACK.md is and the AI prompt that goes with it.
struct Receipt {
    QString session;
    QString report;
    QString prompt;
};
std::optional<Receipt> parseReceipt(const QByteArray &json);

} // namespace review

class ReviewModel : public QAbstractListModel {
    Q_OBJECT
    QML_ELEMENT
    // The session folder (`<project>/feedback/<session>`). Setting it loads the notes.
    Q_PROPERTY(QString sessionDir READ sessionDir WRITE setSessionDir NOTIFY sessionDirChanged)
    // True once the notes are loaded; false with `error` set when they could not be.
    Q_PROPERTY(bool loaded READ loaded NOTIFY stateChanged)
    // A plain sentence about what went wrong with loading or the last save; empty when nothing did.
    Q_PROPERTY(QString error READ error NOTIFY stateChanged)
    Q_PROPERTY(bool saving READ saving NOTIFY stateChanged)
    // The engine is guessing types (only while Prefs.sortNotesIntoTypes is on).
    Q_PROPERTY(bool suggesting READ suggesting NOTIFY stateChanged)
    // What the header shows: notes left in, how many are flagged, how long the recording was ("MM:SS").
    Q_PROPERTY(int activeCount READ activeCount NOTIFY summaryChanged)
    Q_PROPERTY(int flaggedCount READ flaggedCount NOTIFY summaryChanged)
    Q_PROPERTY(QString duration READ duration NOTIFY stateChanged)
    // Notes (not removed) that have a suggested type the user has not taken yet.
    Q_PROPERTY(int suggestionCount READ suggestionCount NOTIFY summaryChanged)
    // Something differs from what was loaded.
    Q_PROPERTY(bool edited READ edited NOTIFY summaryChanged)
public:
    enum Role {
        NumberRole = Qt::UserRole + 1, // int: the note's number
        TimeRole,                      // string: "MM:SS" where it starts
        TextRole,                      // string: what the note says now
        KindRole,                      // string: bug | idea | question | praise | ""
        KindSourceRole,                // string: reviewer | model | ""
        RemovedRole,                   // bool
        SuggestedRole,                 // string: the suggested type, "" when none or already taken
        ThumbnailRole,                 // url: the first picture, empty when the note has none
        ShotCountRole,                 // int
        FlaggedRole,                   // bool
        EditedRole,                    // bool: this note differs from what was loaded
        ShotsRole,                     // QVariantList of {url: QUrl, badge: QString}
        ShotBadgeRole,                 // string: badge of the first valid shot
    };

    explicit ReviewModel(QObject *parent = nullptr);
    ~ReviewModel() override;

    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &modelIndex, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    QString sessionDir() const { return m_sessionDir; }
    void setSessionDir(const QString &dir);
    bool loaded() const { return m_loaded; }
    QString error() const { return m_error; }
    bool saving() const { return m_save != nullptr; }
    bool suggesting() const { return m_suggest != nullptr; }
    int activeCount() const;
    int flaggedCount() const;
    QString duration() const;
    int suggestionCount() const;
    bool edited() const;

    // The words of a note, as the user typed them. Does not tell the delegate again (it is the one typing).
    Q_INVOKABLE void setText(int row, const QString &text);
    // "bug" | "idea" | "question" | "praise", or "" for no type. A choice of the user (source `reviewer`).
    Q_INVOKABLE void setKind(int row, const QString &kind);
    Q_INVOKABLE void setRemoved(int row, bool removed);
    Q_INVOKABLE void restore(int row) { setRemoved(row, false); }
    // Keeps the suggested type of a note (source `model`).
    Q_INVOKABLE void acceptSuggestion(int row);
    Q_INVOKABLE void acceptAllSuggestions();
    // Writes the changes through the engine. Asynchronous: saved() or failed() follows (and `saving` is true meanwhile).
    Q_INVOKABLE void save();
    // Reads the notes from disk again, dropping every unsaved change (the window is shown again for the same brief).
    Q_INVOKABLE void reload();
    // Opens one screenshot from inside this session folder (rejects anything outside it).
    Q_INVOKABLE bool openShot(const QUrl &url);

signals:
    void sessionDirChanged();
    void stateChanged();
    void summaryChanged();
    // The notes are saved: the rewritten FEEDBACK.md and the AI prompt that goes with it.
    void saved(const QString &report, const QString &prompt);
    void failed(const QString &sentence);

private:
    bool validRow(int row) const { return row >= 0 && row < m_notes.size(); }
    void touch(int row, const QList<int> &roles);
    void load();
    void requestSuggestions();
    void applySuggestions(const QHash<int, QString> &suggestions);
    void finishSave(int exitCode, QProcess::ExitStatus status);
    QString notFoundSentence() const;
    void fail(const QString &sentence);
    QString suggestedFor(const review::Note &note) const; // "" while types are off, taken, or the note is removed

    QString m_sessionDir;
    QString m_error;
    bool m_loaded = false;
    bool m_suggestionsAsked = false;
    review::Session m_loadedSession;      // as on disk when the window opened
    QList<review::Note> m_notes;          // as the user has them now
    QList<QUrl> m_thumbs;                 // per note: the picture's file, empty when it has none or the file is gone
    QList<QVariantList> m_noteShots;      // per note: [{url, badge}] validated inside m_sessionDir
    QHash<int, QString> m_suggested;      // note number -> suggested type
    QProcess *m_save = nullptr;
    QProcess *m_suggest = nullptr;
    std::unique_ptr<QTemporaryDir> m_saveDir; // edits.json and the receipt go here; fresh for every save
};
