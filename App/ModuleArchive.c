#include "Guest.h"
#include <archive.h>
#include <archive_entry.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

// On preview upgrades, mount the new package tree over the existing guest. Read
// only the signed app's bundled archive and extract into a new staging directory.
int pp_extract_modules(const char *path, const char *destination, char *message, int size) {
    static const char prefix[] = "opt/pi/node_modules/";
    struct archive *input = archive_read_new();
    if (!input) { snprintf(message, size, "Unable to open bundled packages"); return -1; }
    archive_read_support_filter_gzip(input);
    archive_read_support_format_tar(input);
    int status = archive_read_open_filename(input, path, 65536);
    struct archive_entry *entry;
    int found_cli = 0;
    while (status == ARCHIVE_OK && (status = archive_read_next_header(input, &entry)) == ARCHIVE_OK) {
        const char *name = archive_entry_pathname(entry);
        while (strncmp(name, "./", 2) == 0) name += 2;
        if (strncmp(name, prefix, sizeof(prefix)-1) != 0) continue;
        const char *relative = name + sizeof(prefix)-1;
        if (!*relative) continue;
        char target[PATH_MAX];
        int length = snprintf(target, sizeof(target), "%s/%s", destination, relative);
        if (length < 0 || length >= (int)sizeof(target) || relative[0] == '/' || archive_entry_hardlink(entry)) {
            snprintf(message, size, "Invalid bundled package path");
            archive_read_free(input);
            return -1;
        }
        if (strcmp(relative, "@earendil-works/pi-coding-agent/dist/bundle/cli.js") == 0) found_cli = 1;
        archive_entry_set_pathname(entry, target);
        status = archive_read_extract(input, entry, ARCHIVE_EXTRACT_SECURE_SYMLINKS | ARCHIVE_EXTRACT_SECURE_NODOTDOT);
    }
    if (status != ARCHIVE_EOF || !found_cli) {
        const char *error = archive_error_string(input);
        snprintf(message, size, "%s", error ? error : "Incomplete Pi package archive");
        archive_read_free(input);
        return -1;
    }
    archive_read_free(input);
    return 0;
}
