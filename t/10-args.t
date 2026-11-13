use strict;
use warnings;

use Test::Tester tests => 7;

use Carp qw(confess);
use File::Spec;
use Test::More;

use Test::CodeAudit;

# The error messages are long literals, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting)

# A mistake in the arguments is a bug in the test file, so ok_code_audit dies
# instead of recording a result; valid arguments record one. Each group of
# cases below is one subtest, with two tests per case: whether the call dies,
# and either the message or the results it recorded.

my @base = ( directory => 'fixtures/repo/lib', root => '.' );

# Calls ok_code_audit with args. With expected_exception, checks that it dies
# with a message matching it; with expected_results_count, checks that it
# lives and records that many results.
sub ok_code_audit_args_validation {
    my %args = @_;

    my $test_name               = delete $args{test_name} // confess 'test_name is required';
    my $args                    = delete $args{args}      // confess 'args is required';
    my $env_test_codeaudit_root = delete $args{ENV_TEST_CODEAUDIT_ROOT};
    my $expected_exception      = delete $args{expected_exception};
    my $expected_results_count  = delete $args{expected_results_count};

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    local $ENV{TEST_CODEAUDIT_ROOT} = $env_test_codeaudit_root // $ENV{TEST_CODEAUDIT_ROOT};

    local $@ = '';
    my @results;
    my $lived = eval {
        ( undef, @results ) = run_tests( sub { ok_code_audit(@$args) } );
        1;
    };

    if ( defined $expected_exception ) {
        ok( !$lived, "$test_name: dies" );

        # Only the message: the stack trace after it repeats every caller's
        # arguments, expected_exception among them, so it would always match
        my ($message) = split /\n/, $@;
        like( $message, $expected_exception, "$test_name: says why" );
    } else {
        ok( $lived, "$test_name: lives" ) or diag "died: $@";
        is( scalar @results, $expected_results_count, "$test_name: records $expected_results_count result(s)" );
    }

    return;
}

