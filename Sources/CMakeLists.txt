hardwarekit_add_library(HardwareKit)
target_link_libraries(HardwareKit PUBLIC System)
if(CMAKE_SYSTEM_NAME STREQUAL Linux)
  target_link_libraries(HardwareKit PUBLIC Netlink)
endif()

if(HARDWAREKIT_BUILD_DBUS)
  hardwarekit_add_library(HardwareKitDBus)
  target_link_libraries(HardwareKitDBus PUBLIC
    HardwareKit
    System
    DBus
    UPower
    Login1
    ScreenSaver)
endif()
