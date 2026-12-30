cmake_minimum_required(VERSION 3.21)
project(reelbrief-desktop VERSION 1.2.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release)
endif()

option(REELBRIEF_BUILD_TESTS "Build the ctest suite" ON)

# Qt 6.4 is the floor (Ubuntu 24.04 and Linux Mint 22 ship 6.4.2). Developed on 6.12; the Windows target is 6.8.
# 6.5+ features are behind version checks: QStyleHints::colorScheme (Linux reads the portal instead).
set(REELBRIEF_MIN_QT 6.4)
find_package(Qt6 ${REELBRIEF_MIN_QT} REQUIRED COMPONENTS Core Gui Widgets Qml Quick Multimedia Network)
qt_standard_project_setup()
# Policies exist only in newer Qt; setting them NEW keeps the same behaviour on 6.4 (where they do not exist).
if(QT_KNOWN_POLICY_QTP0001)
  qt_policy(SET QTP0001 NEW)
endif()
if(QT_KNOWN_POLICY_QTP0004)
  qt_policy(SET QTP0004 NEW)
endif()

# Optional, Linux only: the xdg Settings portal (light/dark, UI font, reduced motion) over D-Bus.
set(REELBRIEF_HAVE_DBUS OFF)
if(UNIX AND NOT APPLE)
  find_package(Qt6 ${REELBRIEF_MIN_QT} QUIET OPTIONAL_COMPONENTS DBus)
  if(TARGET Qt6::DBus)
    set(REELBRIEF_HAVE_DBUS ON)
  endif()
endif()

