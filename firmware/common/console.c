#include "console.h"

#include <stdio.h>
#include <string.h>

#include "pico/stdlib.h"

#define LINE_MAX 80
#define ARGS_MAX 8

static char line[LINE_MAX];
static size_t len;
static char *args[ARGS_MAX];

void console_prompt(void) {
    printf("> ");
    fflush(stdout);
}

bool console_poll(int *argc, char ***argv) {
    int c;
    while ((c = getchar_timeout_us(0)) != PICO_ERROR_TIMEOUT) {
        if (c == '\r' || c == '\n') {
            if (c == '\r') printf("\r\n");
            else printf("\n");
            line[len] = 0;
            len = 0;
            int n = 0;
            for (char *tok = strtok(line, " \t"); tok && n < ARGS_MAX; tok = strtok(NULL, " \t")) {
                args[n++] = tok;
            }
            if (!n) {
                console_prompt();
                continue;
            }
            *argc = n;
            *argv = args;
            return true;
        }
        if (c == 0x08 || c == 0x7F) {
            if (len) {
                len--;
                printf("\b \b");
            }
        } else if (c >= 0x20 && c < 0x7F && len < LINE_MAX - 1) {
            line[len++] = (char)c;
            putchar(c);
        }
        fflush(stdout);
    }
    return false;
}
