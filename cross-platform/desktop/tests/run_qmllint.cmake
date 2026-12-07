# ctest `qmllint`: runs the qmllint target Qt generates for the module and fails on any warning or error
# in its output (the target itself exits 0 with warnings, and Qt 6.4's qmllint has no --max-warnings).
execute_process(COMMAND ${CMAKE_COMMAND} --build ${BUILD_DIR} --target reelbrief-ui_qmllint
                RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
if(result OR "${out}${err}" MATCHES "(Warning|Error):")
  message(FATAL_ERROR "qmllint reported problems:\n${out}${err}")
endif()
