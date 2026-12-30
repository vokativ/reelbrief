#include "reviewmodel.h"

#include "briefrunner.h"
#include "prefs.h"

#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QTimer>

using namespace Qt::StringLiterals;

namespace review {

namespace {

constexpr int kSaveTimeoutMs = 2 * 60 * 1000;
constexpr int kSuggestTimeoutMs = 60 * 1000;

QString resolveShotInsideSession(const QString &sessionDir, const QString &candidatePath)
{
    if (sessionDir.isEmpty() || candidatePath.isEmpty())
        return {};
    const QString canonRoot = QFileInfo(sessionDir).canonicalFilePath();
    if (canonRoot.isEmpty())
        return {};
    const QString full = QDir::isAbsolutePath(candidatePath)
        ? candidatePath
        : QDir(canonRoot).filePath(candidatePath);
    const QString canonTarget = QFileInfo(full).canonicalFilePath();
    if (canonTarget.isEmpty() || !canonTarget.startsWith(canonRoot + u'/'))
        return {};
    return QFileInfo(canonTarget).isFile() ? canonTarget : QString();
}

bool validKind(const QString &kind)
{
    return kind == "bug"_L1 || kind == "idea"_L1 || kind == "question"_L1 || kind == "praise"_L1;
}

QJsonObject parseObject(const QByteArray &json)
{
    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(json, &parseError);
    return parseError.error == QJsonParseError::NoError && doc.isObject() ? doc.object() : QJsonObject();
}

} // namespace

std::optional<Session> parseSession(const QByteArray &json, QString *error)
{
    const auto fail = [&](const QString &sentence) -> std::optional<Session> {
        if (error)
            *error = sentence;
        return std::nullopt;
    };
    const QJsonObject root = parseObject(json);
    if (root.isEmpty())
        return fail(QObject::tr("The notes of this recording could not be read."));
    if (!root.value("notes"_L1).isArray())
        return fail(QObject::tr("This recording has no notes to check."));

    Session session;
    session.id = root.value("sessionId"_L1).toString();
    session.durationSec = root.value("durationSec"_L1).toDouble();
    const QJsonArray notes = root.value("notes"_L1).toArray();
    for (const QJsonValue &value : notes) {
        const QJsonObject o = value.toObject();
        Note note;
        note.index = o.value("index"_L1).toInt();
        note.startSec = o.value("startSec"_L1).toDouble();
        note.text = o.value("text"_L1).toString();
        if (const QJsonValue edited = o.value("editedText"_L1); edited.isString()) {
            note.hasEditedText = true;
            note.editedText = edited.toString();
        }
        if (const QString kind = o.value("kind"_L1).toString(); validKind(kind)) {
            note.kind = kind;
            note.kindSource = o.value("kindSource"_L1).toString() == "model"_L1 ? u"model"_s : u"reviewer"_s;
        }
        note.removed = o.value("isRemoved"_L1).toBool();
        note.flagged = o.value("isFlagged"_L1).toBool();
        const QJsonArray shots = o.value("shots"_L1).toArray();
        note.shotCount = int(shots.size());
        for (const QJsonValue &shotVal : shots) {
            const QJsonObject shot = shotVal.toObject();
            // The wider view first, like the Mac app: it shows where on the screen it happened.
            QString path = shot.value("contextImagePath"_L1).toString();
            if (path.isEmpty())
                path = shot.value("imagePath"_L1).toString();
            const QString time = formatTime(shot.value("timeSec"_L1).toDouble());
            const QString reason = shot.value("reason"_L1).toString();
            const QString kind = shot.value("kind"_L1).toString();
            QString badge;
            if (reason == "flag"_L1)
                badge = u"FLAGGED \u00b7 %1"_s.arg(time);
            else if (kind == "transient"_L1)
                badge = u"BRIEF \u00b7 %1"_s.arg(time);
            else if (kind == "change"_L1)
                badge = u"AFTER \u00b7 %1"_s.arg(time);
            else
                badge = u"SCREEN \u00b7 %1"_s.arg(time);
            if (!path.isEmpty())
                note.shots.append(Shot{path, badge});
        }
        if (!note.shots.isEmpty())
            note.thumbnail = note.shots.first().path;
        session.notes.append(note);
    }
    return session;
}

QString formatTime(double seconds)
{
    const int total = seconds > 0 ? int(seconds) : 0;
    const int minutes = total / 60;
    const int secs = total % 60;
    return u"%1:%2"_s.arg(minutes, 2, 10, QLatin1Char('0')).arg(secs, 2, 10, QLatin1Char('0'));
}

QString kindTitle(const QString &kind)
{
    if (kind == "bug"_L1)
        return QObject::tr("Bug");
    if (kind == "idea"_L1)
        return QObject::tr("Idea");
    if (kind == "question"_L1)
        return QObject::tr("Question");
    if (kind == "praise"_L1)
        return QObject::tr("Works well");
    return {};
}

QList<Edit> changes(const QList<Note> &loaded, const QList<Note> &now)
{
    QList<Edit> edits;
    const qsizetype count = qMin(loaded.size(), now.size());
    for (qsizetype i = 0; i < count; ++i) {
        const Note &before = loaded[i];
        const Note &after = now[i];
        Edit edit;
        edit.index = before.index;
        bool changed = false;
        if (before.removed != after.removed) {
            edit.removed = after.removed;
            changed = true;
        }
        if (before.displayText() != after.displayText()) {
            // The transcript itself when the user typed it back: the engine then drops the edit, like the Mac app.
            edit.text = after.displayText();
            changed = true;
        }
        if (before.kind != after.kind || before.kindSource != after.kindSource) {
            edit.kind = after.kind.isEmpty() ? u"none"_s : after.kind;
            edit.kindSource = after.kind.isEmpty() ? QString() : (after.kindSource.isEmpty() ? u"reviewer"_s : after.kindSource);
            changed = true;
        }
        if (changed)
            edits.append(edit);
    }
    return edits;
}

QByteArray editsJson(const QList<Edit> &edits, bool sortIntoTypes)
{
    QJsonArray notes;
    for (const Edit &edit : edits) {
        QJsonObject o;
        o.insert("index"_L1, edit.index);
        if (edit.removed)
            o.insert("removed"_L1, *edit.removed);
        if (edit.text)
            o.insert("text"_L1, *edit.text);
        if (edit.kind) {
            o.insert("kind"_L1, *edit.kind);
            if (!edit.kindSource.isEmpty())
                o.insert("kindSource"_L1, edit.kindSource);
        }
        notes.append(o);
    }
    QJsonObject root;
    root.insert("version"_L1, 1);
    root.insert("sortIntoTypes"_L1, sortIntoTypes);
    root.insert("notes"_L1, notes);
    return QJsonDocument(root).toJson(QJsonDocument::Compact);
}

QHash<int, QString> parseSuggestions(const QByteArray &json)
{
    QHash<int, QString> suggestions;
    const QJsonObject root = parseObject(json);
    if (root.value("version"_L1).toInt() != 1)
        return suggestions;
    const QJsonArray notes = root.value("notes"_L1).toArray();
    for (const QJsonValue &value : notes) {
        const QJsonObject o = value.toObject();
        const QString kind = o.value("suggestedKind"_L1).toString();
        if (validKind(kind))
            suggestions.insert(o.value("index"_L1).toInt(), kind);
    }
    return suggestions;
}

std::optional<Receipt> parseReceipt(const QByteArray &json)
{
    const QJsonObject root = parseObject(json);
    if (root.value("version"_L1).toInt() != 1)
        return std::nullopt;
    Receipt receipt;
    receipt.session = root.value("session"_L1).toString();
    receipt.report = root.value("report"_L1).toString();
    receipt.prompt = root.value("prompt"_L1).toString();
    if (receipt.session.isEmpty() || receipt.report.isEmpty() || receipt.prompt.isEmpty())
        return std::nullopt;
    return receipt;
}

} // namespace review

