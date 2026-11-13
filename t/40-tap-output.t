use strict;
use warnings;

use Test::More tests => 4;

use Carp qw(confess);
use Errno qw(EACCES);
use File::Spec;
use File::Temp qw(tempdir);
use Test::Builder::Tester;

use Test::CodeAudit;

# The exact TAP that ok_code_audit prints, and what it returns.

# Under TEST_VERBOSE, as with prove -v, ok_code_audit adds a note this exact
# output does not expect
delete $ENV{TEST_VERBOSE};

my @repo = ( root => 'fixtures/repo' );

# Calls ok_code_audit with args and checks the TAP it prints: "ok" named
# expected_name when expected_diag is empty or not given, else "not ok",
# the failure's file and line, and expected_diag's lines. Then checks that
# it returns true if it passed, false if not.
sub ok_code_audit_tap {
    my %args = @_;

    my $test_name     = delete $args{test_name}     // confess 'test_name is required';
    my $args          = delete $args{args}          // confess 'args is required';
    my $expected_name = delete $args{expected_name} // confess 'expected_name is required';
    my $expected_diag = delete $args{expected_diag} // [];

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    my $fails = @$expected_diag > 0;

    # The call stays on the line after test_fail, which names it as where
    # the failure is reported
    test_out( ( $fails ? 'not ok' : 'ok' ) . " 1 - $expected_name" );
    test_fail(+1) if $fails;
    my $returned = ok_code_audit(@$args);
    test_diag(@$expected_diag) if $fails;
    test_test("$test_name: prints");

    if ($fails) {
        ok( !$returned, "$test_name: returns false" );
    } else {
        ok( $returned, "$test_name: returns true" );
    }

    return;
}

subtest 'ok_code_audit(...) that passes prints only ok' => sub {
    my @cases = (
        {   test_name     => 'named by the name argument',
            args          => [ @repo, name => 'clean', pattern => qr/never appears anywhere/, directory => 'lib' ],
            expected_name => 'clean',
        },
        {   test_name     => 'without a name, named for the pattern',
            args          => [ @repo, pattern => qr/never appears anywhere/, directory => 'lib' ],
            expected_name => "code audit: ${\ qr/never appears anywhere/ }",
        },
        {   test_name => 'without a name, a rules audit is named for how many rules it has',
            args      =>
                [ @repo, rules => [ { pattern => qr/never appears/ }, { pattern => qr/nor does this/ } ], directory => 'lib' ],
            expected_name => 'code audit: 2 rules',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_tap(%$_) for @cases;
};

subtest 'ok_code_audit(...) that fails prints not ok, where it was called, and what matched' => sub {
    my @cases = (
        {   test_name => 'a pattern lists the matching files',
            args => [ @repo, name => 'no File::Temp', pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_name => 'no File::Temp',
            expected_diag => [
                "  2 of 3 files under lib match ${\ qr/File::Temp/m }:",
                map { '    ' . native_path($_) } qw(lib/Dirty.pm lib/Legacy/Old.pm),
            ],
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
                '    ' . native_path('lib/Dirty.pm') . ': File::Temp; debugger',
                '    ' . native_path('lib/Legacy/Old.pm') . ': File::Temp',
            ],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_tap(%$_) for @cases;
};

subtest 'ok_code_audit(...) with a problem prints it as a diagnostic' => sub {
    my $unreadable_dir = tempdir( CLEANUP => 1 );
    my $unreadable     = File::Spec->catfile( $unreadable_dir, 'Secret.pm' );
    open my $fh, '>', $unreadable or die "cannot create $unreadable: $!";
    close $fh or die "cannot close $unreadable: $!";
    chmod 0000, $unreadable or die "cannot chmod $unreadable: $!";
    plan skip_all => 'an unreadable file stays readable here, as for root or on Windows' if -r $unreadable;

    my $permission_denied = do { local $! = EACCES; "$!" };
    my @cases             = (
        {   test_name     => 'an unreadable file',
            args          => [ root => $unreadable_dir, name => 'problem', pattern => qr/File::Temp/, directory => '.' ],
            expected_name => 'problem',
            expected_diag => ["  cannot read Secret.pm: $permission_denied"],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_tap(%$_) for @cases;
};

subtest 'ok_code_audit(...) through a helper that raises $Test::Builder::Level' => sub {
    plan tests => 1;

    # The failure is reported at this file's line that called the helper,
    # not inside the helper, and the relative root resolves from this file
    test_out('not ok 1 - through a helper');
    test_fail(+1);
    ok_code_audit_with_raised_level( @repo, name => 'through a helper', pattern => qr/\$DB::single/, directory => 'lib' );
    test_diag( "  1 of 4 files under lib match ${\ qr/\$DB::single/m }:", '    ' . native_path('lib/Dirty.pm') );
    test_test('reports the line that called the helper');
};

# A custom tester, as a test suite might write one: it passes its arguments
# to ok_code_audit and raises $Test::Builder::Level, so failures are
# reported at its caller
sub ok_code_audit_with_raised_level {
    my @args = @_;
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    return ok_code_audit(@args);
}

# A relative path written with /, in the platform's form, as the
# diagnostics show it
sub native_path {
    my ($relative) = @_;
    return File::Spec->catfile( split m{/}, $relative );
}
