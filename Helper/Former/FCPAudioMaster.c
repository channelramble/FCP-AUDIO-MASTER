// Until 3.5.2 the helper was called FCP Audio Master. A version from that time tries an update before it uses it: it starts the program of
// that name inside the app with --check and nothing else, and wants to be told "FCP Audio Master" and the version. This is that program. It
// starts the real one beside it, FCPToolkit, and has it answer to the former name.
// Everything else goes through as it was given. An old helper that is still in memory after it has put this version in its place starts its
// Whisper server through the program of its own name, and what follows is meant for that server, which does not know any other word.
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int count, char **given) {
    char here[PATH_MAX], own[PATH_MAX], next[PATH_MAX];
    uint32_t size = sizeof here;
    if (_NSGetExecutablePath(here, &size) != 0 || !realpath(here, own)) return 1;
    if (snprintf(next, sizeof next, "%s/FCPToolkit", dirname(own)) >= (int)sizeof next) return 1;
    char *asked[] = {next, "--check", "--formerly", NULL};
    if (count < 1) return 1;
    given[0] = next;
    execv(next, count == 2 && !strcmp(given[1], "--check") ? asked : given);
    return 1;
}
