# weight-tap 0.2: copy this folder to <VISE-main>/plugins/weight-tap, then re-run CMake.
# plugins/CMakeLists.txt only adds trees that have a CMakeLists.txt; add:
#     if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/weight-tap/CMakeLists.txt")
#         add_subdirectory(weight-tap)
#     endif()
# third_party/ holds VISE's own NearHook sources (MIT, see VISE_LICENSE_MIT.txt), compiled into the plugin so it does not
# depend on vise_core internals. Windows x64 only; elsewhere NearHook refuses to install.
add_library(weight_tap SHARED src/plugin.cpp third_party/near_hook.cpp third_party/hook_memory.cpp)
target_link_libraries(weight_tap PRIVATE vise::sdk)
target_include_directories(weight_tap PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/third_party/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/third_party"
    "${CMAKE_CURRENT_SOURCE_DIR}/src")
set_target_properties(weight_tap PROPERTIES PREFIX "" OUTPUT_NAME "weight-tap" SUFFIX ".asi")
if(MSVC)
    target_compile_options(weight_tap PRIVATE /W4 /permissive- /utf-8)
else()
    target_compile_options(weight_tap PRIVATE -Wall -Wextra -Wpedantic)
endif()
