# libgit2 pin

The git inside History (`docs/36-parts-architecture.md` section 14.1, decided 2026-11-12): a private local history of
the Parts folder as a real git repository, with no need for the Mac's own git and nothing a git config names ever
run. Built as the static library target `git2` (`project.yml`) and linked into the `CoralTerminal` app only. The one
user is `CoralTerminal/Parts/History/GitStore.swift`.

## Pin

- libgit2 `v1.9.7` (2026-08-13), the newest stable release on 2026-11-12 (`v2.0.0-rc.1` is a prerelease). The release
  has no uploaded files, so the pin is GitHub's source archive of the tag:
  `https://github.com/libgit2/libgit2/archive/refs/tags/v1.9.7.tar.gz`,
  sha256 `1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7`.
  **Fact:** three downloads on 2026-11-12 gave the same bytes. **Believed:** GitHub keeps such archives stable; if
  the checksum ever fails, compare with `git archive` of the tag before trusting a new one.
- `vendor/libgit2/` holds 371 of the release's files (3.8 MB), each at its own path and byte for byte as it came:
  never edit one. Anything of Coral's goes in `vendor/libgit2-coral/`.
- `scripts/libgit2-check.sh` downloads the release again, checks it against the checksum above and compares every
  kept file. Run it after any change here. `scripts/libgit2-check.sh --update <tag> <sha256>` replaces the files.

The source is in the repo rather than fetched or built by cmake at build time, so a fresh checkout or worktree builds
with no extra step and no network, and what is built is what was reviewed.

## What is kept

Exactly the files the compiler opens when it builds the library for arm64 and x86_64 (taken from its dependency
files), and `COPYING`:

| Folder | Kept |
|---|---|
| `include/` | `git2.h`, 66 headers in `git2/`, 22 in `git2/sys/` |
| `src/libgit2/` | all 104 `.c` files at its top and 84 headers |
| `src/libgit2/streams/`, `transports/` | 10 headers, **no `.c` file** |
| `src/util/` | all 25 `.c` files at its top and 36 headers |
| `src/util/allocators/`, `unix/` | `stdalloc.c`, `failalloc.c`, `debugalloc.c`, `map.c`, `realpath.c`, 6 headers |
| `src/util/hash/` | `collisiondetect.c`, `sha1dc/sha1.c`, `sha1dc/ubc_check.c` (SHA1), `common_crypto.c` (SHA256), 5 headers |
| `deps/xdiff/` | `xdiff.h` and `git-xdiff.h`, **no `.c` file** |

138 `.c` files in all. The only bundled dependency with code in the build is sha1dc.

## What is left out, and why

- **All network code:** every `.c` file in `src/libgit2/transports/` (smart protocol, `git://`, HTTP, SSH, the
  local transport, credentials, authentication) and `src/libgit2/streams/` (sockets, TLS), and with them
  `deps/llhttp`, `deps/ntlmclient` and `deps/winhttp`. libgit2's own tables still name thirteen things from those
  folders (`libgit2.c`, `settings.c`, `transport.c`), so `libgit2-coral/no_network.c` defines them: start-up steps
  that do nothing, option variables, and transports that fail with "Coral's libgit2 has no network or remote
  transports". The remote machinery above them (`remote.c`, `fetch.c`, `push.c`, `clone.c`, `proxy.c`, `net.c`,
  which only parses URLs) is still compiled, because other files call into it, and ends at those failures.
- **`src/util/unix/process.c`**, the one file that starts a program (`fork`, `execve`). Only the SSH transport that
  runs OpenSSH used it.
- **xdiff** (`deps/xdiff/*.c`): line-by-line diff and merge. It is under the LGPL 2.1 or later with no linking
  exception (below), so none of it is built. `libgit2-coral/no_xdiff.c` defines the two functions libgit2 calls,
  `xdl_diff` and `xdl_merge`, and both fail: no patches, no blame, no merge of file contents. `GitStore` compares
  trees itself and needs none of them.
