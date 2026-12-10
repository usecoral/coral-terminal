#include "qjs_engine.h"
#include "quickjs.h"

#include <mach/mach_time.h>
#include <pthread.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Dispatch threads have 512 KB stacks; stay well inside.
#define QPART_STACK (256 * 1024)
/// What Sucrase may spend on one file, on a thread of its own made larger (`on_own_stack`): it spends about 15 KB a
/// level a file nests, so JSX 80 levels deep needs 384 KB and 200 nested parentheses 3 MB. Its heap is the Part's
/// own cap and its time the transform's clock, so its depth costs nothing else.
#define QPART_BIG_STACK ((size_t)4 * 1024 * 1024)
/// What the compiler may spend, on that thread too (code review of 95210417): far less, since the compiler never
/// looks at the clock and its time grows faster than the file on some shapes (1.8 s for two 36 KB files at 4 MB).
/// Sucrase's JSX 80 levels deep needs about 300 KB of it, 150 levels 512 KB.
#define QPART_COMPILE_STACK ((size_t)512 * 1024)
/// The threads they run on: what each may spend, and 1 MB more for the engine's frames that don't look.
#define QPART_TX_THREAD (QPART_BIG_STACK + (size_t)1024 * 1024)
#define QPART_COMPILE_THREAD (QPART_COMPILE_STACK + (size_t)1024 * 1024)
#define QPART_LOG_MAX (64 * 1024)
/// What one compile may hold (its runtime, the modules it reaches and the bytecode it writes): `compile_heap`. A
/// Part's 512 KB of source compiles in a few MB; a source built to make it grow (thousands of nested functions,
/// each a few hundred bytes of bytecode) is stopped here.
#define QPART_COMPILER_MEMORY ((size_t)64 * 1024 * 1024)
/// At most this many TypeScript modules found in one round of a load's read-ahead (a Part has 64 files at most).
#define QPART_PENDING 128
/// What one call may queue through coral/host (docs/39 section 1.1): this many acts, this many bytes of them as JSON.
#define QPART_EFFECTS_MAX 64
#define QPART_EFFECTS_BYTES (2 * 1024 * 1024)
/// The module `coral/host` takes its natives from.
#define QPART_HOST_NATIVE "coral/host-native"
/// How long the promise jobs a failed call left behind may run, with no acts, before the next call.
#define QPART_DRAIN_MS 10

struct QPart {
    JSRuntime *rt;
    JSContext *ctx;
    JSValue ns;
    QResolve resolve;
    QCanonical canonical;
    void *opaque;
    size_t memory_limit;
    /// Set once the entry has loaded: from then on nothing more is compiled or imported.
    int sealed;
    double deadline;
    int interrupted;
    char err[512];
    /// The failing error's own `stack` ("    at view (bread/view.js:12:5)"), empty when it had none.
    char stack[1024];
    /// The stack of a module that didn't compile, kept while its error is thrown again in the Part's own context.
    char compile_stack[1024];
    char *log;
    size_t log_len;
    /// Sucrase, loaded for this load's TypeScript and JSX modules; freed when the load ends.
    JSRuntime *tx_rt;
    JSContext *tx_ctx;
    JSValue tx_fn;
    /// What this load turned into JavaScript, by module name: the compiler reaches a module once for each module
    /// that imports it, and Sucrase runs once.
    struct QTransformed *transformed;
    /// Why a transform failed, kept while the compiler throws its own error over it.
    int tx_failed;
    char tx_err[512];
    char tx_stack[1024];
    /// While the load's read-ahead looks for the TypeScript modules the entry reaches: an import of one not read
    /// yet is noted in `pending` and stands in as an empty module, instead of failing.
    int discovering;
    char *pending[QPART_PENDING];
    int pending_count;
    /// The last failure was a limit of the engine's (the transformer's or the compiler's stack, a compile larger than
    /// the Part's memory cap), not the code's mistake.
    int limited;
    /// Plain malloc'd strings held across one allocation of the compiler's own heap (`compiler_load`,
    /// `part_normalize`): a compile stopped there at its memory limit (`compile_heap`) frees them.
    char *loose[2];
    /// While the read-ahead looks for imports: the time plain JavaScript modules' own compiles took (the Part's, taken
    /// off its clock after), and the time the modules compiled inside the one compiling now took (`timed_compile`).
    double js_ms;
    double nested_ms;
    /// What coral/host and localStorage may do in the call that runs (QPART_ACTS_*): outside onEvent they throw.
    int acts;
    /// What the next qpart_call is: set by qpart_prepare_call, used once.
    int next_acts;
    int next_data_arg;
    /// The acts this call queued: `{"kind":…,"args":…}` joined by commas, without the brackets.
    char *effects;
    size_t effects_len;
    int effects_count;
    /// The call's own data (view's props, onEvent's fourth argument): what localStorage and shared() read.
    JSValue data;
    /// What localStorage set or removed in this call, read before `data.stored` (a removed key holds null).
    JSValue overlay;
};

_Static_assert(sizeof(((struct QPart *)0)->err) == sizeof(((struct QPart *)0)->tx_err), "err and tx_err are copied whole");
_Static_assert(sizeof(((struct QPart *)0)->stack) == sizeof(((struct QPart *)0)->tx_stack), "stack and tx_stack are copied whole");
_Static_assert(sizeof(((struct QPart *)0)->stack) == sizeof(((struct QPart *)0)->compile_stack), "stacks are copied whole");

struct QTransformed {
    char *name;
    char *js;
    struct QTransformed *next;
};

static char *module_source(QPart *p, const char *name);
static const char *tx_options(const char *name);
static int is_transformed(QPart *p, const char *name);
static void add_pending(QPart *p, const char *name);
static char *part_normalize(JSContext *ctx, const char *base, const char *name, void *opaque);
static int past_deadline(QPart *p);

