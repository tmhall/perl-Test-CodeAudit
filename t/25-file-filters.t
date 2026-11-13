use strict;
use warnings;

use Test::Tester tests => 24;

use Cwd ();
use File::Basename qw(dirname);
use File::Spec;
use Test::More;

use Test::CodeAudit;

# The expected messages are long literals, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting)

# Which files an audit searches: directories, extensions and exclusions.
#
# Fixture tree, t/fixtures/repo:
#   bin/README  bin/tool.pl  docs/guide.md
#   lib/Clean.pm  lib/Dirty.pm  lib/Legacy/Old.pm  lib/Notes.txt
#
# Every file but docs/guide.md and lib/Clean.pm mentions File::Temp, so the
# files a failing audit lists are the files it searched, less those two.

my $fixture = Cwd::abs_path( File::Spec->catdir( dirname( File::Spec->rel2abs(__FILE__) ), 'fixtures', 'repo' ) );
my $temp    = qr/File::Temp/;

# One ok_code_audit call over the fixture tree; returns its result as the
# user sees it: ok, name and diag
sub audit {
    my @args = @_;
    my ( undef, $result ) = run_tests( sub { ok_code_audit( root => 'fixtures/repo', pattern => $temp, @args ) } );
    return $result;
}

# The files a failing audit lists, from its diagnostics
sub listed {
    my @args   = @_;
    my $result = audit(@args);
    return [ map { /\A[ ]{4}(\S+)/ ? $1 : () } split /\n/, $result->{diag} ];
}

# Paths in the output use the platform's separator
sub p {
    my ($path) = @_;
    return File::Spec->catfile( split m{/}, $path );
}

is_deeply(
    listed( directory => 'lib' ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'every file by default'
);

is_deeply( listed( directory => 'lib', include_exts => ['pm'] ), [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ], 'include_exts' );
is_deeply(
    listed( directory => 'lib', include_exts => ['.pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'include_exts with a leading dot'
);
is_deeply( listed( directory => 'lib', exclude_exts => ['txt'] ), [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ], 'exclude_exts' );
is_deeply(
    listed( directory => 'bin', include_exts => ['pl'] ),
    [ p('bin/tool.pl') ],
    'include_exts skips files without an extension'
);
is_deeply(
    listed( directory => 'bin', exclude_exts => ['pl'] ),
    [ p('bin/README') ],
    'exclude_exts keeps files without an extension'
);

is_deeply(
    listed( directory => 'lib', exclude_paths => ['lib/Legacy'] ),
    [ p('lib/Dirty.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a directory'
);
is_deeply(
    listed( directory => 'lib', exclude_paths => ['lib/Dirty.pm'] ),
    [ p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a file'
);
is_deeply(
    listed( directory => 'lib', exclude_paths => [ File::Spec->catdir( $fixture, 'lib', 'Legacy' ) ] ),
    [ p('lib/Dirty.pm'), p('lib/Notes.txt') ],
    'exclude_paths: an absolute directory'
);
is_deeply(
    listed( directory => 'lib', exclude_paths => ['lib/Missing'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a path that does not exist excludes nothing'
);

is_deeply(
    listed( directory => [ 'lib', 'bin' ], include_exts => [qw(pm pl)] ),
    [ p('bin/tool.pl'), p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'several directories, sorted together'
);
is_deeply(
    listed( directory => [ 'lib', 'lib/Legacy' ] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'overlapping directories list a file once'
);
is_deeply(
    listed( directory => File::Spec->catdir( $fixture, 'bin' ) ),
    [ p('bin/README'), p('bin/tool.pl') ],
    'an absolute directory is listed relative to the root'
);

{

    package Local::PathObject;
    use overload '""' => sub { ${ $_[0] } }, fallback => 1;
    sub new { my ( $class, $path ) = @_; return bless \$path, $class }
}
is_deeply(
    listed(
        directory     => Local::PathObject->new('lib'),
        include_exts  => ['pm'],
        exclude_paths => [ Local::PathObject->new('lib/Legacy') ]
    ),
    [ p('lib/Dirty.pm') ],
    'path objects that stringify'
);

my $result = audit( directory => 'lib' );
like( $result->{diag}, qr/\A  3 of 4 files under lib match /, 'the count covers every file searched' );

# Nothing to search fails rather than passing vacuously
$result = audit( directory => 'docs', include_exts => ['pm'] );
ok( !$result->{ok}, 'no files left after filtering fails' );
is( $result->{diag}, "  no files to audit under docs\n", 'and says so' );

$result = audit( directory => 'lib', exclude_paths => ['lib'] );
ok( !$result->{ok}, 'excluding the whole directory fails' );
is( $result->{diag}, "  no files to audit under lib\n", 'and says so' );

$result = audit( directory => [ 'lib', 'nope' ] );
ok( !$result->{ok}, 'a missing directory fails' );
my @diag = split /\n/, $result->{diag};
is( $diag[0], "  directory 'nope' does not exist (" . File::Spec->catdir( $fixture, 'nope' ) . ')', 'and names it' );
like( $diag[1], qr/\A  3 of 4 files under lib, nope match /, 'the other directories are still searched' );

$result = audit( directory => 'lib/Dirty.pm' );
ok( !$result->{ok}, 'a file given as a directory fails' );
is( $result->{diag},
    "  directory 'lib/Dirty.pm' is not a directory (" . File::Spec->catfile( $fixture, 'lib', 'Dirty.pm' ) . ")\n",
    'and says so' );
