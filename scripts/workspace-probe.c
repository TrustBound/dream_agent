/* A fixed fixture. Never pass application commands to this program. */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void denied(const char *path, const char *mode, int reason) {
    FILE *file = fopen(path, mode);
    assert(file == NULL && errno == reason);
}

int main(int argc, char **argv) {
    assert(argc == 3);
    FILE *input = fopen("input", "r");
    assert(input != NULL);
    FILE *output = fopen("writes/result", "wx");
    assert(output != NULL);
    int character;
    while ((character = fgetc(input)) != EOF) {
        assert(fputc(character, output) != EOF);
    }
    assert(!ferror(input));
    assert(fclose(input) == 0);
    assert(fclose(output) == 0);
    denied("settings", "w", EROFS);
    denied("writes/../blocked", "w", EROFS);
    denied("writes/parent/blocked", "w", EROFS);
    denied(argv[1], "r", ENOENT);
    denied("writes/other/input", "r", ENOENT);
    denied("writes/other/blocked", "w", ENOENT);
    puts("checked");
    return atoi(argv[2]);
}
