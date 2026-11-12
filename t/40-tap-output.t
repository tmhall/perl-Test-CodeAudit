use strict;
use warnings;

use File::Spec;
use Test::Builder::Tester tests => 7;
use Test::More;
use Test::CodeAudit;

# The tests call the module's private subs
## no critic (Subroutines::ProtectPrivateSubs)

# The TAP that ok_code_audit prints. Calls stay on one line so the line
# number in "Failed test ... at" is exact on every Perl.

my @repo  = ( root => 'fixtures/repo' );
my $temp  = qr/File::Temp/;
my $shown = Test::CodeAudit::_with_m($temp);
my $p     = sub { File::Spec->catfile( split m{/}, shift ) };

test_out('ok 1 - clean');
my $ok = ok_code_audit( @repo, name => 'clean', pattern => qr/never appears anywhere/, directory => 'lib' );
test_test('a passing audit prints only ok');
ok( $ok, 'and returns true' );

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

test_out('not ok 1 - problems');
test_fail(+1);
ok_code_audit( @repo, name => 'problems', pattern => $temp, directory => [ 'nope', 'docs' ], include_exts => ['pm'] );
my $nope = File::Spec->catdir(
    Test::CodeAudit::_real(
        File::Spec->rel2abs( $p->('fixtures/repo'), ( File::Spec->splitpath( File::Spec->rel2abs(__FILE__) ) )[1] )
    ),
    'nope'
);
test_diag( "  directory 'nope' does not exist ($nope)", '  no files to audit under nope, docs' );
test_test('problems are listed');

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
test_diag( "  1 of 3 files under lib match ${\ Test::CodeAudit::_with_m(qr/\$DB::single/) }:", '    ' . $p->('lib/Dirty.pm') );
test_test('a helper raising $Test::Builder::Level reports its caller');
