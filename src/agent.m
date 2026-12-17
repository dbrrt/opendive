#import <Foundation/Foundation.h>

#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>

#include "appkit.h"
#include "prompt.h"

extern char **environ;

static const char *schema = od_agent_schema;
static const char *instruction = od_agent_instruction;

static bool executable(const char *path) {
    return path && path[0] && access(path, X_OK) == 0;
}

static bool findAgent(char *out, size_t cap) {
    const char *override = getenv("OPENDIVE_AGENT");
    if (executable(override)) {
        strncpy(out, override, cap - 1);
        out[cap - 1] = 0;
        return true;
    }
    const char *home = getenv("HOME");
    if (home) {
        snprintf(out, cap, "%s/.local/bin/claude", home);
        if (executable(out)) return true;
    }
    const char *fixed[] = {"/opt/homebrew/bin/claude", "/usr/local/bin/claude"};
    for (size_t i = 0; i < sizeof fixed / sizeof fixed[0]; i++) {
        if (executable(fixed[i])) {
            strncpy(out, fixed[i], cap - 1);
            out[cap - 1] = 0;
            return true;
        }
    }
    const char *path = getenv("PATH");
    if (!path) return false;
    char copy[4096];
    strncpy(copy, path, sizeof copy - 1);
    copy[sizeof copy - 1] = 0;
    for (char *dir = strtok(copy, ":"); dir; dir = strtok(NULL, ":")) {
        snprintf(out, cap, "%s/claude", dir);
        if (executable(out)) return true;
    }
    return false;
}

static void finish(int code, const char *bytes) {
    dispatch_async(dispatch_get_main_queue(), ^{
        opendive_agent_result(code, bytes ? bytes : "");
    });
}

void opendive_ask_claude(const char *user_text) {
    char bin[1024];
    if (!findAgent(bin, sizeof bin)) {
        finish(1, "");
        return;
    }
    char *request = strdup(user_text ? user_text : "");
    char *program = strdup(bin);
    if (!request || !program) {
        free(request);
        free(program);
        finish(2, "");
        return;
    }
    if (strlen(request) > 4000) request[4000] = 0;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int inpipe[2] = {-1, -1};
        int outpipe[2] = {-1, -1};
        if (pipe(inpipe) != 0 || pipe(outpipe) != 0) {
            free(request);
            free(program);
            finish(2, "");
            return;
        }
        posix_spawn_file_actions_t actions;
        posix_spawn_file_actions_init(&actions);
        posix_spawn_file_actions_adddup2(&actions, inpipe[0], STDIN_FILENO);
        posix_spawn_file_actions_adddup2(&actions, outpipe[1], STDOUT_FILENO);
        posix_spawn_file_actions_addclose(&actions, inpipe[0]);
        posix_spawn_file_actions_addclose(&actions, inpipe[1]);
        posix_spawn_file_actions_addclose(&actions, outpipe[0]);
        posix_spawn_file_actions_addclose(&actions, outpipe[1]);
        const char *home = getenv("HOME");
        if (home) posix_spawn_file_actions_addchdir(&actions, home);

        char *argv[] = {
            program, "-p", "--output-format", "json", "--json-schema", (char *)schema, "--tools", "", "--max-turns", "1", (char *)instruction, NULL,
        };
        pid_t pid = 0;
        int spawned = posix_spawn(&pid, program, &actions, NULL, argv, environ);
        free(program);
        posix_spawn_file_actions_destroy(&actions);
        close(inpipe[0]);
        close(outpipe[1]);
        if (spawned != 0) {
            close(inpipe[1]);
            close(outpipe[0]);
            free(request);
            finish(2, "");
            return;
        }
        const char *prefix = "Request:\n";
        write(inpipe[1], prefix, strlen(prefix));
        write(inpipe[1], request, strlen(request));
        close(inpipe[1]);
        free(request);

        __block int finished = 0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 90 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (!finished) kill(pid, SIGTERM);
        });

        size_t cap = 262144;
        char *buf = calloc(1, cap + 1);
        size_t used = 0;
        if (buf) {
            while (used < cap) {
                ssize_t n = read(outpipe[0], buf + used, cap - used);
                if (n <= 0) break;
                used += (size_t)n;
            }
            buf[used] = 0;
        }
        close(outpipe[0]);
        int status = 0;
        waitpid(pid, &status, 0);
        finished = 1;
        if (!buf || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
            free(buf);
            finish(2, "");
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            opendive_agent_result(0, buf);
            free(buf);
        });
    });
}
