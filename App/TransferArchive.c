#include "Guest.h"
#include <archive.h>
#include <archive_entry.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/mount.h>
#else
#include <sys/statvfs.h>
#endif
#include <unistd.h>

// The outer archive contains ordinary workstation files. Guest special files and
// Linux ownership live inside the nested fakefs export.
static int fail(char *out, int size, const char *detail) {
    snprintf(out, size, "%s", detail ? detail : "Invalid or incomplete PocketPi archive");
    return -1;
}

int pp_pack(const char *source, const char *output, char *message, int size) {
    struct archive *writer = archive_write_new();
    FTS *tree = NULL;
    char *paths[] = {(char *)source, NULL};
    int result = -1;
    if (!writer || archive_write_set_format_pax_restricted(writer) != ARCHIVE_OK ||
        archive_write_add_filter_gzip(writer) != ARCHIVE_OK ||
        archive_write_open_filename(writer, output) != ARCHIVE_OK) goto done;
    tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!tree) { fail(message, size, strerror(errno)); goto done; }
    FTSENT *node;
    while (1) {
        errno = 0;
        node = fts_read(tree);
        if (!node) {
            if (errno) { fail(message, size, strerror(errno)); goto done; }
            break;
        }
        if (node->fts_level == 0 || node->fts_info == FTS_DP) continue;
        if (node->fts_info != FTS_F && node->fts_info != FTS_D && node->fts_info != FTS_SL) {
            fail(message, size, "A workspace item could not be archived"); goto done;
        }
        struct archive_entry *entry = archive_entry_new();
        if (!entry) goto done;
        archive_entry_copy_stat(entry, node->fts_statp);
        archive_entry_set_pathname(entry, node->fts_path + strlen(source) + 1);
        int fd = -1;
        int ok = 1;
        if (node->fts_info == FTS_F) {
            fd = open(node->fts_accpath, O_RDONLY | O_NOFOLLOW);
            ok = fd >= 0;
        } else {
            archive_entry_set_size(entry, 0);
            if (node->fts_info == FTS_SL) {
                char link[PATH_MAX];
                ssize_t n = readlink(node->fts_accpath, link, sizeof(link) - 1);
                ok = n >= 0 && n < (ssize_t)sizeof(link) - 1;
                if (ok) { link[n] = 0; archive_entry_set_symlink(entry, link); }
            }
        }
        if (ok) ok = archive_write_header(writer, entry) == ARCHIVE_OK;
        if (ok && fd >= 0) {
            char buffer[65536];
            ssize_t n;
            off_t remaining = node->fts_statp->st_size;
            while ((n = read(fd, buffer, sizeof(buffer))) > 0) {
                if (n > remaining || archive_write_data(writer, buffer, (size_t)n) != n) { ok = 0; break; }
                remaining -= n;
            }
            if (n < 0 || remaining != 0) ok = 0;
        }
        if (fd >= 0) close(fd);
        archive_entry_free(entry);
        if (!ok || archive_write_finish_entry(writer) != ARCHIVE_OK) goto done;
    }
    if (archive_write_close(writer) == ARCHIVE_OK) result = 0;
done:
    if (result && !message[0]) fail(message, size, writer ? archive_error_string(writer) : NULL);
    if (tree) fts_close(tree);
    if (writer) archive_write_free(writer);
    if (result) unlink(output);
    return result;
}

static int clean_path(const char *path) {
    if (!path || !*path || *path == '/' || strlen(path) >= PATH_MAX) return 0;
    for (const char *p = path; *p;) {
        size_t len = strcspn(p, "/");
        if (!len || (len == 1 && *p == '.') || (len == 2 && !memcmp(p, "..", 2))) return 0;
        p += len;
        if (*p) p++;
    }
    return 1;
}

static uint64_t free_bytes(const char *path) {
#ifdef __APPLE__
    struct statfs volume;
    return statfs(path, &volume) ? 0 : (uint64_t)volume.f_bavail * volume.f_bsize;
#else
    struct statvfs volume;
    return statvfs(path, &volume) ? 0 : (uint64_t)volume.f_bavail * volume.f_frsize;
#endif
}