- **Bundled zlib, PCRE and the other hash backends:** the system's are used (below).
- Windows code, the `git2` command line tool, tests, examples, fuzzers, docs, and every cmake file.

**Fact, and checked by every build:** the library asks the system for no `fork`, `exec*`, `posix_spawn`, `system`,
`popen`, `dlopen`, `socket`, `connect`, `getaddrinfo`, `send` or `recv`. The `git2` target ends with a script phase,
`scripts/libgit2-check.sh --imports <libgit2.a>`, that reads the built library's imports (`nm -u`, every
architecture) and fails the build on any of them, so a file that a later update adds under the target's `**/*.c`
cannot bring one in unnoticed. (A build phase and not a test: it runs in Release too, on the library the app links,
and needs no path from a test to the build folder. Tried on a library made to call `fork`, `execve` and `socket`:
it stops with their names.) **Fact (search of the kept sources):** no file reads `core.fsmonitor`, `core.hooksPath`, `commit.gpgsign`, `gpg.program`,
`core.sshCommand`, `core.editor`, `core.pager`, `credential.helper`, `filter.<name>.clean`, `.smudge` or `.process`,
or `diff.<name>.textconv` or `.command`; "hooks" appears only as the folder a new repository is given and one path
name; and the only filters are the two built in (`crlf`, `ident`), which run in the process. So libgit2 as built here
runs no hook and no command, whatever a config says. `CoralTerminalTests/GitStoreTests` shows the same from outside.

## Coral's own files (`vendor/libgit2-coral/`)

- `git2_features.h`: what cmake would generate, as cmake wrote it (next section).
- `no_network.c`, `no_xdiff.c`: the stand-ins above. Each includes libgit2's own declarations of what it defines, so
  a changed signature stops the build, and a new name the library asks for stops the app's link.
