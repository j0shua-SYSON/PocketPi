#ifndef POCKETPI_GUEST_H
#define POCKETPI_GUEST_H
#include <stdint.h>
void pp_refresh_dns(void);
int pp_pack(const char *source, const char *output, char *message, int size);
int pp_unpack(const char *source, const char *stage, char *message, int size);
int pp_import_checked(const char *source, const char *root, char *message, int size);
int pp_export(const char *root, const char *archive, char *message, int size);
int pp_import(const char *archive, const char *destination, char *message, int size);
int pp_extract_modules(const char *archive, const char *destination, char *message, int size);
int pp_boot(const char *root, const char *workspace, const char *state, const char *tools, const char *modules, void (*activity_changed)(void));
int pp_folder(const char *source, const char *point);
int pp_start(int input, int output, int error, const char *cwd, int login, const char *session);
// environment: extra "KEY=VALUE" strings, each NUL-terminated, ending with an empty string; NULL for none.
int pp_start_env(int input, int output, int error, const char *cwd, int login, const char *session, const char *environment);
int pp_exec(int input, int output, int error, const char *cwd, const char *command, const char *environment);
int pp_package(int input, int output, int install, const char *source);
uint64_t pp_launch_id(int pid);
void pp_end_process(int pid, uint64_t launch);
int pp_wait(int pid);
struct pp_pty;
int pp_pty_start(const char *cwd, int columns, int rows, struct pp_pty **handle, int *reader);
int pp_pty_start_env(const char *cwd, int columns, int rows, struct pp_pty **handle, int *reader, const char *environment);
int pp_pty_input(struct pp_pty *handle, const unsigned char *bytes, int count);
void pp_pty_resize(struct pp_pty *handle, int columns, int rows);
int pp_pty_foreground_job(struct pp_pty *handle);
int pp_pty_wait(struct pp_pty *handle);
void pp_pty_release(struct pp_pty *handle);
void pp_pty_end(struct pp_pty *handle, int force);
#endif
