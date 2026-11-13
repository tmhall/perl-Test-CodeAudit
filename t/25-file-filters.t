use strict;
use warnings;

use Test::Tester tests => 3;

use Carp qw(confess);
use Cwd ();
use File::Basename qw(dirname);
use File::Spec;
use Test::More;

use Test::CodeAudit;

# Which files an audit searches: directories, extensions and exclusions.
#
# Fixture tree, t/fixtures/repo:
#   bin/README  bin/tool.pl  docs/guide.md
#   lib/Clean.pm  lib/Dirty.pm  lib/Legacy/Old.pm  lib/Notes.txt
#
# Every file but docs/guide.md and lib/Clean.pm mentions File::Temp, so the
# files a failing audit lists are the files it searched, less those two.

my $fixture_repo = Cwd::abs_path( File::Spec->catdir( dirname( File::Spec->rel2abs(__FILE__) ), 'fixtures', 'repo' ) );
my $file_temp    = qr/File::Temp/;

# Calls ok_code_audit over the fixture tree with args, looking for
# File::Temp, and checks that it fails. With expected_diag, checks its
# diagnostics exactly; with expected_files, checks the files they list,
# written with / and compared in the platform's form.
sub ok_code_audit_file_filters {
    my %args = @_;

    my $test_name      = delete $args{test_name} // confess 'test_name is required';
    my $args           = delete $args{args}      // confess 'args is required';
    my $expected_diag  = delete $args{expected_diag};
    my $expected_files = delete $args{expected_files};

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    my ( undef, $result ) = run_tests( sub { ok_code_audit( root => 'fixtures/repo', pattern => $file_temp, @$args ) } );

    ok( !$result->{ok}, "$test_name: fails" );
    if ( defined $expected_diag ) {
        is( $result->{diag}, $expected_diag, "$test_name: says why" );
    } else {
        my @listed = map { /\A[ ]{4}(\S+)/ ? $1 : () } split /\n/, $result->{diag};
        is_deeply( \@listed, [ map { native_path($_) } @$expected_files ], "$test_name: lists the files searched" );
    }

    return;
}

subtest 'ok_code_audit(directory => ?, ...)' => sub {
    my @cases = (
        {   test_name      => 'every file by default',
            args           => [ directory => 'lib' ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm', 'lib/Notes.txt' ],
        },
        {   test_name     => 'the count covers every file searched',
            args          => [ directory => 'lib' ],
            expected_diag => join( "\n",
                "  3 of 4 files under lib match ${\ qr/File::Temp/m }:",
                ( map { '    ' . native_path($_) } qw(lib/Dirty.pm lib/Legacy/Old.pm lib/Notes.txt) ), '' ),
        },
        {   test_name      => 'several directories, sorted together',
            args           => [ directory => [ 'lib', 'bin' ], include_exts => [qw(pm pl)] ],
            expected_files => [ 'bin/tool.pl', 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => 'overlapping directories list a file once',
            args           => [ directory => [ 'lib', 'lib/Legacy' ] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm', 'lib/Notes.txt' ],
        },
        {   test_name      => 'an absolute directory is listed relative to the root',
            args           => [ directory => File::Spec->catdir( $fixture_repo, 'bin' ) ],
            expected_files => [ 'bin/README', 'bin/tool.pl' ],
        },
        {   test_name => 'path objects that stringify',
            args      => [
                directory     => Local::PathObject->new('lib'),
                include_exts  => ['pm'],
                exclude_paths => [ Local::PathObject->new('lib/Legacy') ],
            ],
            expected_files => ['lib/Dirty.pm'],
        },
        {   test_name     => 'a missing directory is named, and the others are still searched',
            args          => [ directory => [ 'lib', 'nope' ] ],
            expected_diag => join( "\n",
                "  directory 'nope' does not exist (${\ File::Spec->catdir( $fixture_repo, 'nope' ) })",
                "  3 of 4 files under lib, nope match ${\ qr/File::Temp/m }:",
                ( map { '    ' . native_path($_) } qw(lib/Dirty.pm lib/Legacy/Old.pm lib/Notes.txt) ),
                '' ),
        },
        {   test_name     => 'a file given as a directory',
            args          => [ directory => 'lib/Dirty.pm' ],
            expected_diag => "  directory 'lib/Dirty.pm' is not a directory ("
                . File::Spec->catfile( $fixture_repo, 'lib', 'Dirty.pm' ) . ")\n",
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_file_filters(%$_) for @cases;
};

subtest 'ok_code_audit(include_exts => ?, exclude_exts => ?, ...)' => sub {
    my @cases = (
        {   test_name      => 'include_exts',
            args           => [ directory => 'lib', include_exts => ['pm'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => 'include_exts with a leading dot',
            args           => [ directory => 'lib', include_exts => ['.pm'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => 'exclude_exts',
            args           => [ directory => 'lib', exclude_exts => ['txt'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => 'include_exts skips files without an extension',
            args           => [ directory => 'bin', include_exts => ['pl'] ],
            expected_files => ['bin/tool.pl'],
        },
        {   test_name      => 'exclude_exts keeps files without an extension',
            args           => [ directory => 'bin', exclude_exts => ['pl'] ],
            expected_files => ['bin/README'],
        },
        {   test_name     => 'no files left after filtering, rather than passing vacuously',
            args          => [ directory => 'docs', include_exts => ['pm'] ],
            expected_diag => "  no files to audit under docs\n",
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_file_filters(%$_) for @cases;
};

subtest 'ok_code_audit(exclude_paths => ?, ...)' => sub {
    my @cases = (
        {   test_name      => 'a directory',
            args           => [ directory => 'lib', exclude_paths => ['lib/Legacy'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Notes.txt' ],
        },
        {   test_name      => 'a file',
            args           => [ directory => 'lib', exclude_paths => ['lib/Dirty.pm'] ],
            expected_files => [ 'lib/Legacy/Old.pm', 'lib/Notes.txt' ],
        },
        {   test_name      => 'an absolute directory',
            args           => [ directory => 'lib', exclude_paths => [ File::Spec->catdir( $fixture_repo, 'lib', 'Legacy' ) ] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Notes.txt' ],
        },
        {   test_name      => 'a path that does not exist excludes nothing',
            args           => [ directory => 'lib', exclude_paths => ['lib/Missing'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm', 'lib/Notes.txt' ],
        },
        {   test_name     => 'the whole directory, rather than passing vacuously',
            args          => [ directory => 'lib', exclude_paths => ['lib'] ],
            expected_diag => "  no files to audit under lib\n",
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_file_filters(%$_) for @cases;
};

# A relative path written with /, in the platform's form, as the
# diagnostics show it
sub native_path {
    my ($relative) = @_;
    return File::Spec->catfile( split m{/}, $relative );
}

# A path object, such as Path::Tiny makes, that stringifies to its path
{

    package Local::PathObject;
    use overload '""' => sub { ${ $_[0] } }, fallback => 1;
    sub new { my ( $class, $path ) = @_; return bless \$path, $class }
}
