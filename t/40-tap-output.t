use strict;
use warnings;

use Test::More tests => 3;

use Carp qw(confess);
use Test::Builder::Tester;

use Test::CodeAudit;

# Exact TAP code_audit_ok prints, and what it returns.

my @repo = ( root => 'fixtures/repo' );

# Call code_audit_ok with args, check TAP: "ok - expected_name" if no
# expected_diag, else "not ok", failure file and line, expected_diag lines.
# Then returns true if passed, false if not.
sub code_audit_ok_tap {
    my %args = @_;

    my $test_name     = delete $args{test_name}     // confess 'test_name is required';
    my $args          = delete $args{args}          // confess 'args is required';
    my $expected_name = delete $args{expected_name} // confess 'expected_name is required';
    my $expected_diag = delete $args{expected_diag} // [];

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    my $fails = @$expected_diag > 0;

    # Call must stay on line after test_fail(+1), the reported failure line
    test_out( ( $fails ? 'not ok' : 'ok' ) . " 1 - $expected_name" );
    test_fail(+1) if $fails;
    my $returned = code_audit_ok(@$args);
    test_diag(@$expected_diag) if $fails;
    test_test("$test_name: prints");

    if ($fails) {
        ok( !$returned, "$test_name: returns false" );
    } else {
        ok( $returned, "$test_name: returns true" );
    }

    return;
}

subtest 'code_audit_ok(...) that passes prints only ok' => sub {
    my @cases = (
        {   test_name     => 'named by the name argument',
            args          => [ @repo, name => 'clean', pattern => qr/never appears anywhere/, directory => 'lib' ],
            expected_name => 'clean',
        },
        {   test_name     => 'without a name, named for the pattern',
            args          => [ @repo, pattern => qr/never appears anywhere/, directory => 'lib' ],
            expected_name => "code_audit_ok: ${\ qr/never appears anywhere/ }",
        },
        {   test_name => 'without a name, a rules audit is named for how many rules it has',
            args      =>
                [ @repo, rules => [ { pattern => qr/never appears/ }, { pattern => qr/nor does this/ } ], directory => 'lib' ],
            expected_name => 'code_audit_ok: 2 rules',
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_tap(%$_) for @cases;
};

subtest 'code_audit_ok(...) that fails prints not ok, where it was called, and what matched' => sub {
    my @cases = (
        {   test_name => 'a pattern lists the matching files',
            args => [ @repo, name => 'no File::Temp', pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_name => 'no File::Temp',
            expected_diag =>
                [ '  2 of 3 files under lib match the pattern:', map {"    $_"} qw(lib/Dirty.pm:2 lib/Legacy/Old.pm:2), ],
        },
        {   test_name => 'rules name what each file broke',
            args      => [
                @repo,
                name         => 'temp dirs',
                directory    => 'lib',
                include_exts => ['pm'],
                rules        =>
                    [ { name => 'File::Temp', pattern => qr/File::Temp/ }, { name => 'debugger', pattern => qr/\$DB::single/ } ],
            ],
            expected_name => 'temp dirs',
            expected_diag => [
                '  2 of 3 files under lib match 1 or more of 2 rules:',
                '    lib/Dirty.pm:2: File::Temp',
                '    lib/Dirty.pm:3: debugger',
                '    lib/Legacy/Old.pm:2: File::Temp',
            ],
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_tap(%$_) for @cases;
};

subtest 'code_audit_ok(...) through a helper that raises $Test::Builder::Level' => sub {
    plan tests => 1;

    # Failure reported at line calling helper, not inside it; relative root
    # resolves from this file
    test_out('not ok 1 - through a helper');
    test_fail(+1);
    code_audit_ok_with_raised_level( @repo, name => 'through a helper', pattern => qr/\$DB::single/, directory => 'lib' );
    test_diag( '  1 of 4 files under lib match the pattern:', '    lib/Dirty.pm:3' );
    test_test('reports the line that called the helper');
};

# Custom tester, as a suite might write: raises $Test::Builder::Level, so
# failures reported at its caller
sub code_audit_ok_with_raised_level {
    my @args = @_;
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    return code_audit_ok(@args);
}
