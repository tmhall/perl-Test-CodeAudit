# perl-Test-CodeAudit

`Test::CodeAudit` runs grep-style code audits as ordinary tests. Each `ok_code_audit` call searches directories for a pattern and fails if any file matches, listing them all. It is a lightweight companion to Perl::Critic: core modules and Path::Tiny only, Perl 5.10 and later.

```perl
use Test::More;
use Test::CodeAudit;

ok_code_audit(
    name         => 'Never use the smartmatch operator in lib/',
    pattern      => qr{^(?=.*~~)(?!\s*#)},
    directory    => 'lib',
    include_exts => [qw(pm pl)],
) or diag 'Do not use smartmatch.';

done_testing;
```

Relative directories resolve against the repository root (the nearest `.git` above the test file, with fallbacks), so results don't depend on where `prove` runs. The POD covers every argument, `rules` for several patterns under one test, and how the root is found.

## Development

```bash
perl Makefile.PL && make test
```

```bash
prove -lr t xt
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the branch and commit format.
