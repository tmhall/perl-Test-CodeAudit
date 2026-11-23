# perl-Test-CodeAudit

`Test::CodeAudit` runs grep-style code audits as ordinary tests. Each `code_audit_ok` call searches files and directories for a pattern and fails if any file matches, listing them all. It is a lightweight companion to Perl::Critic: core modules and Path::Tiny only, Perl 5.10 and later.

```perl
use Test::More tests => 1;
use Test::CodeAudit;

code_audit_ok(
    name                => 'Always use safe_fork() over fork()',
    pattern             => qr/^[^#]*\bfork\(\)/,
    unless_line_matches => qr/# safe_fork exception/,
    paths               => [ 'lib', 'bin' ],
) or diag 'Use safe_fork(); add "# safe_fork exception" if you truly need fork().';
```

Relative paths resolve against the repository root (the nearest `.git` above the test file, with fallbacks), so results don't depend on where `prove` runs. The POD covers every argument, `rules` for several patterns under one test, and how the root is found.

## Development

```bash
perl Makefile.PL && make test
```

```bash
prove -lr t xt
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the branch and commit format.
