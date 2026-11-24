use strict;
use warnings;

use Test::More;

use Carp qw(confess);
use Path::Tiny ();
use Test::Script;

use Test::CodeAudit ();

# Long literal messages, clearer without /x
## no critic (RegularExpressions::RequireExtendedFormatting RegularExpressions::ProhibitComplexRegexes)

# Where relative dirs resolve from. Each case lays out a repo in a temp dir,
# writes and runs a test script there, so root found from real calling file.
# Expected root shown by probe file in its lib/, listed relative to root.

# Temp dir removed when $temp goes out of scope. Cases use its real path,
# as root found from calling file always is.
my $temp     = Path::Tiny->tempdir;
my $temp_dir = $temp->realpath;

if ( my $skip_reason = skip_reason_for_temp_dir($temp_dir) ) {
    plan skip_all => $skip_reason;
} else {
    plan tests => 5;
}

delete $ENV{TEST_CODEAUDIT_ROOT};

# Unique probe names: earlier case's probe can't stand in for this one's
my $probe_count = 0;

# Lay out tree, write script calling code_audit_ok with args, run it. Pattern
# matches only probe files. expected_root (dir under temp dir): probe in its
# lib/, audit fails listing it relative to root. expected_exception: dies,
# message matches.
sub code_audit_ok_root_detection {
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

    for my $file (@$tree) {
        write_file_in_temp_dir( $file, '' );
    }

    my $probe = 'lib/probe' . ++$probe_count . '.pm';

    if ( defined $expected_root ) {
        write_file_in_temp_dir( "$expected_root/$probe", 'probe' );
    }

    my $call = q{code_audit_ok( name => 'audit', pattern => qr/\Aprobe\z/, } . $args . q{ )};

    # String eval: no calling file
    if ($string_eval) {
        $call = "eval q{ $call; 1 } or die \$@";
    }

    # die exits with \$!, which varies, so script prints exception, exits 255
    write_file_in_temp_dir( $script, <<"END_SCRIPT" );
use strict;
use warnings;
use Test::More tests => 1;
use Test::CodeAudit;
eval { $call; 1 } or do { print STDERR \$@; exit 255 };
END_SCRIPT

    # Test::Script wants path relative to cwd, forward slashes, as Path::Tiny
    # writes it
    my $script_path = path_in_temp_dir($script)->relative->stringify;

    local $ENV{TEST_CODEAUDIT_ROOT} = $env_test_codeaudit_root // $ENV{TEST_CODEAUDIT_ROOT};

    if ( defined $expected_root ) {
        script_fails( $script_path, { exit => 1 }, "$test_name: finds the probe" );
        script_stderr_like( qr/^\#\s+\Q$probe\E:1$/m, "$test_name: lists it relative to the root" );
    } else {
        script_fails( $script_path, { exit => 255 }, "$test_name: dies" );
        script_stderr_like( $expected_exception, "$test_name: says why" );
    }

    return;
}

subtest 'code_audit_ok(paths => ?, ...) finds the nearest .git' => sub {
    my @cases = (
        {   test_name     => 'a .git directory',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/deep/dir/x.t',
            args          => "paths => 'lib'",
            expected_root => 'git',
        },
        {   test_name     => 'not fooled by a nested t/',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/fixtures/t/y.t',
            args          => "paths => 'lib'",
            expected_root => 'git',
        },
        {   test_name     => 'a .git file, as in worktrees',
            tree          => ['worktree/.git'],
            script        => 'worktree/t/x.t',
            args          => "paths => 'lib'",
            expected_root => 'worktree',
        },
        {   test_name     => 'over a nearer build file',
            tree          => [ 'both/.git/HEAD', 'both/sub/Makefile.PL' ],
            script        => 'both/sub/t/x.t',
            args          => "paths => 'lib'",
            expected_root => 'both',
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_root_detection(%$_) for @cases;
};

subtest 'code_audit_ok(paths => ?, ...) finds the nearest root marker, in priority order' => sub {
    my @cases = (
        (   map {
                +{  test_name     => $_,
                    tree          => ["marker-$_/$_"],
                    script        => "marker-$_/t/x.t",
                    args          => "paths => 'lib'",
                    expected_root => "marker-$_",
                 }
                } Test::CodeAudit::_ROOT_MARKERS()    ## no critic (Subroutines::ProtectPrivateSubs) shared list
        ),
        {   test_name     => 'Makefile.PL over a nearer dist.ini',
            tree          => [ 'ranked/Makefile.PL', 'ranked/sub/dist.ini' ],
            script        => 'ranked/sub/t/x.t',
            args          => "paths => 'lib'",
            expected_root => 'ranked',
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_root_detection(%$_) for @cases;
};

subtest 'code_audit_ok(paths => ?, ...) without a root marker finds the parent of the outermost t/, xt/ or qa/' => sub {
    my @cases = (
        {   test_name     => 'outermost t/',
            script        => 'plain/t/fixtures/t/x.t',
            args          => "paths => 'lib'",
            expected_root => 'plain',
        },
        {   test_name     => 'xt/',
            script        => 'plain-xt/xt/x.t',
            args          => "paths => 'lib'",
            expected_root => 'plain-xt',
        },
        {   test_name     => 'qa/',
            script        => 'plain-qa/qa/server/unit/x.t',
            args          => "paths => 'lib'",
            expected_root => 'plain-qa',
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_root_detection(%$_) for @cases;
};

subtest 'code_audit_ok(root => ?, ...) and TEST_CODEAUDIT_ROOT come before detection' => sub {
    my @cases = (
        {   test_name     => 'a relative root resolves against the calling file',
            tree          => ['git/.git/HEAD'],
            script        => 'git/t/deep/dir/x.t',
            args          => "paths => 'lib', root => '../..'",
            expected_root => 'git/t',
        },
        {   test_name     => 'an absolute root',
            tree          => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script        => 'git/t/deep/dir/x.t',
            args          => "paths => 'lib', root => '${\ path_in_temp_dir('other') }'",
            expected_root => 'other',
        },
        {   test_name               => 'TEST_CODEAUDIT_ROOT',
            tree                    => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script                  => 'git/t/deep/dir/x.t',
            args                    => "paths => 'lib'",
            ENV_TEST_CODEAUDIT_ROOT => path_in_temp_dir('other'),
            expected_root           => 'other',
        },
        {   test_name               => 'the root argument beats TEST_CODEAUDIT_ROOT',
            tree                    => [ 'git/.git/HEAD', 'other/lib/C.pm' ],
            script                  => 'git/t/deep/dir/x.t',
            args                    => "paths => 'lib', root => '../..'",
            ENV_TEST_CODEAUDIT_ROOT => path_in_temp_dir('other'),
            expected_root           => 'git/t',
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_root_detection(%$_) for @cases;
};

subtest 'code_audit_ok(...) dies when no root can be found' => sub {
    my $nowhere = path_in_temp_dir('nothing/here');

    my @cases = (
        {   test_name          => 'a relative directory',
            tree               => ['nothing/here/README'],
            script             => 'nothing/here/x.t',
            args               => "paths => 'lib'",
            expected_exception =>
                qr/cannot find the repository root above \Q$nowhere\E; pass root => \.\.\. or set TEST_CODEAUDIT_ROOT/,
        },
        {   test_name          => 'an absolute directory',
            tree               => [ 'nothing/here/README', 'absolute/lib/A.pm' ],
            script             => 'nothing/here/x.t',
            args               => "paths => '${\ path_in_temp_dir('absolute/lib') }'",
            expected_exception =>
                qr/cannot find the repository root above \Q$nowhere\E; pass root => \.\.\. or set TEST_CODEAUDIT_ROOT/,
        },
        {   test_name          => 'a relative root with no calling file, as in a string eval',
            tree               => ['git/.git/HEAD'],
            script             => 'git/t/eval.t',
            args               => "paths => 'lib', root => 'relative'",
            string_eval        => 1,
            expected_exception => qr/cannot resolve root 'relative': the calling file is unknown, so give an absolute root/,
        },
    );

    plan tests => 2 * @cases;

    code_audit_ok_root_detection(%$_) for @cases;
};

# Why tests can't run in $temp_dir_to_check, or undef if they can. Root-like
# things outside it change answers: root marker in it or above, or test dir
# anywhere in its path.
sub skip_reason_for_temp_dir {
    my ($temp_dir_to_check) = @_;

    my @dirs = ($temp_dir_to_check);

    while ( !$dirs[-1]->is_rootdir ) {
        push @dirs, $dirs[-1]->parent;
    }

    my %test_dirs = map { $_ => 1 } Test::CodeAudit::_TEST_DIRS();    ## no critic (Subroutines::ProtectPrivateSubs) shared list

    my $skip_reason;

    for my $dir (@dirs) {
        if ( my ($marker) = grep { $dir->child($_)->exists } Test::CodeAudit::_ROOT_MARKERS() ) {    ## no critic (Subroutines::ProtectPrivateSubs) shared list
            $skip_reason = "$dir, at or above the temporary directory, has $marker, so it looks like a repository root";
            last;
        }

        if ( $test_dirs{ $dir->basename } ) {
            $skip_reason = "the temporary directory $temp_dir_to_check is under a ${\ $dir->basename }/ directory";
            last;
        }
    }

    return $skip_reason;
}

sub path_in_temp_dir {
    my ($relative) = @_;
    return $temp_dir->child($relative);
}

sub write_file_in_temp_dir {
    my ( $relative, $content ) = @_;
    path_in_temp_dir($relative)->touchpath->spew_raw($content);
    return;
}
