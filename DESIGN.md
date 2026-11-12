# Test::CodeAudit — Design Document

> **Temporary file.** The design is tracked in issue #1. Issue #4 implements it and removes this file once `Test::CodeAudit` and its POD exist; the POD then becomes the user documentation, and issue #1 keeps the design record.

Status: design agreed, not yet implemented (2026-11-11).

## Overview

Test::CodeAudit is a lightweight test module for grep-style code audits: `ok_code_audit` searches chosen directories for a pattern and fails the test if the pattern turns up. It is a quick alternative to Perl::Critic for checks that are really just "this string must not appear in this part of the codebase".

Perl::Critic remains the right tool for parsing-based analysis, but it is heavier to configure and slower to run. Test::CodeAudit sits beside it, not on top of it: it has no dependency on Perl::Critic and needs only core modules.

Each pattern runs against a file's whole text, so one regex can express a ban (`\$Data::Dumper::` set without `local`), a ban with an opt-out comment (`fork()` unless the line says `# safe_fork exception`), or a requirement (every Perl script must `use Process::ScriptLedger`). The design recreates an in-house tool the author built at a previous job; its call style is kept so existing audits port with little change.

The repository (`perl-Test-CodeAudit`) has no module code yet; this document is the starting point.

## Goals and non-goals

Goals:

- One exported function, `ok_code_audit`, configured entirely by its arguments and returning true or false, so a test can write `ok_code_audit(...) or diag $why`.
- Argument names follow the original tool where they still fit (`pattern`, `directory`, `include_exts`, `exclude_exts`), so existing audits port with little change. The test's label is called `name`, the usual term in Test::More and Test2, so later test functions in this distribution can share it.
- Relative paths resolve against the repository root, found automatically (normally the nearest `.git` above the test, with fallbacks to build files and the `t/`, `xt/` or `qa/` directory), so a test gives the same result wherever `prove` runs from.
- Exceptions are expressed in the pattern (a lookahead for an opt-out comment) or by excluding extensions or paths; no special comment syntax is built in.
- Built on Test::Builder, so it mixes with Test::More, `done_testing` and subtests.
- Failure output lists every file that matched, so all of them can be fixed in one pass.
- Core modules only; runs on Perl 5.10 and later.

Non-goals:

- No dependency on, or integration with, Perl::Critic.
- No config file: every setting is an argument to the call.
- No parsing of Perl; a pattern is a regex run over each file's text.
- No automatic fixes; it only reports.

## Usage

Each call is one audit and one test result. The explanation for a failure goes in an `or diag` after the call, so it prints only when the audit fails. Patterns need no `/m`; it is added automatically.

```perl
# t/code-audit.t
use Test::More;
use Test::CodeAudit;    # root: nearest .git, or $ENV{TEST_CODEAUDIT_ROOT}

ok_code_audit(
    name         => 'Never use the smartmatch operator in lib/',
    pattern      => qr{^(?=.*~~)(?!\s*#)},
    directory    => 'lib',
    include_exts => [qw(pm pl)],
) or diag <<'EOM';
    Do not use smartmatch. It has been deprecated since Perl 5.38.
EOM

ok_code_audit(
    name          => 'Always use safe_fork() over fork()',
    pattern       => qr{^(?!\s*#)(?!.*safe_fork exception).*\bfork\(\)},
    directory     => [ 'lib', 'bin' ],
    exclude_exts  => [qw(h)],
    exclude_paths => [
        'lib/Legacy',              # whole directory skipped
        'lib/Process/Fork.pm',     # allowed to mention itself
    ],
) or diag 'Use safe_fork(); add "# safe_fork exception" if you truly need fork().';

done_testing;
```

Running `prove -l t/code-audit.t` prints `ok 1 - Never use the smartmatch operator in lib/` when nothing matches, and `not ok` plus the list of matching files when something does.

When one policy can be broken several ways, `rules` groups the patterns under one test and one explanation, and the failure output names the rule each file broke:

