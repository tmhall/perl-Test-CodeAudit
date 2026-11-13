use strict;
use warnings;

use Test::More tests => 5;

use Test::CodeAudit;

# The distribution audits its own code

ok_code_audit(
    name      => 'no debugger breakpoints in lib/',
    pattern   => qr/\$DB::single\b/,
    directory => 'lib',
    )
    or diag 'Remove the breakpoint before committing.';

ok_code_audit(
    name         => 'no Data::Dumper in lib/',
    pattern      => qr/\bData::Dumper\b/,
    directory    => 'lib',
    include_exts => ['pm'],
    )
    or diag 'Data::Dumper is for debugging; it does not belong in shipped code.';

ok_code_audit(
    name         => 'every test file uses strict and warnings',
    directory    => [ 't', 'xt' ],
    include_exts => ['t'],
    rules        => [
        { name => 'missing use strict',   pattern => qr/\A (?! .* ^use[ ]strict; )/xs },
        { name => 'missing use warnings', pattern => qr/\A (?! .* ^use[ ]warnings; )/xs },
    ],
    )
    or diag 'Start every test file with use strict; and use warnings;';

ok_code_audit(
    name         => 'every test file declares its plan',
    directory    => [ 't', 'xt' ],
    include_exts => ['t'],
    rules        => [
        { name => 'no tests => N plan', pattern => qr/\A (?! .* \b tests \s* => \s* \d )/xs },
        { name => 'uses done_testing',  pattern => qr/^ \s* done_testing \b/x },
    ],
    )
    or diag 'Declare the plan with tests => N, so a test file that stops early fails.';

ok_code_audit(
    name         => 'tests use only the public interface',
    directory    => [ 't', 'xt' ],
    include_exts => ['t'],
    pattern      => qr/ \b Test::CodeAudit:: _ \w /x,
    )
    or diag 'Test behavior through ok_code_audit and what it reports, not through private subs.';
