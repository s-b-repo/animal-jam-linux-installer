#define _GNU_SOURCE
#include <dlfcn.h>
#include <netdb.h>
#include <sys/socket.h>
#include <string.h>
#include <errno.h>
typedef int (*getaddrinfo_fn)(const char *, const char *, const struct addrinfo *, struct addrinfo **);
int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res) {
    static getaddrinfo_fn real_fn = NULL;
    if (!real_fn) real_fn = (getaddrinfo_fn)dlsym(RTLD_NEXT, "getaddrinfo");
    if (!real_fn) return EAI_SYSTEM;
    if (hints && hints->ai_family == AF_INET6) return real_fn(node, service, hints, res);
    if (!hints || hints->ai_family == AF_UNSPEC || hints->ai_family == AF_INET) {
        struct addrinfo h4; memset(&h4, 0, sizeof(h4));
        if (hints) h4 = *hints;
        h4.ai_family = AF_INET;
        int rc = real_fn(node, service, &h4, res);
        if (rc == 0) return rc;
    }
    return real_fn(node, service, hints, res);
}