```perl
ok_code_audit(
    name      => 'tests make their temp directories with temp_dir',
    directory => 't',
    rules     => [
        {   name    => 'Path::Tiny->tempdir or ->tempfile',
            pattern => qr/\bPath::Tiny\s*->\s*temp(?:dir|file)\b/,
        },
        {   name    => 'tempdir or tempfile imported from Path::Tiny',
            pattern => qr/^\s*use\s+Path::Tiny\b.*\btemp(?:dir|file)\b/,
        },
        {   name    => 'File::Temp',
            pattern => qr/\bFile::Temp\b/,
        },
    ],
) or diag 'Use temp_dir() from our test library instead.';
```

## API

`ok_code_audit(%args)` is exported by default. It records one test result and returns true when no file matched, false otherwise, like Test::More's `ok`.

| Argument | Required | Type | Default | Meaning |
| --- | --- | --- | --- | --- |
| `name` | no | string | `code audit: <pattern>`, or `code audit: <n> rules` | Test name shown in TAP |
| `pattern` | `pattern` or `rules`, not both | `qr//` only | none | Regex run over each file's whole text; `/m` is added if missing. Shorthand for a single unnamed rule |
| `rules` | `pattern` or `rules`, not both | arrayref of hashrefs: `{ pattern => qr//, name => '...' }` | none | Several patterns under one test; a file fails if any rule matches. Each rule's `pattern` is required (`/m` added as usual); its `name` is optional and defaults to the pattern |
| `directory` | yes | path (string or object that stringifies, such as Path::Tiny), or arrayref of paths | none | Where to search, recursively; relative paths resolve against the root. An arrayref searches each in turn and still gives one test result |
| `include_exts` | no | arrayref of strings | none | Scan only files with these extensions; everything else is skipped |
| `exclude_exts` | no | arrayref of strings | none | Scan every file except those with these extensions |
| `exclude_paths` | no | arrayref of paths | none | Files or directories to skip, relative to the root or absolute; a directory is skipped with everything under it |
| `root` | no | path: absolute, or relative to the calling file | detected | Repo root for this call only, overriding `TEST_CODEAUDIT_ROOT` and detection |

Extensions are given with or without the leading dot. With neither `include_exts` nor `exclude_exts`, every file under `directory` is scanned; there is no binary-file detection, so binaries in a searched directory are excluded explicitly.

For a suite-wide root, set the `TEST_CODEAUDIT_ROOT` environment variable to an absolute path; the `root` argument overrides it for a single call.

Argument errors are fatal (`confess`) rather than a failing test, because they are bugs in the test file: both or neither of `pattern` and `rules`, a pattern that is not a `Regexp`, an empty `rules` list, a rule with an unknown key, a missing `directory`, an unknown argument name, or `include_exts` and `exclude_exts` given together. A relative `TEST_CODEAUDIT_ROOT` is fatal for the same reason. New arguments and rule keys added later will always be optional.

## Finding the repo root and matching

Relative `directory` and `exclude_paths` values resolve against the repository root. In a git checkout no configuration is needed: the root is the nearest directory holding `.git`.

The root is the first of these that applies:

1. The `root` argument to this call, for a one-off override. An absolute path is used as given. A relative path resolves against the directory of the **calling file**, so `root => '..'` in `t/code-audit.t` always means the folder above `t/`, wherever `prove` runs from.
2. The `TEST_CODEAUDIT_ROOT` environment variable, for a suite-wide setting (set once in CI, the shell, or `.proverc`). Absolute paths only.
3. **Git rule.** The nearest ancestor of the calling file that contains `.git`, as a directory or a file, so worktrees and submodules work. This is the main rule: `.git` marks a real root and is not fooled by nested `t/` directories.
4. **Build-file rule.** For an unpacked CPAN distribution with no `.git`: the nearest ancestor of the calling file containing `Makefile.PL`, `Build.PL`, `dist.ini`, `cpanfile` or `MANIFEST`.
5. **Test directory rule.** Last resort: the parent of the outermost `t/`, `xt/` or `qa/` directory on the calling file's path.
6. None found: the test fails with a diagnostic asking for `root` or `TEST_CODEAUDIT_ROOT`. This only happens when a relative path needs resolving; all-absolute calls never look for a root.

