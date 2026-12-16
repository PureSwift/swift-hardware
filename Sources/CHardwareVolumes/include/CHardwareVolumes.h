// The volumes on this machine's USB mass-storage devices, from sysfs and
// mountinfo. C with no dependencies, so that programs which can't link Swift
// read the same list, in the same order, as HardwareKit does.

#ifndef CHARDWAREVOLUMES_H
#define CHARDWAREVOLUMES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define HWVOL_PATH_SIZE 1024

/// A partition of a USB disk, or a whole disk that has no partitions.
struct hwvol_volume {
    /// The kernel's names: "sdd1" on "sdd".
    char device[32];
    char disk[32];
    /// The partition's number, or 0 for a whole disk.
    uint32_t partition;
    uint32_t major, minor;
    /// The disk's place among the kernel's names (sda is 0, sdb is 1), which
    /// stays the same while it is plugged in, whatever else comes and goes.
    uint32_t disk_index;
    uint64_t size_bytes, disk_size_bytes;
    bool removable;
    uint16_t usb_vendor_id, usb_product_id;
    char usb_serial[128];
    /// The USB device's own strings; either may be empty.
    char usb_manufacturer[64], usb_product[64];
    /// What the drive calls itself, as its SCSI inquiry gives it.
    char vendor[64], model[64];
    char revision[16];
    /// Empty when the volume is not mounted, as is file_system.
    char mount_point[HWVOL_PATH_SIZE];
    char file_system[32];
    bool read_only;
};

/// Fills `volumes` with up to `capacity` of the volumes found, ordered by
/// disk and partition, and returns how many there are in all. `root` is the
/// directory holding `sys` and `proc`: NULL or "" for this machine's own.
size_t hwvol_list(const char *root, struct hwvol_volume *volumes, size_t capacity);

#endif
