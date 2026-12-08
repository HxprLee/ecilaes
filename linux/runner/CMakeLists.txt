cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${BINARY_NAME} PRIVATE ${MIMALLOC_LIB})

# The Flutter engine (`libflutter_linux_gtk.so`) statically links LLVM's
# libunwind and exports its `_Unwind_*` symbols. Because the engine sits in
# the executable's DT_NEEDED list, those symbols land in the global scope
# before any other native library in the process is loaded. A third-party
# library that then binds `_Unwind_RaiseException` to the engine's copy
# instead of libgcc_s's unwinds through a foreign unwinder and segfaults.
#
# Listing libgcc_s first puts the canonical GCC unwinder in the global scope
# ahead of the engine, so every C++ exception unwinds with the unwinder the
# system libraries were built against.
#
# Do not remove this. It is not covered by any test, and the failure mode is a
# silent, intermittent segfault in a native library.
find_library(GCC_S_LIB NAMES gcc_s libgcc_s.so.1)
if(GCC_S_LIB)
    target_link_libraries(${BINARY_NAME} PRIVATE ${GCC_S_LIB})
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
