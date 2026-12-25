// Stands in for sd-server. Jobs never finish, unless a result.b64 file sits next to the
// program: then the third poll returns it as the image. --stubborn ignores SIGTERM,
// and a GET of /crash kills it.
#include <arpa/inet.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

int main(int argc, char **argv) {
    int port = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--listen-port")) port = atoi(argv[i + 1]);
        if (!strcmp(argv[i], "--stubborn")) signal(SIGTERM, SIG_IGN);
        if (!strcmp(argv[i], "--fail")) { fprintf(stderr, "cannot load\n"); return 3; }
    }
    for (char **e = environ; *e; e++) printf("env %s\n", *e);
    fflush(stdout);
    char path[4096], *result = NULL;
    size_t length = 0;
    snprintf(path, sizeof path, "%s", argv[0]);
    strcpy(strrchr(path, '/') + 1, "result.b64");
    FILE *file = fopen(path, "r");
    if (file) {
        fseek(file, 0, SEEK_END);
        length = ftell(file);
        rewind(file);
        result = calloc(length + 1, 1);
        fread(result, 1, length, file);
        fclose(file);
    }
    int polls = 0;
    int s = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = inet_addr("127.0.0.1")};
    if (bind(s, (void *)&a, sizeof a) || listen(s, 8)) { perror("listen"); return 1; }
    for (;;) {
        int c = accept(s, 0, 0);
        char request[65536] = {0}, reply[1024];
        size_t used = 0;
        while (used < sizeof request - 1 && !strstr(request, "\r\n\r\n")) {
            ssize_t n = read(c, request + used, sizeof request - 1 - used);
            if (n <= 0) break;
            used += n;
        }
        if (strstr(request, "/crash")) abort();
        if (strstr(request, "POST ") == request && strstr(request, "/img_gen")) polls = 0;
        int done = result && strstr(request, "GET ") == request && strstr(request, "/jobs/") && ++polls > 2;
        const char *body = done
            ? "{\"id\":\"job_1\",\"status\":\"completed\",\"result\":{\"output_format\":\"png\",\"images\":[{\"index\":0,\"b64_json\":\""
            : "{\"id\":\"job_1\",\"status\":\"generating\",\"progress\":{\"stage\":\"sampling\",\"completed\":3,\"total\":8}}";
        const char *tail = done ? "\"}]}}" : "";
        size_t total = strlen(body) + (done ? length : 0) + strlen(tail);
        int n = snprintf(reply, sizeof reply, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: %zu\r\n\r\n%s", total, body);
        write(c, reply, n);
        for (size_t sent = 0; done && sent < length;) {
            ssize_t w = write(c, result + sent, length - sent);
            if (w <= 0) break;
            sent += w;
        }
        write(c, tail, strlen(tail));
        // Read what is left of the request, so closing does not reset the connection.
        shutdown(c, SHUT_WR);
        while (read(c, request, sizeof request) > 0) {}
        close(c);
    }
}
