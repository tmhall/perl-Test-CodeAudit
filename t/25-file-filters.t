use strict;
use warnings;
use charnames qw(:full);

use Test::Tester tests => 5;

use Carp qw(confess);
use Encode qw(encode_utf8);
use FindBin ();
use Path::Tiny qw(path);
use Test::More;
use Unicode::Normalize qw(NFC NFD);

use Test::CodeAudit;

use lib "$FindBin::Bin/lib";
use Local::Diag qw(files_listed_in_diag);

# Which files audit searches: dirs, extensions, exclusions.
#
# Fixture tree, t/fixtures/repo:
#   bin/README  bin/tool.pl  docs/guide.md
#   lib/Clean.pm  lib/Dirty.pm  lib/Legacy/Old.pm  lib/Notes.txt
#
# All but docs/guide.md and lib/Clean.pm mention File::Temp: failing audit
# lists files searched, minus those two. Searching none of them passes.

my $fixture_repo = path($FindBin::Bin)->child('fixtures/repo')->realpath;
my $file_temp    = qr/File::Temp/;

# Call ok_code_audit on fixture tree with args, looking for File::Temp.
# expected_diag: fails with exactly that diag. expected_files: lists those
# files; fails, or passes if none.
sub ok_code_audit_file_filters {
    my %args = @_;

    my $test_name      = delete $args{test_name} // confess 'test_name is required';
    my $args           = delete $args{args}      // confess 'args is required';
    my $expected_diag  = delete $args{expected_diag};
    my $expected_files = delete $args{expected_files};

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    my ( undef, $result ) = run_tests( sub { ok_code_audit( root => 'fixtures/repo', pattern => $file_temp, @$args ) } );

    my $expected_outcome = ( defined $expected_diag || @$expected_files ) ? 'fails'  : 'passes';
    my $outcome          = $result->{ok}                                  ? 'passes' : 'fails';
    is( $outcome, $expected_outcome, "$test_name: $expected_outcome" );

    if ( defined $expected_diag ) {
        is( $result->{diag}, $expected_diag, "$test_name: says why" );
    } else {
        my @listed = files_listed_in_diag( $result->{diag} );
        is_deeply( \@listed, $expected_files, "$test_name: lists the files searched" );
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
                "  3 of 4 files under lib match ${\ qr/File::Temp/ }:",
                ( map {"    $_"} qw(lib/Dirty.pm:2 lib/Legacy/Old.pm:2 lib/Notes.txt:1) ),
                '' ),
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
            args           => [ directory => $fixture_repo->child('bin') ],
            expected_files => [ 'bin/README', 'bin/tool.pl' ],
        },
        {   test_name => 'path objects that stringify',
            args      => [
                directory     => path('lib'),
                include_exts  => ['pm'],
                exclude_paths => [ path('lib/Legacy') ],
            ],
            expected_files => ['lib/Dirty.pm'],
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
        {   test_name      => 'no files left after filtering',
            args           => [ directory => 'docs', include_exts => ['pm'] ],
            expected_files => [],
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
            args           => [ directory => 'lib', exclude_paths => [ $fixture_repo->child('lib/Legacy') ] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Notes.txt' ],
        },
        {   test_name      => 'the whole directory',
            args           => [ directory => 'lib', exclude_paths => ['lib'] ],
            expected_files => [],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_file_filters(%$_) for @cases;
};

# An exclusion spelled differently from the file it names still excludes it,
# on a file system where both spellings reach the file, as on macOS. Laid
# out in a temp dir, each file holding File::Temp:
#
#   lib/Code.pm         searched
#   lib/Legacy/Old.pm   excluded as lib/legacy, differing in case
#   lib/cafe.pm         é as e plus an accent (NFD), excluded as one char (NFC)
#
# Where the other spelling doesn't exist, as on Linux, the case is skipped.
subtest 'ok_code_audit(exclude_paths => ?, ...) spelled differently from the file' => sub {
    my $temp     = Path::Tiny->tempdir;
    my $temp_dir = $temp->realpath;

    my $cafe     = "lib/caf\N{LATIN SMALL LETTER E WITH ACUTE}.pm";
    my $nfd_cafe = encode_utf8( NFD($cafe) );
    my $nfc_cafe = encode_utf8( NFC($cafe) );

    for my $file ( 'lib/Code.pm', 'lib/Legacy/Old.pm', $nfd_cafe ) {
        $temp_dir->child($file)->touchpath->spew_raw("use File::Temp;\n");
    }

    my @cases = (
        {   test_name     => 'differing in case',
            spelling      => 'lib/legacy',
            exclude_paths => [ 'lib/legacy', $nfd_cafe ],
        },
        {   test_name     => 'differing in Unicode normalization',
            spelling      => $nfc_cafe,
            exclude_paths => [ 'lib/Legacy', $nfc_cafe ],
        },
    );

    plan tests => 2 * @cases;

    for my $case (@cases) {
        my $test_name     = delete $case->{test_name}     // confess 'test_name is required';
        my $spelling      = delete $case->{spelling}      // confess 'spelling is required';
        my $exclude_paths = delete $case->{exclude_paths} // confess 'exclude_paths is required';

        confess "Unrecognized keys: @{[ keys %$case ]}" if keys %$case;

    SKIP: {
            if ( !$temp_dir->child($spelling)->exists ) {
                skip "$test_name: the file system tells the spellings apart", 2;
            }

            my ( undef, $result ) = run_tests(
                sub {
                    ok_code_audit(
                        root          => $temp_dir,
                        pattern       => $file_temp,
                        directory     => 'lib',
                        exclude_paths => $exclude_paths,
                    );
                }
            );

            ok( !$result->{ok}, "$test_name: fails" );

            my @listed = files_listed_in_diag( $result->{diag} );
            is_deeply( \@listed, ['lib/Code.pm'], "$test_name: excludes the file" );
        }
    }
};

# A dangling link has nothing to read, so it is skipped, not searched and
# not an error. Laid out in a temp dir:
#
#   lib/Code.pm   holds File::Temp
#   lib/Gone.pm   a link to a file that doesn't exist
#
# Skipped where symbolic links can't be made.
subtest 'ok_code_audit(directory => ?, ...) skips a dangling link' => sub {
    plan tests => 2;

    my $temp     = Path::Tiny->tempdir;
    my $temp_dir = $temp->realpath;

    $temp_dir->child('lib/Code.pm')->touchpath->spew_raw("use File::Temp;\n");

    my $is_link_made = eval { symlink 'Missing.pm', $temp_dir->child('lib/Gone.pm') };

SKIP: {
        if ( !$is_link_made ) {
            skip 'symbolic links cannot be made here', 2;
        }

        my ( undef, $result ) = run_tests(
            sub {
                ok_code_audit(
                    root      => $temp_dir,
                    pattern   => $file_temp,
                    directory => 'lib',
                );
            }
        );

        ok( !$result->{ok}, 'a dangling link: fails' );

        my @listed = files_listed_in_diag( $result->{diag} );
        is_deeply( \@listed, ['lib/Code.pm'], 'a dangling link: lists the files searched' );
    }
};
