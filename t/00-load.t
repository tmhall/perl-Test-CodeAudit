use strict;
use warnings;

use Test::More;

BEGIN { use_ok('Test::CodeAudit') }

can_ok( 'main', 'ok_code_audit' );

diag("Testing Test::CodeAudit $Test::CodeAudit::VERSION, Perl $], $^X");

done_testing;
