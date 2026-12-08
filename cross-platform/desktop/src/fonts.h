#pragma once

// Registers the OFL fonts compiled into the binary (Barlow Condensed, JetBrains Mono).
// Safe to call more than once; needs a QGuiApplication.
void loadEmbeddedFonts();