# Optional: wlr/plasma layer-shell for the pill and panel on Wayland compositors that offer it.
# Without it both fall back to a frameless always-on-top window.
set(REELBRIEF_HAVE_LAYER_SHELL OFF)
if(UNIX AND NOT APPLE)
  # Major version 6 only: Ubuntu 24.04 / Mint 22 also ship the Qt 5 LayerShellQt 5.27, which must not match.
  find_package(LayerShellQt 6 QUIET)
  if(LayerShellQt_FOUND)
    set(REELBRIEF_HAVE_LAYER_SHELL ON)
    # Window::setActivateOnShow is missing from older 6.x releases (6.3.x on Debian 13): detect it by compiling.
    include(CheckCXXSourceCompiles)
    set(CMAKE_REQUIRED_LIBRARIES LayerShellQt::Interface Qt6::Gui)
    check_cxx_source_compiles("
      #include <LayerShellQt/Window>
      void f(LayerShellQt::Window *w) { w->setActivateOnShow(false); }
      int main() { return 0; }" REELBRIEF_HAVE_ACTIVATE_ON_SHOW)
    unset(CMAKE_REQUIRED_LIBRARIES)
  endif()
endif()
message(STATUS "reelbrief-desktop: Qt ${Qt6_VERSION}, D-Bus portal: ${REELBRIEF_HAVE_DBUS}, layer-shell: ${REELBRIEF_HAVE_LAYER_SHELL}")

# --- UI library: C++ objects, QML module "ReelBrief" and the embedded fonts -------------------
# A static library so the executable and the tests load exactly the same code and QML.
qt_add_library(reelbrief-ui STATIC)

set(QML_FILES
  Theme.qml
  LabelText.qml
  TimerReadout.qml
  Keycap.qml
  FlagGlyph.qml
  OutputIcon.qml
  ModeCard.qml
  SoundSwitch.qml
  MenuRow.qml
  PillWindow.qml
  PanelWindow.qml
  AboutWindow.qml
  SourcePicker.qml
  ProjectPicker.qml
  SettingsRow.qml
  SetupWindow.qml
  SettingsWindow.qml
  ReviewWindow.qml
  RecordingPromptWindow.qml
  AndroidConnectWindow.qml)
set(QML_SOURCES)
foreach(f IN LISTS QML_FILES)
  set(path "${CMAKE_CURRENT_SOURCE_DIR}/src/qml/${f}")
  set_source_files_properties("${path}" PROPERTIES QT_RESOURCE_ALIAS "${f}")
  list(APPEND QML_SOURCES "${path}")
endforeach()
set_source_files_properties("${CMAKE_CURRENT_SOURCE_DIR}/src/qml/Theme.qml" PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(reelbrief-ui
  URI ReelBrief
  VERSION 1.0
  RESOURCE_PREFIX /qt/qml
  # ReviewModel is a QAbstractListModel: qmllint finds that type in QtQml.Models.
  DEPENDENCIES QtQml.Models
  OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/ReelBrief
  QML_FILES ${QML_SOURCES}
  SOURCES
    src/controller.h src/controller.cpp
    src/launchrouter.h
    src/briefrunner.h src/briefrunner.cpp
    src/subtitlerunner.h src/subtitlerunner.cpp
    src/winjob.h src/winjob.cpp
    src/platform.h src/platform.cpp
    src/control.h src/control.cpp
    src/fonts.h src/fonts.cpp
    src/recorder.h src/recorder.cpp
    src/screenshot.h src/screenshot.cpp
    src/tools.h src/tools.cpp
    src/micrecorder.h src/micrecorder.cpp
    src/androidrecorder.h src/androidrecorder.cpp
    src/androidtoolsdownload.h src/androidtoolsdownload.cpp
    src/androidwifi.h src/androidwifi.cpp
    src/hotkeys.h src/hotkeys.cpp
    src/portalshortcuts.h src/portalshortcuts.cpp
    src/screencastportal.h src/screencastportal.cpp
    src/waylandwindowrecorder.h src/waylandwindowrecorder.cpp
    src/inputlog.h src/inputlog.cpp
    src/prefs.h src/prefs.cpp
    src/sounds.h src/sounds.cpp
    src/setupcheck.h src/setupcheck.cpp
    src/voicedownload.h src/voicedownload.cpp
    src/reviewmodel.h src/reviewmodel.cpp
    src/appwindows.h src/appwindows.cpp
)
# Linux capture backend: gpu-screen-recorder + ffmpeg (both run as programs, nothing is linked). Other
# platforms get a recorder that says plainly that recording is not available yet.
if(UNIX AND NOT APPLE)
  target_sources(reelbrief-ui PRIVATE src/gsrrecorder.h src/gsrrecorder.cpp)
  target_compile_definitions(reelbrief-ui PUBLIC REELBRIEF_HAVE_GSR=1)
endif()
# Windows capture backend: Desktop Duplication + WASAPI (microphone, loopback) + Media Foundation, then an ffmpeg
# stream-copy remux for the titled audio tracks.
if(WIN32)
  target_sources(reelbrief-ui PRIVATE src/winrecorder.h src/winrecorder.cpp src/winmedia.h src/winmedia.cpp)
  target_compile_definitions(reelbrief-ui PUBLIC REELBRIEF_HAVE_WIN_RECORDER=1)
endif()

# The OFL fonts are compiled into the binary: nothing is installed system-wide and every machine
# (and the offscreen screenshots) renders with the same glyphs.
set(FONT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/assets/fonts)
set(FONT_BOLD  "${FONT_DIR}/BarlowCondensed-Bold.ttf")
set(FONT_XBOLD "${FONT_DIR}/BarlowCondensed-ExtraBold.ttf")
set(FONT_MONO  "${FONT_DIR}/JetBrainsMono[wght].ttf")
set_source_files_properties("${FONT_BOLD}"  PROPERTIES QT_RESOURCE_ALIAS fonts/BarlowCondensed-Bold.ttf)
set_source_files_properties("${FONT_XBOLD}" PROPERTIES QT_RESOURCE_ALIAS fonts/BarlowCondensed-ExtraBold.ttf)
set_source_files_properties("${FONT_MONO}"  PROPERTIES QT_RESOURCE_ALIAS fonts/JetBrainsMono.ttf)
qt_add_resources(reelbrief-ui fonts PREFIX / FILES "${FONT_BOLD}" "${FONT_XBOLD}" "${FONT_MONO}")

# The Mac app's sound cues as WAV (QSoundEffect plays WAV only), compiled into the binary.
file(GLOB SOUND_FILES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/assets/sounds/*.wav")
foreach(f IN LISTS SOUND_FILES)
  get_filename_component(name "${f}" NAME)
  set_source_files_properties("${f}" PROPERTIES QT_RESOURCE_ALIAS "sounds/${name}")
endforeach()
qt_add_resources(reelbrief-ui sounds PREFIX / FILES ${SOUND_FILES})

# The Mac app icon (Resources/AppIcon.png, 128 px): the panel header shows it (:/icons/appicon.png).
set_source_files_properties("${CMAKE_CURRENT_SOURCE_DIR}/assets/appicon.png" PROPERTIES QT_RESOURCE_ALIAS icons/appicon.png)
qt_add_resources(reelbrief-ui icons PREFIX / FILES "${CMAKE_CURRENT_SOURCE_DIR}/assets/appicon.png")

target_include_directories(reelbrief-ui PUBLIC src)
target_link_libraries(reelbrief-ui PUBLIC Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::Multimedia Qt6::Network)
if(MSVC)
  target_compile_options(reelbrief-ui PRIVATE /W4)
else()
  target_compile_options(reelbrief-ui PRIVATE -Wall -Wextra)
endif()
if(REELBRIEF_HAVE_DBUS)
  target_link_libraries(reelbrief-ui PUBLIC Qt6::DBus)
  target_compile_definitions(reelbrief-ui PUBLIC REELBRIEF_HAVE_DBUS=1)
endif()
if(REELBRIEF_HAVE_LAYER_SHELL)
  target_link_libraries(reelbrief-ui PUBLIC LayerShellQt::Interface)
  target_compile_definitions(reelbrief-ui PUBLIC REELBRIEF_HAVE_LAYER_SHELL=1)
  if(REELBRIEF_HAVE_ACTIVATE_ON_SHOW)
    target_compile_definitions(reelbrief-ui PUBLIC REELBRIEF_HAVE_ACTIVATE_ON_SHOW=1)
  endif()
endif()
if(WIN32)
  # user32: SetWindowDisplayAffinity (pill out of capture), RegisterHotKey, low-level mouse hook, SetWinEventHook.
  # d3d11/dxgi/mf*/avrt/ksuser: the recorder. uiautomationcore/oleaut32/version: names of clicked buttons and apps.
  # runtimeobject: Windows Runtime (the microphone access check and request, setupcheck.cpp).
  target_link_libraries(reelbrief-ui PUBLIC user32 ole32 oleaut32 d3d11 dxgi mfplat mfreadwrite mfuuid mf avrt ksuser
                                            uiautomationcore version dwmapi runtimeobject)
endif()

# --- The app --------------------------------------------------------------------------------
qt_add_executable(reelbrief-desktop WIN32 src/main.cpp src/tray.h src/tray.cpp)
if(WIN32)
  # The exe's own icon (Explorer, taskbar, Task Manager); the tray icon is painted at run time.
  target_sources(reelbrief-desktop PRIVATE assets/reelbrief.rc)
  if(MSVC)
    # Application manifest (per-monitor DPI awareness, Windows 10/11, long paths). CMake merges a .manifest listed in
    # the sources into the one it embeds, so it does not clash with the linker's default.
    target_sources(reelbrief-desktop PRIVATE assets/reelbrief.manifest)
  endif()
endif()
target_link_libraries(reelbrief-desktop PRIVATE reelbrief-ui reelbrief-uiplugin Qt6::Widgets)
target_compile_definitions(reelbrief-desktop PRIVATE REELBRIEF_VERSION="${PROJECT_VERSION}")
if(MSVC)
  target_compile_options(reelbrief-desktop PRIVATE /W4)
else()
  target_compile_options(reelbrief-desktop PRIVATE -Wall -Wextra)
endif()

install(TARGETS reelbrief-desktop RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES ${CMAKE_CURRENT_SOURCE_DIR}/../../LICENSE ${CMAKE_CURRENT_SOURCE_DIR}/../../NOTICE
              assets/fonts/OFL-BarlowCondensed.txt assets/fonts/OFL-JetBrainsMono.txt
        DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/reelbrief-desktop)

# --- Tests ----------------------------------------------------------------------------------
if(REELBRIEF_BUILD_TESTS)
  enable_testing()
  find_package(Qt6 ${REELBRIEF_MIN_QT} REQUIRED COMPONENTS Test)

  # Every test runs offscreen with the software scene graph, so results do not depend on a GPU.
  set(TEST_ENV "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software;QT_FORCE_STDERR_LOGGING=1;REELBRIEF_BIN=$<TARGET_FILE:reelbrief-desktop>")

  # `ui`: loads the real QML windows against the real Theme/controller; fails on any QML warning;
  # checks that nothing in the pill or panel changes size or position while the numbers change.
  qt_add_executable(test_ui tests/ui_tests.cpp)
  target_include_directories(test_ui PRIVATE tests)
  target_link_libraries(test_ui PRIVATE reelbrief-ui reelbrief-uiplugin Qt6::Test)
  add_test(NAME ui COMMAND test_ui)
  set_tests_properties(ui PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `control` and `screenshot`: drive the finished binary as a separate process.
  foreach(name control screenshot)
    qt_add_executable(test_${name} tests/${name}_tests.cpp)
    target_link_libraries(test_${name} PRIVATE Qt6::Core Qt6::Gui Qt6::Test)
    target_include_directories(test_${name} PRIVATE tests)
    add_dependencies(test_${name} reelbrief-desktop)
    add_test(NAME ${name} COMMAND test_${name})
    set_tests_properties(${name} PROPERTIES ENVIRONMENT "${TEST_ENV}")
  endforeach()

  # `recorder`: the recorder's pure parts (command lines, first-frame file, monitor names).
  qt_add_executable(test_recorder tests/recorder_tests.cpp)
  target_link_libraries(test_recorder PRIVATE reelbrief-ui Qt6::Test)
  add_test(NAME recorder COMMAND test_recorder)
  set_tests_properties(recorder PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `brief`: the brief runner's pure parts (reelbrief-cli arguments, events.json, file names, finding the CLI).
  qt_add_executable(test_brief tests/brief_tests.cpp)
  target_include_directories(test_brief PRIVATE tests)
  target_link_libraries(test_brief PRIVATE reelbrief-ui Qt6::Test)
  add_test(NAME brief COMMAND test_brief)
  set_tests_properties(brief PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `android`: phone mode's pure parts (adb device list, scrcpy/logcat command lines, tool lookup, WAV header).
  qt_add_executable(test_android tests/android_tests.cpp)
  target_include_directories(test_android PRIVATE tests)
  target_link_libraries(test_android PRIVATE reelbrief-ui Qt6::Test)
  add_test(NAME android COMMAND test_android)
  set_tests_properties(android PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `review`: the Check Your Notes model (session.json, suggestions, edits.json) and the setup check (doctor --json).
  qt_add_executable(test_review tests/review_tests.cpp)
  target_include_directories(test_review PRIVATE tests)
  target_link_libraries(test_review PRIVATE reelbrief-ui reelbrief-uiplugin Qt6::Test)
  add_test(NAME review COMMAND test_review)
  set_tests_properties(review PROPERTIES ENVIRONMENT "${TEST_ENV};REELBRIEF_FIXTURES_DIR=${CMAKE_CURRENT_SOURCE_DIR}/../fixtures")

  # `inputlog`: click/app-switch events (screen to video pixels, events.json entries, what is never logged).
  qt_add_executable(test_inputlog tests/inputlog_tests.cpp)
  target_link_libraries(test_inputlog PRIVATE reelbrief-ui Qt6::Test)
  add_test(NAME inputlog COMMAND test_inputlog)
  set_tests_properties(inputlog PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `setup_launch_router`: exhaustive truth table for Setup / tray / window launch transitions.
  qt_add_executable(setup_launch_router_tests tests/setup_launch_router_tests.cpp)
  target_include_directories(setup_launch_router_tests PRIVATE src)
  target_link_libraries(setup_launch_router_tests PRIVATE Qt6::Test)
  add_test(NAME setup_launch_router_tests COMMAND setup_launch_router_tests)
  set_tests_properties(setup_launch_router_tests PROPERTIES ENVIRONMENT "${TEST_ENV}")

  # `hotkeys`: pure XDG Portal GlobalShortcuts state machine, trigger formatting, rehearsal, and pill capture honesty.
  qt_add_executable(test_hotkeys tests/hotkeys_tests.cpp)
  target_include_directories(test_hotkeys PRIVATE src)
  target_link_libraries(test_hotkeys PRIVATE reelbrief-ui Qt6::Test)
  add_test(NAME hotkeys COMMAND test_hotkeys)
  set_tests_properties(hotkeys PROPERTIES ENVIRONMENT "${TEST_ENV}")

  if(REELBRIEF_HAVE_DBUS)
    # `portal_dbus`: real QtDBus wire tests against fake_portal on a private dbus-daemon.
    qt_add_executable(fake_portal tests/fake_portal_main.cpp)
    target_link_libraries(fake_portal PRIVATE Qt6::Core Qt6::DBus)
    target_compile_options(fake_portal PRIVATE -Wall -Wextra)

    qt_add_executable(test_portal_dbus tests/portal_dbus_tests.cpp)
    target_include_directories(test_portal_dbus PRIVATE src)
    target_link_libraries(test_portal_dbus PRIVATE reelbrief-ui Qt6::DBus Qt6::Test)
    add_dependencies(test_portal_dbus fake_portal)
    add_test(NAME portal_dbus COMMAND test_portal_dbus)
    set_tests_properties(portal_dbus PROPERTIES ENVIRONMENT "${TEST_ENV};FAKE_PORTAL_BIN=$<TARGET_FILE:fake_portal>")
  endif()

  if(WIN32)
    # `winrecorder`: the Windows recorder's pure parts and, on a real desktop, a short capture.
    qt_add_executable(test_winrecorder tests/winrecorder_tests.cpp)
    target_include_directories(test_winrecorder PRIVATE tests)
    target_link_libraries(test_winrecorder PRIVATE reelbrief-ui Qt6::Test)
    add_test(NAME winrecorder COMMAND test_winrecorder)
    set_tests_properties(winrecorder PROPERTIES ENVIRONMENT "${TEST_ENV}")
  endif()

  # `qmllint`: zero warnings across the QML module. Qt 6.4's qmllint cannot resolve inline components used
  # from another file (SettingsRow.ActionButton) and reports hundreds of false warnings, so it runs on 6.5+.
  if(Qt6_VERSION VERSION_GREATER_EQUAL 6.5)
    add_test(NAME qmllint COMMAND ${CMAKE_COMMAND} -DBUILD_DIR=${CMAKE_BINARY_DIR} -P ${CMAKE_SOURCE_DIR}/tests/run_qmllint.cmake)
  endif()

  if(WIN32)
    # Ensure Qt6 DLLs are on PATH for every ctest executable so running ctest outside a Qt shell
    # never pops up a "Qt6Test.dll was not found" modal dialog.
    set(_all_tests ui control screenshot recorder brief android review inputlog setup_launch_router_tests hotkeys winrecorder)
    foreach(_t IN LISTS _all_tests)
      set_tests_properties(${_t} PROPERTIES
        ENVIRONMENT_MODIFICATION "PATH=path_list_prepend:$<TARGET_FILE_DIR:Qt6::Core>")
    endforeach()
  endif()
endif()
