#ifndef POCKETPI_GUEST_H
#define POCKETPI_GUEST_H
int pp_import(const char *archive, const char *destination, char *message, int size);
int pp_extract_modules(const char *archive, const char *destination, char *message, int size);
int pp_boot(const char *root, const char *workspace, const char *state, const char *tools, const char *modules);
int pp_folder(const char *source, const char *point);
int pp_start(int input, int output, int error, const char *cwd, int login, const char *session);
int pp_package(int input, int output, int install, const char *source);
int pp_wait(int pid);
#endif