namespace {

// The same file or folder, whatever the spelling (the packaged app sees virtualized paths, the CLI the real ones).
bool samePath(const QString &a, const QString &b)
{
    return brief::sameFile(a, b);
}

bool differs(const review::Note &a, const review::Note &b)
{
    return a.removed != b.removed || a.displayText() != b.displayText() || a.kind != b.kind || a.kindSource != b.kindSource;
}

// The last line the engine wrote to stderr, as far as it is a sentence worth showing.
QString lastLine(const QByteArray &text)
{
    const QList<QByteArray> lines = text.trimmed().split('\n');
    const QString line = lines.isEmpty() ? QString() : QString::fromUtf8(lines.last()).trimmed();
    return line.size() > 300 ? line.left(300) + u"\u2026"_s : line;
}

} // namespace

ReviewModel::ReviewModel(QObject *parent) : QAbstractListModel(parent)
{
    // Types on: the engine guesses (once); types off: the guesses are hidden again.
    connect(Prefs::instance(), &Prefs::sortNotesIntoTypesChanged, this, [this] {
        if (Prefs::instance()->sortNotesIntoTypes())
            requestSuggestions();
        if (!m_notes.isEmpty())
            emit dataChanged(index(0), index(int(m_notes.size()) - 1), {SuggestedRole});
        emit summaryChanged();
    });
}

