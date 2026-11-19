package Local::ListedFiles;

use 5.010;
use strict;
use warnings;

BEGIN {
    our @EXPORT_OK = qw(listed_files);
}

use Exporter 5.57 qw(import);

# Files a failing ok_code_audit lists, in order: each indented four spaces,
# followed by ": " and the rules it broke when there is more than one rule
sub listed_files {
    my ($diag) = @_;

    my @listed_files = map { /\A [ ]{4} (.+?) (?: :[ ] | \z )/x ? $1 : () } split /\n/, $diag;

    return @listed_files;
}

1;
