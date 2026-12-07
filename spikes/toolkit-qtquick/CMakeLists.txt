cmake_minimum_required(VERSION 3.21)
project(reelbrief-spike-qtquick VERSION 0.1 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

find_package(Qt6 6.5 REQUIRED COMPONENTS Core Gui Widgets DBus Qml Quick)
find_package(LayerShellQt REQUIRED)
qt_standard_project_setup(REQUIRES 6.5)
qt_policy(SET QTP0004 NEW)

qt_add_executable(reelbrief-qtquick
  src/main.cpp
  src/controller.h src/controller.cpp
  src/platform.h src/platform.cpp
  src/control.h src/control.cpp
)

qt_add_qml_module(reelbrief-qtquick
  URI ReelBrief
  QML_FILES
    src/PillWindow.qml
    src/PanelWindow.qml
    src/Keycap.qml
    src/ModeCard.qml
)

# The shared OFL fonts are compiled into the binary: nothing is installed system-wide.
set(FONT_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../toolkit-assets/fonts)
set(FONT_BOLD     "${FONT_DIR}/BarlowCondensed-Bold.ttf")
set(FONT_XBOLD    "${FONT_DIR}/BarlowCondensed-ExtraBold.ttf")
set(FONT_MONO     "${FONT_DIR}/JetBrainsMono[wght].ttf")
set_source_files_properties("${FONT_BOLD}"  PROPERTIES QT_RESOURCE_ALIAS fonts/BarlowCondensed-Bold.ttf)
set_source_files_properties("${FONT_XBOLD}" PROPERTIES QT_RESOURCE_ALIAS fonts/BarlowCondensed-ExtraBold.ttf)
set_source_files_properties("${FONT_MONO}"  PROPERTIES QT_RESOURCE_ALIAS fonts/JetBrainsMono.ttf)
qt_add_resources(reelbrief-qtquick fonts PREFIX / FILES "${FONT_BOLD}" "${FONT_XBOLD}" "${FONT_MONO}")

target_compile_options(reelbrief-qtquick PRIVATE -Wall -Wextra)
target_link_libraries(reelbrief-qtquick PRIVATE
  Qt6::Core Qt6::Gui Qt6::Widgets Qt6::DBus Qt6::Qml Qt6::Quick
  LayerShellQt::Interface
)