subtest 'ok_code_audit([invalid args])' => sub {
    my @cases = (
        {   test_name          => 'odd argument list',
            args               => ['pattern'],
            expected_exception => qr/name => value pairs/,
        },
        {   test_name          => 'unknown argument',
            args               => [ @base, pattern => qr/x/, colour => 'red' ],
            expected_exception => qr/unknown argument\(s\): colour/,
        },
        {   test_name          => 'old test_name argument',
            args               => [ @base, test_name => 'x', pattern => qr/x/ ],
            expected_exception => qr/unknown argument\(s\): test_name/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, rules => ?, ...)' => sub {
    my @cases = (
        {   test_name          => 'pattern and rules',
            args               => [ @base, pattern => qr/x/, rules => [ { pattern => qr/y/ } ] ],
            expected_exception => qr/give pattern or rules, not both/,
        },
        {   test_name          => 'neither pattern nor rules',
            args               => [@base],
            expected_exception => qr/pattern or rules is required/,
        },
        {   test_name          => 'string pattern',
            args               => [ @base, pattern => 'x' ],
            expected_exception => qr/pattern must be a Regexp/,
        },
        {   test_name          => 'undef pattern',
            args               => [ @base, pattern => undef ],
            expected_exception => qr/pattern must be a Regexp/,
        },
        {   test_name          => 'rules hash',
            args               => [ @base, rules => {} ],
            expected_exception => qr/rules must be a non-empty array reference/,
        },
        {   test_name          => 'empty rules',
            args               => [ @base, rules => [] ],
            expected_exception => qr/rules must be a non-empty array reference/,
        },
        {   test_name          => 'rule not a hash',
            args               => [ @base, rules => ['x'] ],
            expected_exception => qr/rules->\[0\] must be a hash reference/,
        },
        {   test_name          => 'rule with unknown key',
            args               => [ @base, rules => [ { pattern => qr/x/ }, { pattern => qr/y/, flags => 'i' } ] ],
            expected_exception => qr/rules->\[1\] has unknown key\(s\): flags/,
        },
        {   test_name          => 'rule without pattern',
            args               => [ @base, rules => [ { name => 'x' } ] ],
            expected_exception => qr/rules->\[0\] needs a pattern that is a Regexp/,
        },
        {   test_name          => 'rule with string pattern',
            args               => [ @base, rules => [ { pattern => 'x' } ] ],
            expected_exception => qr/rules->\[0\] needs a pattern that is a Regexp/,
        },
        {   test_name          => 'rule name not a string',
            args               => [ @base, rules => [ { pattern => qr/x/, name => [] } ] ],
            expected_exception => qr/rules->\[0\] name must be a string/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit(directory => ?, exclude_paths => ?, ...)' => sub {
    my @cases = (
        {   test_name          => 'no directory argument',
            args               => [ pattern => qr/x/ ],
            expected_exception => qr/directory is required/,
        },
        {   test_name          => 'directory hash',
            args               => [ pattern => qr/x/, directory => {} ],
            expected_exception => qr/directory must be paths/,
        },
        {   test_name          => 'empty directory list',
            args               => [ pattern => qr/x/, directory => [] ],
            expected_exception => qr/directory must not be an empty list/,
        },
        {   test_name          => 'empty directory',
            args               => [ pattern => qr/x/, directory => '' ],
            expected_exception => qr/directory must not contain an empty path/,
        },
        {   test_name          => 'empty directory in a list',
            args               => [ pattern => qr/x/, directory => [''] ],
            expected_exception => qr/directory must not contain an empty path/,
        },
        {   test_name          => 'a directory that does not exist, even among others that do',
            args               => [ pattern => qr/x/, root => '.', directory => [ 'fixtures/repo/lib', 'fixtures/repo/nope' ] ],
            expected_exception => qr/directory 'fixtures\/repo\/nope' does not exist/,
        },
        {   test_name          => 'a file given as a directory',
            args               => [ pattern => qr/x/, root => '.', directory => 'fixtures/repo/lib/Dirty.pm' ],
            expected_exception => qr/directory 'fixtures\/repo\/lib\/Dirty\.pm' is not a directory/,
        },
        {   test_name          => 'exclude_paths hash',
            args               => [ @base, pattern => qr/x/, exclude_paths => [ {} ] ],
            expected_exception => qr/exclude_paths must be paths/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit(include_exts => ?, exclude_exts => ?, ...)' => sub {
    my @cases = (
        {   test_name          => 'include and exclude extensions',
            args               => [ @base, pattern => qr/x/, include_exts => ['pm'], exclude_exts => ['t'] ],
            expected_exception => qr/give include_exts or exclude_exts, not both/,
        },
        {   test_name          => 'include_exts string',
            args               => [ @base, pattern => qr/x/, include_exts => 'pm' ],
            expected_exception => qr/include_exts must be a non-empty array reference/,
        },
        {   test_name          => 'empty exclude_exts',
            args               => [ @base, pattern => qr/x/, exclude_exts => [] ],
            expected_exception => qr/exclude_exts must be a non-empty array reference/,
        },
        {   test_name          => 'extension with a slash',
            args               => [ @base, pattern => qr/x/, include_exts => ['p/m'] ],
            expected_exception => qr/include_exts must contain extension strings/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit(name => ?, ...)' => sub {
    my @cases = (
        {   test_name          => 'name not a string',
            args               => [ @base, pattern => qr/x/, name => [] ],
            expected_exception => qr/name must be a string/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit(root => ?, ...)' => sub {
    my @cases = (
        {   test_name          => 'root list',
            args               => [ pattern => qr/x/, directory => 'lib', root => [ '.', '..' ] ],
            expected_exception => qr/root must be a single path/,
        },
        {   test_name          => 'a root that does not exist',
            args               => [ pattern => qr/x/, directory => 'lib', root => 'fixtures/missing' ],
            expected_exception => qr/root '[^']*fixtures.missing' is not a directory/,
        },
        {   test_name               => 'relative TEST_CODEAUDIT_ROOT',
            args                    => [ pattern => qr/x/, directory => 'lib' ],
            ENV_TEST_CODEAUDIT_ROOT => 'relative/root',
            expected_exception      => qr/TEST_CODEAUDIT_ROOT must be an absolute path/,
        },
        {   test_name               => 'a TEST_CODEAUDIT_ROOT that does not exist',
            args                    => [ pattern => qr/x/, directory => 'lib' ],
            ENV_TEST_CODEAUDIT_ROOT => File::Spec->catdir( File::Spec->rootdir, 'no', 'such', 'root' ),
            expected_exception      => qr/root '[^']*no.such.root' is not a directory/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};

subtest 'ok_code_audit([valid args])' => sub {
    my @cases = (
        {   test_name              => 'a pattern that matches nothing',
            args                   => [ @base, pattern => qr/never appears anywhere/ ],
            expected_results_count => 1,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_args_validation(%$_) for @cases;
};
