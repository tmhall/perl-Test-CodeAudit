#!/usr/bin/env perl
#
# release-issues.pl: tie each issue to the one release its code ships in.
#
#   tools/release-issues.pl check <branch> <base> <head>
#       fail if the pull request adds code for an issue that has shipped
#       (.github/workflows/issue-reference.yml)
#   tools/release-issues.pl set-milestones [--dry-run]
#       put the issues and pull requests that are in HEAD, but in no release
#       yet, in the next version's milestone (.github/workflows/milestones.yml)
#
# Git is the record: an issue has shipped when a v* tag contains a commit,
# merges apart, whose subject starts with "Issue #<n> ". Milestones are a
# readable copy, never read to decide what shipped. Without a v* tag, both
# commands do nothing.
#
# Exit status: 0 fine, or nothing to do; 1 an issue has shipped, or a
# milestone could not be set; 2 git or gh failed, or the arguments are wrong.

use 5.014;
use strict;
use warnings;

use IO::Handle ();

# In step with what git and gh write to stderr
STDOUT->autoflush(1);

my $USAGE = <<'END_USAGE';
usage: tools/release-issues.pl check <branch> <base> <head>
       tools/release-issues.pl set-milestones [--dry-run]
END_USAGE

my $exit_status = eval { main(@ARGV) };

if ( !defined $exit_status ) {
    print STDERR $@;
    $exit_status = 2;
}

exit $exit_status;

sub main {
    my ( $command, @args ) = @_;

    $command //= '';

    my $status;

    if ( $command eq 'check' && @args == 3 ) {
        my ( $branch, $base, $head ) = @args;
        $status = check( branch => $branch, base => $base, head => $head );
    } elsif ( $command eq 'set-milestones' && "@args" =~ /\A(?:--dry-run)?\z/ ) {
        $status = set_milestones( dry_run => scalar @args );
    } else {
        die $USAGE;
    }

    return $status;
}

sub check {
    my %args = @_;

    my $branch = delete $args{branch} // die "branch is required\n";
    my $base   = delete $args{base}   // die "base is required\n";
    my $head   = delete $args{head}   // die "head is required\n";

    die "Unrecognized parameters: @{[ keys %args ]}\n" if keys %args;

    # Nothing new: a release's own pull request, once the release is tagged
    return 0 if _lines_from( 'git', 'tag', '--list', 'v*', '--contains', $head );

    my ($branch_issue) = $branch =~ /\Aissue-(\d+)-/;
    my %is_named       = map { $_ => 1 } grep {defined} $branch_issue, _issues_with_commits_in("$base..$head");

    my $version_shipped_in = _version_each_issue_shipped_in();
    my @shipped_issues     = grep { $version_shipped_in->{$_} } sort { $a <=> $b } keys %is_named;

    for my $issue (@shipped_issues) {
        print "::error::#$issue shipped in $version_shipped_in->{$issue}; open a new issue that links to it\n";
    }

    return @shipped_issues ? 1 : 0;
}

