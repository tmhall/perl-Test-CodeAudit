use strict;
use warnings;

use Test::Tester tests => 1;

use Carp qw(confess);
use Encode qw(encode);
use FindBin    ();
use Path::Tiny ();
use Test::More;

use Test::CodeAudit;

use lib "$FindBin::Bin/lib";
use Local::Diag qw(files_listed_in_diag);

# exclude_binary skips a file with a NUL byte in its first 8000 bytes, as
# git does. Files are written to a temp dir, so the byte positions are
# exact. Each file but the UTF-16 one holds FORBIDDEN as ASCII:
#
#   a-nul-early.bin     NUL right after FORBIDDEN
#   b-nul-at-7999.bin   NUL at byte 7999, the last one checked
#   c-nul-at-8000.txt   NUL at byte 8000, the first one not checked
#   d-utf8.txt          UTF-8 text with a non-ASCII character
#   e-utf16.txt         UTF-16 text: holds NULs, so counts as binary
#
# A failing audit says how many files it searched and lists those matching.

my $temp     = Path::Tiny->tempdir;
my $temp_dir = $temp->realpath;

my %contents = (
    'a-nul-early.bin'   => "FORBIDDEN\0\n",
    'b-nul-at-7999.bin' => 'FORBIDDEN' . ( 'x' x ( 7999 - 9 ) ) . "\0",
    'c-nul-at-8000.txt' => 'FORBIDDEN' . ( 'x' x ( 8000 - 9 ) ) . "\0",
    'd-utf8.txt'        => encode( 'UTF-8',    'FORBIDDEN caf' . chr(0xE9) . "\n" ),
    'e-utf16.txt'       => encode( 'UTF-16LE', "FORBIDDEN\n" ),
);

for my $file ( sort keys %contents ) {
    $temp_dir->child($file)->spew_raw( $contents{$file} );
}

subtest 'ok_code_audit(exclude_binary => ?, ...)' => sub {
    my @cases = (
        {   test_name         => 'off by default: every file is searched',
            args              => [],
            expected_searched => 5,
            expected_files    => [qw(a-nul-early.bin b-nul-at-7999.bin c-nul-at-8000.txt d-utf8.txt)],
        },
        {   test_name         => 'a false value is off',
            args              => [ exclude_binary => 0 ],
            expected_searched => 5,
            expected_files    => [qw(a-nul-early.bin b-nul-at-7999.bin c-nul-at-8000.txt d-utf8.txt)],
        },
        {   test_name         => 'on: a NUL in the first 8000 bytes skips the file, and UTF-16 with it',
            args              => [ exclude_binary => 1 ],
            expected_searched => 2,
            expected_files    => [qw(c-nul-at-8000.txt d-utf8.txt)],
        },
    );

    plan tests => 2 * @cases;

    # Ban FORBIDDEN in temp dir. Fails, saying it searched expected_searched
    # files and listing expected_files.
    for my $case (@cases) {
        my $test_name         = delete $case->{test_name}         // confess 'test_name is required';
        my $args              = delete $case->{args}              // confess 'args is required';
        my $expected_searched = delete $case->{expected_searched} // confess 'expected_searched is required';
        my $expected_files    = delete $case->{expected_files}    // confess 'expected_files is required';

        confess "Unrecognized keys: @{[ keys %$case ]}" if keys %$case;

        my ( undef, $result )
            = run_tests( sub { ok_code_audit( root => $temp_dir, directory => '.', pattern => qr/FORBIDDEN/, @$args ) } );

        my ($searched) = $result->{diag} =~ /\A \s+ \d+ \s of \s (\d+) \s files/x;
        is( $searched, $expected_searched, "$test_name: searches $expected_searched files" );

        my @listed = files_listed_in_diag( $result->{diag} );
        is_deeply( \@listed, $expected_files, "$test_name: lists the matching files" );
    }
};
