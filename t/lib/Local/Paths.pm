package Local::Paths;

use strict;
use warnings;

use Exporter 5.57 qw(import);
use File::Spec;

# Path helpers shared by the test files
our @EXPORT_OK = qw(native_path);

# A relative path written with /, in the platform's form, as ok_code_audit's
# diagnostics show it
sub native_path {
    my ($relative) = @_;
    return File::Spec->catfile( split m{/}, $relative );
}

1;