sub set_milestones {
    my %args = @_;

    my $dry_run = delete $args{dry_run} // die "dry_run is required\n";

    die "Unrecognized parameters: @{[ keys %args ]}\n" if keys %args;

    my @release_tags = _release_tags();

    if ( !@release_tags ) {
        print "No v* tag, so nothing has been released: nothing to do.\n";
        return 0;
    }

    my $version = _next_version();

    my %is_released = map { $_ => 1 } @release_tags;

    if ( !defined $version || $is_released{"v$version"} ) {
        print "Changes has no Not Released entry at the top: nothing to do until one is opened.\n";
        return 0;
    }

    # By commit, not merge time, so each run picks up what an earlier one missed
    my @unreleased = ( 'HEAD', '--not', @release_tags );
    my @pull_requests;

    for my $subject ( _lines_from( 'git', 'log', '--merges', '--format=%s', @unreleased ) ) {
        my ( $pull_request, $branch ) = $subject =~ m{ \A Merge [ ] pull [ ] request [ ] [#](\d+) [ ] from [ ] [^/]+ / (\S+) }x
            or next;

        # A release's own pull request merges just after its tag
        next if $branch =~ / \A issue- \d+ -release \z /x;

        push @pull_requests, $pull_request;
    }

    my @issues = _issues_with_commits_in(@unreleased);

    my $milestone          = _find_or_create_milestone( version => $version, dry_run => $dry_run );
    my %is_in_milestone    = map { $_ => 1 } defined $milestone ? _numbers_in_milestone($milestone) : ();
    my $version_shipped_in = _version_each_issue_shipped_in();
    my $failures           = 0;

    # One that fails doesn't hold back the rest; the next run tries it again
    for my $number ( sort { $a <=> $b } @pull_requests, @issues ) {
        my $done = eval {
            if ( my $shipped_version = $version_shipped_in->{$number} ) {
                _say_it_ships_again(
                    issue           => $number,
                    shipped_version => $shipped_version,
                    version         => $version,
                    dry_run         => $dry_run,
                );
            } elsif ( !$is_in_milestone{$number} ) {
                _put_in_milestone(
                    number    => $number,
                    milestone => $milestone,
                    version   => $version,
                    dry_run   => $dry_run,
                );
            }

            1;
        };

        if ( !$done ) {
            print "::error::#$number: $@";
            $failures++;
        }
    }

    return $failures ? 1 : 0;
}

# The version of the top entry in Changes, if it is Not Released
sub _next_version {
    return if !_lines_from( 'git', 'ls-tree', '--name-only', 'HEAD', 'Changes' );

    my ($top_entry)    = grep {/\A\d/} _lines_from( 'git', 'show', 'HEAD:Changes' );
    my ($next_version) = ( $top_entry // '' ) =~ / \A (\S+) \s+ Not [ ] Released \b /x;

    return $next_version;
}

# A reference to a hash of each shipped issue to the first version it is in
sub _version_each_issue_shipped_in {
    my %version_shipped_in;
    my @earlier_tags;

    for my $tag ( _release_tags() ) {
        my $version = $tag =~ s/\Av//r;

        for my $issue ( _issues_with_commits_in( $tag, '--not', @earlier_tags ) ) {
            $version_shipped_in{$issue} //= $version;
        }

        push @earlier_tags, $tag;
    }

    return \%version_shipped_in;
}

# Oldest version first
sub _release_tags {
    my @release_tags = _lines_from( 'git', 'tag', '--list', 'v*', '--sort=version:refname' );

    return @release_tags;
}

# The issues named by the commits git log lists, merges apart: "Issue #5 Merge
# main" on a parent issue's branch is no code of its own
sub _issues_with_commits_in {
    my @revisions = @_;

    my %is_named;

    for my $subject ( _lines_from( 'git', 'log', '--no-merges', '--format=%s', @revisions ) ) {
        if ( $subject =~ / \A (?: (?:fixup|squash|amend) ! [ ] )* Issue [ ] [#](\d+) [ ] /x ) {
            $is_named{$1} = 1;
        }
    }

    my @issues = sort { $a <=> $b } keys %is_named;

    return @issues;
}

# The number GitHub's API knows the version's milestone by; undef in a dry run
# that would create it
sub _find_or_create_milestone {
    my %args = @_;

    my $version = delete $args{version} // die "version is required\n";
    my $dry_run = delete $args{dry_run} // die "dry_run is required\n";

    die "Unrecognized parameters: @{[ keys %args ]}\n" if keys %args;

    my @milestones = _lines_from( 'gh', 'api', '--paginate', 'repos/{owner}/{repo}/milestones?state=all&per_page=100',
        '--jq', '.[] | "\(.number) \(.title)"' );
    my ($milestone) = map { / \A (\d+) [ ] \Q$version\E \z /x ? $1 : () } @milestones;

    if ( !defined $milestone ) {
        _announce( "Create the milestone $version", $dry_run );

        if ( !$dry_run ) {
            ($milestone) = _lines_from( 'gh', 'api', '-X', 'POST', 'repos/{owner}/{repo}/milestones',
                '-f', "title=$version", '--jq', '.number' );
        }
    }

    return $milestone;
}

# Issues and pull requests, open and closed
sub _numbers_in_milestone {
    my ($milestone) = @_;

    my @numbers
        = _lines_from( 'gh', 'api', '--paginate', "repos/{owner}/{repo}/issues?milestone=$milestone&state=all&per_page=100",
        '--jq', '.[].number' );

    return @numbers;
}

# For an issue or a pull request, which GitHub's API numbers and treats alike
sub _put_in_milestone {
    my %args = @_;

    my $number    = delete $args{number} // die "number is required\n";
    my $milestone = delete $args{milestone};                              # undef in a dry run
    my $version   = delete $args{version} // die "version is required\n";
    my $dry_run   = delete $args{dry_run} // die "dry_run is required\n";

    die "Unrecognized parameters: @{[ keys %args ]}\n" if keys %args;

    my ( $kind, $old_version ) = _lines_from( 'gh', 'api', "repos/{owner}/{repo}/issues/$number",
        '--jq', '(if .pull_request then "pull request" else "issue" end), (.milestone.title // "")' );

    _announce( "Put $kind #$number in $version" . ( length $old_version ? ", from $old_version" : '' ), $dry_run );

    return if $dry_run;

    _lines_from( 'gh', 'api', '-X', 'PATCH', "repos/{owner}/{repo}/issues/$number", '-F', "milestone=$milestone", '--silent' );

    if ( $kind eq 'issue' && length $old_version ) {
        _comment( $number, "Moved from the $old_version milestone to $version, the release its code will ship in." );
    }

    return;
}

# The issue stays in the release it shipped in; say so once, not on every run
sub _say_it_ships_again {
    my %args = @_;

    my $issue           = delete $args{issue}           // die "issue is required\n";
    my $shipped_version = delete $args{shipped_version} // die "shipped_version is required\n";
    my $version         = delete $args{version}         // die "version is required\n";
    my $dry_run         = delete $args{dry_run}         // die "dry_run is required\n";

    die "Unrecognized parameters: @{[ keys %args ]}\n" if keys %args;

    my $comment
        = "This issue shipped in $shipped_version, and more code that names it will ship in $version. It stays in $shipped_version; the later pull request is in the $version milestone.";
    my %is_posted = map { $_ => 1 }
        _lines_from( 'gh', 'api', '--paginate', "repos/{owner}/{repo}/issues/$issue/comments?per_page=100", '--jq', '.[].body' );

    return if $is_posted{$comment};

    _announce( "Comment on issue #$issue, which shipped in $shipped_version, that more of it will ship in $version", $dry_run );

    if ( !$dry_run ) {
        _comment( $issue, $comment );
    }

    return;
}

sub _comment {
    my ( $issue, $comment ) = @_;

    _lines_from( 'gh', 'api', '-X', 'POST', "repos/{owner}/{repo}/issues/$issue/comments", '-f', "body=$comment", '--silent' );

    return;
}

sub _announce {
    my ( $change, $dry_run ) = @_;

    print $dry_run ? "Would: $change\n" : "$change\n";

    return;
}

# A command's output; dies if it fails, after its own message on stderr
sub _lines_from {
    my @command = @_;

    open my $output_fh, '-|', @command
        or die "Can't run $command[0]: $!\n";
    chomp( my @lines = <$output_fh> );

    close $output_fh
        or die "@command[ 0, 1 ] failed\n";

    return @lines;
}
