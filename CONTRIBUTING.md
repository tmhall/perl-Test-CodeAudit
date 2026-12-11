# Contributing

Every change starts from a GitHub issue, and every branch and commit names it.

## Branches

Name the branch `issue-<number>-<short-name>`, using lowercase letters, digits and hyphens:

```
issue-2-require-issue-references
```

The issue must exist and be open. If the work follows up on a closed issue, reopen it or open a new one.

## Commits

Start every commit subject with `Issue #<number> `, using the branch's issue number, followed by the summary:

```
Issue #2 Add the issue-reference check
```

`fixup!`, `squash!` and `amend!` prefixes are fine (`fixup! Issue #2 Add the issue-reference check`), so `git commit --fixup` and `git rebase --autosquash` work as usual. Merge commits are exempt.

## Pull requests

Start the description with `Closes #<number>` so the issue closes on merge; the pull request template does this for you. The `issue-reference` check fails a pull request whose branch or commits break the rules above, and warns when `Closes #<number>` is missing.

Each push runs the tests on every supported Perl on Linux and the latest on Windows. Once the pull request is reviewed, turn on auto-merge, and GitHub merges it when the `all-tests`, `lint` and `issue-reference` checks pass:

```bash
gh pr merge --auto --merge
```

## Versions and Changes

Every pull request bumps `$VERSION` in `lib/Test/CodeAudit.pm` by 0.001 (0.011, 0.012 and so on) and adds an entry to the top of `Changes` naming the new version, the date and the issue:

```
0.012  <date of the merge>
    [Added]
      - What changed, for someone upgrading (#<issue>)
```

Each entry goes under one or more category headings, most important to users first. Pick the category when filing the issue:

- `[Incompatible]`: something that worked before no longer does, such as a renamed argument.
- `[Added]`: a new argument, function or supported platform.
- `[Changed]`: different behavior, output or documentation that breaks nothing.
- `[Fixed]`: a bug fix.
- `[Internal]`: refactors, tests, tooling and CI, with no effect a user can see.

`xt/changes.t` fails when the current version has no entry, or any entry, in any version, isn't under one of these headings.

Versions are plain decimals, with no underscore development versions. 1.0 waits until the interface is stable.

## Tests

Tests show how the module behaves, so they use only its public interface: they call `code_audit_ok` and check what it reports, never private subs or internal data. `xt/self-audit.t` fails a test file that calls a `Test::CodeAudit::_` sub.

- Test::Tester's `run_tests` captures a call's result (ok, name and diagnostics) for assertions.
- Test::Script runs a test script written into a temporary directory, for behavior that depends on where the calling file is, such as finding the root.
- Test::Builder::Tester checks the exact TAP a user sees.

Every test file declares its plan with `tests => N`; `xt/self-audit.t` fails one that uses `done_testing`.

## Formatting

Perl code is formatted with perltidy using the repository's `.perltidyrc`. Perl files are `*.pm`, `*.pl`, `*.t` and `*.PL`; fixtures under `t/fixtures/` are left alone. perltidy's output changes between releases, so install the version CI uses, which `tools/tidy-check --version` prints:

```bash
cpanm Perl::Tidy@$(tools/tidy-check --version)
```

Tidy files in place from the repository root:

```bash
perltidy -b -bext=/ lib/Test/CodeAudit.pm
```

`tools/tidy-check` lists every tracked Perl file that is not tidy. The `lint` check runs it on pull requests.

## Perl::Critic

Perl code must pass perlcritic with the repository's `.perlcriticrc`, on the same files as perltidy. New releases of Perl::Critic, or of the B::Keywords and PPI it uses, change its results, so install the versions CI uses, which `tools/critic-check --pins` prints:

```bash
cpanm $(tools/critic-check --pins)
```

`tools/critic-check` lists each violation with its file, line and policy. Fix the code, or change `.perlcriticrc` in the same pull request when a policy does not fit, with a comment saying why. The `lint` check runs it on pull requests, after the perltidy check.

## Local hooks

Catch mistakes before pushing by enabling the repository's hooks once per clone:

```bash
git config core.hooksPath .githooks
```

The `commit-msg` hook applies the same commit rules locally, taking the issue number from the branch name, including while rewording during a rebase.

The `pre-commit` hook runs `tools/tidy-check --staged` and `tools/critic-check --staged`, which check the staged contents of the Perl files being committed. When perltidy or perlcritic is not installed, it warns, skips that check and lets the commit through.
