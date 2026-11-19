package Local::Diag;

use 5.010;
use strict;
use warnings;

BEGIN {
    our @EXPORT_OK = qw(files_listed_in_diag);
}

use Exporter 5.57 qw(import);

# Files a failing ok_code_audit lists, in order: each indented four spaces,
# followed by ": " and the rules it broke when there is more than one rule
sub files_listed_in_diag {
    my ($diag) = @_;

    my @files_listed_in_diag = map { /\A [ ]{4} (.+?) (?: :[ ] | \z )/x ? $1 : () } split /\n/, $diag;

    return @files_listed_in_diag;
}

1;
