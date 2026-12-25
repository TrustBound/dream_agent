/* Fixed fixture for the macOS host test. No user-supplied commands. */
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv) {
    assert(argc == 2);
    /* Ask to bind a loopback socket, without listening or sending traffic. */
    int socket_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (socket_fd >= 0) {
        struct sockaddr_in address = {
            .sin_len = sizeof(address), .sin_family = AF_INET,
            .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
        };
        assert(bind(socket_fd, (struct sockaddr *)&address, sizeof(address)) == -1);
        assert(errno == EPERM);
        close(socket_fd);
    } else {
        assert(errno == EPERM);
    }
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        int file = open(argv[1], O_RDWR | O_CREAT | O_EXCL, 0600);
        assert(file >= 0);
        assert(flock(file, LOCK_EX | LOCK_NB) == 0);
        assert(write(STDOUT_FILENO, "locked\n", 7) == 7);
    } else {
        /* A failed child must also close the readiness channel. */
        close(STDOUT_FILENO);
    }
    /* EOF lets either process unwind if the test fails before cancellation. */
    char unused;
    return read(STDIN_FILENO, &unused, 1) != 0;
}
