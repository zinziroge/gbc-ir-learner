// Line-based command input over USB CDC (stdio), non-blocking.
#pragma once

#include <stdbool.h>
#include <stddef.h>

// Collects characters typed so far. Returns true when a full line is ready;
// then argc/argv hold the whitespace-separated words (valid until the next call).
bool console_poll(int *argc, char ***argv);

void console_prompt(void);
