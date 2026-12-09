#ifndef CORAL_CRASH_HANDLER_H
#define CORAL_CRASH_HANDLER_H

#include <stdbool.h>

/// Coral's own crash note (docs/15-crash-reports.md), for Coral Island and Coral Terminal with its pty host. Only
/// built for macOS. Installs handlers for the fatal signals that write a small
/// plain-text note to `path` and then let the crash continue, so macOS still writes its own report.
///
/// `header` is written as is at the top of the note (Coral's version and build, set while launching). Both strings
/// are copied. Returns false when a path or header is too long. Safe to call again: it replaces the path and header.
bool coral_crash_install(const char *path, const char *header);

/// Restores the handlers that were there before `coral_crash_install`.
void coral_crash_uninstall(void);

/// While a file exists at `path`, a crash writes no note. For a long-running process that can't follow its app's
/// "Never send" setting (Coral Terminal's pty host): the app creates the file when asking is off. Call before
/// `coral_crash_install`. Returns false when the path is too long.
bool coral_crash_set_off_path(const char *path);

/// Remembers an uncaught exception's name (only its name, never its reason) for the note.
void coral_crash_note_exception(const char *name);

#endif
