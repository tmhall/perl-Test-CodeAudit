use strict;
use warnings;

use Test::More tests => 9;

use Errno qw(EACCES);
use File::Spec;
use File::Temp qw(tempdir);
use Test::Builder::Tester;

use Test::CodeAudit;

# The TAP that ok_code_audit prints. Calls stay on one line so the line
# number in "Failed test ... at" is exact on every Perl.

# Under TEST_VERBOSE, as with prove -v, ok_code_audit adds a note this exact
# output does not expect
delete $ENV{TEST_VERBOSE};

my @repo  = ( root => 'fixtures/repo' );
my $temp  = qr/File::Temp/;
my $shown = qr/File::Temp/m;                                    # the pattern as matched, with /m added
my $p     = sub { File::Spec->catfile( split m{/}, shift ) };

test_out('ok 1 - clean');
my $ok = ok_code_audit( @repo, name => 'clean', pattern => qr/never appears anywhere/, directory => 'lib' );
test_test('a passing audit prints only ok');
ok( $ok, 'and returns true' );

test_out("ok 1 - code audit: ${\ qr/never appears anywhere/ }");
ok_code_audit( @repo, pattern => qr/never appears anywhere/, directory => 'lib' );
test_test('without a name, the test is named for the pattern');

test_out('ok 1 - code audit: 2 rules');
ok_code_audit( @repo, rules => [ { pattern => qr/never appears/ }, { pattern => qr/nor does this/ } ], directory => 'lib' );
test_test('without a name, a rules audit is named for how many rules it has');

test_out('not ok 1 - no File::Temp');
test_fail(+1);
$ok = ok_code_audit( @repo, name => 'no File::Temp', pattern => $temp, directory => 'lib', include_exts => ['pm'] );
test_diag( "  2 of 3 files under lib match $shown:", '    ' . $p->('lib/Dirty.pm'), '    ' . $p->('lib/Legacy/Old.pm') );
test_test('a failing audit lists the matching files');
ok( !$ok, 'and returns false' );

test_out('not ok 1 - temp dirs');
test_fail(+1);
ok_code_audit(
    @repo,
    name         => 'temp dirs',
    directory    => 'lib',
    include_exts => ['pm'],
    rules        => [ { name => 'File::Temp', pattern => $temp }, { name => 'debugger', pattern => qr/\$DB::single/ } ]
);
test_diag(
    '  2 of 3 files under lib match 1 or more of 2 rules:',
    '    ' . $p->('lib/Dirty.pm') . ': File::Temp; debugger',
    '    ' . $p->('lib/Legacy/Old.pm') . ': File::Temp'
);
test_test('rules name what each file broke');

SKIP: {
    my $unreadable_dir = tempdir( CLEANUP => 1 );
    my $unreadable     = File::Spec->catfile( $unreadable_dir, 'Secret.pm' );
    open my $fh, '>', $unreadable or die "cannot create $unreadable: $!";
    close $fh or die "cannot close $unreadable: $!";
    chmod 0000, $unreadable or die "cannot chmod $unreadable: $!";
    skip 'an unreadable file stays readable here, as for root or on Windows', 1 if -r $unreadable;

    my $permission_denied = do { local $! = EACCES; "$!" };
    test_out('not ok 1 - problem');
    test_fail(+1);
    ok_code_audit( root => $unreadable_dir, name => 'problem', pattern => $temp, directory => '.' );
    test_diag("  cannot read Secret.pm: $permission_denied");
    test_test('a problem is reported as a diagnostic');
}

# A helper that raises $Test::Builder::Level reports its own caller's line,
# and relative roots resolve from that caller's file
sub audit_helper {
    my @args = @_;
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    return ok_code_audit( @args, root => 'fixtures/repo', directory => 'lib', include_exts => ['pm'] );
}

test_out('not ok 1 - through a helper');
test_fail(+1);
audit_helper( name => 'through a helper', pattern => qr/\$DB::single/ );
test_diag( "  1 of 3 files under lib match ${\ qr/\$DB::single/m }:", '    ' . $p->('lib/Dirty.pm') );
test_test('a helper raising $Test::Builder::Level reports its caller');