- `coral_git2.h`, `coral_git2.c`, `module.modulemap`: libgit2's public headers as the Swift module `CGit2`, plus
  `git2/sys/repository.h` (to give a repository a config and an object store of `GitStore`'s making), with two plain
  functions over `git_libgit2_opts`, which is variadic and so can't be called from Swift.

## How `GitStore` uses it (decided 2026-11-12, after the code and security reviews)

libgit2 is only as safe as the folder it is pointed at: it follows links, waits on pipes and maps packs into memory.
So `GitStore` gives it very little.

- **The git dir is Coral's own and never inside the work tree** (nor the work tree inside it; real paths compared).
  A `.git` in the work tree is someone else's: never opened, never recorded, never removed. No index is written,
  read or deleted.
- **The git dir is walked before it is opened, before a repository is made in it, and again before every commit**,
  by open folders, never following a link and never opening anything but a folder (so a pipe is never waited on).
  It refuses:
  - anything that is not a plain file with one name or a real folder, owned by this user. That covers a link as
    `config`, `HEAD`, `objects`, `refs`, `refs/heads`, the branch, a reflog or an object, a hard link, a pipe;
  - what only another git leaves: `commondir`, `gitdir`, `packed-refs`, `shallow`, `info/grafts`, a `logs` folder,
    and anything at all in `objects/pack` or `objects/info` (packs, their indexes, a multi-pack index, a commit
    graph, alternates). `.DS_Store` is let be.
- **Coral makes the repository itself**: `objects`, `refs/heads`, `HEAD` and `config`, written with its own checked
  writes. libgit2's `git_repository_init` (a template, a config written through whatever is there) is never called.
  `HEAD` and `config` are put back as Coral writes them before every open, so the config libgit2 reads while it
  opens the folder is three fixed lines.
- **The repository's config is never used.** After the open the repository is given an empty config held in memory
  (`git_repository_set_config`): `include.path`, `core.logAllRefUpdates` and the rest of a `config` file mean
  nothing. With that and a bare open, libgit2 writes no reflog.
- **Loose objects only.** The repository is given an object store with libgit2's loose backend and nothing else
  (`git_odb_new`, `git_odb_backend_loose`, `git_repository_set_odb`): no pack reader, no alternates, no commit
  graph, so nothing is mapped into memory whatever turns up later. Before any object is read its file is looked at
  without being opened (plain, one name, this user's), and its size is read from its header before it is loaded.
- **The branch is one file that `GitStore` reads and writes itself**, `refs/heads/main`: libgit2's refs, lock files
  and reflogs are never called (a commit is created with no ref named).
- Never called at all: index, checkout, diff, merge, blame, attributes, ignore rules, filters, remotes, revwalk.

## Build

`git2_features.h` was generated once, on 2026-11-12, with cmake 4.4.4 from a throwaway Python venv (cmake is not
installed on the Mac and is not needed to build), Xcode 26.5, configure only:

```
cmake -S libgit2-1.9.7 -B out \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF -DBUILD_FUZZERS=OFF \
  -DUSE_THREADS=ON -DUSE_NSEC=ON -DUSE_HTTPS=OFF -DUSE_SSH=OFF -DUSE_NTLMCLIENT=OFF -DUSE_GSSAPI=OFF \
  -DUSE_SHA1=CollisionDetection -DUSE_SHA256=CommonCrypto -DUSE_HTTP_PARSER=builtin -DREGEX_BACKEND=regcomp_l \
  -DUSE_BUNDLED_ZLIB=OFF -DUSE_ICONV=ON \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64"
cp out/gen_headers/git2_features.h terminal/vendor/libgit2-coral/
```

What it says: threads on; 64-bit (both architectures, so one header serves both); nanosecond file times; SHA1 by
sha1dc, with collision detection; SHA256 by CommonCrypto; regular expressions by the system's `regcomp_l`; the
system's zlib; iconv on; no HTTPS, SSH, NTLM or GSSAPI. Two lines mean less than they say: `GIT_HTTPPARSER_BUILTIN`
is set because cmake has no "none" (no HTTP code is built, so nothing reads it), and `GIT_RAND_GETENTROPY` is off
because cmake's test, in strict C90, doesn't see `getentropy` (the seed then comes from `/dev/urandom`). The public
`include/git2/experimental.h` is the release's own file, with SHA256 repositories off.

The `git2` target in `project.yml` then builds it the way libgit2's cmake would: C90 (`-std=c89`), `-D_GNU_SOURCE`,
hidden symbols, sha1dc's three defines, libgit2's include order, no header map (libgit2 has two `posix.h` and two
`map.h`) and no clang modules (with them on, a struct of xdiff's met the system's `<search.h>`; kept off so includes
mean what they mean in libgit2's own build). Its files are compiled `-O2 -w` in every configuration, as QuickJS is.
Not carried over: cmake's `-D_DEBUG` in Debug builds, which no kept file reads.

The app links `libgit2.a`, `libz` and `libiconv`.

**Nothing of libgit2 leaves the app (Fact, 2026-11-12, `nm -gU`).** libgit2's headers mark its public functions for
export whatever the target's visibility setting says, and they did show as exported (1,691 `git_*` names in a Debug
build). The app's link now carries `-unexported_symbol` for `_git_*`, `_giterr_*`, `_xdl_*` and `_coral_git_*`:
none is exported from the Debug or the Release app.

**zlib, as linked (Fact, 2026-11-12, `nm -m` on the Debug and Release apps):** libgit2 is compiled against the
system's `zlib.h`, but in the app its nine zlib functions (`inflate`, `deflate`, `crc32` and their kin) bind to the
zlib 1.3.1 that GhosttyKit's archive already carries, because the linker takes the first definition it meets and the
archive comes first. Nothing is taken from `/usr/lib/libz.1.dylib`, which is linked so the build doesn't depend on
that. Putting `libz` before GhosttyKit would move Ghostty's own code to the system's zlib too, so the order stays.
iconv does come from the system (`/usr/lib/libiconv.2.dylib`).

**Release builds until History calls `GitStore` (Fact, 2026-11-12):** nothing in the app uses `GitStore` yet, so the
optimizer drops most of it and the linker takes only the libgit2 members its leftovers name. `_git_repository_free`,
the evidence in `acknowledgements.json`, is there either way.

## License

libgit2 is under the GNU General Public License, version 2, with this exception, quoted from `libgit2/COPYING`:

> In addition to the permissions in the GNU General Public License,
> the authors give you unlimited permission to link the compiled
> version of this library into combinations with other programs,
> and to distribute those combinations without any restriction
> coming from the use of this file.  (The General Public License
> restrictions do apply in other respects; for example, they cover
> modification of the file, and distribution when not linked into
> a combined executable.)

So Coral Terminal may link it as built from unmodified files, which is one more reason never to edit one: a changed
file would have to be published under the GPL. About lists it (`Resources/Acknowledgements/libgit2.txt`: a few lines
of Coral's, then `COPYING` whole; `libgit2-check.sh` checks the two still match).

Not everything in the release is under those terms. What matters here:

- **xdiff is LGPL 2.1 or later** (every file in `deps/xdiff` but `git-xdiff.h` says so in its header; `COPYING` does
  not mention it). Linked statically into a closed app, it would ask for what the LGPL asks: a way for the person to
  relink the app with a changed xdiff. Coral avoids LGPL code in the app for that reason (`vendor/GHOSTTY.md`, libintl),
  so no xdiff code is built. One of its headers, `xdiff.h`, is kept and included, for the types and constants
  libgit2's own files are written against. **Believed, not legal advice:** that is the use section 5 of the LGPL
  leaves unrestricted (data structure layouts, constants, no functions). **Fact (`nm` on the Release app):** the only
  `xdl_` symbols in the app are the two stand-ins from `no_xdiff.c`.
- Built in under their own, permissive terms, all in `COPYING`: sha1dc (MIT), wildmatch (BSD), xoroshiro256**
  (public domain), the `basename` function (BSD, Android).
- Named by `COPYING` and **not** built in: bundled zlib, PCRE, the winhttp files (LGPL), ntlmclient, llhttp, Clar,
  the RFC 6234 SHA256.

## Known in this version

- **libgit2 maps pack, index and packed-refs files into memory**, and a file cut short under it kills the process (a
  bus error). `GitStore` never lets it open one: see above. This is why a git dir another git has packed (`git gc`)
  is refused rather than read.
- **Loose objects are parsed by C code**, and each is one file for ever: `GitStore` never packs, and its walk of
  the git dir before a commit looks at every object file, so both grow with the history (about one `fstatat` per
  object per commit). **Believed** fine for years of use; look again if a history passes some hundred thousand
  objects.
- **Between the walk and libgit2's own writes there is a gap.** Someone who can write the git dir can still swap a
  folder for a link in it. The walk makes that a race to win during one commit, not a file to leave lying.
- **Opening still reads `config`** (three fixed lines by then) and checks that `HEAD` is there.

Check these again on every update.

## Updating

1. Read the release notes and security advisories since the pin.
2. `scripts/libgit2-check.sh --update <tag> <sha256>`, then set `tag` and `sha` in the script and the pin above.
3. If the script says `git2_features.h.in` changed: generate `git2_features.h` again with the cmake line above (a
   venv in a scratch folder, `pip install cmake`, configure only), compare it with the old one, and set
   `features_in` in the script.
4. Build. A missing include means a new file to copy from the release, at the same path. A missing symbol at the
   app's link means a new name for `no_network.c` or `no_xdiff.c`: read what it is before standing in for it.
5. Look again at the facts under "What is left out": the build itself fails on a process or socket call, so read
   what it names; run the search for config names that would run something; look at how the app's zlib is bound
   and at `nm -gU` on the app (no `git_*`).
6. Check `Resources/Acknowledgements/libgit2.txt`: its first lines say which bundled code Coral carries.
7. Run `CoralTerminalTests/GitStoreTests` and `scripts/libgit2-check.sh`.