The calling file is the file that called `ok_code_audit`, found with `caller` and honouring `$Test::Builder::Level`, the same frame the "at t/code-audit.t line 17" failure line names. It is the only reference point: never the current working directory, and never `$0`, which differs when audits are wrapped in a shared helper such as `t/lib/Audits.pm`.

`TEST_CODEAUDIT_ROOT` must be absolute because test files sit at different depths, so a relative value has no single meaning; a relative value is a fatal error. In a shell, `TEST_CODEAUDIT_ROOT=$PWD/...` gives an absolute path. A detected root (steps 3 to 5) is cached per calling directory for the rest of the process.

Matching:

1. `pattern => $re` is turned into `rules => [ { pattern => $re } ]` first, so everything below works on a list of rules.
2. Every rule's `pattern` must be a compiled `Regexp`; anything else is fatal.
3. `/m` is added to each pattern if missing, as the original tool did: `re::regexp_pattern` splits the pattern from its modifiers, and the pattern is rebuilt with `m` added. Other modifiers are kept as written.
4. Each file is read once, whole (`:raw`, no decoding), and tested against every rule with `$text =~ $pattern`. A file that matches any rule goes on the failure list with the names of the rules it matched; where in the file it matched is not reported.

File selection and failure cases:

- Files are found with File::Find under each `directory`, then filtered by `include_exts` or `exclude_exts` and by `exclude_paths`. An excluded directory is not entered at all. Results are sorted so output order is stable.
- Nothing is skipped automatically: no binary detection and no special case for `.git`.
- A `directory` that does not exist fails the test with a diagnostic, so a typo cannot pass silently.
- If no files are left after filtering, the test also fails: an audit of nothing proves nothing.

## Architecture

`ok_code_audit` is one function over a few small private helpers: validate arguments, find the repo root, list and filter files, run the pattern over each file, report through Test::Builder.

```
 Test file                 Argument check               Repo root
 t/code-audit.t calls  ->  dies on bad pattern/rules, -> root arg or env var, else
 ok_code_audit(%args)      no directory, unknown args    .git, build file, or t/
                                                              |
                                                              | absolute paths
                                                              v
 Test::Builder             Pattern matcher              File finder
 one ok / not ok per   <-  reads each file once,    <-  recurses each directory,
 call, plus each           tests every rule (+/m)       applies ext and path filters
 matching file
```

Work flows left to right along the top, then down and back along the bottom; only Test::Builder writes to the TAP stream.

- **Test::Builder integration.** The module uses the shared builder from `Test::Builder->new` and calls `ok` and `diag` on it, with `local $Test::Builder::Level` raised by one, so failures point at the caller's line in the `.t` file.
- **Single module.** Everything lives in `lib/Test/CodeAudit.pm`; helpers such as `_find_repo_root` and `_files_in` are private subs, not separate classes, until the argument list grows enough to need them.
- **Runtime dependencies.** Core only: Test::Builder, Exporter, File::Find, File::Spec, Cwd, Carp.

## Output and diagnostics

A failing call produces one `not ok`, then every matching file, sorted. The caller's own `or diag` explanation follows it. With `pattern`, each line is just a path:

```
not ok 2 - Always use safe_fork() over fork()
#   Failed test 'Always use safe_fork() over fork()'
#   at t/code-audit.t line 17.
#   2 of 143 files under lib, bin match (?^m:^(?!\s*#)(?!.*safe_fork exception).*\bfork\(\)):
#     bin/nightly.pl
#     lib/Worker/Pool.pm
#   Use safe_fork(); add "# safe_fork exception" if you truly need fork().
```

