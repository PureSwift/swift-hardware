# Also for programs that can't link Swift. Static, with its header and module
# map installed beside the Swift modules, which import it.
add_library(CHardwareVolumes STATIC CHardwareVolumes/volumes.c)
target_include_directories(CHardwareVolumes PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR}/CHardwareVolumes/include)
set_target_properties(CHardwareVolumes PROPERTIES
  C_STANDARD 11
  C_EXTENSIONS ON
  POSITION_INDEPENDENT_CODE ON)
install(TARGETS CHardwareVolumes
  ARCHIVE DESTINATION ${HARDWAREKIT_INSTALL_LIBDIR})
install(FILES
    CHardwareVolumes/include/CHardwareVolumes.h
    CHardwareVolumes/include/module.modulemap
  DESTINATION ${HARDWAREKIT_INSTALL_SWIFTMODULEDIR}/CHardwareVolumes)

hardwarekit_add_library(HardwareKit)
target_link_libraries(HardwareKit PRIVATE CHardwareVolumes)
target_link_libraries(HardwareKit PUBLIC System)
if(CMAKE_SYSTEM_NAME STREQUAL Linux)
  target_link_libraries(HardwareKit PUBLIC Netlink)
endif()

if(HARDWAREKIT_BUILD_DBUS AND NOT CMAKE_SYSTEM_NAME STREQUAL Android)
  hardwarekit_add_library(HardwareKitDBus)
  target_link_libraries(HardwareKitDBus PUBLIC
    HardwareKit
    System
    DBus
    UPower
    Login1
    ScreenSaver)
  # As for Android below: HardwareKit's module refers to the C volumes module.
  target_link_libraries(HardwareKitDBus PRIVATE CHardwareVolumes)
endif()

# Android has no DBus; its hardware comes from Java services through swift-java. The
# PureSwift/Android modules are the installed ones, found like Netlink and DBus above; they bring
# in swift-java themselves, as in Package.swift.
if(CMAKE_SYSTEM_NAME STREQUAL Android)
  hardwarekit_add_library(HardwareKitAndroid)
  target_link_libraries(HardwareKitAndroid PUBLIC
    HardwareKit
    AndroidOS
    AndroidContent
    AndroidApp
    AndroidNet
    AndroidView)
  # HardwareKit's module refers to this one, so its module map must be on the include path.
  target_link_libraries(HardwareKitAndroid PRIVATE CHardwareVolumes)
endif()