ReviewModel::~ReviewModel()
{
    for (QProcess *process : {m_save, m_suggest}) {
        if (!process)
            continue;
        process->disconnect(this);
        process->kill();
        process->waitForFinished(2000);
        delete process;
    }
    m_save = nullptr;
    m_suggest = nullptr;
}

int ReviewModel::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : int(m_notes.size());
}

QHash<int, QByteArray> ReviewModel::roleNames() const
{
    return {{NumberRole, "noteNumber"},   {TimeRole, "timeText"},     {TextRole, "text"},
            {KindRole, "kind"},           {KindSourceRole, "kindSource"}, {RemovedRole, "removed"},
            {SuggestedRole, "suggestedKind"}, {ThumbnailRole, "thumbnail"}, {ShotCountRole, "shotCount"},
            {FlaggedRole, "flagged"},     {EditedRole, "edited"},
            {ShotsRole, "shots"},         {ShotBadgeRole, "shotBadge"}};
}

QString ReviewModel::suggestedFor(const review::Note &note) const
{
    if (!Prefs::instance()->sortNotesIntoTypes() || note.removed || !note.kind.isEmpty())
        return {};
    return m_suggested.value(note.index);
}

QVariant ReviewModel::data(const QModelIndex &modelIndex, int role) const
{
    if (!modelIndex.isValid() || !validRow(modelIndex.row()))
        return {};
    const int row = modelIndex.row();
    const review::Note &note = m_notes[row];
    switch (role) {
    case NumberRole: return note.index;
    case TimeRole: return review::formatTime(note.startSec);
    case TextRole: return note.displayText();
    case KindRole: return note.kind;
    case KindSourceRole: return note.kindSource;
    case RemovedRole: return note.removed;
    case SuggestedRole: return suggestedFor(note);
    case ThumbnailRole: return m_thumbs.value(row);
    case ShotCountRole: return note.shotCount;
    case FlaggedRole: return note.flagged;
    case EditedRole: return row < m_loadedSession.notes.size() && differs(m_loadedSession.notes[row], note);
    case ShotsRole: return m_noteShots.value(row);
    case ShotBadgeRole: {
        const QVariantList shots = m_noteShots.value(row);
        return shots.isEmpty() ? QString() : shots.first().toMap().value(u"badge"_s).toString();
    }
    default: return {};
    }
}

int ReviewModel::activeCount() const
{
    int count = 0;
    for (const review::Note &note : m_notes)
        count += note.removed ? 0 : 1;
    return count;
}

int ReviewModel::flaggedCount() const
{
    int count = 0;
    for (const review::Note &note : m_notes)
        count += !note.removed && note.flagged ? 1 : 0;
    return count;
}

QString ReviewModel::duration() const
{
    return review::formatTime(m_loadedSession.durationSec);
}

int ReviewModel::suggestionCount() const
{
    int count = 0;
    for (const review::Note &note : m_notes)
        count += suggestedFor(note).isEmpty() ? 0 : 1;
    return count;
}

bool ReviewModel::edited() const
{
    for (qsizetype i = 0; i < m_notes.size() && i < m_loadedSession.notes.size(); ++i) {
        if (differs(m_loadedSession.notes[i], m_notes[i]))
            return true;
    }
    return false;
}

void ReviewModel::reload()
{
    if (m_save)
        return;
    if (m_suggest) {
        m_suggest->disconnect(this);
        m_suggest->kill();
        m_suggest->waitForFinished(2000);
        delete m_suggest;
        m_suggest = nullptr;
    }
    load();
}

void ReviewModel::setSessionDir(const QString &dir)
{
    if (dir == m_sessionDir || m_save)
        return;
    m_sessionDir = dir;
    emit sessionDirChanged();
    reload();
}

