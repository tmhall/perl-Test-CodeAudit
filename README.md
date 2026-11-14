# perl-Test-CodeAudit

`Test::CodeAudit` runs grep-style code audits as ordinary tests. Each `ok_code_audit` call searches directories for a pattern and fails, listing every matching file, if the pattern turns up. It is a lightweight companion to Perl::Critic: core modules and Path::Tiny only, Perl 5.10 and later.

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

Relative directories resolve against the repository root (the nearest `.git` above the test file, with fallbacks), so results do not depend on where `prove` runs. See the module's POD for every argument, `rules` for grouping several patterns under one test, and the root rules.

## Development

```bash
perl Makefile.PL && make test
```

```bash
prove -lr t xt
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the branch and commit format.
