use strict;
use warnings;

use Test::More;

use Carp qw(confess);
use Cwd ();
use File::Path qw(mkpath);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin ();
use Test::Script;

use lib "$FindBin::Bin/lib";
use Local::Paths qw(native_path);
use Test::CodeAudit ();

# The expected messages are long literals, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitComplexRegexes)

# Where relative directories are resolved from. Each case lays out a
# repository in a temporary directory, writes a test script into it that
# makes one ok_code_audit call, and runs it, so the root is found from a real
# calling file. A case shows the root it expects with a probe file in that
# root's lib/, which the audit must list, relative to the root.

my $temp_dir = Cwd::abs_path( tempdir( CLEANUP => 1 ) );

if ( my $skip_reason = skip_reason_for_temp_dir($temp_dir) ) {
    plan skip_all => $skip_reason;
} else {
    plan tests => 5;
}

delete $ENV{TEST_CODEAUDIT_ROOT};

# The relative path is written with / on every platform
sub path_in_temp_dir {
    my ($relative) = @_;
    return File::Spec->catfile( $temp_dir, split m{/}, $relative );
}

sub write_file_in_temp_dir {
    my ( $relative, $content ) = @_;
    my $file = path_in_temp_dir($relative);
    my ( $volume, $dirs ) = File::Spec->splitpath($file);
    mkpath( File::Spec->catpath( $volume, $dirs, '' ) );
    open my $fh, '>', $file or die "cannot create $file: $!";
    print {$fh} $content or die "cannot write $file: $!";
    close $fh            or die "cannot close $file: $!";
    return;
}

# Each probe file has its own name, so a probe left by an earlier case under
# another root can't stand in for this case's
my $probe_count = 0;

