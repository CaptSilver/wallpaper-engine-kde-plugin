# Probes libmpv and liblz4 the way the real targets do and compiles one
# translation unit that includes their headers. test_PkgConfigPrefix.cmake
# points PKG_CONFIG_PATH at a prefix that is not on the compiler's default
# search path, so the TU only compiles when the include dirs reported by
# pkg-config reach the compile line.
#
# PROBE_BARE=ON reproduces the old hand-linked form (bare ${..._LIBRARIES}
# only). The test expects that form to fail, which shows the fake prefix
# really is invisible to a default compile.
cmake_minimum_required(VERSION 3.22)
project(prefix_probe CXX)

option(PROBE_BARE "link only the bare pkg-config library names" OFF)

find_package(PkgConfig REQUIRED)
pkg_check_modules(MPV REQUIRED IMPORTED_TARGET mpv)
pkg_check_modules(LZ4 REQUIRED IMPORTED_TARGET liblz4)

add_library(probe STATIC probe.cpp)
if(PROBE_BARE)
    target_link_libraries(probe PRIVATE ${MPV_LIBRARIES} ${LZ4_LIBRARIES})
else()
    target_link_libraries(probe PRIVATE PkgConfig::MPV PkgConfig::LZ4)
endif()
