/* A fixed fixture. Never pass application commands to this program. */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <net/if.h>
#include <sys/file.h>
#include <unistd.h>

static void denied(const char *path, const char *mode, int reason) {
    FILE *file = fopen(path, mode);
    assert(file == NULL && errno == reason);
}

/* Check the network namespace locally without sending traffic. */
static void check_interfaces(void) {
    struct if_nameindex *names = if_nameindex();
    assert(names != NULL);
    for (struct if_nameindex *entry = names; entry->if_index != 0; ++entry) {
        assert(strcmp(entry->if_name, "lo") == 0);
    }
    if_freenameindex(names);
}

/* Tell the command to fail only when a descendant owns the file. The host
 * keeps stdin open through its lock check. Closing it releases a stray child
 * even when running the negative control without a PID namespace. */
static void start_holder(void) {
    int ready[2];
    assert(pipe(ready) == 0);
    pid_t child = fork();
    assert(child >= 0);
    char signal;
    if (child == 0) {
        close(ready[0]);
        int file = open("writes/result", O_RDONLY);
        assert(file >= 0);
        assert(flock(file, LOCK_EX | LOCK_NB) == 0);
        assert(write(ready[1], "!", 1) == 1);
        close(ready[1]);
        close(STDOUT_FILENO);
        close(STDERR_FILENO);
        if (read(STDIN_FILENO, &signal, 1) == 0) {
            _exit(0);
        }
        _exit(1);
    }
    close(ready[1]);
    assert(read(ready[0], &signal, 1) == 1 && signal == '!');
    close(ready[0]);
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
    check_interfaces();
    /* Let the host acquire a stable namespace-init handle before exit. */
    puts("ready");
    fflush(stdout);
    char go;
    assert(read(STDIN_FILENO, &go, 1) == 1 && go == '!');
    if (strcmp(argv[2], "cancel") == 0) {
        start_holder();
        puts("locked");
        fflush(stdout);
        /* The namespace must end while the descendant holds the lock.
         * A closed control pipe also lets a failed test unwind. */
        assert(read(STDIN_FILENO, &go, 1) == 0);
        return EXIT_FAILURE;
    }
    if (atoi(argv[2]) != 0) {
        start_holder();
    }
    puts("checked");
    return atoi(argv[2]);
}
