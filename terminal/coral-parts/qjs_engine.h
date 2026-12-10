// One Part on QuickJS: its own runtime (heap, memory cap, time limit) and one context that has no way to turn text
// into code. docs/36 section 8; taken from terminal/spikes/parts-runner (P1.3). Public quickjs.h API only.
#ifndef QJS_ENGINE_H
#define QJS_ENGINE_H

#include <stddef.h>

typedef struct QPart QPart;

/// The source of a module by its full name, as a malloc'd string the engine frees, or NULL when the import isn't
/// allowed. Called for the entry and for every import, with relative names already joined to their importer's.
typedef char *(*QResolve)(void *opaque, const char *name);

/// The full name an import stands for, once its relative part is joined to its importer's (`bread/lib/rows.js`):
/// the file that is there under that name, or under the same name in TypeScript (`bread/lib/rows.ts`), as a malloc'd
/// string; NULL keeps the name as it is. Every module is known by its file's own name, so one file is one module
/// however it is imported, and a stack frame names the file its author wrote (plan P3.9).
typedef char *(*QCanonical)(void *opaque, const char *name);

enum {
    QPART_OK = 0,
    QPART_EXCEPTION = 1,
    QPART_TIMEOUT = 2,
    QPART_MEMORY = 3,
    /// The result as JSON is longer than the caller allows.
    QPART_TOO_LARGE = 4,
    /// The module has no such export (or it is not a function, for a call).
    QPART_MISSING = 5,
    /// The arguments are not JSON: the caller's mistake, not the Part's.
    QPART_BAD_INPUT = 6,
    /// Reading its TypeScript and JSX took longer than the transform's own clock: Coral's work, not the Part's code.
    QPART_TRANSFORM_TIMEOUT = 7,
};

QPart *qpart_new(size_t memory_limit, QResolve resolve, QCanonical canonical, void *opaque);

/// Sucrase's source (vendor/SUCRASE.md), given once when the service starts; copied. A module whose name ends in
/// `.ts`, `.tsx` or `.jsx` is turned into JavaScript by it before it is compiled: types taken out, JSX made into
/// calls to `coral/jsx-runtime`, every line where it was. It runs in a runtime of its own, made for one load and
/// thrown away after, with the Part's memory cap and the Part's clock: Sucrase is Coral's code, its input is the
/// Part's, and nothing it leaves behind reaches the Part or another Part. 0 when it was taken.
int qpart_set_transformer(const char *source, size_t length);

/// Compiles Sucrase to bytecode, once per process; the service calls it before the clocks of the first load that
/// has TypeScript start (the Part's and the watchdog's), so the time it takes is never a Part's. A runner that
/// only ever loads JavaScript never compiles it. 0, or -1 when it has no transformer.
int qpart_prepare_transformer(void);
void qpart_free(QPart *part);

/// Loads the entry module and everything it imports, compiling and running their top-level code within `budget_ms`.
/// A QPART_ status; the text is in `qpart_error`.
/// A `.ts`, `.tsx` or `.jsx` module the entry reaches is turned into JavaScript first (`qpart_set_transformer`),
/// within `transform_ms` of its own, before `budget_ms` starts: no code of the Part's runs while it is read.
/// `has_typed` says the Part has such files at all, so a Part in JavaScript alone is compiled once, as before.
/// A plain JavaScript module's own compile time while the read-ahead looks for imports is the Part's: it comes off
/// `budget_ms`. A read-ahead past `transform_ms` is QPART_TRANSFORM_TIMEOUT.
int qpart_load(QPart *part, const char *entry, int has_typed, double transform_ms, double budget_ms);

/// The read-ahead alone, run ahead of a load on a queue of its own (`RunnerRequest.transform`): what it turns into
/// JavaScript goes into the process's cache (`qpart_load` then finds every file there), nothing is loaded and none of
/// the Part's code runs. QPART_OK (a file's own error is the load's to tell) or QPART_TRANSFORM_TIMEOUT.
int qpart_read_ahead(QPart *part, const char *entry, double transform_ms);

/// Debug builds' tests only: each transform that isn't cached also waits this long, on the transform's clock, as a
/// slow Mac would. 0 turns it off.
void qpart_set_transform_delay(double ms);

/// Debug builds' tests only: the next `count` threads Sucrase and the compiler run on aren't made, as on a service
/// out of threads. 0 turns it off.
void qpart_set_thread_failures(int count);

/// Calls an exported function. `json_arguments` is a JSON array, one element per argument. `*out` gets the result
/// as JSON (malloc'd, the caller frees), or NULL when the function returned undefined; a result longer than
/// `max_out` bytes is QPART_TOO_LARGE. Promise jobs the call queued run inside the same budget.
int qpart_call(QPart *part, const char *function, const char *json_arguments, double budget_ms, size_t max_out,
               char **out);

/// What coral/host and the global localStorage may do (docs/39 section 1.1). Outside an event every act throws: in
/// view() with "view only draws".
enum {
    QPART_ACTS_NONE = 0,
    QPART_ACTS_VIEW = 1,
    QPART_ACTS_EVENT = 2,
};

/// Says what the next `qpart_call` is: what its acts may do, and which of its arguments (from 0) is its data, the
/// object localStorage reads `stored` from and shared() reads `shared` from; -1 for none. Used by that call only.
void qpart_prepare_call(QPart *part, int acts, int data_arg);

/// The acts the last call queued, as a JSON array of `{ "kind", "args" }` in order (malloc'd, the caller frees), or
/// NULL when none. A call that failed queued nothing worth taking: the caller drops them.
char *qpart_take_effects(QPart *part);

/// An export's value as JSON (malloc'd), for exports that are plain data (`data`, `state`).
int qpart_get(QPart *part, const char *name, size_t max_out, char **out);

/// 1 when the module exports a function by this name.
int qpart_has_function(QPart *part, const char *name);

const char *qpart_error(QPart *part);
/// The last error's own `stack`, a line per frame ("    at view (bread/view.js:12:5)"); empty when it had none.
const char *qpart_error_stack(QPart *part);

/// What the Part wrote with console.log since the last call, one line per call (malloc'd, the caller frees), or
/// NULL when nothing. At most 64 KB is kept between calls; the rest is dropped.
char *qpart_take_log(QPart *part);

/// Bytes the runtime holds now (its own count of what it allocated).
size_t qpart_memory(QPart *part);

/// What its JavaScript may spend of the calling thread's stack, for Coral's own reader (`HerdrReader`), which runs on a
/// thread made larger. Never raised for a mod.
void qpart_set_stack(QPart *part, size_t bytes);
void qpart_gc(QPart *part);

#endif