# Lays out tree, writes a test script at script that calls ok_code_audit with
# args, and runs it. The audit's pattern matches only probe files. With
# expected_root, a directory under the temporary directory, writes a probe
# file in its lib/ and checks that the audit fails listing it relative to that
# root. With expected_exception, checks that the call dies with a message
# matching it.
sub ok_code_audit_root_detection {
    my %args = @_;

    my $test_name               = delete $args{test_name} // confess 'test_name is required';
    my $tree                    = delete $args{tree}      // [];
    my $script                  = delete $args{script}    // confess 'script is required';
    my $args                    = delete $args{args}      // confess 'args is required';
    my $string_eval             = delete $args{string_eval};
    my $env_test_codeaudit_root = delete $args{ENV_TEST_CODEAUDIT_ROOT};
    my $expected_root           = delete $args{expected_root};
    my $expected_exception      = delete $args{expected_exception};

    confess "Unrecognized parameters: @{[ keys %args ]}" if keys %args;

    write_file_in_temp_dir( $_, '' ) for @$tree;

    my $probe = 'lib/probe' . ++$probe_count . '.pm';
    write_file_in_temp_dir( "$expected_root/$probe", 'probe' ) if defined $expected_root;

    # A string eval has no calling file
    my $call = q{ok_code_audit( name => 'audit', pattern => qr/\Aprobe\z/, } . $args . q{ )};
    $call = "eval q{ $call; 1 } or die \$@" if $string_eval;

    # A die exits with \$! as its status, which varies, so the script reports
    # the exception itself and exits with 255
    write_file_in_temp_dir( $script, <<"END_SCRIPT" );
use strict;
use warnings;
use Test::More tests => 1;
use Test::CodeAudit;
eval { $call; 1 } or do { print STDERR \$@; exit 255 };
END_SCRIPT

    # Test::Script wants the path relative to the current directory, with
    # forward slashes
    my $script_path = join '/', File::Spec->splitdir( File::Spec->abs2rel( path_in_temp_dir($script) ) );

    local $ENV{TEST_CODEAUDIT_ROOT} = $env_test_codeaudit_root // $ENV{TEST_CODEAUDIT_ROOT};

    if ( defined $expected_root ) {
        script_fails( $script_path, { exit => 1 }, "$test_name: finds the probe" );
        script_stderr_like( qr/^\#\s+\Q${\ native_path($probe) }\E$/m, "$test_name: lists it relative to the root" );
    } else {
        script_fails( $script_path, { exit => 255 }, "$test_name: dies" );
        script_stderr_like( $expected_exception, "$test_name: says why" );
    }

    return;
}

subtest 'ok_code_audit(directory => ?, ...) finds the nearest .git' => sub {
    my @cases = (
        {   test_name     => 'a .git directory',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/deep/dir/x.t',
            args          => "directory => 'lib'",
            expected_root => 'git',
        },
        {   test_name     => 'not fooled by a nested t/',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/fixtures/t/y.t',
            args          => "directory => 'lib'",
            expected_root => 'git',
        },
        {   test_name     => 'a .git file, as in worktrees',
            tree          => ['worktree/.git'],
            script        => 'worktree/t/x.t',
            args          => "directory => 'lib'",
            expected_root => 'worktree',
        },
        {   test_name     => 'over a nearer build file',
            tree          => [ 'both/.git/HEAD', 'both/sub/Makefile.PL' ],
            script        => 'both/sub/t/x.t',
            args          => "directory => 'lib'",
            expected_root => 'both',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_root_detection(%$_) for @cases;
};

subtest 'ok_code_audit(directory => ?, ...) finds the nearest root marker, in priority order' => sub {
    my @cases = (
        (   map {
                +{  test_name     => $_,
                    tree          => ["marker-$_/$_"],
                    script        => "marker-$_/t/x.t",
                    args          => "directory => 'lib'",
                    expected_root => "marker-$_",
                 }
            } Test::CodeAudit::ROOT_MARKERS()
        ),
        {   test_name     => 'Makefile.PL over a nearer dist.ini',
            tree          => [ 'ranked/Makefile.PL', 'ranked/sub/dist.ini' ],
            script        => 'ranked/sub/t/x.t',
            args          => "directory => 'lib'",
            expected_root => 'ranked',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_root_detection(%$_) for @cases;
};

subtest 'ok_code_audit(directory => ?, ...) without a root marker finds the parent of the outermost t/, xt/ or qa/' => sub {
    my @cases = (
        {   test_name     => 'outermost t/',
            script        => 'plain/t/fixtures/t/x.t',
            args          => "directory => 'lib'",
            expected_root => 'plain',
        },
        {   test_name     => 'xt/',
            script        => 'plain-xt/xt/x.t',
            args          => "directory => 'lib'",
            expected_root => 'plain-xt',
        },
        {   test_name     => 'qa/',
            script        => 'plain-qa/qa/server/unit/x.t',
            args          => "directory => 'lib'",
            expected_root => 'plain-qa',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_root_detection(%$_) for @cases;
};

subtest 'ok_code_audit(root => ?, ...) and TEST_CODEAUDIT_ROOT come before detection' => sub {
    my @cases = (
        {   test_name     => 'a relative root resolves against the calling file',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/deep/dir/x.t',
            args          => "directory => 'lib', root => '../..'",
            expected_root => 'git/t',
        },
        {   test_name     => 'an absolute root',
            tree          => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script        => 'git/t/deep/dir/x.t',
            args          => "directory => 'lib', root => '${\ path_in_temp_dir('other') }'",
            expected_root => 'other',
        },
        {   test_name               => 'TEST_CODEAUDIT_ROOT',
            tree                    => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script                  => 'git/t/deep/dir/x.t',
            args                    => "directory => 'lib'",
            ENV_TEST_CODEAUDIT_ROOT => path_in_temp_dir('other'),
            expected_root           => 'other',
        },
        {   test_name               => 'the root argument beats TEST_CODEAUDIT_ROOT',
            tree                    => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script                  => 'git/t/deep/dir/x.t',
            args                    => "directory => 'lib', root => '../..'",
            ENV_TEST_CODEAUDIT_ROOT => path_in_temp_dir('other'),
            expected_root           => 'git/t',
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_root_detection(%$_) for @cases;
};

subtest 'ok_code_audit(...) dies when no root can be found' => sub {
    my $nowhere = path_in_temp_dir('nothing/here');

    my @cases = (
        {   test_name          => 'a relative directory',
            tree               => ['nothing/here/README'],
            script             => 'nothing/here/x.t',
            args               => "directory => 'lib'",
            expected_exception =>
                qr/cannot find the repository root above \Q$nowhere\E; pass root => \.\.\. or set TEST_CODEAUDIT_ROOT/,
        },
        {   test_name          => 'an absolute directory',
            tree               => [ 'nothing/here/README', 'absolute/lib/A.pm' ],
            script             => 'nothing/here/x.t',
            args               => "directory => '${\ path_in_temp_dir('absolute/lib') }'",
            expected_exception =>
                qr/cannot find the repository root above \Q$nowhere\E; pass root => \.\.\. or set TEST_CODEAUDIT_ROOT/,
        },
        {   test_name          => 'a relative root with no calling file, as in a string eval',
            tree               => ['git/.git/HEAD'],
            script             => 'git/t/eval.t',
            args               => "directory => 'lib', root => 'relative'",
            string_eval        => 1,
            expected_exception => qr/cannot resolve root 'relative': the calling file is unknown, so give an absolute root/,
        },
    );

    plan tests => 2 * @cases;

    ok_code_audit_root_detection(%$_) for @cases;
};

# Why these tests can't run with the temporary directory at $temp_dir_to_check, or
# undef if they can. The cases lay out their own repositories inside it, so
# anything outside it that looks like a root would change the answers: a root
# marker in it or any directory above it, or a test directory anywhere in its
# path.
sub skip_reason_for_temp_dir {
    my ($temp_dir_to_check) = @_;

    my $skip_reason;

    my @root_markers = Test::CodeAudit::ROOT_MARKERS();
    my $dir          = $temp_dir_to_check;
    while ( !defined $skip_reason ) {
        my ($marker) = grep { -e File::Spec->catfile( $dir, $_ ) } @root_markers;
        if ( defined $marker ) {
            $skip_reason = "$dir, at or above the temporary directory, has $marker, so it looks like a repository root";
        } else {
            my $parent = Cwd::abs_path( File::Spec->catdir( $dir, File::Spec->updir ) );
            last if $parent eq $dir;
            $dir = $parent;
        }
    }

    if ( !defined $skip_reason ) {
        my %test_dirs = map { $_ => 1 } Test::CodeAudit::TEST_DIRS();
        my ($test_dir) = grep { $test_dirs{$_} } File::Spec->splitdir($temp_dir_to_check);
        $skip_reason = "the temporary directory $temp_dir_to_check is under a $test_dir/ directory" if defined $test_dir;
    }

    return $skip_reason;
}
