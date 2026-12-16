#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif

#include "CHardwareVolumes.h"

#include <ctype.h>
#include <dirent.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/// The first line of `directory/name`, without the spaces around it.
static bool read_attribute(const char *directory, const char *name, char *out, size_t size) {
    char path[PATH_MAX];
    out[0] = '\0';
    if ((size_t)snprintf(path, sizeof(path), "%s/%s", directory, name) >= sizeof(path)) return false;
    FILE *file = fopen(path, "r");
    if (!file) return false;
    char line[256];
    bool read = fgets(line, sizeof(line), file) != NULL;
    fclose(file);
    if (!read) return false;
    char *start = line;
    while (isspace((unsigned char)*start)) start++;
    size_t length = strlen(start);
    while (length > 0 && isspace((unsigned char)start[length - 1])) length--;
    snprintf(out, size, "%.*s", (int)length, start);
    return out[0] != '\0';
}

static uint64_t read_number(const char *directory, const char *name, int base) {
    char text[64];
    return read_attribute(directory, name, text, sizeof(text)) ? strtoull(text, NULL, base) : 0;
}

/// The directory of the USB device a disk is on: the nearest of its sysfs
/// parents with a vendor ID.
static bool usb_parent(const char *disk, char *out, size_t size) {
    if ((size_t)snprintf(out, size, "%s", disk) >= size) return false;
    char text[16];
    for (;;) {
        char *slash = strrchr(out, '/');
        if (!slash || slash == out) return false;
        *slash = '\0';
        if (read_attribute(out, "idVendor", text, sizeof(text))) return true;
    }
}

/// sda is 0, sdz 25, sdaa 26.
static uint32_t disk_index(const char *name) {
    uint32_t index = 0;
    for (const char *letter = name + 2; *letter >= 'a' && *letter <= 'z'; letter++)
        index = index * 26 + (uint32_t)(*letter - 'a' + 1);
    return index ? index - 1 : 0;
}

/// A mountinfo field, with its octal escapes (\040 for a space) undone.
static void unescape(const char *field, size_t length, char *out, size_t size) {
    size_t written = 0;
    for (size_t i = 0; i < length && written + 1 < size; i++) {
        if (field[i] == '\\' && i + 3 < length && field[i + 1] >= '0' && field[i + 1] <= '3' &&
            field[i + 2] >= '0' && field[i + 2] <= '7' && field[i + 3] >= '0' && field[i + 3] <= '7') {
            out[written++] = (char)(((field[i + 1] - '0') << 6) | ((field[i + 2] - '0') << 3) | (field[i + 3] - '0'));
            i += 3;
        } else {
            out[written++] = field[i];
        }
    }
    out[written] = '\0';
}

/// Whether a comma-separated list of mount options has "ro".
static bool has_read_only(const char *options, size_t length) {
    for (size_t start = 0; start < length;) {
        size_t end = start;
        while (end < length && options[end] != ',') end++;
        if (end - start == 2 && strncmp(options + start, "ro", 2) == 0) return true;
        start = end + 1;
    }
    return false;
}

/// Where the volume is mounted, by its device number. The first mount is the
/// one that counts; later ones are usually bind mounts of it.
static void find_mount(const char *root, struct hwvol_volume *volume) {
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/proc/self/mountinfo", root);
    FILE *file = fopen(path, "r");
    if (!file) return;
    char *line = NULL;
    size_t capacity = 0;
    while (getline(&line, &capacity, file) > 0) {
        // "id parent major:minor root mount options [tags] - type source super".
        const char *fields[6];
        size_t lengths[6];
        const char *cursor = line;
        int count = 0;
        while (count < 6 && *cursor) {
            fields[count] = cursor;
            lengths[count] = strcspn(cursor, " \n");
            cursor += lengths[count];
            while (*cursor == ' ') cursor++;
            count++;
        }
        unsigned major, minor;
        if (count < 6 || sscanf(fields[2], "%u:%u", &major, &minor) != 2 || major != volume->major ||
            minor != volume->minor)
            continue;
        const char *separator = strstr(fields[5], " - ");
        if (!separator) continue;
        unescape(fields[4], lengths[4], volume->mount_point, sizeof(volume->mount_point));
        sscanf(separator + 3, "%31s", volume->file_system);
        volume->read_only = has_read_only(fields[5], lengths[5]);
        break;
    }
    free(line);
    fclose(file);
}

static bool read_device_number(const char *directory, struct hwvol_volume *volume) {
    char text[32];
    unsigned major, minor;
    if (!read_attribute(directory, "dev", text, sizeof(text)) || sscanf(text, "%u:%u", &major, &minor) != 2)
        return false;
    volume->major = major;
    volume->minor = minor;
    return true;
}