void ReviewModel::load()
{
    beginResetModel();
    m_notes.clear();
    m_thumbs.clear();
    m_noteShots.clear();
    m_suggested.clear();
    m_loadedSession = {};
    m_loaded = false;
    m_error.clear();
    m_suggestionsAsked = false;

    QString problem;
    QFile file(QDir(m_sessionDir).filePath(u"session.json"_s));
    if (m_sessionDir.isEmpty()) {
        // Nothing to show yet.
    } else if (!file.open(QIODevice::ReadOnly)) {
        problem = tr("The notes of this recording could not be opened. Was the folder moved or deleted?");
    } else if (const auto session = review::parseSession(file.readAll(), &problem)) {
        m_loadedSession = *session;
        m_notes = session->notes;
        m_loaded = true;
        const auto resolveInside = [&](const QString &relPath) -> QUrl {
            const QString resolved = review::resolveShotInsideSession(m_sessionDir, relPath);
            return resolved.isEmpty() ? QUrl() : QUrl::fromLocalFile(resolved);
        };
        for (const review::Note &note : m_notes) {
            QVariantList validShots;
            for (const review::Shot &shot : note.shots) {
                const QUrl url = resolveInside(shot.path);
                if (!url.isEmpty())
                    validShots.append(QVariantMap{{u"url"_s, url}, {u"badge"_s, shot.badge}});
            }
            m_thumbs.append(validShots.isEmpty() ? resolveInside(note.thumbnail)
                                                 : validShots.first().toMap().value(u"url"_s).toUrl());
            m_noteShots.append(validShots);
        }
    }
    m_error = problem;
    endResetModel();
    emit stateChanged();
    emit summaryChanged();
    if (m_loaded && Prefs::instance()->sortNotesIntoTypes())
        requestSuggestions();
}

bool ReviewModel::openShot(const QUrl &url)
{
    if (!url.isLocalFile() || m_sessionDir.isEmpty())
        return false;
    const QString resolved = review::resolveShotInsideSession(m_sessionDir, url.toLocalFile());
    if (resolved.isEmpty())
        return false;
    return QDesktopServices::openUrl(QUrl::fromLocalFile(resolved));
}

void ReviewModel::touch(int row, const QList<int> &roles)
{
    emit dataChanged(index(row), index(row), roles);
    emit summaryChanged();
}

void ReviewModel::setText(int row, const QString &text)
{
    if (!validRow(row))
        return;
    review::Note &note = m_notes[row];
    const bool changed = text != note.text;
    if (note.displayText() == text && note.hasEditedText == changed)
        return;
    note.hasEditedText = changed;
    note.editedText = changed ? text : QString();
    // TextRole is not announced: the field the user types in already shows it.
    touch(row, {EditedRole});
}

void ReviewModel::setKind(int row, const QString &kind)
{
    if (!validRow(row) || (!kind.isEmpty() && review::kindTitle(kind).isEmpty()))
        return;
    review::Note &note = m_notes[row];
    const QString source = kind.isEmpty() ? QString() : u"reviewer"_s;
    if (note.kind == kind && note.kindSource == source)
        return;
    note.kind = kind;
    note.kindSource = source;
    touch(row, {KindRole, KindSourceRole, SuggestedRole, EditedRole});
}

void ReviewModel::setRemoved(int row, bool removed)
{
    if (!validRow(row) || m_notes[row].removed == removed)
        return;
    m_notes[row].removed = removed;
    touch(row, {RemovedRole, SuggestedRole, EditedRole});
}

void ReviewModel::acceptSuggestion(int row)
{
    if (!validRow(row))
        return;
    review::Note &note = m_notes[row];
    const QString suggested = suggestedFor(note);
    if (suggested.isEmpty())
        return;
    note.kind = suggested;
    note.kindSource = u"model"_s;
    touch(row, {KindRole, KindSourceRole, SuggestedRole, EditedRole});
}

void ReviewModel::acceptAllSuggestions()
{
    for (int row = 0; row < m_notes.size(); ++row)
        acceptSuggestion(row);
}

