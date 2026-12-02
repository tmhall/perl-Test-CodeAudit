use strict;
use warnings;

use Test::More tests => 2;

use CPAN::Changes       ();
use ExtUtils::MakeMaker ();
use FindBin             ();
use Path::Tiny qw(path);

# Every Changes entry sits under a category heading, so readers can tell what
# reaches them from what doesn't.  Most important to users first.
my @CATEGORIES = qw(Incompatible Added Changed Fixed Internal);

my $root = path("$FindBin::Bin/..")->realpath;

my $version = MM->parse_version( $root->child('lib/Test/CodeAudit.pm')->stringify );
my $changes = CPAN::Changes->load( $root->child('Changes')->stringify );

subtest 'the current version' => sub {
    plan tests => 2;

    my $release = $changes->release($version);
    ok( $release, "Changes has an entry for $version" )
        or diag 'Add an entry for the new version to the top of Changes.';

    my @groups = $release ? grep {length} $release->groups : ();
    ok( scalar @groups, "the $version entry has a category heading" )
        or diag 'Put the entry under [' . join( '], [', @CATEGORIES ) . '].';
};

subtest 'every heading is a category' => sub {
    my @releases = $changes->releases;
    plan tests => scalar @releases;

    my %is_category = map { $_ => 1 } @CATEGORIES;

    for my $release (@releases) {
        my @unknown_groups = grep { length && !$is_category{$_} } $release->groups;
        is_deeply( \@unknown_groups, [], $release->version . ' uses only ' . join( ', ', @CATEGORIES ) );
    }
};