With `rules`, each path is followed by the names of the rules that file broke:

```
not ok 3 - tests make their temp directories with temp_dir
#   Failed test 'tests make their temp directories with temp_dir'
#   at t/code-audit.t line 25.
#   2 of 87 files under t match 1 or more of 3 rules:
#     t/legacy.t: Path::Tiny->tempdir or ->tempfile; File::Temp
#     t/lib/Helper.pm: File::Temp
#   Use temp_dir() from our test library instead.
```

- Paths are relative to the root; no line numbers or matched text. The developer opens each file and searches for the pattern or rule.
- A missing directory, an empty file list or an undetectable root gives a `not ok` with one diagnostic saying which.
- A passing call prints only `ok N - <name>`; under `TEST_VERBOSE=1` it adds a `# note` with the root used and the number of files scanned.

## Testing, packaging and release

Planned repository layout:

```
lib/Test/CodeAudit.pm     exports ok_code_audit and its private helpers
t/00-load.t               module loads, ok_code_audit is exported
t/10-args.t               dies on non-qr pattern, bad rules, unknown or conflicting arguments
t/20-repo-root.t          root arg (absolute and caller-relative), env var, git, build-file and t/ rules
t/25-file-filters.t       include_exts, exclude_exts, exclude_paths (files and dirs)
t/30-matching.t           /m added or kept, /s and /x kept, \A patterns, rules
t/40-tap-output.t         exact ok / not ok and file-list diagnostics
t/fixtures/repo/          a small fake repo with clean and dirty files
xt/self-audit.t           the module audits its own lib/ for $DB::single
```

Testing approach:

1. Fixtures hold clean and dirty files, so each test asserts the exact list of failing files.
2. TAP output is checked with Test::Builder::Tester (core), so the `ok`, `not ok` and diagnostic lines are pinned exactly.
3. Root detection is tested with scripts placed at `t/fixtures/repo/t/deep/dir/`, `.../xt/` and `.../qa/server/`, each expected to resolve to `t/fixtures/repo`.

Packaging: a plain `Makefile.PL` (ExtUtils::MakeMaker), `MIN_PERL_VERSION => '5.010'`, and no non-core runtime dependencies. Target is CPAN release 0.01 once the tests above pass on Perl 5.10 through the current release.

## Decisions

| Topic | Decision |
| --- | --- |
| Purpose | Quick grep-style pattern audit of chosen directories; a lightweight companion to Perl::Critic |
| Function name | `ok_code_audit`, lowercase only, no uppercase alias |
| Package name | `Test::CodeAudit` |
| Configuration | Arguments to each call, plus `TEST_CODEAUDIT_ROOT` for a suite-wide root; no config file |
| Arguments | `name`, `pattern`, `rules`, `directory`, `include_exts`, `exclude_exts`, `exclude_paths`, `root`; more to come later |
| Pattern | Every pattern, alone or in `rules`, must be a `qr//`; `/m` added automatically, no other flags |
| Repo root | `root` argument (absolute, or relative to the calling file), else `TEST_CODEAUDIT_ROOT` (absolute only), else nearest `.git`, else nearest build file, else parent of the outermost `t/`, `xt/` or `qa/` |
| `directory` | One path or an arrayref, relative to the root; an arrayref still gives one test result listing every matching file |
| Extensions | `include_exts` = only these; `exclude_exts` = all but these; neither = all files |
| Exclusions | `exclude_paths`: files or directories, relative to the root or absolute, replacing base-name `exclude_files` and `exclude_rel_dirs` |
| Binary files | No detection; exclude them explicitly |
| Matching | Whole file, tested once; a match is always a failure, and "must contain" rules are written as lookaheads |
| Diagnostics | List every matching file; no line numbers or matched text; with `rules`, each file also names the rules it broke |
| Failure explanation | Caller's `or diag`, as before |
| Perl::Critic | Not a dependency in any form |
| Minimum Perl | 5.10 |

## Open questions

None at present; the design is ready to implement.
