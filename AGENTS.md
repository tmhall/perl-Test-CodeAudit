# AGENTS.md

Test::CodeAudit: grep-style code audits as ordinary tests. `code_audit_ok`
searches files for a pattern and fails, listing every file that matches.
Released on CPAN as `Test-CodeAudit`; the repository is
`tmhall/perl-Test-CodeAudit`. The whole module is `lib/Test/CodeAudit.pm`.

## Tests and lint

```
prove -l t
prove -l xt
tools/tidy-check
tools/critic-check
```

CI runs all four, and also checks that the branch and each commit name an
issue (`issue-<n>-<name>`, `Issue #<n> ...`), and that no such issue has
shipped in an earlier release: more work on one that has goes in a new issue.
`xt/changes.t` needs CPAN::Changes. CI tests every Perl from 5.8 to the
latest on Linux, and 5.24 and the latest on Windows; `xt` runs on the latest Linux Perl only. A test
run that passes but writes to stderr fails CI. CI also runs `make distcheck`
and `make disttest`.

## Pitfalls

- **Perl 5.8.1 and up.** No `//`, `say` or `use parent`. `re::is_regexp` and
  `regexp_pattern` don't exist on 5.8, so the module has stand-ins for them.
  `Makefile.PL` gives MakeMaker before 6.68 meta-spec 1.4, since meta-spec 2
  drops every prerequisite from its MYMETA, and folds `TEST_REQUIRES` into
  `PREREQ_PM` before 6.64; keep both.
- **`MANIFEST` is kept by hand.** A new file goes in `MANIFEST` or
  `MANIFEST.SKIP`, or the `distcheck` step fails.
- **Tests use only `code_audit_ok` and what it reports.** `xt/self-audit.t`
  fails a test file that calls a `Test::CodeAudit::_` sub. The one exception,
  a shared list such as `_ROOT_MARKERS`, is marked
  `## no critic (Subroutines::ProtectPrivateSubs)`. It also requires a
  `tests => N` plan (no `done_testing`), `use strict` and `use warnings` in
  every test file, and test helpers in `t/lib` under `Local::`.
- **Test tools.** Test::Tester's `run_tests` for a result and its
  diagnostics, Test::Script for behavior that depends on where the calling
  file is, Test::Builder::Tester for exact TAP. `t/lib/Local/Diag.pm` parses
  the files a failure lists; `t/lib/Local/Script.pm` runs a script in a
  temporary directory.
- **`t/fixtures/` is sample code** that the tests search. It is not tidied or
  critiqued, and changing it changes what the tests see.
- **The calling file matters.** `code_audit_ok` skips the test file that
  calls it and, with `find_root`, searches above it. Defaults from the import
  reach it through `goto &code_audit_ok`, so no frame is added; keep it that
  way.
- **File systems differ.** `exclude_paths` matches by device and inode, or by
  real path on a Windows Perl with no inodes. Its tests spell names in
  another case or Unicode normalization, and skip where the file system
  can't make such a name.
- **`lib/.perlcrc`** is perlc's configuration for this repository.
  `MY::libscan` in `Makefile.PL` keeps it from being installed.
- **`README.md`** repeats the POD's description and SYNOPSIS by hand; change
  them together.

## Settled decisions

Don't propose changing these.

- Relative paths resolve against the current directory; finding the root is
  opt-in, with `find_root` (#118).
- Defaults go on the import, `code_audit_ok => { ... }`, and only for the
  arguments that say what to search; `-find_root` is gone (#154).
  `TEST_CODEAUDIT_FIND_ROOT` stays (#142).
- Files are decoded before matching: BOM, else UTF-8, else Latin-1, with the
  BOM and CRLF kept (#65).
- Binary files are searched; leave them out with `exclude_exts` (#66).
- Version-control directories and the calling file are never searched
  (#23, #20).
- A rule without a name is shown as its pattern; name it to keep a secret out
  of the log (#80).
- The root-finding lists are private (#82).
- Minimum Perl is 5.8.1 (#105).
