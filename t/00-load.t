use strict;
use warnings;

use Test::More tests => 2;

BEGIN { use_ok('Test::CodeAudit') }

can_ok( 'main', 'ok_code_audit' );

diag("Testing Test::CodeAudit $Test::CodeAudit::VERSION, Perl $], $^X");
