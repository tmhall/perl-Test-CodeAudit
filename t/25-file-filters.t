use strict;
use warnings;

use File::Spec;
use Test::More;
use Test::CodeAudit;

# The tests call the module's private subs, and match long literal messages
## no critic (Subroutines::ProtectPrivateSubs RegularExpressions::RequireExtendedFormatting)

# Fixture tree, t/fixtures/repo:
#   bin/README  bin/tool.pl  docs/guide.md
#   lib/Clean.pm  lib/Dirty.pm  lib/Legacy/Old.pm  lib/Notes.txt
my $here = File::Spec->rel2abs(__FILE__);

sub audit {
    my @args = @_;
    return Test::CodeAudit::_audit( $here, root => 'fixtures/repo', @args );
}

sub p {
    my ($path) = @_;
    return File::Spec->catfile( split m{/}, $path );
}

sub matched {
    my @args   = @_;
    my $result = audit(@args);
    return [ map { $_->{display} } @{ $result->{matches} } ];
}

my $temp = qr/File::Temp/;

is_deeply(
    matched( pattern => $temp, directory => 'lib' ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'every file by default'
);

is_deeply(
    matched( pattern => $temp, directory => 'lib', include_exts => ['pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'include_exts'
);
is_deeply(
    matched( pattern => $temp, directory => 'lib', include_exts => ['.pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'include_exts with a leading dot'
);
is_deeply(
    matched( pattern => $temp, directory => 'lib', exclude_exts => ['txt'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'exclude_exts'
);
is_deeply(
    matched( pattern => $temp, directory => 'bin', include_exts => ['pl'] ),
    [ p('bin/tool.pl') ],
    'include_exts skips files without an extension'
);
is_deeply(
    matched( pattern => $temp, directory => 'bin', exclude_exts => ['pl'] ),
    [ p('bin/README') ],
    'exclude_exts keeps files without an extension'
);

is_deeply(
    matched( pattern => $temp, directory => 'lib', exclude_paths => ['lib/Legacy'] ),
    [ p('lib/Dirty.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a directory'
);
is_deeply(
    matched( pattern => $temp, directory => 'lib', exclude_paths => ['lib/Dirty.pm'] ),
    [ p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a file'
);

my $legacy = File::Spec->rel2abs( p('fixtures/repo/lib/Legacy'), ( File::Spec->splitpath($here) )[1] );
is_deeply(
    matched( pattern => $temp, directory => 'lib', exclude_paths => [$legacy] ),
    [ p('lib/Dirty.pm'), p('lib/Notes.txt') ],
    'exclude_paths: an absolute directory'
);
is_deeply(
    matched( pattern => $temp, directory => 'lib', exclude_paths => ['lib/Missing'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'exclude_paths: a path that does not exist excludes nothing'
);

is_deeply(
    matched( pattern => $temp, directory => [ 'lib', 'bin' ], include_exts => [qw(pm pl)] ),
    [ p('bin/tool.pl'), p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'several directories, sorted together'
);
is_deeply(
    matched( pattern => $temp, directory => [ 'lib', 'lib/Legacy' ] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm'), p('lib/Notes.txt') ],
    'overlapping directories list a file once'
);

{

    package Local::PathObject;
    use overload '""' => sub { ${ $_[0] } }, fallback => 1;
    sub new { my ( $class, $path ) = @_; return bless \$path, $class }
}
is_deeply(
    matched(
        pattern       => $temp,
        directory     => Local::PathObject->new('lib'),
        include_exts  => ['pm'],
        exclude_paths => [ Local::PathObject->new('lib/Legacy') ]
    ),
    [ p('lib/Dirty.pm') ],
    'path objects that stringify'
);

my $result = audit( pattern => $temp, directory => 'lib' );
is( $result->{files_scanned}, 4, 'files_scanned counts every file searched' );

$result = audit( pattern => $temp, directory => 'docs', include_exts => ['pm'] );
ok( !$result->{ok}, 'no files left after filtering fails' );
is_deeply( $result->{problems}, ['no files to audit under docs'], 'and says so' );

$result = audit( pattern => $temp, directory => 'lib', exclude_paths => ['lib'] );
ok( !$result->{ok}, 'excluding the whole directory fails' );

$result = audit( pattern => $temp, directory => [ 'lib', 'nope' ] );
ok( !$result->{ok}, 'a missing directory fails' );
like( $result->{problems}[0], qr/directory 'nope' does not exist/, 'and names it' );
is( scalar @{ $result->{matches} }, 3, 'the other directories are still searched' );

$result = audit( pattern => $temp, directory => 'lib/Dirty.pm' );
like( $result->{problems}[0], qr/directory 'lib\/Dirty\.pm' is not a directory/, 'a file given as directory fails' );

done_testing;
