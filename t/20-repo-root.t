use strict;
use warnings;

use Test::More;

use Cwd ();
use File::Path qw(mkpath);
use File::Spec;
use File::Temp qw(tempdir);
use Test::Script;

# The expected messages are long literals, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitComplexRegexes)

# Where relative directories are resolved from. Each case writes a test
# script into a repository laid out in a temporary directory and runs it, so
# the root is found from a real calling file. Under TEST_VERBOSE,
# ok_code_audit notes the root it used.

my $base = Cwd::abs_path( tempdir( CLEANUP => 1 ) );

# Anything above the temporary directory that looks like a root would change
# the answers
my @markers   = ( '.git', qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST) );
my %test_dirs = map { $_ => 1 } qw(t xt qa);
my $dir       = $base;
while (1) {
    for my $marker (@markers) {
        plan skip_all => "$dir, above the temporary directory, looks like a repository root"
            if -e File::Spec->catfile( $dir, $marker );
    }
    my $parent = Cwd::abs_path( File::Spec->catdir( $dir, File::Spec->updir ) );
    last if $parent eq $dir;
    $dir = $parent;
}
for my $part ( File::Spec->splitdir($base) ) {
    plan skip_all => "the temporary directory $base is under a t/, xt/ or qa/ directory" if $test_dirs{$part};
}
plan tests => 39;

delete $ENV{TEST_CODEAUDIT_ROOT};

# An absolute path inside the temporary directory
sub path {
    my ($relative) = @_;
    return File::Spec->catfile( $base, split m{/}, $relative );
}

sub write_file {
    my ( $relative, $content ) = @_;
    my $file = path($relative);
    my ( $volume, $dirs ) = File::Spec->splitpath($file);
    mkpath( File::Spec->catpath( $volume, $dirs, '' ) );
    open my $fh, '>', $file or die "cannot create $file: $!";
    print {$fh} $content or die "cannot write $file: $!";
    close $fh            or die "cannot close $file: $!";
    return;
}

sub touch {
    my @relative = @_;
    write_file( $_, '' ) for @relative;
    return;
}

# Writes a test script that makes one ok_code_audit call, with the given
# argument source and a pattern that matches nothing, not even the script, and returns its path as Test::Script wants it: relative to
# the current directory, with forward slashes
sub audit_script {
    my ( $relative, $arguments ) = @_;
    write_file( $relative, <<"END_SCRIPT" );
use strict;
use warnings;
use Test::More tests => 1;
use Test::CodeAudit;
ok_code_audit( name => 'audit', pattern => qr/z{100}/, $arguments );
END_SCRIPT
    return join '/', File::Spec->splitdir( File::Spec->abs2rel( path($relative) ) );
}

# Runs an audit of '.' from a script at $relative, and checks the root it used
sub root_is {
    my ( $relative, $expected, $name, $arguments ) = @_;
    $arguments = "directory => '.'" . ( defined $arguments ? ", $arguments" : '' );
    local $ENV{TEST_VERBOSE} = 1;
    script_runs( audit_script( $relative, $arguments ), "$name: passes" );
    script_stdout_like( qr/^\# code audit root: \Q$expected\E;/m, "$name: root" );
    return;
}

# Runs a script expected to fail its audit, and checks the diagnostics
sub audit_fails {
    my ( $relative, $arguments, $diag, $name ) = @_;
    script_fails( audit_script( $relative, $arguments ), { exit => 1 }, "$name: fails" );
    script_stderr_like( $diag, "$name: says why" );
    return;
}

# The nearest .git, file or directory
touch( 'git/.git/HEAD', 'git/lib/A.pm' );
root_is( 'git/t/deep/dir/x.t',   path('git'), 'git: nearest .git directory' );
root_is( 'git/t/fixtures/t/y.t', path('git'), 'git: not fooled by a nested t/' );

touch( 'worktree/.git', 'worktree/lib/A.pm' );
root_is( 'worktree/t/x.t', path('worktree'), 'git: a .git file, as in worktrees' );

touch( 'both/.git/HEAD', 'both/sub/Makefile.PL' );
root_is( 'both/sub/t/x.t', path('both'), 'git wins over a nearer build file' );

# Else the nearest build file
for my $file (qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST)) {
    touch("dist-$file/$file");
    root_is( "dist-$file/t/x.t", path("dist-$file"), "build file: $file" );
}

# Else the parent of the outermost t/, xt/ or qa/
root_is( 'plain/t/fixtures/t/x.t',      path('plain'),    'test dir: outermost t/' );
root_is( 'plain-xt/xt/x.t',             path('plain-xt'), 'test dir: xt/' );
root_is( 'plain-qa/qa/server/unit/x.t', path('plain-qa'), 'test dir: qa/' );

# The root argument and TEST_CODEAUDIT_ROOT come first
touch('other/lib/C.pm');
root_is( 'git/t/deep/dir/x.t', path('git/t'), 'a relative root resolves against the calling file', "root => '../..'" );
root_is( 'git/t/deep/dir/x.t', path('other'), 'an absolute root', "root => '${\ path('other') }'" );
{
    local $ENV{TEST_CODEAUDIT_ROOT} = path('other');
    root_is( 'git/t/deep/dir/x.t', path('other'), 'TEST_CODEAUDIT_ROOT beats detection' );
    root_is( 'git/t/deep/dir/x.t', path('git/t'), 'the root argument beats TEST_CODEAUDIT_ROOT', "root => '../..'" );
}

# No root
touch('nothing/here/README');
my $nowhere = path('nothing/here');
my $missing = path('missing');
audit_fails(
    'nothing/here/x.t',
    "directory => 'lib'",
    qr/cannot find the repository root above \Q$nowhere\E; pass root => \.\.\. or set TEST_CODEAUDIT_ROOT/,
    'no root for a relative directory'
);
script_runs( audit_script( 'nothing/here/x.t', "directory => '${\ path('git/lib') }'" ), 'an absolute directory needs no root' );
audit_fails(
    'git/t/x.t',
    "directory => 'lib', root => '$missing'",
    qr/root '\Q$missing\E' is not a directory/,
    'a root that does not exist'
);

# Called from code with no file, such as a string eval, a relative root has
# nothing to resolve against
write_file( 'git/t/eval.t', <<'END_SCRIPT' );
use strict;
use warnings;
use Test::More tests => 1;
use Test::CodeAudit;
eval q{ ok_code_audit( name => 'audit', pattern => qr/x/, directory => 'lib', root => 'relative' ); 1 } or die $@;
END_SCRIPT
script_fails(
    join( '/', File::Spec->splitdir( File::Spec->abs2rel( path('git/t/eval.t') ) ) ),
    { exit => 1 },
    'a relative root with no calling file: fails'
);
script_stderr_like( qr/cannot resolve root 'relative': the calling file is unknown, so give an absolute root/,
    'a relative root with no calling file: says why' );
