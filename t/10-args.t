use strict;
use warnings;

use Test::Tester tests => 56;

use Test::More;

use Test::CodeAudit;

# The error messages are long literals, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting)

# A mistake in the arguments is a bug in the test file, so ok_code_audit dies
# instead of recording a result. run_tests catches the result a call records,
# in case it does not die.
my @base = ( directory => 'fixtures/repo/lib', root => '.' );

sub dies_like {
    my ( $args, $expected, $name ) = @_;
    local $@ = '';
    my $lived = eval {
        run_tests( sub { ok_code_audit(@$args) } );
        1;
    };
    ok( !$lived, "$name: dies" );
    like( $@, $expected, "$name: says why" );
    return;
}

dies_like( ['pattern'], qr/name => value pairs/, 'odd argument list' );
dies_like( [ @base, pattern   => qr/x/, colour  => 'red' ], qr/unknown argument\(s\): colour/,    'unknown argument' );
dies_like( [ @base, test_name => 'x',   pattern => qr/x/ ], qr/unknown argument\(s\): test_name/, 'old test_name argument' );

dies_like(
    [ @base, pattern => qr/x/, rules => [ { pattern => qr/y/ } ] ],
    qr/give pattern or rules, not both/,
    'pattern and rules'
);
dies_like( [@base], qr/pattern or rules is required/, 'neither pattern nor rules' );
dies_like( [ @base, pattern => 'x' ],   qr/pattern must be a Regexp/, 'string pattern' );
dies_like( [ @base, pattern => undef ], qr/pattern must be a Regexp/, 'undef pattern' );

dies_like( [ @base, rules => {} ],    qr/rules must be a non-empty array reference/, 'rules hash' );
dies_like( [ @base, rules => [] ],    qr/rules must be a non-empty array reference/, 'empty rules' );
dies_like( [ @base, rules => ['x'] ], qr/rules->\[0\] must be a hash reference/,     'rule not a hash' );
dies_like(
    [ @base, rules => [ { pattern => qr/x/ }, { pattern => qr/y/, flags => 'i' } ] ],
    qr/rules->\[1\] has unknown key\(s\): flags/,
    'rule with unknown key'
);
dies_like( [ @base, rules => [ { name => 'x' } ] ], qr/rules->\[0\] needs a pattern that is a Regexp/, 'rule without pattern' );
dies_like(
    [ @base, rules => [ { pattern => 'x' } ] ],
    qr/rules->\[0\] needs a pattern that is a Regexp/,
    'rule with string pattern'
);
dies_like(
    [ @base, rules => [ { pattern => qr/x/, name => [] } ] ],
    qr/rules->\[0\] name must be a string/,
    'rule name not a string'
);

dies_like( [ pattern => qr/x/ ],                    qr/directory is required/,                    'missing directory' );
dies_like( [ pattern => qr/x/, directory => {} ],   qr/directory must be paths/,                  'directory hash' );
dies_like( [ pattern => qr/x/, directory => [] ],   qr/directory must not be an empty list/,      'empty directory list' );
dies_like( [ pattern => qr/x/, directory => '' ],   qr/directory must not contain an empty path/, 'empty directory' );
dies_like( [ pattern => qr/x/, directory => [''] ], qr/directory must not contain an empty path/, 'empty directory in a list' );
dies_like( [ @base, pattern => qr/x/, exclude_paths => [ {} ] ], qr/exclude_paths must be paths/, 'exclude_paths hash' );

dies_like(
    [ @base, pattern => qr/x/, include_exts => ['pm'], exclude_exts => ['t'] ],
    qr/give include_exts or exclude_exts, not both/,
    'include and exclude extensions'
);
dies_like(
    [ @base, pattern => qr/x/, include_exts => 'pm' ],
    qr/include_exts must be a non-empty array reference/,
    'include_exts string'
);
dies_like(
    [ @base, pattern => qr/x/, exclude_exts => [] ],
    qr/exclude_exts must be a non-empty array reference/,
    'empty exclude_exts'
);
dies_like(
    [ @base, pattern => qr/x/, include_exts => ['p/m'] ],
    qr/include_exts must contain extension strings/,
    'extension with a slash'
);

dies_like( [ @base, pattern => qr/x/, name => [] ], qr/name must be a string/, 'name not a string' );
dies_like( [ pattern => qr/x/, directory => 'lib', root => [ '.', '..' ] ], qr/root must be a single path/, 'root list' );

{
    local $ENV{TEST_CODEAUDIT_ROOT} = 'relative/root';
    dies_like(
        [ pattern => qr/x/, directory => 'lib' ],
        qr/TEST_CODEAUDIT_ROOT must be an absolute path/,
        'relative TEST_CODEAUDIT_ROOT'
    );
}

# A valid call records one result and does not die
{
    local $@ = '';
    my @results;
    my $lived = eval {
        ( undef, @results ) = run_tests( sub { ok_code_audit( @base, pattern => qr/never appears anywhere/ ) } );
        1;
    };
    ok( $lived, 'a valid call lives' );
    is( scalar @results, 1, 'and records one result' );
}
