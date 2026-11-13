use 5.010;
use strict;
use warnings;

use ExtUtils::MakeMaker;

my %args = (
    NAME             => 'Test::CodeAudit',
    AUTHOR           => 'Miller Hall',
    VERSION_FROM     => 'lib/Test/CodeAudit.pm',
    ABSTRACT_FROM    => 'lib/Test/CodeAudit.pm',
    LICENSE          => 'perl_5',
    MIN_PERL_VERSION => '5.010',
    PREREQ_PM        => {
        'Carp'          => 0,
        'Cwd'           => 0,
        'Exporter'      => '5.57',
        'File::Find'    => 0,
        'File::Spec'    => 0,
        'Scalar::Util'  => 0,
        'Test::Builder' => 0,
        're'            => 0,
    },
    TEST_REQUIRES => {
        'File::Temp'            => 0,
        'Test::Builder::Tester' => 0,
        'Test::More'            => '0.96',
        'Test::Script'          => '1.29',
        'Test::Tester'          => '0.108',
    },
    META_MERGE => {
        'meta-spec' => { version => 2 },
        resources   => {
            repository => {
                type => 'git',
                url  => 'https://github.com/tmhall/perl-Test-CodeAudit.git',
                web  => 'https://github.com/tmhall/perl-Test-CodeAudit',
            },
            bugtracker => { web => 'https://github.com/tmhall/perl-Test-CodeAudit/issues' },
        },
        no_index => { directory => [qw(t xt)] },
    },
    test => { TESTS => 't/*.t' },
);

# MakeMaker before 6.64 (Perl 5.10's is 6.55) has no TEST_REQUIRES
if ( !eval { ExtUtils::MakeMaker->VERSION('6.64'); 1 } ) {
    my $test_requires = delete $args{TEST_REQUIRES};
    $args{PREREQ_PM} = { %{ $args{PREREQ_PM} }, %$test_requires };
}

WriteMakefile(%args);
