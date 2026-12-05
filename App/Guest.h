#ifndef POCKETPI_GUEST_H
#define POCKETPI_GUEST_H
int pp_import(const char *archive, const char *destination, char *message, int size);
int pp_boot(const char *root, const char *workspace, const char *state, const char *bridge);
int pp_start(int input, int output, int error);
int pp_wait(int pid);
#endif