void ReviewModel::requestSuggestions()
{
    if (m_suggestionsAsked || !m_loaded || m_notes.isEmpty() || m_suggest)
        return;
    const QString cli = brief::findCli(QCoreApplication::applicationDirPath());
    if (cli.isEmpty())
        return; // no guesses: the user picks the types
    m_suggestionsAsked = true;
    m_suggest = new QProcess(this);
    m_suggest->setProgram(cli);
    m_suggest->setArguments({u"review"_s, m_sessionDir, u"--suggest"_s});
    connect(m_suggest, &QProcess::finished, this, [this](int exitCode, QProcess::ExitStatus status) {
        QProcess *process = m_suggest;
        m_suggest = nullptr;
        const QByteArray output = process->readAllStandardOutput();
        process->deleteLater();
        if (status == QProcess::NormalExit && exitCode == 0)
            applySuggestions(review::parseSuggestions(output));
        emit stateChanged();
    });
    connect(m_suggest, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        QProcess *process = m_suggest;
        m_suggest = nullptr;
        process->deleteLater();
        emit stateChanged();
    });
    // A guess that takes a minute is no use: leave the types to the user.
    QTimer::singleShot(review::kSuggestTimeoutMs, m_suggest, [process = m_suggest] { process->kill(); });
    m_suggest->start();
    emit stateChanged();
}

void ReviewModel::applySuggestions(const QHash<int, QString> &suggestions)
{
    m_suggested = suggestions;
    if (!m_notes.isEmpty())
        emit dataChanged(index(0), index(int(m_notes.size()) - 1), {SuggestedRole});
    emit summaryChanged();
}

QString ReviewModel::notFoundSentence() const
{
    return tr("ReelBrief's engine (reelbrief-cli) was not found next to the app, so your changes were not saved. "
              "Reinstall ReelBrief.");
}

void ReviewModel::fail(const QString &sentence)
{
    m_error = sentence;
    emit stateChanged();
    emit failed(sentence);
}

void ReviewModel::save()
{
    if (m_save || !m_loaded)
        return;
    const QString cli = brief::findCli(QCoreApplication::applicationDirPath());
    if (cli.isEmpty()) {
        fail(notFoundSentence());
        return;
    }
    m_saveDir = std::make_unique<QTemporaryDir>();
    if (!m_saveDir->isValid()) {
        m_saveDir.reset();
        fail(tr("Your changes were not saved: ReelBrief could not make a work folder."));
        return;
    }
    const QString editsFile = m_saveDir->filePath(u"edits.json"_s);
    QFile edits(editsFile);
    if (!edits.open(QIODevice::WriteOnly) ||
        edits.write(review::editsJson(review::changes(m_loadedSession.notes, m_notes), Prefs::instance()->sortNotesIntoTypes())) < 0) {
        m_saveDir.reset();
        fail(tr("Your changes were not saved: ReelBrief could not write them down."));
        return;
    }
    edits.close();

    m_error.clear();
    m_save = new QProcess(this);
    m_save->setProgram(cli);
    m_save->setArguments({u"review"_s, m_sessionDir, u"--notes"_s, editsFile, u"--receipt"_s,
                          m_saveDir->filePath(u"r.json"_s)});
    connect(m_save, &QProcess::finished, this, &ReviewModel::finishSave);
    connect(m_save, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        m_save->deleteLater();
        m_save = nullptr;
        m_saveDir.reset();
        fail(tr("Your changes were not saved: the engine could not be started."));
    });
    QTimer::singleShot(review::kSaveTimeoutMs, m_save, [process = m_save] { process->kill(); });
    m_save->start();
    emit stateChanged();
}

void ReviewModel::finishSave(int exitCode, QProcess::ExitStatus status)
{
    QProcess *process = m_save;
    m_save = nullptr;
    const QByteArray errors = process->readAllStandardError();
    process->deleteLater();
    std::unique_ptr<QTemporaryDir> dir = std::move(m_saveDir);

    if (status != QProcess::NormalExit || exitCode != 0) {
        const QString detail = lastLine(errors);
        fail(tr("Your changes were not saved.") + (detail.isEmpty() ? QString() : QString(u' ') + detail));
        return;
    }
    QFile receiptFile(dir ? dir->filePath(u"r.json"_s) : QString());
    std::optional<review::Receipt> receipt;
    if (receiptFile.open(QIODevice::ReadOnly))
        receipt = review::parseReceipt(receiptFile.readAll());
    if (!receipt || !samePath(receipt->session, m_sessionDir) || !QFileInfo(receipt->report).isFile()) {
        fail(tr("Your changes may not have been saved: the engine did not confirm them. Check the notes folder."));
        return;
    }
    // What is on disk now is the new starting point.
    m_loadedSession.notes = m_notes;
    if (!m_notes.isEmpty())
        emit dataChanged(index(0), index(int(m_notes.size()) - 1), {EditedRole});
    emit summaryChanged();
    emit stateChanged();
    emit saved(receipt->report, receipt->prompt);
}
