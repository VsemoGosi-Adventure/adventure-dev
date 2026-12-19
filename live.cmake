cmake_minimum_required(VERSION 3.19)

if(CMAKE_ARGC EQUAL 5 AND CMAKE_ARGV3 STREQUAL "--")
  set(action "${CMAKE_ARGV4}")
elseif(CMAKE_ARGC EQUAL 4 AND CMAKE_ARGV3 MATCHES "^--(.+)$")
  set(action "${CMAKE_MATCH_1}")
endif()

if(NOT action MATCHES "^(up|iphone|timepad|push|logs|down)$")
  message(FATAL_ERROR "Usage: cmake -P live.cmake -- <up|iphone|timepad|push|logs|down> (also accepts --push and other action flags)")
endif()

find_program(POWERSHELL NAMES pwsh powershell
  HINTS "$ENV{ProgramFiles}/PowerShell/7" "$ENV{SystemRoot}/System32/WindowsPowerShell/v1.0"
  REQUIRED)
set(launcher "${POWERSHELL}" -NoProfile -ExecutionPolicy RemoteSigned
  -File "${CMAKE_CURRENT_LIST_DIR}/scripts/live.ps1" "${action}")
if(action MATCHES "^(up|iphone)$")
  file(MAKE_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}/.live")
  set(log "${CMAKE_CURRENT_LIST_DIR}/.live/${action}.log")
  message(STATUS "Starting Adventure. Startup log: ${log}")
  # On Windows, background descendants can keep CMake's output pipes open.
  execute_process(
    COMMAND ${launcher}
    WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}"
    OUTPUT_FILE "${log}"
    ERROR_FILE "${log}"
    RESULT_VARIABLE result
  )
  if(NOT result STREQUAL "0")
    message(FATAL_ERROR "Adventure startup failed (${result}). See ${log}")
  endif()
  if(action STREQUAL "iphone")
    file(STRINGS "${log}" phone_url REGEX "^iPhone: ")
    message(STATUS "${phone_url}")
  else()
    message(STATUS "Adventure is ready at http://localhost:8492")
  endif()
  return()
endif()

execute_process(
  COMMAND ${launcher}
  WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}"
  ENCODING UTF-8
  COMMAND_ERROR_IS_FATAL ANY
)
