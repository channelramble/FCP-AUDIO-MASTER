// Until 3.5.2 the helper was called FCP Audio Master. A version from that time tries an update before it uses it: it starts the program of
// that name inside the app with --check, and wants to be told "FCP Audio Master" and the version. This is that program. It starts the real
// one beside it, FCPToolkit, with everything it was given, and has it answer to the former name.
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int count, char **given) {
    char here[PATH_MAX], own[PATH_MAX], next[PATH_MAX];
    uint32_t size = sizeof here;
    if (_NSGetExecutablePath(here, &size) != 0 || !realpath(here, own)) return 1;
    if (snprintf(next, sizeof next, "%s/FCPToolkit", dirname(own)) >= (int)sizeof next) return 1;
    char **arguments = calloc((size_t)count + 2, sizeof *arguments);
    if (!arguments) return 1;
    arguments[0] = next;
    for (int place = 1; place < count; place++) arguments[place] = given[place];
    arguments[count > 0 ? count : 1] = "--formerly";
    execv(next, arguments);
    return 1;
}
