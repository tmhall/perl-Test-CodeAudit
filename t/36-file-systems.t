use strict;
use warnings;
use charnames qw(:full);

use Test::Tester tests => 2;

use Carp qw(confess);
use Encode qw(encode_utf8);
use FindBin    ();
use Path::Tiny ();
use Test::More;
use Unicode::Normalize qw(NFC NFD);

use Test::CodeAudit;

use lib "$FindBin::Bin/lib";
use Local::Diag qw(files_listed_in_diag);

# Which files audit searches where file systems differ: names spelled
# differently that reach one file, and links to nothing. A case skips where
# the file system can't show the difference.

my $file_temp = qr/File::Temp/;

# An exclusion spelled differently from the file it names still excludes it,
# on a file system where both spellings reach the file, as on macOS. Laid
# out in a temp dir, each file holding File::Temp:
#
#   lib/Code.pm         searched
#   lib/Legacy/Old.pm   excluded as lib/legacy, differing in case
#   lib/cafe.pm         é as e plus an accent (NFD), excluded as one char (NFC)
#
# Where the other spelling doesn't exist, as on Linux, the case is skipped.
subtest 'code_audit_ok(exclude_paths => ?, ...) spelled differently from the file' => sub {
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
        my $test_name     = delete $case->{test_name}     or confess 'test_name is required';
        my $spelling      = delete $case->{spelling}      or confess 'spelling is required';
        my $exclude_paths = delete $case->{exclude_paths} or confess 'exclude_paths is required';

        confess "Unrecognized keys: @{[ keys %$case ]}" if keys %$case;

    SKIP: {
            if ( !$temp_dir->child($spelling)->exists ) {
                skip "$test_name: the file system tells the spellings apart", 2;
            }

            my ( undef, $result ) = run_tests(
                sub {
                    code_audit_ok(
                        root          => $temp_dir,
                        pattern       => $file_temp,
                        paths         => 'lib',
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
subtest 'code_audit_ok(paths => ?, ...) skips a dangling link' => sub {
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
                code_audit_ok(
                    root    => $temp_dir,
                    pattern => $file_temp,
                    paths   => 'lib',
                );
            }
        );

        ok( !$result->{ok}, 'a dangling link: fails' );

        my @listed = files_listed_in_diag( $result->{diag} );
        is_deeply( \@listed, ['lib/Code.pm'], 'a dangling link: lists the files searched' );
    }
};
