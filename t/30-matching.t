use strict;
use warnings;

use Test::Tester tests => 23;

use File::Spec;
use Test::More;

use Test::CodeAudit;

# The patterns under test are written as a test file would write them
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitFixedStringMatches)

# What a pattern matches, and how the result is named and reported.
#
# Fixture tree, t/fixtures/repo:
#   bin/README       "Scripts here may use File::Temp."
#   bin/tool.pl      #! script with use strict and File::Temp, no warnings
#   lib/Clean.pm     strict and warnings, nothing else
#   lib/Dirty.pm     use File::Temp on line 2, $DB::single on line 3
#   lib/Legacy/Old.pm  use File::Temp on line 2
#   lib/Notes.txt    mentions File::Temp

# One ok_code_audit call over the fixture tree; returns its result as the
# user sees it: ok, name and diag
sub audit {
    my @args = @_;
    my ( undef, $result ) = run_tests( sub { ok_code_audit( root => 'fixtures/repo', @args ) } );
    return $result;
}

# The files a failing audit lists, from its diagnostics
sub listed {
    my @args   = @_;
    my $result = audit(@args);
    return [ map { /\A[ ]{4}([^:\s]+)/ ? $1 : () } split /\n/, $result->{diag} ];
}

# Paths in the output use the platform's separator
sub p {
    my ($path) = @_;
    return File::Spec->catfile( split m{/}, $path );
}

# Each file is matched whole, with /m added so ^ and $ match at every line
is_deeply(
    listed( pattern => qr/^use File::Temp/, directory => 'lib', include_exts => ['pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    '^ matches at any line, not only the first'
);
is_deeply(
    listed( pattern => qr/^use File::Temp/m, directory => 'lib', include_exts => ['pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    'a pattern that already has /m behaves the same'
);
is_deeply(
    listed( pattern => qr/^1;$/, directory => 'lib', include_exts => ['pm'] ),
    [ p('lib/Clean.pm'), p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    '$ matches at the end of any line'
);

# The pattern's own modifiers are kept
is_deeply(
    listed( pattern => qr/package Dirty;.*\$DB::single/s, directory => 'lib' ),
    [ p('lib/Dirty.pm') ],
    '/s kept: . crosses lines'
);
is_deeply( listed( pattern => qr/package Dirty;.*\$DB::single/, directory => 'lib' ), [], 'without /s, . does not cross lines' );
is_deeply( listed( pattern => qr/ \$DB :: single /x, directory => 'lib' ), [ p('lib/Dirty.pm') ],                 '/x kept' );
is_deeply( listed( pattern => qr/file::temp/i,       directory => 'bin' ), [ p('bin/README'), p('bin/tool.pl') ], '/i kept' );
is_deeply( listed( pattern => qr/file::temp/,        directory => 'bin' ), [], 'without /i, case matters' );

# Patterns over the whole file
is_deeply( listed( pattern => qr/\A#!/, directory => 'bin' ), [ p('bin/tool.pl') ], '\A anchors at the start of the file' );
is_deeply(
    listed( pattern => qr/\A (?= \#! .* perl ) (?! .* use \s+ warnings )/xs, directory => 'bin' ),
    [ p('bin/tool.pl') ],
    'a requirement written as lookaheads: scripts without warnings'
);

# One pattern
my $result = audit( pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] );
ok( !$result->{ok}, 'a match fails' );
is( $result->{name}, 'code audit: ' . qr/File::Temp/, 'the default name shows the pattern' );
is( $result->{diag},
    join( "\n",
        "  2 of 3 files under lib match ${\ qr/File::Temp/m }:",
        '    ' . p('lib/Dirty.pm'),
        '    ' . p('lib/Legacy/Old.pm'), '' ),
    'the diagnostics show the pattern as matched, with /m, and list the files'
  );

$result = audit( pattern => qr/never appears anywhere/, directory => 'lib' );
ok( $result->{ok}, 'no match passes' );
is( $result->{diag}, '', 'with no diagnostics' );

$result = audit( pattern => qr/x/, directory => 'lib', name => 'custom name' );
is( $result->{name}, 'custom name', 'the name argument names the test' );

# Rules
my @rules = (
    { name    => 'File::Temp', pattern => qr/\bFile::Temp\b/ },
    { name    => 'debugger',   pattern => qr/\$DB::single/ },
    { pattern => qr/never appears anywhere/ },
);
$result = audit( rules => \@rules, directory => 'lib', include_exts => ['pm'] );
ok( !$result->{ok}, 'rules: any rule matching fails' );
is( $result->{name}, 'code audit: 3 rules', 'rules: the default name counts the rules' );
is( $result->{diag},
    join( "\n",
        '  2 of 3 files under lib match 1 or more of 3 rules:',
        '    ' . p('lib/Dirty.pm') . ': File::Temp; debugger',
        '    ' . p('lib/Legacy/Old.pm') . ': File::Temp',
        '' ),
    'rules: each file lists the rules it broke, in rule order'
  );

$result = audit( rules => [ { pattern => qr/^use File::Temp;/ } ], directory => 'lib' );
is( $result->{diag},
    join( "\n",
        '  1 of 4 files under lib match 1 or more of 1 rule:',
        '    ' . p('lib/Legacy/Old.pm') . ': ' . qr/^use File::Temp;/,
        '' ),
    'rules: an unnamed rule is named by its pattern, and gets /m'
  );

$result = audit( rules => [ $rules[2] ], directory => 'lib' );
ok( $result->{ok}, 'rules: no rule matching passes' );

$result = audit( rules => \@rules, directory => 'lib', name => 'custom name' );
is( $result->{name}, 'custom name', 'rules: the name argument names the test' );

# The call reports its own result, at the caller's line
$result = audit( pattern => qr/File::Temp/, directory => 'lib' );
is( $result->{depth}, 1, 'the result is reported at the line that called ok_code_audit' );
