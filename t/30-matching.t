use strict;
use warnings;

use Test::Tester tests => 8;

use Carp qw(confess);
use FindBin ();
use Test::More;

use Test::CodeAudit;

use lib "$FindBin::Bin/lib";
use Local::Diag qw(files_listed_in_diag);

# Patterns written as a test file would write them
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitFixedStringMatches)

# What pattern matches; how result is named and reported.
#
# Fixture tree, t/fixtures/repo:
#   bin/README         "Scripts here may use File::Temp."
#   bin/tool.pl        #! script with use strict and File::Temp, no warnings
#   lib/Clean.pm       strict and warnings, nothing else
#   lib/Dirty.pm       use File::Temp qw(tempdir) on line 2; $DB::single and
#                      tempdir() on line 3
#   lib/Legacy/Old.pm  use File::Temp on line 2
#   lib/Notes.txt      mentions File::Temp
#   marked/all_marked.pl    $DB::single on lines 1 and 3, both marked # audit-ok, no my
#   marked/one_unmarked.pl  $DB::single on line 1, marked; on line 2, not,
#                           with no newline at the end
#   marked/spanning.pl      my on line 1, marked; my and $DB::single on line 2

# Call ok_code_audit on fixture tree with args. expected_diag: exact diag.
# expected_files: files listed. Fails, or passes if nothing expected.
sub ok_code_audit_matching {
    my %args = @_;

    my $test_name      = delete $args{test_name} // confess 'test_name is required';
    my $args           = delete $args{args}      // confess 'args is required';
    my $expected_diag  = delete $args{expected_diag};
    my $expected_files = delete $args{expected_files};

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    my ( undef, $result ) = run_tests( sub { ok_code_audit( root => 'fixtures/repo', @$args ) } );

    my $expects_matches  = defined $expected_diag ? $expected_diag ne '' : @$expected_files > 0;
    my $expected_outcome = $expects_matches       ? 'fails'              : 'passes';
    my $outcome          = $result->{ok}          ? 'passes'             : 'fails';
    is( $outcome, $expected_outcome, "$test_name: $expected_outcome" );

    if ( defined $expected_diag ) {
        is( $result->{diag}, $expected_diag, "$test_name: diagnostics" );
    } else {
        my @listed = files_listed_in_diag( $result->{diag} );
        is_deeply( \@listed, $expected_files, "$test_name: lists the matching files" );
    }

    return;
}

