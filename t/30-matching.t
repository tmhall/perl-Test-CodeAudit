use strict;
use warnings;

use File::Spec;
use Test::More;
use Test::CodeAudit;

# The tests call the module's private subs, and match long literal messages
## no critic (Subroutines::ProtectPrivateSubs RegularExpressions::RequireExtendedFormatting)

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

# /m is added, and other modifiers are kept
{
    my $with_m = Test::CodeAudit::_with_m(qr/^use File::Temp/);
    ok( "Dirty\nuse File::Temp;" =~ $with_m, '/m added: ^ matches after a newline' );

    my $already = qr/^x/m;
    is( Test::CodeAudit::_with_m($already), $already, 'a pattern with /m is returned as is' );

    my ( undef, $modifiers ) = re::regexp_pattern( Test::CodeAudit::_with_m(qr/a b/xi) );
    like( $modifiers, qr/x/, '/x kept' );
    like( $modifiers, qr/i/, '/i kept' );
    like( $modifiers, qr/m/, '/m added' );
}

is_deeply(
    matched( pattern => qr/^use File::Temp/, directory => 'lib', include_exts => ['pm'] ),
    [ p('lib/Dirty.pm'), p('lib/Legacy/Old.pm') ],
    '^ matches any line, not only the first'
);

is_deeply(
    matched( pattern => qr/package Dirty;.*\$DB::single/s, directory => 'lib' ),
    [ p('lib/Dirty.pm') ],
    '/s kept: . crosses lines'
);
is_deeply( matched( pattern => qr/package Dirty;.*\$DB::single/, directory => 'lib' ), [], 'without /s, . does not cross lines' );
is_deeply( matched( pattern => qr/ \$DB :: single /x, directory => 'lib' ), [ p('lib/Dirty.pm') ],                 '/x kept' );
is_deeply( matched( pattern => qr/file::temp/i,       directory => 'bin' ), [ p('bin/README'), p('bin/tool.pl') ], '/i kept' );

is_deeply( matched( pattern => qr/\A#!/, directory => 'bin' ), [ p('bin/tool.pl') ], '\A anchors at the start of the file' );
is_deeply(
    matched( pattern => qr/\A(?=#!.*perl)(?!.*use\s+warnings)/s, directory => 'bin' ),
    [ p('bin/tool.pl') ],
    'a requirement written as lookaheads: scripts without warnings'
);

# One pattern
my $result = audit( pattern => qr/File::Temp/, directory => 'lib', include_exts => ['pm'] );
ok( !$result->{ok}, 'a match fails' );
is( $result->{name}, 'code audit: ' . qr/File::Temp/, 'default name shows the pattern' );
is_deeply( $result->{matches}[0]{rules}, ["${\ qr/File::Temp/}"], 'a single pattern is one rule named by its pattern' );

$result = audit( pattern => qr/never appears anywhere/, directory => 'lib' );
ok( $result->{ok}, 'no match passes' );
is_deeply( $result->{problems}, [], 'with no problems' );

# Rules
my @rules = (
    { name    => 'File::Temp', pattern => qr/\bFile::Temp\b/ },
    { name    => 'debugger',   pattern => qr/\$DB::single/ },
    { pattern => qr/never appears anywhere/ },
);
$result = audit( rules => \@rules, directory => 'lib', include_exts => ['pm'] );
ok( !$result->{ok}, 'rules: any rule matching fails' );
is( $result->{name}, 'code audit: 3 rules', 'rules: default name counts the rules' );
is_deeply(
    [ map { [ $_->{display}, $_->{rules} ] } @{ $result->{matches} } ],
    [ [ p('lib/Dirty.pm'), [ 'File::Temp', 'debugger' ] ], [ p('lib/Legacy/Old.pm'), ['File::Temp'] ] ],
    'rules: each file lists the rules it broke, in rule order'
);

$result = audit( rules => [ { pattern => qr/^use File::Temp;/ } ], directory => 'lib' );
is_deeply(
    $result->{matches}[0]{rules},
    ["${\ qr/^use File::Temp;/}"],
    'rules: an unnamed rule is named by its pattern, and gets /m'
);

$result = audit( rules => [ $rules[2] ], directory => 'lib' );
ok( $result->{ok}, 'rules: no rule matching passes' );

$result = audit( pattern => qr/x/, directory => 'lib', name => 'custom name' );
is( $result->{name}, 'custom name', 'name argument' );

done_testing;