int pp_unpack(const char *source, const char *stage, char *message, int size) {
    struct archive *reader = archive_read_new(), *disk = archive_write_disk_new();
    int result = -1, rc;
    int64_t count = 0;
    uint64_t available = free_bytes(stage);
    if (!reader || !disk) goto done;
    archive_read_support_filter_gzip(reader);
    archive_read_support_format_tar(reader);
    archive_write_disk_set_options(disk, ARCHIVE_EXTRACT_SECURE_SYMLINKS | ARCHIVE_EXTRACT_SECURE_NODOTDOT |
                                         ARCHIVE_EXTRACT_NO_OVERWRITE | ARCHIVE_EXTRACT_TIME);
    if (archive_read_open_filename(reader, source, 65536) != ARCHIVE_OK) goto done;
    struct archive_entry *entry;
    while ((rc = archive_read_next_header(reader, &entry)) == ARCHIVE_OK) {
        const char *name = archive_entry_pathname(entry);
        mode_t type = archive_entry_filetype(entry);
        int64_t length = archive_entry_size(entry);
        if (!clean_path(name) || archive_entry_hardlink(entry) ||
            (type != AE_IFREG && type != AE_IFDIR && type != AE_IFLNK) ||
            length < 0 || (uint64_t)length > available || ++count > 1000000) {
            fail(message, size, "Unsafe archive entry or insufficient free space"); goto done;
        }
        available -= (uint64_t)length;
        char path[PATH_MAX];
        if (snprintf(path, sizeof(path), "%s/%s", stage, name) >= (int)sizeof(path)) goto done;
        archive_entry_set_pathname(entry, path);
        archive_entry_set_perm(entry, type == AE_IFDIR ? 0700 : (0600 | (archive_entry_perm(entry) & 0111)));
        if (archive_write_header(disk, entry) != ARCHIVE_OK) goto done;
        char buffer[65536];
        la_ssize_t bytes;
        int64_t copied = 0;
        while ((bytes = archive_read_data(reader, buffer, sizeof(buffer))) > 0) {
            if (bytes > length - copied || archive_write_data(disk, buffer, bytes) != bytes) goto done;
            copied += bytes;
        }
        if (bytes < 0 || copied != length || archive_write_finish_entry(disk) != ARCHIVE_OK) goto done;
    }
    if (rc == ARCHIVE_EOF && archive_filter_code(reader, 0) == ARCHIVE_FILTER_GZIP &&
        archive_read_close(reader) == ARCHIVE_OK && archive_write_close(disk) == ARCHIVE_OK) result = 0;
done:
    if (result && !message[0]) {
        const char *detail = reader ? archive_error_string(reader) : NULL;
        fail(message, size, detail ? detail : (disk ? archive_error_string(disk) : NULL));
    }
    if (reader) archive_read_free(reader);
    if (disk) archive_write_free(disk);
    return result;
}

// fakefs stores a guest symlink's target as regular file data. Validate its
// fixed-size input paths and the expanded size before handing it an external archive.
int pp_import_checked(const char *source, const char *root, char *message, int size) {
    struct archive *reader = archive_read_new();
    if (!reader) return fail(message, size, NULL);
    archive_read_support_format_tar(reader);
    archive_read_support_filter_gzip(reader);
    uint64_t available = free_bytes(source);
    int status = archive_read_open_filename(reader, source, 65536);
    struct archive_entry *entry;
    int count = 0;
    if (status == ARCHIVE_OK) {
        while ((status = archive_read_next_header(reader, &entry)) == ARCHIVE_OK) {
            const char *path = archive_entry_pathname(entry), *link = archive_entry_hardlink(entry);
            const char *target = archive_entry_symlink(entry);
            int64_t bytes = archive_entry_size(entry);
            if (!path || strlen(path) >= 4094 || (link && strlen(link) >= 4094) ||
                (target && strlen(target) >= 4094) || bytes < 0 || (uint64_t)bytes > available || ++count > 1000000) {
                status = ARCHIVE_FATAL; break;
            }
            available -= (uint64_t)bytes;
            if (archive_read_data_skip(reader) != ARCHIVE_OK) { status = ARCHIVE_FATAL; break; }
        }
    }
    int valid = status == ARCHIVE_EOF && archive_filter_code(reader, 0) == ARCHIVE_FILTER_GZIP;
    archive_read_free(reader);
    if (!valid) return fail(message, size, "Invalid Linux filesystem or insufficient free storage");
    return pp_import(source, root, message, size);
}