static double now_ms(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

static void set_error(QPart *p, const char *message) {
    snprintf(p->err, sizeof p->err, "%s", message);
    p->stack[0] = 0;
}

/// A thrown value as the error: its text, and its `stack` when it is an error object. Returns 1 when it couldn't
/// even be turned into text, which is what running out of memory looks like.
static int set_error_value(QPart *p, JSContext *ctx, JSValueConst e, const char *fallback) {
    const char *s = JS_ToCString(ctx, e);
    set_error(p, s ? s : fallback);
    int silent = s == NULL;
    if (s) JS_FreeCString(ctx, s);
    if (!silent && JS_IsObject(e)) {
        JSValue stack = JS_GetPropertyStr(ctx, e, "stack");
        if (JS_IsString(stack)) {
            const char *where = JS_ToCString(ctx, stack);
            if (where) {
                snprintf(p->stack, sizeof p->stack, "%s", where);
                JS_FreeCString(ctx, where);
            }
        } else if (JS_IsException(stack)) {
            // A getter that threw: the error's own text stands.
            JS_FreeValue(ctx, JS_GetException(ctx));
        }
        JS_FreeValue(ctx, stack);
    }
    // The error of a module that didn't compile was made again here, where it has no place of its own.
    if (p->compile_stack[0]) memcpy(p->stack, p->compile_stack, sizeof p->stack);
    p->compile_stack[0] = 0;
    return silent;
}

/// Moves the context's pending exception into `err`. Returns 1 when it couldn't even be turned into text, which is
/// what running out of memory looks like.
static int take_error(QPart *p, JSContext *ctx) {
    JSValue e = JS_GetException(ctx);
    int silent = set_error_value(p, ctx, e, "(no message: out of memory)");
    JS_FreeValue(ctx, e);
    return silent;
}

/// The status of a failure whose text `take_error` just stored.
static int failure_status(QPart *p, int silent) {
    if (p->interrupted) return QPART_TIMEOUT;
    if (p->limited) return QPART_TOO_LARGE;
    // A failed allocation deep inside the engine can surface as a bare `null` exception.
    if (silent || strstr(p->err, "out of memory") || !strcmp(p->err, "null")) return QPART_MEMORY;
    return QPART_EXCEPTION;
}

static int on_interrupt(JSContext *ctx, void *opaque) {
    (void)ctx;
    QPart *p = opaque;
    if (p->deadline > 0 && now_ms() > p->deadline) {
        p->interrupted = 1;
        return 1;
    }
    return 0;
}

static void start_clock(QPart *p, double budget_ms) {
    p->interrupted = 0;
    p->limited = 0;
    p->deadline = budget_ms > 0 ? now_ms() + budget_ms : 0;
}

// console.log: the only thing a Part can reach outside its own heap, and it only appends text to a buffer.

static JSValue console_log(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    for (int i = 0; i < argc && p->log_len < QPART_LOG_MAX; i++) {
        size_t len = 0;
        const char *s = JS_ToCStringLen(ctx, &len, argv[i]);
        if (!s) return JS_EXCEPTION;
        size_t room = QPART_LOG_MAX - p->log_len;
        if (len > room) len = room;
        char *grown = realloc(p->log, p->log_len + len + 2);
        if (grown) {
            p->log = grown;
            memcpy(p->log + p->log_len, s, len);
            p->log_len += len;
            p->log[p->log_len++] = i + 1 < argc ? ' ' : '\n';
            p->log[p->log_len] = 0;
        }
        JS_FreeCString(ctx, s);
    }
    return JS_UNDEFINED;
}

// coral/host (docs/39 section 1.1): the acts a Part asks for are queued here and handed back with the event's reply;
// the app decides on each. Nothing here reaches outside the heap. Outside onEvent every act throws, so view() only
// draws and a module's top level only defines.

static JSValue refuse_act(JSContext *ctx, QPart *p) {
    if (p->acts == QPART_ACTS_VIEW) {
        return JS_ThrowTypeError(ctx, "view only draws: coral/host and localStorage change things only inside onEvent");
    }
    return JS_ThrowTypeError(ctx, "coral/host and localStorage change things only inside onEvent");
}

/// A kind is Coral's own word (`run`, `store.set`): 1 to 32 of a to z and dots.
static int is_kind(const char *s, size_t len) {
    if (len < 1 || len > 32) return 0;
    for (size_t i = 0; i < len; i++) {
        if (!((s[i] >= 'a' && s[i] <= 'z') || s[i] == '.')) return 0;
    }
    return 1;
}

/// Queues one act. `args` must be an object; what it holds is the Part's, read as JSON (a toJSON of its own runs on
/// the call's clock).
static JSValue push_effect(JSContext *ctx, QPart *p, const char *kind, size_t kind_len, JSValueConst args) {
    if (p->acts != QPART_ACTS_EVENT) return refuse_act(ctx, p);
    if (!is_kind(kind, kind_len)) return JS_ThrowTypeError(ctx, "not an act Coral has");
    if (p->effects_count >= QPART_EFFECTS_MAX) {
        return JS_ThrowRangeError(ctx, "one event does at most %d things through coral/host", QPART_EFFECTS_MAX);
    }
    JSValue text = JS_JSONStringify(ctx, args, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(text)) return JS_EXCEPTION;
    size_t len = 0;
    const char *s = JS_IsUndefined(text) ? NULL : JS_ToCStringLen(ctx, &len, text);
    JS_FreeValue(ctx, text);
    if (!s || len == 0 || s[0] != '{') {
        if (s) JS_FreeCString(ctx, s);
        return JS_ThrowTypeError(ctx, "an act takes an object of plain values");
    }
    // A toJSON of the Part's own may have queued acts of its own meanwhile: the count is checked again.
    if (p->effects_count >= QPART_EFFECTS_MAX) {
        JS_FreeCString(ctx, s);
        return JS_ThrowRangeError(ctx, "one event does at most %d things through coral/host", QPART_EFFECTS_MAX);
    }
    static const char head[] = "{\"kind\":\"", mid[] = "\",\"args\":";
    size_t need = (p->effects_count ? 1 : 0) + sizeof head - 1 + kind_len + sizeof mid - 1 + len + 1;
    if (p->effects_len + need > QPART_EFFECTS_BYTES) {
        JS_FreeCString(ctx, s);
        return JS_ThrowRangeError(ctx, "one event's acts are %d KB at most", QPART_EFFECTS_BYTES / 1024);
    }
    char *grown = realloc(p->effects, p->effects_len + need + 1);
    if (!grown) {
        JS_FreeCString(ctx, s);
        return JS_ThrowOutOfMemory(ctx);
    }
    p->effects = grown;
    char *at = grown + p->effects_len;
    if (p->effects_count) *at++ = ',';
    memcpy(at, head, sizeof head - 1); at += sizeof head - 1;
    memcpy(at, kind, kind_len); at += kind_len;
    memcpy(at, mid, sizeof mid - 1); at += sizeof mid - 1;
    memcpy(at, s, len); at += len;
    *at++ = '}';
    *at = 0;
    p->effects_len = (size_t)(at - grown);
    p->effects_count++;
    JS_FreeCString(ctx, s);
    return JS_UNDEFINED;
}

/// `effect(kind, args)` of `coral/host-native`: what `coral/host` calls.
static JSValue host_effect(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    if (argc < 2 || !JS_IsString(argv[0]) || !JS_IsObject(argv[1])) return JS_ThrowTypeError(ctx, "an act is a kind and an object");
    size_t len = 0;
    const char *kind = JS_ToCStringLen(ctx, &len, argv[0]);
    if (!kind) return JS_EXCEPTION;
    JSValue done = push_effect(ctx, p, kind, len, argv[1]);
    JS_FreeCString(ctx, kind);
    return done;
}

/// `section` of the call's data (`stored`, `shared`, `channels`) when it is an object, else undefined.
static JSValue data_section(JSContext *ctx, QPart *p, const char *section) {
    if (!JS_IsObject(p->data)) return JS_UNDEFINED;
    JSValue v = JS_GetPropertyStr(ctx, p->data, section);
    if (JS_IsException(v)) return v;
    if (!JS_IsObject(v)) {
        JS_FreeValue(ctx, v);
        return JS_UNDEFINED;
    }
    return v;
}

/// `read(section, key)` of `coral/host-native`: what `shared(key)` reads, from the call's data. Undefined when none.
static JSValue host_read(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    if (argc < 2) return JS_UNDEFINED;
    const char *section = JS_ToCString(ctx, argv[0]);
    if (!section) return JS_EXCEPTION;
    int known = !strcmp(section, "shared") || !strcmp(section, "channels");
    JSValue object = known ? data_section(ctx, p, section) : JS_UNDEFINED;
    JS_FreeCString(ctx, section);
    if (JS_IsException(object) || JS_IsUndefined(object)) return object;
    JSAtom atom = JS_ValueToAtom(ctx, argv[1]);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, object);
        return JS_EXCEPTION;
    }
    JSValue v = JS_GetProperty(ctx, object, atom);
    JS_FreeAtom(ctx, atom);
    JS_FreeValue(ctx, object);
    return v;
}

/// `coral/host-native`: the two natives `coral/host` is made of, as a module of Coral's own. Nothing of it sits on the
/// global object; a Part that imports it by name gets no more than `coral/host` gives.
static int host_native_init(JSContext *ctx, JSModuleDef *m) {
    if (JS_SetModuleExport(ctx, m, "effect", JS_NewCFunction(ctx, host_effect, "effect", 2)) < 0) return -1;
    return JS_SetModuleExport(ctx, m, "read", JS_NewCFunction(ctx, host_read, "read", 2));
}

static JSModuleDef *host_native_module(JSContext *ctx, const char *name) {
    JSModuleDef *m = JS_NewCModule(ctx, name, host_native_init);
    if (!m || JS_AddModuleExport(ctx, m, "effect") < 0 || JS_AddModuleExport(ctx, m, "read") < 0) return NULL;
    return m;
}

/// The key a localStorage call names, as a string atom.
static JSAtom storage_key(JSContext *ctx, int argc, JSValueConst *argv) {
    JSValue key = JS_ToString(ctx, argc > 0 ? argv[0] : JS_UNDEFINED);
    if (JS_IsException(key)) return JS_ATOM_NULL;
    JSAtom atom = JS_ValueToAtom(ctx, key);
    JS_FreeValue(ctx, key);
    return atom;
}

/// What this call wrote for `atom`: 1 with `*out` set (a string, or null when removed), 0 when it wrote nothing.
static int overlay_value(JSContext *ctx, QPart *p, JSAtom atom, JSValue *out) {
    if (!JS_IsObject(p->overlay)) return 0;
    int has = JS_GetOwnProperty(ctx, NULL, p->overlay, atom);
    if (has <= 0) return has;
    *out = JS_GetProperty(ctx, p->overlay, atom);
    return 1;
}

static JSValue storage_get(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    JSAtom atom = storage_key(ctx, argc, argv);
    if (atom == JS_ATOM_NULL) return JS_EXCEPTION;
    JSValue v = JS_UNDEFINED;
    int written = overlay_value(ctx, p, atom, &v);
    if (written < 0) {
        JS_FreeAtom(ctx, atom);
        return JS_EXCEPTION;
    }
    if (!written) {
        JSValue stored = data_section(ctx, p, "stored");
        if (JS_IsException(stored)) {
            JS_FreeAtom(ctx, atom);
            return stored;
        }
        if (!JS_IsUndefined(stored)) {
            v = JS_GetProperty(ctx, stored, atom);
            JS_FreeValue(ctx, stored);
        }
    }
    JS_FreeAtom(ctx, atom);
    if (JS_IsException(v)) return v;
    if (JS_IsString(v)) return v;
    JS_FreeValue(ctx, v);
    return JS_NULL;
}

/// Sets (`value` a string) or removes (null) a key in this call's overlay and queues the act that keeps it.
static JSValue storage_write(JSContext *ctx, QPart *p, JSAtom atom, JSValue value) {
    if (p->acts != QPART_ACTS_EVENT) {
        JS_FreeValue(ctx, value);
        return refuse_act(ctx, p);
    }
    JSValue args = JS_NewObject(ctx);
    if (JS_IsException(args)) {
        JS_FreeValue(ctx, value);
        return args;
    }
    int removing = JS_IsNull(value);
    if (JS_SetPropertyStr(ctx, args, "key", JS_AtomToString(ctx, atom)) < 0
        || (!removing && JS_SetPropertyStr(ctx, args, "value", JS_DupValue(ctx, value)) < 0)) {
        JS_FreeValue(ctx, args);
        JS_FreeValue(ctx, value);
        return JS_EXCEPTION;
    }
    JSValue done = removing ? push_effect(ctx, p, "store.remove", 12, args) : push_effect(ctx, p, "store.set", 9, args);
    JS_FreeValue(ctx, args);
    if (JS_IsException(done)) {
        JS_FreeValue(ctx, value);
        return done;
    }
    if (!JS_IsObject(p->overlay)) {
        p->overlay = JS_NewObjectProto(ctx, JS_NULL);
        if (JS_IsException(p->overlay)) {
            p->overlay = JS_UNDEFINED;
            JS_FreeValue(ctx, value);
            return JS_EXCEPTION;
        }
    }
    if (JS_SetProperty(ctx, p->overlay, atom, value) < 0) return JS_EXCEPTION;
    return JS_UNDEFINED;
}

static JSValue storage_set(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    if (p->acts != QPART_ACTS_EVENT) return refuse_act(ctx, p);
    JSAtom atom = storage_key(ctx, argc, argv);
    if (atom == JS_ATOM_NULL) return JS_EXCEPTION;
    JSValue value = JS_ToString(ctx, argc > 1 ? argv[1] : JS_UNDEFINED);
    JSValue done = JS_IsException(value) ? value : storage_write(ctx, p, atom, value);
    JS_FreeAtom(ctx, atom);
    return done;
}

