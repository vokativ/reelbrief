#include "fonts.h"

#include <QFontDatabase>
#include <QtGlobal>

using namespace Qt::StringLiterals;

void loadEmbeddedFonts()
{
    static bool loaded = false;
    if (loaded)
        return;
    loaded = true;
    for (const char *font : {"BarlowCondensed-Bold", "BarlowCondensed-ExtraBold", "JetBrainsMono"})
        if (QFontDatabase::addApplicationFont(u":/fonts/%1.ttf"_s.arg(QLatin1StringView(font))) < 0)
            qWarning("could not load embedded font %s", font);
}
