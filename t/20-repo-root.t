use strict;
use warnings;

use Cwd ();
use File::Path qw(mkpath);
use File::Spec;
use File::Temp qw(tempdir);
use Test::More;
use Test::CodeAudit;

# The tests call the module's private subs, and match long literal messages
## no critic (Subroutines::ProtectPrivateSubs RegularExpressions::RequireExtendedFormatting)

my $base = Cwd::abs_path( tempdir( CLEANUP => 1 ) );

# The rules walk up from the calling file, so anything above the temporary
# directory that looks like a root would change the answers
my @markers = ( '.git', qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST) );
for my $dir ( Test::CodeAudit::_ancestors($base) ) {
    for my $marker (@markers) {
        plan skip_all => "$dir, above the temporary directory, looks like a repository root"
            if -e File::Spec->catfile( $dir, $marker );
    }
}
my %test_dirs = map { $_ => 1 } qw(t xt qa);
for my $part ( File::Spec->splitdir($base) ) {
    plan skip_all => "the temporary directory $base is under a t/, xt/ or qa/ directory" if $test_dirs{$part};
}
plan tests => 23;

sub path {
    my ($relative) = @_;
    return File::Spec->catfile( $base, split m{/}, $relative );
}

sub touch {
    my @relative = @_;
    for my $relative (@relative) {
        my $file = path($relative);
        my ( $volume, $dirs ) = File::Spec->splitpath($file);
        mkpath( File::Spec->catpath( $volume, $dirs, '' ) );
        open my $fh, '>', $file or die "cannot create $file: $!";
        close $fh or die "cannot close $file: $!";
    }
    return;
}

sub root_for {
    my ($relative) = @_;
    return Test::CodeAudit::_detect_root( path($relative) );
}

# Git rule
touch( 'git/.git/HEAD', 'git/t/deep/dir/x.t', 'git/t/fixtures/t/y.t' );
is( root_for('git/t/deep/dir'),   path('git'), 'git: nearest .git directory' );
is( root_for('git/t/fixtures/t'), path('git'), 'git: not fooled by a nested t/' );

touch( 'worktree/.git', 'worktree/t/x.t' );
is( root_for('worktree/t'), path('worktree'), 'git: a .git file, as in worktrees' );

touch( 'both/.git/HEAD', 'both/sub/Makefile.PL', 'both/sub/t/x.t' );
is( root_for('both/sub/t'), path('both'), 'git rule wins over a nearer build file' );

# Build-file rule
for my $file (qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST)) {
    touch( "dist-$file/$file", "dist-$file/t/x.t" );
    is( root_for("dist-$file/t"), path("dist-$file"), "build file: $file" );
}

# Test directory rule
touch( 'plain/t/fixtures/t/x.t', 'plain-xt/xt/x.t', 'plain-qa/qa/server/unit/x.t' );
is( root_for('plain/t/fixtures/t'),      path('plain'),    'test dir: outermost t/' );
is( root_for('plain-xt/xt'),             path('plain-xt'), 'test dir: xt/' );
is( root_for('plain-qa/qa/server/unit'), path('plain-qa'), 'test dir: qa/' );

touch('nothing/here/x.t');
is( root_for('nothing/here'), undef, 'no root found' );

# Through _audit: which root wins, and relative roots
touch( 'git/lib/A.pm', 'git/t/lib/B.pm', 'other/lib/C.pm' );
my $caller = path('git/t/deep/dir/x.t');

sub audit_root {
    my @args   = @_;
    my $result = Test::CodeAudit::_audit( $caller, pattern => qr/x/, @args );
    return $result->{root};
}

{
    local $ENV{TEST_CODEAUDIT_ROOT} = undef;
    is( audit_root( directory => 'lib' ), path('git'), 'detected root by default' );
    is( audit_root( directory => 'lib', root => '../..' ), path('git/t'), 'relative root resolves against the calling file' );
    is( audit_root( directory => 'lib', root => path('other') ), path('other'), 'absolute root' );

    local $ENV{TEST_CODEAUDIT_ROOT} = path('other');
    is( audit_root( directory => 'lib' ),                  path('other'), 'TEST_CODEAUDIT_ROOT beats detection' );
    is( audit_root( directory => 'lib', root => '../..' ), path('git/t'), 'root argument beats TEST_CODEAUDIT_ROOT' );
}

{
    local $ENV{TEST_CODEAUDIT_ROOT} = undef;
    my $result = Test::CodeAudit::_audit(
        path('nothing/here/x.t'),
        pattern   => qr/x/,
        directory => 'lib'
    );
    ok( !$result->{ok}, 'no root for a relative directory fails' );
    like( $result->{problems}[0], qr/cannot find the repository root.*TEST_CODEAUDIT_ROOT/, 'and says how to fix it' );

    $result = Test::CodeAudit::_audit(
        path('nothing/here/x.t'),
        pattern   => qr/x/,
        directory => path('git/lib')
    );
    ok( $result->{ok}, 'absolute paths need no root' );

    $result = Test::CodeAudit::_audit(
        undef,
        pattern   => qr/x/,
        directory => 'lib',
        root      => 'relative'
    );
    like( $result->{problems}[0], qr/calling file is unknown/, 'a relative root without a calling file fails' );

    $result = Test::CodeAudit::_audit(
        $caller,
        pattern   => qr/x/,
        directory => 'lib',
        root      => path('missing')
    );
    like( $result->{problems}[0], qr/is not a directory/, 'a root that does not exist fails' );
}
