// Attempts one action and reports the result. Run it with and without the
// sandbox: "allowed" outside and "denied" inside proves the profile did it.
//   exit 0 = allowed, 1 = denied, 2 = usage error or other failure
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

static int verdict(int ok) {
    if (ok) { puts("allowed"); return 0; }
    int e = errno;
    printf("%s (%s)\n", (e == EPERM || e == EACCES) ? "denied" : "failed", strerror(e));
    return (e == EPERM || e == EACCES) ? 1 : 2;
}

static struct sockaddr_in addr(const char *ip, int port) {
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port)};
    inet_pton(AF_INET, ip, &a.sin_addr);
    return a;
}

static int gpu(void) {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) { puts("denied (no Metal device)"); return 1; }
    // The unique constant defeats the shader cache, so this always compiles.
    int k = (int)(arc4random_uniform(1000000)) + 1;
    NSString *src = [NSString stringWithFormat:
        @"kernel void f(device int *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] = int(i) * %d; }", k];
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    id<MTLComputePipelineState> ps = lib ? [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"f"] error:&err] : nil;
    if (!ps) { printf("denied (shader compile: %s)\n", err.localizedDescription.UTF8String); return 1; }
    id<MTLBuffer> buf = [dev newBufferWithLength:4096 * sizeof(int) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:ps];
    [enc setBuffer:buf offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
    int *b = buf.contents;
    for (int i = 0; i < 4096; i++) if (b[i] != i * k) { puts("failed (wrong GPU result)"); return 2; }
    printf("allowed (%s)\n", dev.name.UTF8String);
    return 0;
}

int main(int argc, char **argv) { @autoreleasepool {
    const char *op = argc > 1 ? argv[1] : "", *arg = argc > 2 ? argv[2] : "";
    int port = argc > 3 ? atoi(argv[3]) : 0;
    if (!strcmp(op, "connect") || !strcmp(op, "udp")) {
        BOOL udp = !strcmp(op, "udp");
        int s = socket(AF_INET, udp ? SOCK_DGRAM : SOCK_STREAM, 0);
        struct sockaddr_in a = addr(arg, port);
        if (udp) return verdict(sendto(s, "x", 1, 0, (void *)&a, sizeof a) == 1);
        struct timeval t = {.tv_sec = 5};
        setsockopt(s, IPPROTO_TCP, 0x20 /* TCP_CONNECTIONTIMEOUT */, &t.tv_sec, sizeof(int));
        return verdict(connect(s, (void *)&a, sizeof a) == 0);
    }
    if (!strcmp(op, "bind")) {
        int s = socket(AF_INET, SOCK_STREAM, 0), on = 1;
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
        struct sockaddr_in a = addr(arg, port);
        return verdict(bind(s, (void *)&a, sizeof a) == 0 && listen(s, 1) == 0);
    }
    if (!strcmp(op, "resolve")) {
        struct addrinfo *r = NULL;
        int e = getaddrinfo(arg, "443", NULL, &r);
        if (e) { printf("denied (%s)\n", gai_strerror(e)); return 1; }
        puts("allowed"); return 0;
    }
    if (!strcmp(op, "read")) { char c; int f = open(arg, O_RDONLY); return verdict(f >= 0 && read(f, &c, 1) >= 0); }
    if (!strcmp(op, "list")) { DIR *d = opendir(arg); return verdict(d && readdir(d)); }
    if (!strcmp(op, "write")) { int f = open(arg, O_WRONLY | O_CREAT, 0600); return verdict(f >= 0 && write(f, "x", 1) == 1); }
    if (!strcmp(op, "exec")) {
        pid_t p = fork();
        if (p < 0) return verdict(0);
        if (p == 0) { execl(arg, arg, NULL); _exit(errno == EPERM ? 1 : 2); }
        int st; waitpid(p, &st, 0);
        return WEXITSTATUS(st) == 1 ? (puts("denied"), 1) : (puts("allowed"), 0);
    }
    if (!strcmp(op, "gpu")) return gpu();
    fprintf(stderr, "unknown operation: %s\n", op);
    return 2;
} }