subtest 'ok_code_audit(pattern => ?, ...) matches each file whole, with /m added' => sub {
    my @cases = (
        {   test_name      => '^ matches at any line, not only the first',
            args           => [ pattern => qr/^use File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => 'a pattern that already has /m behaves the same',
            args           => [ pattern => qr/^use File::Temp/m, directory => 'lib', include_exts => ['pm'] ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
        {   test_name      => '$ matches at the end of any line',
            args           => [ pattern => qr/^1;$/, directory => 'lib', include_exts => ['pm'] ],
            expected_files => [ 'lib/Clean.pm', 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest "ok_code_audit(pattern => ?, ...) keeps the pattern's own modifiers" => sub {
    my @cases = (
        {   test_name      => '/s: . crosses lines',
            args           => [ pattern => qr/package Dirty;.*\$DB::single/s, directory => 'lib' ],
            expected_files => ['lib/Dirty.pm'],
        },
        {   test_name      => 'without /s, . does not cross lines',
            args           => [ pattern => qr/package Dirty;.*\$DB::single/, directory => 'lib' ],
            expected_files => [],
        },
        {   test_name      => '/x',
            args           => [ pattern => qr/ \$DB :: single /x, directory => 'lib' ],
            expected_files => ['lib/Dirty.pm'],
        },
        {   test_name      => '/i',
            args           => [ pattern => qr/file::temp/i, directory => 'bin' ],
            expected_files => [ 'bin/README', 'bin/tool.pl' ],
        },
        {   test_name      => 'without /i, case matters',
            args           => [ pattern => qr/file::temp/, directory => 'bin' ],
            expected_files => [],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, ...) over the whole file' => sub {
    my @cases = (
        {   test_name      => '\A anchors at the start of the file',
            args           => [ pattern => qr/\A#!/, directory => 'bin' ],
            expected_files => ['bin/tool.pl'],
        },
        {   test_name      => 'a requirement written as lookaheads: scripts without warnings',
            args           => [ pattern => qr/\A (?= \#! .* perl ) (?! .* use \s+ warnings )/xs, directory => 'bin' ],
            expected_files => ['bin/tool.pl'],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, unless_file_matches => ?, ...) and rules with it' => sub {
    my @cases = (
        {   test_name => 'a file matching pattern but not unless_file_matches breaks the rule',
            args      => [
                pattern             => qr/File::Temp/,
                unless_file_matches => qr/\$DB::single/,
                directory           => 'lib',
                include_exts        => ['pm']
            ],
            expected_files => ['lib/Legacy/Old.pm'],
        },
        {   test_name => 'a file matching both is excused',
            args      =>
                [ pattern => qr/File::Temp/, unless_file_matches => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_files => [],
        },
        {   test_name      => 'a file not matching pattern passes, whatever unless_file_matches matches',
            args           => [ pattern => qr/never appears anywhere/, unless_file_matches => qr/strict/, directory => 'lib' ],
            expected_files => [],
        },
        {   test_name => 'unless_file_matches gets /m, so ^ matches at any line',
            args      =>
                [ pattern => qr/File::Temp/, unless_file_matches => qr/^sub debug/, directory => 'lib', include_exts => ['pm'] ],
            expected_files => ['lib/Legacy/Old.pm'],
        },
        {   test_name => 'in rules, unless_file_matches covers only its own rule',
            args      => [
                rules =>
                    [ { pattern => qr/File::Temp/, unless_file_matches => qr/\$DB::single/ }, { pattern => qr/\$DB::single/ }, ],
                directory    => 'lib',
                include_exts => ['pm'],
            ],
            expected_files => [ 'lib/Dirty.pm', 'lib/Legacy/Old.pm' ],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, unless_line_matches => ?, ...) and rules with it' => sub {
    my @cases = (
        {   test_name      => 'a match on a marked line does not count; one on an unmarked line does',
            args           => [ pattern => qr/\$DB::single/, unless_line_matches => qr/# audit-ok/, directory => 'marked' ],
            expected_files => [ 'marked/one_unmarked.pl', 'marked/spanning.pl' ],
        },
        {   test_name      => 'without unless_line_matches, every match counts',
            args           => [ pattern => qr/\$DB::single/, directory => 'marked' ],
            expected_files => [ 'marked/all_marked.pl', 'marked/one_unmarked.pl', 'marked/spanning.pl' ],
        },
        {   test_name => 'a match belongs to the line it starts on',
            args      => [ pattern => qr/\bmy\b.*?\$DB::single/s, unless_line_matches => qr/# audit-ok/, directory => 'marked' ],
            expected_files => ['marked/spanning.pl'],
        },
        {   test_name => 'with unless_file_matches, a file it matches passes, whatever its lines',
            args      => [
                pattern             => qr/\$DB::single/,
                unless_file_matches => qr/^my \$y/,
                unless_line_matches => qr/# audit-ok/,
                directory           => 'marked',
            ],
            expected_files => ['marked/one_unmarked.pl'],
        },
        {   test_name => 'in rules, unless_line_matches covers only its own rule',
            args      => [
                rules =>
                    [ { pattern => qr/\$DB::single/, unless_line_matches => qr/# audit-ok/ }, { pattern => qr/\$DB::single/ } ],
                directory => 'marked',
            ],
            expected_files => [ 'marked/all_marked.pl', 'marked/one_unmarked.pl', 'marked/spanning.pl' ],
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, ...) diagnostics' => sub {
    my @cases = (
        {   test_name     => 'without a name, a match shows the pattern as written and lists the files',
            args          => [ pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n",
                "  2 of 3 files under lib match ${\ qr/File::Temp/ }:",
                ( map {"    $_"} qw(lib/Dirty.pm:2 lib/Legacy/Old.pm:2) ),
                '' ),
        },

        # A pattern may hold a secret, such as a password it bans
        {   test_name => 'with a name, a match does not show the pattern',
            args => [ name => 'no hardcoded secret', pattern => qr/\bFile::Temp\b/, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n",
                '  2 of 3 files under lib match the pattern:',
                ( map {"    $_"} qw(lib/Dirty.pm:2 lib/Legacy/Old.pm:2) ), '' ),
        },
        {   test_name     => 'no match has no diagnostics',
            args          => [ pattern => qr/never appears anywhere/, directory => 'lib' ],
            expected_diag => '',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(rules => ?, ...) diagnostics' => sub {
    my @rules = (
        { name    => 'File::Temp', pattern => qr/\bFile::Temp\b/ },
        { name    => 'debugger',   pattern => qr/\$DB::single/ },
        { pattern => qr/never appears anywhere/ },
    );

    my @cases = (
        {   test_name     => 'each file has a line per rule it broke, in rule order',
            args          => [ rules => \@rules, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n",
                '  2 of 3 files under lib match 1 or more of 3 rules:',
                '    lib/Dirty.pm:2: File::Temp',
                '    lib/Dirty.pm:3: debugger',
                '    lib/Legacy/Old.pm:2: File::Temp', '' ),
        },
        {   test_name     => 'one unnamed rule reports as a pattern does, and matches with /m',
            args          => [ rules => [ { pattern => qr/^use File::Temp;/ } ], directory => 'lib' ],
            expected_diag =>
                join( "\n", "  1 of 4 files under lib match ${\ qr/^use File::Temp;/ }:", '    lib/Legacy/Old.pm:2', '' ),
        },
        {   test_name     => 'no rule matching passes',
            args          => [ rules => [ $rules[2] ], directory => 'lib' ],
            expected_diag => '',
        },

        # With a name, unnamed rules are numbered, pattern first, instead of
        # showing a pattern that may hold a secret
        {   test_name => 'with a name, unnamed rules are shown by number',
            args      => [
                name         => 'no hardcoded secrets',
                pattern      => qr/\$DB::single/,
                rules        => [ { pattern => qr/never appears anywhere/ }, { pattern => qr/\bFile::Temp\b/ } ],
                directory    => 'lib',
                include_exts => ['pm'],
            ],
            expected_diag => join( "\n",
                '  2 of 3 files under lib match 1 or more of 3 rules:',
                '    lib/Dirty.pm:3: rule 1',
                '    lib/Dirty.pm:2: rule 3',
                '    lib/Legacy/Old.pm:2: rule 3', '' ),
        },
        {   test_name => 'with a name, named rules keep their names beside numbered ones',
            args      => [
                name         => 'debugging left in',
                rules        => [ $rules[1], { pattern => qr/\bFile::Temp\b/ } ],
                directory    => 'lib',
                include_exts => ['pm']
            ],
            expected_diag => join( "\n",
                '  2 of 3 files under lib match 1 or more of 2 rules:',
                '    lib/Dirty.pm:3: debugger',
                '    lib/Dirty.pm:2: rule 2',
                '    lib/Legacy/Old.pm:2: rule 2', '' ),
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

subtest 'ok_code_audit(pattern => ?, ...) reports the line of the first match' => sub {
    my @cases = (
        {   test_name     => 'a pattern matching several lines reports the first',
            args          => [ name => 'tempdir', pattern => qr/tempdir/, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n", '  1 of 3 files under lib match the pattern:', '    lib/Dirty.pm:2', '' ),
        },
        {   test_name => 'a match across lines reports the line it starts on',
            args      => [
                name         => 'File::Temp, then the debugger',
                pattern      => qr/File::Temp.*\n.*\$DB::single/,
                directory    => 'lib',
                include_exts => ['pm'],
            ],
            expected_diag => join( "\n", '  1 of 3 files under lib match the pattern:', '    lib/Dirty.pm:2', '' ),
        },
        {   test_name => 'a requirement written as a lookahead over the whole file reports line 1',
            args      => [
                name         => 'no debugger',
                pattern      => qr/\A (?! .* \$DB::single )/xs,
                directory    => 'lib',
                include_exts => ['pm'],
            ],
            expected_diag =>
                join( "\n", '  2 of 3 files under lib match the pattern:', '    lib/Clean.pm:1', '    lib/Legacy/Old.pm:1', '' ),
        },
        {   test_name => 'with unless_line_matches, the first match not excused',
            args      => [
                name                => 'no debugger',
                pattern             => qr/\$DB::single/,
                unless_line_matches => qr/# audit-ok/,
                directory           => 'marked',
            ],
            expected_diag => join( "\n",
                '  2 of 3 files under marked match the pattern:',
                '    marked/one_unmarked.pl:2',
                '    marked/spanning.pl:2', '' ),
        },
        {   test_name => 'with unless_line_matches, a match across lines from the first unmarked line',
            args      => [
                name                => 'my, then the debugger',
                pattern             => qr/\bmy\b.*?\$DB::single/s,
                unless_line_matches => qr/# audit-ok/,
                directory           => 'marked',
            ],
            expected_diag => join( "\n", '  1 of 3 files under marked match the pattern:', '    marked/spanning.pl:2', '' ),
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};
