# ObeliskHello : fexdarwin compilé en bibliothèque statique pour iphoneos.
# Mêmes sources et mêmes définitions que fexdarwin-run (voile-lkd 9a210e6 + patches du dépôt),
# main() renommé en fexdarwin_main() pour être appelé depuis l'app.
cmake_minimum_required(VERSION 3.20)
project(fexdarwin_ios LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS ON)
set(VOILE_DIR "" CACHE PATH "Checkout voile-lkd patché")
set(FEX_BUILD_DIR "" CACHE PATH "Build FEXCore iphoneos")
set(COMPAT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../compat")
set(D ${VOILE_DIR}/fexdarwin/src)
add_library(fexdarwin_ios STATIC
  ${D}/main.cpp ${D}/CodeValidation.cpp ${D}/CrashReport.cpp ${D}/GuestMemory.cpp ${D}/ElfLoader.cpp
  ${D}/LinuxAbi.cpp ${D}/DarwinHostFeatures.cpp ${D}/DarwinSignalDelegator.cpp ${D}/DarwinSyscallHandler.cpp
  ${D}/GuestSignals.cpp ${D}/GuestThread.cpp ${D}/GuardAlias.cpp ${D}/GuardedLoadPatch.cpp ${D}/HitchLog.cpp
  ${D}/LkdGlue.cpp ${D}/LkdLoader.cpp ${D}/LkdShim.c
  ${D}/DarwinCpuClock.c ${D}/Ia32Syscall.cpp)  # 2026-12-04 update (obelisk/patches/2026-12-04/voile-lkd)
target_include_directories(fexdarwin_ios BEFORE PRIVATE ${COMPAT_DIR})
target_include_directories(fexdarwin_ios PRIVATE
  ${VOILE_DIR}/fexdarwin/include
  ${VOILE_DIR}/fex/FEXCore/include ${FEX_BUILD_DIR}/include ${FEX_BUILD_DIR}/generated
  ${VOILE_DIR}/fex/External/fmt/include ${VOILE_DIR}/fex/External/unordered_dense/include
  ${VOILE_DIR}/fex/FEXHeaderUtils ${VOILE_DIR}/fex/CodeEmitter ${VOILE_DIR}/lkd/include)
set_source_files_properties(${D}/LkdShim.c PROPERTIES INCLUDE_DIRECTORIES ${VOILE_DIR}/lkd/src/include COMPILE_OPTIONS -std=c11)
set_source_files_properties(${D}/main.cpp PROPERTIES COMPILE_DEFINITIONS main=fexdarwin_main)
target_compile_definitions(fexdarwin_ios PRIVATE
  ARCHITECTURE_arm64=1 FEX_DARWIN=1 FEX_DISABLE_TELEMETRY=1 FEX_IOS=1
  FEX_HAS_PRESERVE_ALL_ATTR=1 "FEX_PRESERVE_ALL_ATTR=__attribute__((preserve_all))"
  FEXCORE_HAS_PRESERVE_ALL_ATTR=1 "FEXCORE_PRESERVE_ALL_ATTR=__attribute__((preserve_all))"
  JIT_ARM64 _LARGEFILE64_SOURCE LKD_MONO_PROCESS=1 OBELISK_SLOTS=1)
target_compile_options(fexdarwin_ios PRIVATE -Wall -Wno-trigraphs -Wno-deprecated-enum-enum-conversion -fno-strict-aliasing -fno-exceptions)
