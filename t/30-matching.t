use strict;
use warnings;

use Test::Tester tests => 5;

use Carp qw(confess);
use File::Spec;
use Test::More;

use Test::CodeAudit;

# The patterns under test are written as a test file would write them
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitFixedStringMatches)

# What a pattern matches, and how the result is named and reported.
#
# Fixture tree, t/fixtures/repo:
#   bin/README         "Scripts here may use File::Temp."
#   bin/tool.pl        #! script with use strict and File::Temp, no warnings
#   lib/Clean.pm       strict and warnings, nothing else
#   lib/Dirty.pm       use File::Temp on line 2, $DB::single on line 3
#   lib/Legacy/Old.pm  use File::Temp on line 2
#   lib/Notes.txt      mentions File::Temp

# Calls ok_code_audit over the fixture tree with args. With expected_diag,
# checks its diagnostics exactly; with expected_files, checks the files they
# list, written with / and compared in the platform's form. Either way it
# checks that the audit fails, or passes if nothing is expected.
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
        my @listed = map { /\A[ ]{4}([^:\s]+)/ ? $1 : () } split /\n/, $result->{diag};
        is_deeply( \@listed, [ map { native_path($_) } @$expected_files ], "$test_name: lists the matching files" );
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

subtest 'ok_code_audit(pattern => ?, ...) diagnostics' => sub {
    my @cases = (
        {   test_name     => 'a match shows the pattern as matched, with /m, and lists the files',
            args          => [ pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n",
                "  2 of 3 files under lib match ${\ qr/File::Temp/m }:",
                ( map { '    ' . native_path($_) } qw(lib/Dirty.pm lib/Legacy/Old.pm) ),
                '' ),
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
        {   test_name     => 'each file lists the rules it broke, in rule order',
            args          => [ rules => \@rules, directory => 'lib', include_exts => ['pm'] ],
            expected_diag => join( "\n",
                '  2 of 3 files under lib match 1 or more of 3 rules:',
                '    ' . native_path('lib/Dirty.pm') . ': File::Temp; debugger',
                '    ' . native_path('lib/Legacy/Old.pm') . ': File::Temp',
                '' ),
        },
        {   test_name     => 'an unnamed rule is named by its pattern, and matches with /m',
            args          => [ rules => [ { pattern => qr/^use File::Temp;/ } ], directory => 'lib' ],
            expected_diag => join( "\n",
                '  1 of 4 files under lib match 1 or more of 1 rule:',
                '    ' . native_path('lib/Legacy/Old.pm') . ': ' . qr/^use File::Temp;/,
                '' ),
        },
        {   test_name     => 'no rule matching passes',
            args          => [ rules => [ $rules[2] ], directory => 'lib' ],
            expected_diag => '',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_matching(%$_) for @cases;
};

# A relative path written with /, in the platform's form, as the
# diagnostics show it
sub native_path {
    my ($relative) = @_;
    return File::Spec->catfile( split m{/}, $relative );
}