static JSValue storage_remove(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    QPart *p = JS_GetContextOpaque(ctx);
    if (p->acts != QPART_ACTS_EVENT) return refuse_act(ctx, p);
    JSAtom atom = storage_key(ctx, argc, argv);
    if (atom == JS_ATOM_NULL) return JS_EXCEPTION;
    JSValue done = storage_write(ctx, p, atom, JS_NULL);
    JS_FreeAtom(ctx, atom);
    return done;
}

/// Every key held: the stored ones this call didn't remove, then the ones it set.
static JSValue storage_keys(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    (void)this_val;
    (void)argc;
    (void)argv;
    QPart *p = JS_GetContextOpaque(ctx);
    JSValue out = JS_NewArray(ctx);
    if (JS_IsException(out)) return out;
    uint32_t n = 0;
    JSValue sources[2] = {data_section(ctx, p, "stored"), JS_IsObject(p->overlay) ? JS_DupValue(ctx, p->overlay) : JS_UNDEFINED};
    int failed = JS_IsException(sources[0]);
    for (int s = 0; s < 2 && !failed; s++) {
        if (!JS_IsObject(sources[s])) continue;
        JSPropertyEnum *tab = NULL;
        uint32_t len = 0;
        if (JS_GetOwnPropertyNames(ctx, &tab, &len, sources[s], JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0) {
            failed = 1;
            break;
        }
        for (uint32_t i = 0; i < len && !failed; i++) {
            JSValue v = JS_UNDEFINED;
            int written = s == 0 ? overlay_value(ctx, p, tab[i].atom, &v) : 0;
            if (written < 0) {
                failed = 1;
                break;
            }
            // A stored key this call wrote is listed once, from the overlay, if it is still there.
            if (written) {
                JS_FreeValue(ctx, v);
                continue;
            }
            v = JS_GetProperty(ctx, sources[s], tab[i].atom);
            if (JS_IsException(v)) {
                failed = 1;
                break;
            }
            if (JS_IsString(v) && JS_SetPropertyUint32(ctx, out, n++, JS_AtomToString(ctx, tab[i].atom)) < 0) failed = 1;
            JS_FreeValue(ctx, v);
        }
        JS_FreePropertyEnum(ctx, tab, len);
    }
    JS_FreeValue(ctx, sources[0]);
    JS_FreeValue(ctx, sources[1]);
    if (failed) {
        JS_FreeValue(ctx, out);
        return JS_EXCEPTION;
    }
    return out;
}

#if DEBUG
static int thread_failures;

void qpart_set_thread_failures(int count) { __atomic_store_n(&thread_failures, count > 0 ? count : 0, __ATOMIC_SEQ_CST); }

/// Debug builds' tests: the next `thread_failures` threads aren't made, as on a service out of threads.
static int fail_thread(void) {
    int left = __atomic_load_n(&thread_failures, __ATOMIC_SEQ_CST);
    while (left > 0) {
        if (__atomic_compare_exchange_n(&thread_failures, &left, left - 1, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) return 1;
    }
    return 0;
}
#else
void qpart_set_thread_failures(int count) { (void)count; }

static int fail_thread(void) { return 0; }
#endif

/// Runs `fn(arg)` on a thread of its own with `size` bytes of stack, and waits for it: a runtime made and used only
/// there may spend that, less 1 MB. 0 when no such thread could be made, and `fn` didn't run: the caller says so,
/// and nothing of it is kept (`no_thread`), rather than running it on a smaller stack, where a file people write
/// would be refused as nested too deeply.
static int on_own_stack(void *(*fn)(void *), void *arg, size_t size) {
    if (fail_thread()) return 0;
    pthread_attr_t attr;
    pthread_t thread;
    if (pthread_attr_init(&attr) != 0) return 0;
    int made = pthread_attr_setstacksize(&attr, size) == 0 && pthread_create(&thread, &attr, fn, arg) == 0;
    pthread_attr_destroy(&attr);
    if (made) pthread_join(thread, NULL);
    return made;
}

/// What `on_own_stack` failing says: the service is short of threads or memory, which says nothing about the file,
/// so the transform cache doesn't keep it (`transform`) and the next load reads the file again.
#define QPART_NO_THREAD "the runner couldn't start a thread to read it; the next load tries again"

static void no_thread(QPart *p) {
    set_error(p, QPART_NO_THREAD);
    p->stack[0] = 0;
}

/// The engine's own words for running out of stack, at the start of an error's text: never words of the code's
/// (an import's name is quoted later in its error, `import not allowed: '…'`).
#define QPART_COMPILE_TOO_LARGE "it is too large to compile: the compiler reached its memory limit"

static int is_stack_overflow(const char *err) {
    return !strncmp(err, "RangeError: Maximum call stack size exceeded", 44) || !strncmp(err, "SyntaxError: stack overflow", 27);
}

// The compiler's heap (code review of 95210417). quickjs-ng's compiler isn't safe when an allocation fails: it goes
// on parsing and later writes and reads past buffers that didn't grow (vendor/QUICKJS.md; a cap sweep and failing
// each allocation in turn found eight places). So no allocation of the compiler's ever fails. Every block it takes is
// on one list, and a compile that would pass QPART_COMPILER_MEMORY is stopped where it stands: `longjmp` back to
// `compile_bytecode_here`, which frees the whole list without touching the runtime again. Nothing else holds that
// runtime, it is used on one thread only, and quickjs-ng keeps no global state for it.

struct CompileBlock {
    struct CompileBlock *prev, *next;
    size_t size;
    size_t pad; // 32 bytes: the block after it stays 16-byte aligned
};

struct CompileHeap {
    struct CompileBlock head;
    size_t used;
    jmp_buf stop;
};

_Static_assert(sizeof(struct CompileBlock) % 16 == 0, "blocks stay 16-byte aligned");

static void *heap_take(struct CompileHeap *h, struct CompileBlock *b, size_t size) {
    b->size = size;
    b->next = h->head.next;
    b->prev = &h->head;
    h->head.next->prev = b;
    h->head.next = b;
    h->used += size;
    return b + 1;
}

static void heap_unlink(struct CompileHeap *h, struct CompileBlock *b) {
    b->prev->next = b->next;
    b->next->prev = b->prev;
    h->used -= b->size;
}

/// Room for `size` more bytes, or the compile stops here.
static void heap_room(struct CompileHeap *h, size_t size) {
    if (size > QPART_COMPILER_MEMORY || h->used > QPART_COMPILER_MEMORY - size) longjmp(h->stop, 1);
}

static void *heap_malloc(void *opaque, size_t size) {
    struct CompileHeap *h = opaque;
    heap_room(h, size);
    struct CompileBlock *b = malloc(sizeof *b + size);
    if (!b) longjmp(h->stop, 1);
    return heap_take(h, b, size);
}

static void *heap_calloc(void *opaque, size_t count, size_t size) {
    struct CompileHeap *h = opaque;
    if (size && count > QPART_COMPILER_MEMORY / size) longjmp(h->stop, 1);
    heap_room(h, count * size);
    struct CompileBlock *b = calloc(1, sizeof *b + count * size);
    if (!b) longjmp(h->stop, 1);
    return heap_take(h, b, count * size);
}

static void heap_free(void *opaque, void *ptr) {
    if (!ptr) return;
    struct CompileBlock *b = (struct CompileBlock *)ptr - 1;
    heap_unlink(opaque, b);
    free(b);
}

static void *heap_realloc(void *opaque, void *ptr, size_t size) {
    struct CompileHeap *h = opaque;
    if (!ptr) return heap_malloc(opaque, size);
    struct CompileBlock *b = (struct CompileBlock *)ptr - 1;
    if (size > b->size) heap_room(h, size - b->size);
    heap_unlink(h, b);
    struct CompileBlock *grown = realloc(b, sizeof *b + size);
    if (!grown) {
        // The old block is still whole: back on the list, so the stop frees it.
        heap_take(h, b, b->size);
        longjmp(h->stop, 1);
    }
    return heap_take(h, grown, size);
}

static size_t heap_usable_size(const void *ptr) {
    return ptr ? ((const struct CompileBlock *)ptr - 1)->size : 0;
}

static const JSMallocFunctions compile_heap_functions = {heap_calloc, heap_malloc, heap_free, heap_realloc,
                                                         heap_usable_size};

/// Everything still on the list, after a stop.
static void heap_free_all(struct CompileHeap *h) {
    struct CompileBlock *b = h->head.next;
    while (b != &h->head) {
        struct CompileBlock *next = b->next;
        free(b);
        b = next;
    }
    h->head.next = h->head.prev = &h->head;
    h->used = 0;
}

// The compiler: a full runtime that only ever compiles. It never runs a Part's code.

/// Compiles one module. While the read-ahead looks for imports (`discovering`), a plain JavaScript module's own
/// compile is the Part's work, not Coral's: its time (less the modules compiled inside it) goes into `js_ms`, which
/// comes off the Part's clock (code review, G2 fixes). A TypeScript module's compile there is the transform's.
static JSValue timed_compile(QPart *p, JSContext *ctx, const char *src, const char *name) {
    double start = now_ms(), outer = p->nested_ms;
    p->nested_ms = 0;
    JSValue v = JS_Eval(ctx, src, strlen(src), name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    double took = now_ms() - start;
    if (p->discovering && !tx_options(name)) p->js_ms += took - p->nested_ms;
    p->nested_ms = outer + took;
    return v;
}

static int stub_init(JSContext *ctx, JSModuleDef *m) {
    (void)ctx;
    (void)m;
    return 0;
}

static JSModuleDef *compiler_load(JSContext *ctx, const char *name, void *opaque) {
    QPart *p = opaque;
    // Coral's native module has no source: an empty one stands in while the importer compiles.
    if (!strcmp(name, QPART_HOST_NATIVE)) return JS_NewCModule(ctx, name, stub_init);
    if (p->discovering && tx_options(name) && !is_transformed(p, name)) {
        // Read ahead next round, at the top of the stack; for now an empty module, so the rest is still found.
        add_pending(p, name);
        return JS_NewCModule(ctx, name, stub_init);
    }
    // The compiler never looks at the clock (vendor/QUICKJS.md): it is looked at here, between one module and the next.
    if (past_deadline(p)) {
        JS_ThrowInternalError(ctx, "interrupted");
        return NULL;
    }
    char *src = module_source(p, name);
    if (!src) {
        if (tx_options(name)) JS_ThrowReferenceError(ctx, "'%s' was not read ahead", name);
        else JS_ThrowReferenceError(ctx, "import not allowed: '%s'", name);
        return NULL;
    }
    // On the compiler's own heap, so a stop at its memory limit frees it with the rest (`compile_bytecode_here`).
    size_t len = strlen(src);
    p->loose[0] = src;
    char *copy = js_malloc(ctx, len + 1);
    p->loose[0] = NULL;
    if (copy) memcpy(copy, src, len + 1);
    free(src);
    if (!copy) return NULL;
    JSValue v = timed_compile(p, ctx, copy, name);
    js_free(ctx, copy);
    if (JS_IsException(v)) return NULL;
    JSModuleDef *m = JS_VALUE_GET_PTR(v);
    JS_FreeValue(ctx, v);
    return m;
}

/// The compiler's error, taken from its context: running out of stack is said as the limit it is (the load's answer
/// is then `tooLarge`), not as the code's mistake. The read-ahead's own compile ignores its errors, so its limit
/// isn't carried into the load (`qpart_load` keeps the read-ahead's `limited`); the load's compile says it again.
static void compile_error(QPart *p, JSContext *ctx) {
    take_error(p, ctx);
    if (is_stack_overflow(p->err)) {
        if (!p->discovering) p->limited = 1;
        set_error(p, "it is nested too deeply to compile: the compiler reached its stack limit");
    }
}

/// One module as bytecode (malloc'd), compiled on the calling thread (`compile_thread`) in a runtime of its own that
/// is thrown away after: QPART_COMPILE_STACK of stack, at most QPART_COMPILER_MEMORY of heap (`CompileHeap`), and
/// the clock looked at between modules (`compiler_load`). Bytecode the Part's own runtime couldn't hold is refused
/// before it is copied.
static uint8_t *compile_bytecode_here(QPart *p, const char *name, const char *src, size_t *size) {
    struct CompileHeap *h = malloc(sizeof *h);
    if (!h) {
        set_error(p, "out of memory");
        return NULL;
    }
    h->head.next = h->head.prev = &h->head;
    h->used = 0;
    double nested = p->nested_ms;
    if (setjmp(h->stop)) {
        // Stopped at the memory limit, anywhere inside the engine: none of its state is touched again.
        heap_free_all(h);
        free(h);
        for (int i = 0; i < 2; i++) {
            free(p->loose[i]);
            p->loose[i] = NULL;
        }
        p->nested_ms = nested;
        if (!p->discovering) p->limited = 1;
        set_error(p, QPART_COMPILE_TOO_LARGE);
        return NULL;
    }
    JSRuntime *rt = JS_NewRuntime2(&compile_heap_functions, h);
    JSContext *ctx = rt ? JS_NewContext(rt) : NULL;
    if (!ctx) {
        // Not a stop (that never returns here): one of the engine's own checks while it starts.
        if (rt) JS_FreeRuntime(rt);
        heap_free_all(h);
        free(h);
        set_error(p, "out of memory");
        return NULL;
    }
    JS_SetMaxStackSize(rt, QPART_COMPILE_STACK);
    JS_SetInterruptHandler(rt, on_interrupt, p);
    // Compiling a module resolves its imports too: by the same names as in the Part's own runtime.
    JS_SetModuleLoaderFunc(rt, part_normalize, compiler_load, p);
    uint8_t *copy = NULL;
    JSValue v = timed_compile(p, ctx, src, name);
    if (JS_IsException(v)) {
        compile_error(p, ctx);
    } else {
        uint8_t *bytes = JS_WriteObject(ctx, size, v, JS_WRITE_OBJ_BYTECODE);
        if (!bytes) {
            compile_error(p, ctx);
        } else if (*size > p->memory_limit) {
            // More than the Part's whole heap: it could never be read there, and the copy below has no cap.
            if (!p->discovering) p->limited = 1;
            set_error(p, "it is too large to load: its code is larger than the mod's memory limit");
        } else if (!(copy = malloc(*size))) {
            set_error(p, "out of memory");
        } else {
            memcpy(copy, bytes, *size);
        }
        if (bytes) js_free(ctx, bytes);
    }
    JS_FreeValue(ctx, v);
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    heap_free_all(h);
    free(h);
    return copy;
}

struct CompileJob {
    QPart *p;
    const char *name, *src;
    size_t *size;
    uint8_t *out;
};

static void *compile_thread(void *arg) {
    struct CompileJob *job = arg;
    job->out = compile_bytecode_here(job->p, job->name, job->src, job->size);
    return NULL;
}

/// `compile_bytecode_here` on a thread of its own (G2: the compiler, like Sucrase, ran out of 256 KB on JSX people
/// write). NULL with the error set.
static uint8_t *compile_bytecode(QPart *p, const char *name, const char *src, size_t *size) {
    struct CompileJob job = {p, name, src, size, NULL};
    if (!on_own_stack(compile_thread, &job, QPART_COMPILE_THREAD)) {
        no_thread(p);
        return NULL;
    }
    return job.out;
}

// TypeScript and JSX (plan P3.9): Sucrase, run on the module's source before it is compiled. Sucrase is Coral's own
// pinned code (vendor/SUCRASE.md); what it reads is the Part's. Its output is JavaScript that goes through the same
// compiler and the same eval-less context as a view.js, so it can do nothing a view.js couldn't.

static char *tx_source;
static size_t tx_source_len;
/// Sucrase as bytecode, compiled once per process on the first load that needs it.
static uint8_t *tx_bytecode;
static size_t tx_bytecode_len;

static int tx_compile(void);

int qpart_prepare_transformer(void) { return tx_compile(); }

int qpart_set_transformer(const char *source, size_t length) {
    if (tx_source || !source) return -1;
    tx_source = malloc(length + 1);
    if (!tx_source) return -1;
    memcpy(tx_source, source, length);
    tx_source[length] = 0;
    tx_source_len = length;
    return 0;
}

/// The options for a file by its name's ending, or NULL when it is plain JavaScript. Fixed and Coral's: a Part
/// can't pick another transform, another JSX runtime or another import for it. `disableESTransforms` leaves modern
/// syntax as it is (QuickJS runs it) and adds no helpers, so every line stays where it was.
static const char *tx_options(const char *name) {
    size_t n = strlen(name);
    if (n > 4 && !strcmp(name + n - 4, ".tsx"))
        return "{\"transforms\":[\"typescript\",\"jsx\"],\"jsxRuntime\":\"automatic\",\"jsxImportSource\":\"coral\","
               "\"production\":true,\"disableESTransforms\":true}";
    if (n > 4 && !strcmp(name + n - 4, ".jsx"))
        return "{\"transforms\":[\"jsx\"],\"jsxRuntime\":\"automatic\",\"jsxImportSource\":\"coral\",\"production\":true,"
               "\"disableESTransforms\":true}";
    if (n > 3 && !strcmp(name + n - 3, ".ts"))
        return "{\"transforms\":[\"typescript\"],\"production\":true,\"disableESTransforms\":true}";
    return NULL;
}

static void tx_free(QPart *p) {
    if (!p->tx_rt) return;
    JS_UpdateStackTop(p->tx_rt);
    JS_FreeValue(p->tx_ctx, p->tx_fn);
    JS_FreeContext(p->tx_ctx);
    JS_FreeRuntime(p->tx_rt);
    p->tx_rt = NULL;
    p->tx_ctx = NULL;
    p->tx_fn = JS_UNDEFINED;
}

/// Sucrase's bytecode and the cache below: the transform queue and the runner's own queue both read them.
static pthread_mutex_t tx_lock = PTHREAD_MUTEX_INITIALIZER;

static int tx_compile_locked(void);

/// Sucrase's source as bytecode, once per process (`qpart_prepare_transformer`). Coral's own fixed code. 0 or -1.
static int tx_compile(void) {
    pthread_mutex_lock(&tx_lock);
    int status = tx_compile_locked();
    pthread_mutex_unlock(&tx_lock);
    return status;
}

static int tx_compile_locked(void) {
    if (tx_bytecode) return 0;
    if (!tx_source) return -1;
    JSRuntime *rt = JS_NewRuntime();
    JSContext *ctx = rt ? JS_NewContext(rt) : NULL;
    int status = -1;
    if (ctx) {
        JS_SetMemoryLimit(rt, QPART_COMPILER_MEMORY);
        JS_SetMaxStackSize(rt, QPART_STACK);
        JSValue v = JS_Eval(ctx, tx_source, tx_source_len, "coral/sucrase", JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
        if (!JS_IsException(v)) {
            size_t size = 0;
            uint8_t *bytes = JS_WriteObject(ctx, &size, v, JS_WRITE_OBJ_BYTECODE);
            if (bytes && (tx_bytecode = malloc(size))) {
                memcpy(tx_bytecode, bytes, size);
                tx_bytecode_len = size;
                status = 0;
            }
            if (bytes) js_free(ctx, bytes);
        }
        JS_FreeValue(ctx, v);
    }
    if (ctx) JS_FreeContext(ctx);
    if (rt) JS_FreeRuntime(rt);
    return status;
}

/// Sucrase in a runtime of this load's own: the Part's memory cap, the Part's clock, no eval, nothing from any
/// other Part. 0, or -1 with the error set.
static int tx_start(QPart *p) {
    if (p->tx_rt) return 0;
    pthread_mutex_lock(&tx_lock);
    int ready = tx_bytecode != NULL;
    pthread_mutex_unlock(&tx_lock);
    if (!ready) {
        set_error(p, "TypeScript and JSX can't be read here: this runner has no transformer");
        return -1;
    }
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) {
        set_error(p, "out of memory");
        return -1;
    }
    JS_SetMemoryLimit(rt, p->memory_limit);
    JS_SetMaxStackSize(rt, QPART_STACK);
    JS_SetInterruptHandler(rt, on_interrupt, p);
    JSContext *ctx = JS_NewContextRaw(rt);
    if (!ctx) {
        JS_FreeRuntime(rt);
        set_error(p, "out of memory");
        return -1;
    }
    p->tx_rt = rt;
    p->tx_ctx = ctx;
    p->tx_fn = JS_UNDEFINED;
    JS_AddIntrinsicBaseObjects(ctx);
    JS_AddIntrinsicRegExpCompiler(ctx);
    JS_AddIntrinsicRegExp(ctx);
    JS_AddIntrinsicJSON(ctx);
    JS_AddIntrinsicMapSet(ctx);
    JS_AddIntrinsicTypedArrays(ctx);
    JS_AddIntrinsicPromise(ctx);
    JSValue m = JS_ReadObject(ctx, tx_bytecode, tx_bytecode_len, JS_READ_OBJ_BYTECODE);
    if (JS_IsException(m)) goto failed;
    JSModuleDef *def = JS_VALUE_GET_PTR(m);
    if (JS_ResolveModule(ctx, m) < 0) {
        JS_FreeValue(ctx, m);
        goto failed;
    }
    JSValue done = JS_EvalFunction(ctx, m);
    if (JS_IsException(done)) goto failed;
    JSContext *job = NULL;
    while (JS_ExecutePendingJob(rt, &job) > 0) {}
    int settled = JS_PromiseState(ctx, done) == JS_PROMISE_FULFILLED;
    JS_FreeValue(ctx, done);
    if (!settled) {
        set_error(p, "TypeScript and JSX can't be read here: the transformer didn't start");
        tx_free(p);
        return -1;
    }
    JSValue ns = JS_GetModuleNamespace(ctx, def);
    p->tx_fn = JS_GetPropertyStr(ctx, ns, "transform");
    JS_FreeValue(ctx, ns);
    if (!JS_IsFunction(ctx, p->tx_fn)) {
        set_error(p, "TypeScript and JSX can't be read here: the transformer has no transform");
        tx_free(p);
        return -1;
    }
    return 0;
failed:
    take_error(p, ctx);
    tx_free(p);
    return -1;
}

/// Sucrase's SyntaxError as the compiler's would be: `SyntaxError: Unexpected token`, and a stack that names the
/// Part's own file and the place in it (`at bread/view.tsx:5:41`; Sucrase's line and column both start at 1), which
/// is where the error is, since Sucrase reads the file as the author wrote it. Its other errors keep their own kind;
/// running out of stack or memory is said as the limit it is.
static void tx_error(QPart *p, JSContext *ctx, const char *name) {
    JSValue e = JS_GetException(ctx);
    int silent = set_error_value(p, ctx, e, "(no message: out of memory)");
    p->stack[0] = 0;
    if (silent || !strcmp(p->err, "null") || strstr(p->err, "out of memory")) {
        // What `failure_status` reads as the memory limit, and says which work reached it.
        set_error(p, "out of memory while its TypeScript was read");
    } else if (p->interrupted) {
        set_error(p, "interrupted");
    } else if (is_stack_overflow(p->err)) {
        p->limited = 1;
        set_error(p, "its TypeScript is nested too deeply to read: the transformer reached its stack limit");
    } else if (!strncmp(p->err, "SyntaxError: ", 13) && JS_IsObject(e)) {
        JSValue loc = JS_GetPropertyStr(ctx, e, "loc");
        int32_t line = 0, column = 0;
        if (JS_IsObject(loc)) {
            JSValue l = JS_GetPropertyStr(ctx, loc, "line"), c = JS_GetPropertyStr(ctx, loc, "column");
            if (JS_IsNumber(l)) JS_ToInt32(ctx, &line, l);
            if (JS_IsNumber(c)) JS_ToInt32(ctx, &column, c);
            JS_FreeValue(ctx, l);
            JS_FreeValue(ctx, c);
        }
        JS_FreeValue(ctx, loc);
        if (JS_HasException(ctx)) JS_FreeValue(ctx, JS_GetException(ctx));
        if (line > 0) {
            // Sucrase says the place in the text too, "Unexpected token (5:41)": the place goes in the stack.
            char *paren = strrchr(p->err, '(');
            if (paren && paren > p->err && paren[-1] == ' ' && strchr(paren, ')')) paren[-1] = 0;
            snprintf(p->stack, sizeof p->stack, "    at %s:%d:%d", name, line, column > 0 ? column : 1);
        }
    }
    JS_FreeValue(ctx, e);
}

/// Sucrase's own run on the calling thread (`tx_thread`), with QPART_BIG_STACK of it: `src` as JavaScript
/// (malloc'd), or NULL with the error set.
static char *tx_run_here(QPart *p, const char *name, const char *src, const char *options) {
    if (tx_start(p) < 0) return NULL;
    JSContext *ctx = p->tx_ctx;
    JS_SetMaxStackSize(p->tx_rt, QPART_BIG_STACK);
    JS_UpdateStackTop(p->tx_rt);
    char *out = NULL;
    JSValue args[2] = {JS_NewString(ctx, src), JS_ParseJSON(ctx, options, strlen(options), "<options>")};
    if (JS_IsException(args[0]) || JS_IsException(args[1])) {
        take_error(p, ctx);
    } else {
        JSValue result = JS_Call(ctx, p->tx_fn, JS_UNDEFINED, 2, args);
        if (JS_IsException(result)) {
            tx_error(p, ctx, name);
        } else {
            JSValue code = JS_GetPropertyStr(ctx, result, "code");
            size_t len = 0;
            const char *s = JS_IsString(code) ? JS_ToCStringLen(ctx, &len, code) : NULL;
            if (s) {
                if ((out = malloc(len + 1))) {
                    memcpy(out, s, len);
                    out[len] = 0;
                } else {
                    set_error(p, "out of memory");
                }
                JS_FreeCString(ctx, s);
            } else if (JS_HasException(ctx)) {
                take_error(p, ctx);
            } else {
                set_error(p, "the transformer gave no code");
            }
            JS_FreeValue(ctx, code);
        }
        JS_FreeValue(ctx, result);
    }
    JS_FreeValue(ctx, args[0]);
    JS_FreeValue(ctx, args[1]);
    // What one file left is garbage before the next: each file gets the whole cap.
    JS_RunGC(p->tx_rt);
    return out;
}

struct TxJob {
    QPart *p;
    const char *name, *src, *options;
    char *out;
};

static void *tx_thread(void *arg) {
    struct TxJob *job = arg;
    job->out = tx_run_here(job->p, job->name, job->src, job->options);
    return NULL;
}

/// Sucrase's own run: `src` as JavaScript (malloc'd), or NULL with the error set. It runs with QPART_BIG_STACK to
/// spend (G2: a plain 638-line view needed 224 KB), on a thread of its own.
static char *tx_run(QPart *p, const char *name, const char *src, const char *options) {
    struct TxJob job = {p, name, src, options, NULL};
    if (!on_own_stack(tx_thread, &job, QPART_TX_THREAD)) {
        no_thread(p);
        return NULL;
    }
    return job.out;
}

// What Sucrase made of a file, kept for the process by the text it read (code review, G2 fixes): every copy of a
// mod, its trial beside it and each reload of an unchanged file take it from here, and only an edit pays for Sucrase.
// Its errors are kept too (a syntax error, a file nested too deeply, one too large for the memory cap), each said for
// the file that asks; a run that ran out of time is not kept. The oldest go first past QPART_TX_CACHE_BYTES.

#define QPART_TX_CACHE_BYTES ((size_t)16 * 1024 * 1024)

struct TxCached {
    uint64_t hash;
    const char *options;
    char *src;
    size_t src_len;
    /// The JavaScript, or NULL for an error: its text, whether it was a limit, and the place after the file's name
    /// (`:5:41`), which is the same whatever the file is called.
    char *js;
    char err[512];
    char where[64];
    int limited;
    size_t bytes;
    struct TxCached *next;
};

static struct TxCached *tx_cache;
static size_t tx_cache_bytes;
static double tx_delay_ms;

void qpart_set_transform_delay(double ms) {
    pthread_mutex_lock(&tx_lock);
    tx_delay_ms = ms > 0 ? ms : 0;
    pthread_mutex_unlock(&tx_lock);
}

static uint64_t tx_hash(const char *options, const char *src, size_t len) {
    uint64_t h = 1469598103934665603ULL;
    for (const char *c = options; *c; c++) h = (h ^ (uint8_t)*c) * 1099511628211ULL;
    for (size_t i = 0; i < len; i++) h = (h ^ (uint8_t)src[i]) * 1099511628211ULL;
    return h;
}

/// The kept result for this text, moved to the front; 1 with `*js` (malloc'd) or the error set, 0 when none is kept.
static int tx_cache_take(QPart *p, const char *name, const char *src, size_t len, const char *options, uint64_t hash, char **js) {
    pthread_mutex_lock(&tx_lock);
    struct TxCached **link = &tx_cache, *hit = NULL;
    for (; *link; link = &(*link)->next) {
        struct TxCached *c = *link;
        if (c->hash == hash && c->options == options && c->src_len == len && !memcmp(c->src, src, len)) {
            hit = c;
            *link = c->next;
            hit->next = tx_cache;
            tx_cache = hit;
            break;
        }
    }
    int found = hit != NULL;
    if (hit && hit->js) {
        *js = strdup(hit->js);
        if (!*js) set_error(p, "out of memory");
    } else if (hit) {
        *js = NULL;
        set_error(p, hit->err);
        if (hit->where[0]) snprintf(p->stack, sizeof p->stack, "    at %s%s", name, hit->where);
        p->limited = hit->limited;
    }
    pthread_mutex_unlock(&tx_lock);
    return found;
}

static void tx_cache_put(QPart *p, const char *name, const char *src, size_t len, const char *options, uint64_t hash, const char *js) {
    struct TxCached *c = calloc(1, sizeof *c);
    if (!c) return;
    c->hash = hash;
    c->options = options;
    c->src_len = len;
    c->src = malloc(len + 1);
    c->js = js ? strdup(js) : NULL;
    if (!c->src || (js && !c->js)) {
        free(c->src);
        free(c->js);
        free(c);
        return;
    }
    memcpy(c->src, src, len);
    c->src[len] = 0;
    if (!js) {
        snprintf(c->err, sizeof c->err, "%s", p->err);
        c->limited = p->limited;
        // The place in the file, without the file's name: `    at <name>:5:41` keeps `:5:41`.
        char prefix[600];
        snprintf(prefix, sizeof prefix, "    at %s", name);
        size_t n = strlen(prefix);
        if (!strncmp(p->stack, prefix, n) && strlen(p->stack + n) < sizeof c->where) snprintf(c->where, sizeof c->where, "%s", p->stack + n);
    }
    c->bytes = sizeof *c + len + (js ? strlen(js) : 0);
    pthread_mutex_lock(&tx_lock);
    c->next = tx_cache;
    tx_cache = c;
    tx_cache_bytes += c->bytes;
    // The oldest go, never the one just kept.
    while (tx_cache_bytes > QPART_TX_CACHE_BYTES && tx_cache->next) {
        struct TxCached **last = &tx_cache->next;
        while ((*last)->next) last = &(*last)->next;
        struct TxCached *old = *last;
        *last = NULL;
        tx_cache_bytes -= old->bytes;
        free(old->src);
        free(old->js);
        free(old);
    }
    pthread_mutex_unlock(&tx_lock);
}

/// `src` as JavaScript (malloc'd), or NULL with the error set (and `p->stack` naming the place, when it has one):
/// from the cache when this text was read before, else by Sucrase, and kept.
static char *transform(QPart *p, const char *name, const char *src, const char *options) {
    size_t len = strlen(src);
    uint64_t hash = tx_hash(options, src, len);
    char *js = NULL;
    if (tx_cache_take(p, name, src, len, options, hash, &js)) return js;
    pthread_mutex_lock(&tx_lock);
    double delay = tx_delay_ms;
    pthread_mutex_unlock(&tx_lock);
    if (delay > 0) {
        // A slow Mac, for the tests: the wait is on the transform's clock like Sucrase's own time.
        double until = now_ms() + delay;
        while (now_ms() < until) {
            if (p->deadline > 0 && now_ms() > p->deadline) {
                p->interrupted = 1;
                set_error(p, "interrupted");
                return NULL;
            }
        }
    }
    js = tx_run(p, name, src, options);
    // Kept: the JavaScript, or an error the text itself gives every time (its syntax, its nesting, Sucrase's heap
    // for it). A run the clock stopped, or one that couldn't start, says nothing about the text.
    int keeps = js != NULL || !strncmp(p->err, "SyntaxError: ", 13) || p->limited
        || !strcmp(p->err, "out of memory while its TypeScript was read");
    if (!p->interrupted && keeps) tx_cache_put(p, name, src, len, options, hash, js);
    return js;
}

static int is_transformed(QPart *p, const char *name) {
    for (struct QTransformed *t = p->transformed; t; t = t->next) {
        if (!strcmp(t->name, name)) return 1;
    }
    return 0;
}

static void add_pending(QPart *p, const char *name) {
    for (int i = 0; i < p->pending_count; i++) {
        if (!strcmp(p->pending[i], name)) return;
    }
    if (p->pending_count < QPART_PENDING) {
        char *copy = strdup(name);
        if (copy) p->pending[p->pending_count++] = copy;
    }
}

static void pending_free(QPart *p) {
    for (int i = 0; i < p->pending_count; i++) free(p->pending[i]);
    p->pending_count = 0;
}

/// Turns one TypeScript module into JavaScript and keeps it for the load. Only the load's read-ahead calls it, at
/// the top of the stack, never from inside a compile. A name that is no file of the Part's is left for the load to
/// refuse. 0, or -1 with `tx_failed` and the error and its place kept.
static int read_ahead(QPart *p, const char *name) {
    const char *options = tx_options(name);
    if (!options || is_transformed(p, name)) return 0;
    char *src = p->resolve(p->opaque, name);
    if (!src) return 0;
    char *js = transform(p, name, src, options);
    free(src);
    if (!js) {
        // Sucrase's own stack (its frames are coral/sucrase's) is no place of the Part's.
        if (strstr(p->stack, "coral/sucrase")) p->stack[0] = 0;
        p->tx_failed = 1;
        memcpy(p->tx_err, p->err, sizeof p->tx_err);
        memcpy(p->tx_stack, p->stack, sizeof p->tx_stack);
        return -1;
    }
    struct QTransformed *t = calloc(1, sizeof *t);
    if (!t || !(t->name = strdup(name))) {
        free(t);
        free(js);
        set_error(p, "out of memory while its TypeScript was read");
        p->tx_failed = 1;
        memcpy(p->tx_err, p->err, sizeof p->tx_err);
        p->tx_stack[0] = 0;
        return -1;
    }
    t->js = js;
    t->next = p->transformed;
    p->transformed = t;
    return 0;
}

/// A module's source as the compiler takes it (malloc'd): the file as sent, or for a `.ts`, `.tsx` or `.jsx` file
/// what the read-ahead made of it. Fails closed: a TypeScript module that wasn't read ahead is never transformed
/// here, inside a compile, nor compiled as it is. NULL when there is no such module.
static char *module_source(QPart *p, const char *name) {
    if (tx_options(name)) {
        for (struct QTransformed *t = p->transformed; t; t = t->next) {
            if (!strcmp(t->name, name)) return strdup(t->js);
        }
        return NULL;
    }
    return p->resolve(p->opaque, name);
}

static void transformed_free(QPart *p) {
    while (p->transformed) {
        struct QTransformed *next = p->transformed->next;
        free(p->transformed->name);
        free(p->transformed->js);
        free(p->transformed);
        p->transformed = next;
    }
}

/// A module in the Part's context, not yet run: read from bytecode, since the context can't compile.
static JSValue module_value(QPart *p, JSContext *ctx, const char *name) {
    // Loading modules doesn't look at the clock either: each import looks once.
    if (past_deadline(p)) return JS_ThrowInternalError(ctx, "interrupted");
    char *src = p->tx_failed ? NULL : module_source(p, name);
    if (!src && !p->tx_failed) {
        if (tx_options(name) && p->resolve != NULL) {
            char *there = p->resolve(p->opaque, name);
            int exists = there != NULL;
            free(there);
            if (exists) return JS_ThrowReferenceError(ctx, "'%s' was not read ahead", name);
        }
        return JS_ThrowReferenceError(ctx, "import not allowed: '%s'", name);
    }
    JSValue v;
    size_t size = 0;
    uint8_t *bytes = src ? compile_bytecode(p, name, src, &size) : NULL;
    if (bytes) {
        v = JS_ReadObject(ctx, bytes, size, JS_READ_OBJ_BYTECODE);
        free(bytes);
        // Reading it back recurses once a function nests (`JS_ReadObjectRec`), on the Part's own QPART_STACK: code
        // the compiler's larger stack took can still be too deep here (700 nested arrow functions).
        if (JS_IsException(v)) {
            JSValue e = JS_GetException(ctx);
            const char *s = JS_ToCString(ctx, e);
            int deep = s && is_stack_overflow(s);
            if (s) JS_FreeCString(ctx, s);
            if (deep) {
                JS_FreeValue(ctx, e);
                p->limited = 1;
                v = JS_ThrowInternalError(ctx, "it is nested too deeply to load: the engine reached its stack limit");
            } else {
                // The Part's own heap, most often: its error as it is.
                v = JS_Throw(ctx, e);
            }
        }
    } else {
        // A transform that failed, here or in a module the compiler reached, is the error: the file and the line
        // in the person's own file, not the compiler's words about it.
        if (p->tx_failed) {
            memcpy(p->err, p->tx_err, sizeof p->err);
            memcpy(p->stack, p->tx_stack, sizeof p->stack);
        }
        memcpy(p->compile_stack, p->stack, sizeof p->compile_stack);
        // The compiler's text names its kind already. A transform's error that is no syntax error keeps its own
        // words: a limit, or Sucrase's own mistake; so do the compiler's limits, the clock and a missing thread.
        const char *said = p->err;
        if (!strncmp(said, "SyntaxError: ", 13)) v = JS_ThrowSyntaxError(ctx, "%s", said + 13);
        else if (p->tx_failed || p->limited || p->interrupted || !strcmp(said, QPART_NO_THREAD))
            v = JS_ThrowInternalError(ctx, "%s", said);
        else v = JS_ThrowSyntaxError(ctx, "%s", said);
    }
    free(src);
    return v;
}

/// An import's full name: joined to its importer's as QuickJS's own normalizer does (only leading `./` and `../`),
/// then the name of the file that is there (`QCanonical`).
static char *part_normalize(JSContext *ctx, const char *base, const char *name, void *opaque) {
    QPart *p = opaque;
    size_t cap = strlen(base) + strlen(name) + 2;
    char *joined = malloc(cap);
    if (!joined) {
        JS_ThrowOutOfMemory(ctx);
        return NULL;
    }
    if (name[0] != '.') {
        snprintf(joined, cap, "%s", name);
    } else {
        const char *slash = strrchr(base, '/');
        size_t len = slash ? (size_t)(slash - base) : 0;
        memcpy(joined, base, len);
        joined[len] = 0;
        const char *r = name;
        for (;;) {
            if (r[0] == '.' && r[1] == '/') {
                r += 2;
            } else if (r[0] == '.' && r[1] == '.' && r[2] == '/') {
                if (!joined[0]) break;
                char *last = strrchr(joined, '/');
                char *word = last ? last + 1 : joined;
                if (!strcmp(word, ".") || !strcmp(word, "..")) break;
                *(last ? last : joined) = 0;
                r += 3;
            } else {
                break;
            }
        }
        size_t used = strlen(joined);
        snprintf(joined + used, cap - used, "%s%s", used ? "/" : "", r);
    }
    char *found = p->canonical ? p->canonical(p->opaque, joined) : NULL;
    const char *named = found ? found : joined;
    // Held where a stop at the compiler's memory limit frees them (`compile_bytecode_here`).
    p->loose[0] = joined;
    p->loose[1] = found;
    char *out = js_malloc(ctx, strlen(named) + 1);
    p->loose[0] = p->loose[1] = NULL;
    if (out) strcpy(out, named);
    free(found);
    free(joined);
    return out;
}

static JSModuleDef *part_load(JSContext *ctx, const char *name, void *opaque) {
    QPart *p = opaque;
    // import() from running code would compile on every call, at a time of the Part's choosing. A Part's modules
    // are the ones its entry names.
    if (p->sealed) {
        JS_ThrowReferenceError(ctx, "import() is not available: '%s'", name);
        return NULL;
    }
    if (!strcmp(name, QPART_HOST_NATIVE)) return host_native_module(ctx, name);
    JSValue v = module_value(opaque, ctx, name);
    if (JS_IsException(v)) return NULL;
    JSModuleDef *m = JS_VALUE_GET_PTR(v);
    JS_FreeValue(ctx, v);
    return m;
}

QPart *qpart_new(size_t memory_limit, QResolve resolve, QCanonical canonical, void *opaque) {
    QPart *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->resolve = resolve;
    p->canonical = canonical;
    p->tx_fn = JS_UNDEFINED;
    p->opaque = opaque;
    p->memory_limit = memory_limit;
    p->ns = JS_UNDEFINED;
    p->data = JS_UNDEFINED;
    p->overlay = JS_UNDEFINED;
    p->next_data_arg = -1;
    p->rt = JS_NewRuntime();
    if (!p->rt) {
        free(p);
        return NULL;
    }
    JS_SetMemoryLimit(p->rt, memory_limit);
    JS_SetMaxStackSize(p->rt, QPART_STACK);
    JS_SetInterruptHandler(p->rt, on_interrupt, p);
    JS_SetModuleLoaderFunc(p->rt, part_normalize, part_load, p);
    // A raw context with the intrinsics a view needs and no eval: no eval(), no Function(), no way to compile.
    p->ctx = JS_NewContextRaw(p->rt);
    if (!p->ctx) {
        JS_FreeRuntime(p->rt);
        free(p);
        return NULL;
    }
    JS_AddIntrinsicBaseObjects(p->ctx);
    JS_AddIntrinsicDate(p->ctx);
    JS_AddIntrinsicRegExpCompiler(p->ctx);
    JS_AddIntrinsicRegExp(p->ctx);
    JS_AddIntrinsicJSON(p->ctx);
    JS_AddIntrinsicMapSet(p->ctx);
    JS_AddIntrinsicTypedArrays(p->ctx);
    JS_AddIntrinsicPromise(p->ctx);
    JS_SetContextOpaque(p->ctx, p);
    JSValue global = JS_GetGlobalObject(p->ctx);
    JSValue console = JS_NewObject(p->ctx);
    JS_SetPropertyStr(p->ctx, console, "log", JS_NewCFunction(p->ctx, console_log, "log", 1));
    JS_SetPropertyStr(p->ctx, global, "console", console);
    // herdr's localStorage, per copy (docs/39 section 4): reads what Coral handed the call as `stored`, writes queue
    // acts. Not one of the browser's: only these four.
    JSValue storage = JS_NewObject(p->ctx);
    JS_SetPropertyStr(p->ctx, storage, "getItem", JS_NewCFunction(p->ctx, storage_get, "getItem", 1));
    JS_SetPropertyStr(p->ctx, storage, "setItem", JS_NewCFunction(p->ctx, storage_set, "setItem", 2));
    JS_SetPropertyStr(p->ctx, storage, "removeItem", JS_NewCFunction(p->ctx, storage_remove, "removeItem", 1));
    JS_SetPropertyStr(p->ctx, storage, "keys", JS_NewCFunction(p->ctx, storage_keys, "keys", 0));
    JS_SetPropertyStr(p->ctx, global, "localStorage", storage);
    JS_FreeValue(p->ctx, global);
    return p;
}

void qpart_free(QPart *p) {
    if (!p) return;
    tx_free(p);
    transformed_free(p);
    pending_free(p);
    JS_UpdateStackTop(p->rt);
    JS_FreeValue(p->ctx, p->ns);
    JS_FreeValue(p->ctx, p->data);
    JS_FreeValue(p->ctx, p->overlay);
    JS_FreeContext(p->ctx);
    JS_FreeRuntime(p->rt);
    free(p->log);
    free(p->effects);
    free(p);
}

/// Runs the promise jobs queued so far, inside the clock already started. 0, or -1 with the exception taken.
static int run_jobs(QPart *p) {
    JSContext *job = NULL;
    for (;;) {
        // A chain of jobs that each queue the next never ends by itself.
        if (p->deadline > 0 && now_ms() > p->deadline) {
            p->interrupted = 1;
            set_error(p, "interrupted");
            return -1;
        }
        int r = JS_ExecutePendingJob(p->rt, &job);
        if (r == 0) return 0;
        if (r < 0) {
            take_error(p, job ? job : p->ctx);
            return -1;
        }
    }
}

/// Past the clock: a compile never trips the interrupt (it never runs code), so the read-ahead looks itself.
static int past_deadline(QPart *p) {
    if (p->deadline > 0 && now_ms() > p->deadline) p->interrupted = 1;
    return p->interrupted;
}

/// The read-ahead: every TypeScript and JSX module the entry reaches is turned into JavaScript here, at the top of the
/// stack (inside the compiler, which reaches a module from each importer's compile, Sucrase's recursion would sit on
/// top of the compiler's own). A round compiles the graph with the modules not read yet standing in as empty ones,
/// and notes them; the next reads them. A file nothing imports is never read.
/// It runs on a clock of its own (`transform_ms`), with its own runtime's memory cap: Coral's work on the files, never
/// the Part's time. None of the Part's code runs here (Sucrase reads it as text; the compiler only compiles), and a
/// plain JavaScript module's compile here is counted in `js_ms` for the Part's clock (G2, 2026-11-15: a 95 KB TSX
/// mod spent about 140 ms of its 155 ms load in here, and was refused on a busy Mac). QPART_OK, or
/// QPART_TRANSFORM_TIMEOUT with the error set; a file's own error is kept in `tx_failed` for the load to tell.
static int read_ahead_all(QPart *p, const char *entry, int has_typed, double transform_ms) {
    start_clock(p, transform_ms);
    p->js_ms = 0;
    p->nested_ms = 0;
    if (tx_options(entry)) add_pending(p, entry);
    for (int round = 0; has_typed && !p->tx_failed && round <= QPART_PENDING; round++) {
        for (int i = 0; i < p->pending_count && !p->tx_failed && !past_deadline(p); i++) read_ahead(p, p->pending[i]);
        int read = p->pending_count;
        pending_free(p);
        if (p->interrupted || p->tx_failed || (round > 0 && !read)) break;
        char *src = module_source(p, entry);
        if (!src) break;
        size_t size = 0;
        p->discovering = 1;
        // Its errors are the load's to tell, below: here only what it reaches counts. Except when it couldn't look
        // at all (no thread, or the compiler's memory limit): the imports it missed would then be told as "not read
        // ahead", a mistake of the code's. That is the load's answer instead.
        uint8_t *bytes = compile_bytecode(p, entry, src, &size);
        p->discovering = 0;
        free(src);
        int no_room = !bytes && !strcmp(p->err, QPART_COMPILE_TOO_LARGE);
        if (!bytes && (no_room || !strcmp(p->err, QPART_NO_THREAD))) {
            p->limited = no_room;
            p->tx_failed = 1;
            memcpy(p->tx_err, p->err, sizeof p->tx_err);
            p->tx_stack[0] = 0;
        }
        free(bytes);
        if (past_deadline(p)) break;
    }
    pending_free(p);
    // Sucrase is done: its heap goes before the Part's own code runs.
    tx_free(p);
    if (p->interrupted) {
        // Its own status, never the Part's time limit (`PartRuntime.failure` says what to do about it).
        set_error(p, "interrupted while its TypeScript was read");
        return QPART_TRANSFORM_TIMEOUT;
    }
    return QPART_OK;
}

int qpart_read_ahead(QPart *p, const char *entry, double transform_ms) {
    JS_UpdateStackTop(p->rt);
    p->tx_failed = 0;
    int status = read_ahead_all(p, entry, 1, transform_ms);
    transformed_free(p);
    p->deadline = 0;
    return status;
}

int qpart_load(QPart *p, const char *entry, int has_typed, double transform_ms, double budget_ms) {
    JSContext *ctx = p->ctx;
    JS_UpdateStackTop(p->rt);
    p->compile_stack[0] = 0;
    p->tx_failed = 0;
    int status = read_ahead_all(p, entry, has_typed, transform_ms);
    if (status != QPART_OK) goto done;
    // The read-ahead's own limit (a transformer's stack) stays the load's answer under the Part's clock, and the plain
    // JavaScript it compiled while it looked was the Part's time.
    int limited = p->limited;
    start_clock(p, budget_ms);
    p->limited = limited;
    if (p->deadline > 0) p->deadline -= p->js_ms;
    JSValue v = module_value(p, ctx, entry);
    if (JS_IsException(v)) {
        status = failure_status(p, take_error(p, ctx));
        goto done;
    }
    if (JS_ResolveModule(ctx, v) < 0) {
        JS_FreeValue(ctx, v);
        status = failure_status(p, take_error(p, ctx));
        goto done;
    }
    JSModuleDef *m = JS_VALUE_GET_PTR(v);
    JSValue result = JS_EvalFunction(ctx, v);
    if (JS_IsException(result)) {
        status = failure_status(p, take_error(p, ctx));
        goto done;
    }
    if (run_jobs(p) < 0) {
        status = failure_status(p, 0);
    } else if (JS_PromiseState(ctx, result) == JS_PROMISE_REJECTED) {
        JSValue reason = JS_PromiseResult(ctx, result);
        int silent = set_error_value(p, ctx, reason, "module failed");
        JS_FreeValue(ctx, reason);
        status = failure_status(p, silent);
    } else if (JS_PromiseState(ctx, result) == JS_PROMISE_PENDING) {
        // Top-level await on something that never settles: there are no timers, so it never will.
        set_error(p, "the module never finished loading (top-level await)");
        status = QPART_EXCEPTION;
    } else {
        p->ns = JS_GetModuleNamespace(ctx, m);
    }
    JS_FreeValue(ctx, result);
done:
    // Sucrase is for loading only, like the compiler: nothing of it stays beside the Part.
    tx_free(p);
    transformed_free(p);
    JS_UpdateStackTop(p->rt);
    p->sealed = 1;
    p->deadline = 0;
    return status;
}

/// `value` as JSON in `*out`. Takes ownership of nothing. Returns a QPART_ status with the exception taken.
static int stringify(QPart *p, JSValueConst value, size_t max_out, char **out) {
    JSContext *ctx = p->ctx;
    if (JS_IsUndefined(value)) return QPART_OK;
    JSValue text = JS_JSONStringify(ctx, value, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(text)) return failure_status(p, take_error(p, ctx));
    int status = QPART_OK;
    if (!JS_IsUndefined(text)) {
        size_t len = 0;
        const char *s = JS_ToCStringLen(ctx, &len, text);
        if (!s) {
            status = failure_status(p, take_error(p, ctx));
        } else {
            if (len > max_out) {
                set_error(p, "the result is too large");
                status = QPART_TOO_LARGE;
            } else if (!(*out = strdup(s))) {
                set_error(p, "out of memory");
                status = QPART_MEMORY;
            }
            JS_FreeCString(ctx, s);
        }
    }
    JS_FreeValue(ctx, text);
    // JSON.stringify doesn't look at the clock, and a toJSON inside it can swallow the stop: the time is checked
    // once more here, so a result that took too long is a timeout whatever it holds.
    if (status == QPART_OK && p->deadline > 0 && now_ms() > p->deadline) {
        free(*out);
        *out = NULL;
        p->interrupted = 1;
        set_error(p, "interrupted");
        status = QPART_TIMEOUT;
    }
    return status;
}

void qpart_prepare_call(QPart *p, int acts, int data_arg) {
    p->next_acts = acts;
    p->next_data_arg = data_arg;
}

char *qpart_take_effects(QPart *p) {
    if (!p->effects_count) return NULL;
    char *out = malloc(p->effects_len + 3);
    if (!out) return NULL;
    out[0] = '[';
    memcpy(out + 1, p->effects, p->effects_len);
    out[p->effects_len + 1] = ']';
    out[p->effects_len + 2] = 0;
    return out;
}

static void reset_effects(QPart *p) {
    free(p->effects);
    p->effects = NULL;
    p->effects_len = 0;
    p->effects_count = 0;
}

void qpart_set_stack(QPart *p, size_t bytes) { JS_SetMaxStackSize(p->rt, bytes); }

int qpart_call(QPart *p, const char *function, const char *json_arguments, double budget_ms, size_t max_out,
               char **out) {
    JSContext *ctx = p->ctx;
    JS_UpdateStackTop(p->rt);
    *out = NULL;
    int acts = p->next_acts, data_arg = p->next_data_arg;
    p->next_acts = QPART_ACTS_NONE;
    p->next_data_arg = -1;
    reset_effects(p);
    JSValue f = JS_GetPropertyStr(ctx, p->ns, function);
    if (!JS_IsFunction(ctx, f)) {
        JS_FreeValue(ctx, f);
        set_error(p, "no such export");
        return QPART_MISSING;
    }
    start_clock(p, budget_ms);
    int status = QPART_OK;
    JSValue args = JS_ParseJSON(ctx, json_arguments, strlen(json_arguments), "<arguments>");
    JSValue argv[4] = {JS_UNDEFINED, JS_UNDEFINED, JS_UNDEFINED, JS_UNDEFINED};
    int argc = 0;
    if (JS_IsException(args)) {
        // Not JSON is the caller's mistake; running out of time or memory while reading it is the Part's.
        int silent = take_error(p, ctx);
        status = p->interrupted || silent || strstr(p->err, "out of memory") ? failure_status(p, silent) : QPART_BAD_INPUT;
    } else {
        for (; argc < 4; argc++) {
            JSValue v = JS_GetPropertyUint32(ctx, args, (uint32_t)argc);
            if (JS_IsUndefined(v)) break;
            argv[argc] = v;
        }
        p->acts = acts;
        if (data_arg >= 0 && data_arg < argc) p->data = JS_DupValue(ctx, argv[data_arg]);
        JSValue result = JS_Call(ctx, f, JS_UNDEFINED, argc, argv);
        if (JS_IsException(result)) {
            status = failure_status(p, take_error(p, ctx));
        } else if (run_jobs(p) < 0) {
            status = failure_status(p, 0);
        } else {
            // An async function's answer is its promise's: settled by now, since there is nothing to wait for but
            // the jobs that just ran.
            switch (JS_PromiseState(ctx, result)) {
            case JS_PROMISE_FULFILLED: {
                JSValue settled = JS_PromiseResult(ctx, result);
                status = stringify(p, settled, max_out, out);
                JS_FreeValue(ctx, settled);
                break;
            }
            case JS_PROMISE_REJECTED: {
                JSValue reason = JS_PromiseResult(ctx, result);
                int silent = set_error_value(p, ctx, reason, "(no message: out of memory)");
                JS_FreeValue(ctx, reason);
                status = failure_status(p, silent);
                break;
            }
            case JS_PROMISE_PENDING:
                set_error(p, "it waits for something that never comes (a Part has no timers and no network)");
                status = QPART_EXCEPTION;
                break;
            default:
                status = stringify(p, result, max_out, out);
            }
        }
        JS_FreeValue(ctx, result);
    }
    p->deadline = 0;
    p->acts = QPART_ACTS_NONE;
    if (status != QPART_OK) {
        // A failed call queued nothing worth keeping, and the jobs it left behind must never run inside the next
        // call, in that call's mode: they run out here, where every act throws, on a short clock of their own.
        reset_effects(p);
        start_clock(p, QPART_DRAIN_MS);
        JSContext *job = NULL;
        while (now_ms() <= p->deadline && JS_ExecutePendingJob(p->rt, &job) != 0) {
            if (JS_HasException(job ? job : ctx)) JS_FreeValue(ctx, JS_GetException(job ? job : ctx));
        }
        p->deadline = 0;
        p->interrupted = 0;
        p->limited = 0;
    }
    JS_FreeValue(ctx, p->data);
    p->data = JS_UNDEFINED;
    JS_FreeValue(ctx, p->overlay);
    p->overlay = JS_UNDEFINED;
    for (int i = 0; i < argc; i++) JS_FreeValue(ctx, argv[i]);
    JS_FreeValue(ctx, args);
    JS_FreeValue(ctx, f);
    return status;
}

int qpart_get(QPart *p, const char *name, size_t max_out, char **out) {
    JSContext *ctx = p->ctx;
    JS_UpdateStackTop(p->rt);
    *out = NULL;
    // A getter or a toJSON on the export is the Part's code too: it runs on the clock.
    start_clock(p, 50);
    int status;
    JSValue v = JS_GetPropertyStr(ctx, p->ns, name);
    if (JS_IsException(v)) {
        status = failure_status(p, take_error(p, ctx));
    } else if (JS_IsUndefined(v)) {
        set_error(p, "no such export");
        status = QPART_MISSING;
    } else {
        status = stringify(p, v, max_out, out);
    }
    JS_FreeValue(ctx, v);
    p->deadline = 0;
    return status;
}

int qpart_has_function(QPart *p, const char *name) {
    JS_UpdateStackTop(p->rt);
    JSValue v = JS_GetPropertyStr(p->ctx, p->ns, name);
    int is = JS_IsFunction(p->ctx, v);
    JS_FreeValue(p->ctx, v);
    return is;
}

const char *qpart_error(QPart *p) { return p->err; }
const char *qpart_error_stack(QPart *p) { return p->stack; }

char *qpart_take_log(QPart *p) {
    char *log = p->log;
    p->log = NULL;
    p->log_len = 0;
    return log;
}

size_t qpart_memory(QPart *p) {
    JSMemoryUsage usage;
    JS_ComputeMemoryUsage(p->rt, &usage);
    return (size_t)usage.malloc_size;
}

void qpart_gc(QPart *p) {
    JS_UpdateStackTop(p->rt);
    JS_RunGC(p->rt);
}
