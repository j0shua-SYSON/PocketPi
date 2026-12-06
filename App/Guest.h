#ifndef POCKETPI_GUEST_H
#define POCKETPI_GUEST_H
int pp_import(const char *archive, const char *destination, char *message, int size);
int pp_extract_modules(const char *archive, const char *destination, char *message, int size);
int pp_boot(const char *root, const char *workspace, const char *state, const char *tools, const char *modules);
int pp_folder(const char *source, const char *point);
int pp_start(int input, int output, int error, const char *cwd, int login, const char *session);
int pp_package(int input, int output, int install, const char *source);
int pp_wait(int pid);
struct pp_pty;
int pp_pty_start(const char *cwd, int columns, int rows, struct pp_pty **handle, int *reader);
int pp_pty_input(struct pp_pty *handle, const unsigned char *bytes, int count);
void pp_pty_resize(struct pp_pty *handle, int columns, int rows);
int pp_pty_status(struct pp_pty *handle, int *status);
void pp_pty_release(struct pp_pty *handle);
void pp_pty_end(struct pp_pty *handle, int force);
#endif
