#pragma once

// The Mac app's sound cues (Sources/FeedbackRecorderApp/SoundPlayer.swift, Resources/Sounds), played only while
// Prefs::soundsEnabled() is on. Never blocks; a missing audio output is silently ignored.
namespace sounds {

enum class Cue {
    RecStart,   // recording began (first frame)
    RecStop,    // Stop was pressed
    Flag,       // a flag was added (the five flag sounds take turns, like the Mac app)
    BriefReady, // the notes are ready
    Problem,    // something went wrong (a notice was shown)
};

void play(Cue cue);

} // namespace sounds