static int compare_volumes(const void *left, const void *right) {
    const struct hwvol_volume *a = left, *b = right;
    if (a->disk_index != b->disk_index) return a->disk_index < b->disk_index ? -1 : 1;
    if (a->partition != b->partition) return a->partition < b->partition ? -1 : 1;
    return 0;
}

struct list {
    struct hwvol_volume *items;
    size_t count, capacity;
};

static void append(struct list *list, const char *root, struct hwvol_volume *volume) {
    if (list->count == list->capacity) {
        size_t capacity = list->capacity ? list->capacity * 2 : 4;
        struct hwvol_volume *items = realloc(list->items, capacity * sizeof(*items));
        if (!items) return;
        list->items = items;
        list->capacity = capacity;
    }
    find_mount(root, volume);
    list->items[list->count++] = *volume;
}

/// Adds the volumes of the disk `name`, if it is a USB disk.
static void add_disk(struct list *list, const char *root, const char *name) {
    char link[PATH_MAX], disk[PATH_MAX], usb[PATH_MAX];
    snprintf(link, sizeof(link), "%s/sys/class/block/%s", root, name);
    if (!realpath(link, disk)) return;
    // A partition has a "partition" attribute; its disk adds it.
    if (read_number(disk, "partition", 10) || !usb_parent(disk, usb, sizeof(usb))) return;
    // Card readers have a disk for each empty slot.
    uint64_t sectors = read_number(disk, "size", 10);
    if (!sectors) return;

    struct hwvol_volume volume;
    memset(&volume, 0, sizeof(volume));
    snprintf(volume.disk, sizeof(volume.disk), "%s", name);
    volume.disk_index = disk_index(name);
    // sysfs counts sectors of 512 bytes, whatever the drive's own are.
    volume.disk_size_bytes = sectors * 512;
    volume.removable = read_number(disk, "removable", 10) != 0;
    volume.usb_vendor_id = (uint16_t)read_number(usb, "idVendor", 16);
    volume.usb_product_id = (uint16_t)read_number(usb, "idProduct", 16);
    read_attribute(usb, "serial", volume.usb_serial, sizeof(volume.usb_serial));
    read_attribute(usb, "manufacturer", volume.usb_manufacturer, sizeof(volume.usb_manufacturer));
    read_attribute(usb, "product", volume.usb_product, sizeof(volume.usb_product));
    read_attribute(disk, "device/vendor", volume.vendor, sizeof(volume.vendor));
    read_attribute(disk, "device/model", volume.model, sizeof(volume.model));
    read_attribute(disk, "device/rev", volume.revision, sizeof(volume.revision));

    bool partitioned = false;
    DIR *directory = opendir(disk);
    if (!directory) return;
    struct dirent *entry;
    while ((entry = readdir(directory))) {
        if (strncmp(entry->d_name, name, strlen(name)) != 0) continue;
        char partition[PATH_MAX];
        if ((size_t)snprintf(partition, sizeof(partition), "%s/%s", disk, entry->d_name) >= sizeof(partition))
            continue;
        uint32_t number = (uint32_t)read_number(partition, "partition", 10);
        struct hwvol_volume part = volume;
        if (!number || !read_device_number(partition, &part)) continue;
        snprintf(part.device, sizeof(part.device), "%.31s", entry->d_name);
        part.partition = number;
        part.size_bytes = read_number(partition, "size", 10) * 512;
        partitioned = true;
        append(list, root, &part);
    }
    closedir(directory);

    if (!partitioned && read_device_number(disk, &volume)) {
        snprintf(volume.device, sizeof(volume.device), "%s", volume.disk);
        volume.size_bytes = volume.disk_size_bytes;
        append(list, root, &volume);
    }
}

size_t hwvol_list(const char *root, struct hwvol_volume *volumes, size_t capacity) {
    if (!root || strcmp(root, "/") == 0) root = "";
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/sys/class/block", root);
    DIR *directory = opendir(path);
    if (!directory) return 0;
    struct list list = {NULL, 0, 0};
    struct dirent *entry;
    // USB storage is a SCSI disk to Linux: only the "sd" devices can be on USB.
    while ((entry = readdir(directory)))
        if (strncmp(entry->d_name, "sd", 2) == 0 && strlen(entry->d_name) < sizeof(volumes->disk))
            add_disk(&list, root, entry->d_name);
    closedir(directory);

    if (list.count) qsort(list.items, list.count, sizeof(*list.items), compare_volumes);
    for (size_t i = 0; volumes && i < list.count && i < capacity; i++) volumes[i] = list.items[i];
    free(list.items);
    return list.count;
}
