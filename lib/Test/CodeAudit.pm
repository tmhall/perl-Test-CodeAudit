package Test::CodeAudit;

use 5.010;
use strict;
use warnings;
use re qw(is_regexp regexp_pattern);

our $VERSION = '0.01';

BEGIN {
    # A test module exports its assertion by default, as Test::More does
    our @EXPORT = qw(ok_code_audit);    ## no critic (Modules::ProhibitAutomaticExportation)
}

use Exporter 5.57 qw(import);           # first, so a module loaded below can import from this one
use Carp qw(confess);
use Cwd        ();
use File::Find ();
use File::Spec ();
use Scalar::Util qw(blessed);
use Test::Builder;

# The directory the process started in. Caller file names are recorded at
# compile time relative to it, so they still resolve after a test changes
# directory.
my $START_DIR = Cwd::getcwd();

my %ARGUMENTS = map { $_ => 1 } qw(name pattern rules directory include_exts exclude_exts exclude_paths root);
my %RULE_KEYS = map { $_ => 1 } qw(name pattern);

# What marks a repository root, in priority order, and the test directories
# whose parent is the root when there is no marker. Public so tests and tools
# can use the same lists, but not exported.
sub ROOT_MARKERS {
    my @vcs_markers = qw(.git);
    my @build_files = qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST);
    return ( @vcs_markers, @build_files );
}
sub TEST_DIRS { return qw(t xt qa) }

# Detected roots, by the calling file's directory
my %ROOT_CACHE;

sub ok_code_audit {
    my @args   = @_;
    my $result = _audit( _caller_file(), @args );

    # Called directly by the test, like Test::More's ok(), so the default
    # $Test::Builder::Level reports the caller's file and line
    my $tb = Test::Builder->new;
    my $ok = $tb->ok( $result->{ok}, $result->{name} );
    $tb->diag( _diagnostics($result) ) unless $ok;
    if ( $ENV{TEST_VERBOSE} ) {
        my $root = defined $result->{root} ? $result->{root} : '(none)';
        $tb->note("code audit root: $root; $result->{files_scanned} files scanned");
    }
    return $ok;
}

# The audit itself, without any TAP output. Takes the calling file (absolute,
# or undef when unknown) and the arguments to ok_code_audit, and returns a
# hash reference describing the result.
sub _audit {
    my ( $caller_file, @args ) = @_;

    confess 'ok_code_audit takes name => value pairs' if @args % 2;
    my %args    = @args;
    my @unknown = sort grep { !$ARGUMENTS{$_} } keys %args;
    confess "ok_code_audit: unknown argument(s): @unknown" if @unknown;

    my $rules  = _rules( \%args );
    my $single = exists $args{pattern};
    my @dirs   = _paths( 'directory', $args{directory}, 1 );
    my @excludes
        = exists $args{exclude_paths}
        ? _paths( 'exclude_paths', $args{exclude_paths}, 0 )
        : ();
    my ( $ext_mode, $exts ) = _extensions( \%args );

    my $name = _name( \%args, $single, $rules );

    my ( $root, $root_problem ) = _root( \%args, $caller_file );
    my @problems;

    my $needs_root = grep { !File::Spec->file_name_is_absolute($_) } @dirs, @excludes;
    if ( $needs_root && !defined $root ) {
        push @problems, $root_problem;
    }

    my @search  = _search_dirs( \@dirs, $root );
    my %exclude = map { ( _real($_) => 1 ) } grep {defined} map { _absolute( $_, $root ) } @excludes;
    my @files   = _files( \@search, \%exclude, $ext_mode, $exts );
    my @matches = _scan( \@files, $rules, $root, \@problems );

    return {
        ok            => ( @problems || @matches ) ? 0 : 1,
        name          => $name,
        single        => $single,
        rules         => $rules,
        dirs          => \@dirs,
        root          => $root,
        files_scanned => scalar @files,
        matches       => \@matches,
        problems      => \@problems,
    };
}

# The test name: the name argument, or one made from the pattern or rules
sub _name {
    my ( $args, $single, $rules ) = @_;
    if ( exists $args->{name} ) {
        confess 'ok_code_audit: name must be a string' unless _is_string( $args->{name} );
        return $args->{name};
    }
    return $single ? "code audit: $rules->[0]{original}" : 'code audit: ' . @$rules . ' rules';
}

# The directories to search, as real paths. A directory that does not exist,
# or is not a directory, is a bug in the test file, so it is fatal.
sub _search_dirs {
    my ( $dirs, $root ) = @_;
    my @search;
    for my $dir (@$dirs) {
        my $abs = _absolute( $dir, $root );
        next unless defined $abs;
        confess "ok_code_audit: directory '$dir' does not exist ($abs)"     if !-e $abs;
        confess "ok_code_audit: directory '$dir' is not a directory ($abs)" if !-d $abs;
        push @search, _real($abs);
    }
    return @search;
}

# The files that match a rule, each with the names of the rules it matches;
# a file that cannot be read adds a problem instead
sub _scan {
    my ( $files, $rules, $root, $problems ) = @_;
    my @matches;
    for my $file (@$files) {
        my $text = _slurp($file);
        if ( !defined $text ) {
            push @$problems, 'cannot read ' . _display( $file, $root ) . ": $!";
            next;
        }
        my @hits = grep { $text =~ $_->{pattern} } @$rules;
        next unless @hits;
        push @matches,
            {
            file    => $file,
            display => _display( $file, $root ),
            rules   => [ map { $_->{name} } @hits ],
            };
    }
    return @matches;
}

# A file's contents, or undef with $! set when it cannot be read
sub _slurp {
    my ($file) = @_;
    open my $fh, '<:raw', $file or return;
    local $/ = undef;
    my $text = <$fh>;
    close $fh or return;
    return defined $text ? $text : '';
}

# pattern => qr// or rules => [ { pattern => qr//, name => '...' }, ... ],
# normalised to a list of { name, pattern (with /m), original }
sub _rules {
    my ($args)      = @_;
    my $has_pattern = exists $args->{pattern};
    my $has_rules   = exists $args->{rules};
    confess 'ok_code_audit: give pattern or rules, not both' if $has_pattern && $has_rules;
    confess 'ok_code_audit: pattern or rules is required' unless $has_pattern || $has_rules;

    if ($has_pattern) {
        my $re = $args->{pattern};
        confess 'ok_code_audit: pattern must be a Regexp (qr//)' unless is_regexp($re);
        return [ { name => "$re", pattern => _with_m($re), original => $re } ];
    }

    my $list = $args->{rules};
    confess 'ok_code_audit: rules must be a non-empty array reference'
        unless ref $list eq 'ARRAY' && @$list;

    my @rules;
    for my $i ( 0 .. $#$list ) {
        my $rule  = $list->[$i];
        my $label = "rules->[$i]";
        confess "ok_code_audit: $label must be a hash reference" unless ref $rule eq 'HASH';
        my @bad = sort grep { !$RULE_KEYS{$_} } keys %$rule;
        confess "ok_code_audit: $label has unknown key(s): @bad" if @bad;
        my $re = $rule->{pattern};
        confess "ok_code_audit: $label needs a pattern that is a Regexp (qr//)"
            unless is_regexp($re);
        confess "ok_code_audit: $label name must be a string"
            if exists $rule->{name} && !_is_string( $rule->{name} );
        push @rules,
            {
            name     => exists $rule->{name} ? $rule->{name} : "$re",
            pattern  => _with_m($re),
            original => $re,
            };
    }
    return \@rules;
}

# Adds /m to a pattern unless it already has it, keeping its other modifiers
sub _with_m {
    my ($re) = @_;
    my ( $pattern, $modifiers ) = regexp_pattern($re);
    return $re if $modifiers =~ /m/;
    confess "ok_code_audit: unexpected modifiers '$modifiers' on $re"
        unless $modifiers =~ /\A[a-z]*\z/;

    ## no critic (BuiltinFunctions::ProhibitStringyEval)
    # $pattern is interpolated as a variable, not as code; only the checked
    # modifier letters become part of the source
    my $with_m = eval "qr/\$pattern/${modifiers}m";
    ## use critic
    confess "ok_code_audit: could not add /m to $re: $@" unless defined $with_m;
    return $with_m;
}

# A path or a list of paths; strings, or objects that stringify (Path::Tiny)
sub _paths {
    my ( $label, $value, $required ) = @_;
    confess "ok_code_audit: $label is required" if $required && !defined $value;
    my @list = ref $value eq 'ARRAY' ? @$value : ($value);
    confess "ok_code_audit: $label must not be an empty list" if $required && !@list;
    for my $path (@list) {
        confess "ok_code_audit: $label must be paths: strings, or objects that stringify"
            if !defined $path || ( ref $path && !blessed $path );
        confess "ok_code_audit: $label must not contain an empty path" if "$path" eq '';
    }
    return map {"$_"} @list;
}

# Returns ('include', \%exts), ('exclude', \%exts) or () for all files
sub _extensions {
    my ($args) = @_;
    confess 'ok_code_audit: give include_exts or exclude_exts, not both'
        if exists $args->{include_exts} && exists $args->{exclude_exts};

    for my $mode (qw(include exclude)) {
        my $key = "${mode}_exts";
        next unless exists $args->{$key};
        my $list = $args->{$key};
        confess "ok_code_audit: $key must be a non-empty array reference of extensions"
            unless ref $list eq 'ARRAY' && @$list;
        my %exts;
        for my $ext (@$list) {
            confess "ok_code_audit: $key must contain extension strings such as 'pm'"
                unless _is_string($ext) && $ext =~ /\A\.?[^.\/\\]+\z/;
            ( my $bare = $ext ) =~ s/\A\.//;
            $exts{$bare} = 1;
        }
        return ( $mode, \%exts );
    }
    return;
}

# Returns ($root, undef) or (undef, $why)
sub _root {
    my ( $args, $caller_file ) = @_;
    my $caller_dir = defined $caller_file ? _real( _dir_of($caller_file) ) : undef;
    my $root;

    if ( exists $args->{root} ) {
        confess 'ok_code_audit: root must be a single path' if ref $args->{root} eq 'ARRAY';
        my ($given) = _paths( 'root', $args->{root}, 1 );
        if ( File::Spec->file_name_is_absolute($given) ) {
            $root = $given;
        } elsif ( defined $caller_dir ) {
            $root = File::Spec->catdir( $caller_dir, $given );
        } else {
            return ( undef, "cannot resolve root '$given': the calling file is unknown, so give an absolute root" );
        }
    } elsif ( defined $ENV{TEST_CODEAUDIT_ROOT} && $ENV{TEST_CODEAUDIT_ROOT} ne '' ) {
        $root = $ENV{TEST_CODEAUDIT_ROOT};
        confess "TEST_CODEAUDIT_ROOT must be an absolute path, not '$root'"
            unless File::Spec->file_name_is_absolute($root);
    } elsif ( defined $caller_dir ) {
        $root = _detect_root($caller_dir);
        return ( undef, "cannot find the repository root above $caller_dir; pass root => ... or set TEST_CODEAUDIT_ROOT" )
            unless defined $root;
    } else {
        return ( undef,
            'cannot find the repository root: the calling file is unknown; pass an absolute root or set TEST_CODEAUDIT_ROOT' );
    }

    # A root that was given, as an argument or in TEST_CODEAUDIT_ROOT, is a
    # bug in the test setup if it is not a directory
    confess "ok_code_audit: root '$root' is not a directory" unless -d $root;
    return ( _real($root), undef );
}

# The repository root above a directory: for each root marker in priority
# order, the nearest directory that has it; else the parent of the outermost
# test directory
sub _detect_root {
    my ($dir) = @_;
    $dir = _real($dir);
    return $ROOT_CACHE{$dir} if exists $ROOT_CACHE{$dir};

    my @ancestors = _ancestors($dir);
    my $root;
MARKER:
    for my $marker ( ROOT_MARKERS() ) {
        for my $candidate (@ancestors) {

            # A file or a directory: .git is a file in worktrees
            if ( -e File::Spec->catfile( $candidate, $marker ) ) {
                $root = $candidate;
                last MARKER;
            }
        }
    }
    if ( !defined $root ) {
        my %test_dirs = map { $_ => 1 } TEST_DIRS();
        my ( $volume, $dirs ) = File::Spec->splitpath( $dir, 1 );
        my @parts = File::Spec->splitdir($dirs);
        for my $i ( 1 .. $#parts ) {
            if ( $test_dirs{ $parts[$i] } ) {
                $root = File::Spec->catpath( $volume, File::Spec->catdir( @parts[ 0 .. $i - 1 ] ), '' );
                last;
            }
        }
    }

    return $ROOT_CACHE{$dir} = $root;
}

# A directory and each of its parents, nearest first
sub _ancestors {
    my ($dir) = @_;
    my ( $volume, $dirs ) = File::Spec->splitpath( File::Spec->canonpath($dir), 1 );
    my @parts = File::Spec->splitdir($dirs);
    while ( @parts > 1 && $parts[-1] eq '' ) {
        pop @parts;
    }
    my @ancestors;
    while (@parts) {
        push @ancestors, File::Spec->catpath( $volume, File::Spec->catdir(@parts), '' );
        pop @parts;
    }
    return @ancestors;
}

# Every file to audit, sorted, without duplicates
sub _files {
    my ( $search, $exclude, $ext_mode, $exts ) = @_;
    my ( %seen, @files );
    for my $dir (@$search) {
        File::Find::find(
            {   no_chdir => 1,
                wanted   => sub {
                    my $path = File::Spec->canonpath($File::Find::name);
                    if ( $exclude->{$path} ) {
                        $File::Find::prune = 1 if -d $path;
                        return;
                    }
                    return unless -f $path;
                    if ($ext_mode) {
                        my $base   = ( File::Spec->splitpath($path) )[2];
                        my ($ext)  = $base =~ /.\.([^.]+)\z/s;
                        my $listed = defined $ext && $exts->{$ext};
                        return if $ext_mode eq 'include' ? !$listed : $listed;
                    }
                    push @files, $path unless $seen{$path}++;
                },
            },
            $dir
        );
    }
    my @sorted = sort @files;
    return @sorted;
}

sub _diagnostics {
    my ($result) = @_;
    my @lines = map {"  $_"} @{ $result->{problems} };

    my $matches = $result->{matches};
    if (@$matches) {
        my $scanned = $result->{files_scanned};
        my $files   = $scanned == 1 ? 'file' : 'files';
        my $under   = join ', ', @{ $result->{dirs} };
        if ( $result->{single} ) {
            push @lines, sprintf '  %d of %d %s under %s match %s:',
                scalar @$matches, $scanned, $files, $under, $result->{rules}[0]{pattern};
            push @lines, map {"    $_->{display}"} @$matches;
        } else {
            my $count = @{ $result->{rules} };
            push @lines, sprintf '  %d of %d %s under %s match 1 or more of %d %s:',
                scalar @$matches, $scanned, $files, $under, $count,
                $count == 1 ? 'rule' : 'rules';
            push @lines, map { "    $_->{display}: " . join '; ', @{ $_->{rules} } } @$matches;
        }
    }
    return join "\n", @lines;
}

# The file that called ok_code_audit, honouring $Test::Builder::Level the way
# Test::Builder does: 1 means the direct caller, and a wrapper that raises it
# by one names its own caller instead
sub _caller_file {
    my $level = $Test::Builder::Level || 1;
    my @frame;
    while ( $level >= 1 ) {
        # Inside this sub, caller(1) is ok_code_audit's caller
        @frame = caller($level);
        last if @frame;
        $level--;
    }
    return unless @frame;
    my $file = File::Spec->rel2abs( $frame[1], $START_DIR );
    return -f $file ? $file : undef;
}

sub _absolute {
    my ( $path, $root ) = @_;
    return $path if File::Spec->file_name_is_absolute($path);
    return unless defined $root;
    return File::Spec->catdir( $root, $path );
}

sub _dir_of {
    my ($file) = @_;
    my ( $volume, $dirs ) = File::Spec->splitpath($file);
    return File::Spec->canonpath( File::Spec->catpath( $volume, $dirs, '' ) );
}

# An absolute path with symbolic links in its directories resolved, so paths
# from different sources compare equal; paths that do not exist are only
# cleaned up
sub _real {
    my ($path) = @_;
    my $canon = File::Spec->canonpath($path);
    if ( -d $canon ) {
        my $real = eval { Cwd::abs_path($canon) };
        return defined $real ? $real : $canon;
    }
    my ( $volume, $dirs, $file ) = File::Spec->splitpath($canon);
    my $dir = File::Spec->catpath( $volume, $dirs, '' );
    if ( $dir ne '' && -d $dir ) {
        my $real = eval { Cwd::abs_path($dir) };
        return File::Spec->catfile( $real, $file ) if defined $real;
    }
    return $canon;
}

# A path relative to the root when it is under the root, else absolute
sub _display {
    my ( $path, $root ) = @_;
    return $path unless defined $root;
    my $relative = File::Spec->abs2rel( $path, $root );
    my ($first) = File::Spec->splitdir($relative);
    return $path if $first eq File::Spec->updir;
    return $relative;
}

sub _is_string {
    my ($value) = @_;
    return defined $value && !ref $value;
}

1;

__END__

=head1 NAME

Test::CodeAudit - Grep-style code audits as tests

=head1 SYNOPSIS

    # t/code-audit.t
    use Test::More;
    use Test::CodeAudit;

    ok_code_audit(
        name         => 'Never use the smartmatch operator in lib/',
        pattern      => qr{^(?=.*~~)(?!\s*#)},
        directory    => 'lib',
        include_exts => [qw(pm pl)],
    ) or diag 'Do not use smartmatch. It has been deprecated since Perl 5.38.';

    ok_code_audit(
        name          => 'Always use safe_fork() over fork()',
        pattern       => qr{^(?!\s*#)(?!.*safe_fork exception).*\bfork\(\)},
        directory     => [ 'lib', 'bin' ],
        exclude_paths => [ 'lib/Legacy', 'lib/Process/Fork.pm' ],
    ) or diag 'Use safe_fork(); add "# safe_fork exception" if you truly need fork().';

    ok_code_audit(
        name      => 'tests make their temp directories with temp_dir',
        directory => 't',
        rules     => [
            {   name    => 'Path::Tiny->tempdir or ->tempfile',
                pattern => qr/\bPath::Tiny\s*->\s*temp(?:dir|file)\b/,
            },
            {   name    => 'File::Temp',
                pattern => qr/\bFile::Temp\b/,
            },
        ],
    ) or diag 'Use temp_dir() from our test library instead.';

    done_testing;

=head1 DESCRIPTION

Test::CodeAudit runs quick, grep-style audits of a codebase from an ordinary
test file. Each call to L</ok_code_audit> searches one or more directories,
tests every file's whole text against a pattern, and records one test result:
it passes when no file matches, and fails listing every file that does.

It is a lightweight companion to L<Perl::Critic>, for checks that are really
"this text must not appear in this part of the codebase". It does not parse
Perl, depends only on core modules, and runs on Perl 5.10 and later.

Because a pattern sees the whole file, one regex can express a ban, a ban
with an opt-out comment (a negative lookahead for the comment), or a
requirement (a pattern that matches files I<missing> something, such as
C<\A(?=#!.*perl)(?!.*use\s+strict)> with C</s>).

=head1 FUNCTIONS

=head2 ok_code_audit

    ok_code_audit(%arguments) or diag $explanation;

Exported by default. Records one test result and returns true when no file
matched, false otherwise, like L<Test::More>'s C<ok>. Put the explanation for a
failure in an C<or diag> after the call, so it prints only when the audit
fails.

Arguments:

=over 4

=item name

The test name. Defaults to C<code audit: E<lt>patternE<gt>>, or
C<code audit: E<lt>nE<gt> rules>.

=item pattern

A compiled regular expression (C<qr//>). Anything else is a fatal error. It is
run against each file's whole text; C</m> is added if missing, so C<^> and
C<$> match at line boundaries, and every other modifier is kept as written.
Give either C<pattern> or C<rules>, not both.

=item rules

An array reference of rules, each a hash reference with a required C<pattern>
(a C<qr//>, with C</m> added as above) and an optional C<name>, which defaults
to the pattern. A file fails if any rule matches it, and the failure output
names the rules each file broke. Use this when one policy can be broken
several ways.

=item directory

Required. A path, or an array reference of paths, to search recursively.
Paths may be strings or objects that stringify, such as L<Path::Tiny>.
Relative paths resolve against the repository root (see L</ROOT>). Several
directories still give one test result.

=item include_exts

An array reference of extensions, with or without the leading dot. Only files
with these extensions are scanned.

=item exclude_exts

An array reference of extensions. Every file except those with these
extensions is scanned. With neither C<include_exts> nor C<exclude_exts>, every
file is scanned; giving both is a fatal error. There is no binary-file
detection, so exclude binaries explicitly.

=item exclude_paths

An array reference of files or directories to skip, relative to the root or
absolute. An excluded directory is not searched at all.

=item root

The repository root for this call only: an absolute path, or a path relative
to the directory of the calling file (so C<root =E<gt> '..'> in
F<t/code-audit.t> means the directory above F<t/>).

=back

Argument mistakes are fatal (C<confess>) rather than failing tests, because
they are bugs in the test file: an unknown argument, both or neither of
C<pattern> and C<rules>, a pattern that is not a C<qr//>, an empty or
malformed C<rules> list, a missing C<directory> argument, a path in
C<directory> that does not exist or is not a directory, a C<root> (or
C<TEST_CODEAUDIT_ROOT>) that is not a directory, or both C<include_exts> and
C<exclude_exts>. A bad path stops the call before anything is searched.

=head2 ROOT_MARKERS

  my @markers = Test::CodeAudit::ROOT_MARKERS();

The files or directories that mark a repository root, in priority order:
version control first (F<.git>), then build files (F<Makefile.PL>,
F<Build.PL>, F<dist.ini>, F<cpanfile>, F<MANIFEST>); see L</ROOT>. Not
exported.

=head2 TEST_DIRS

  my @dirs = Test::CodeAudit::TEST_DIRS();

The test directories whose parent is the root when there is no root marker;
see L</ROOT>. Not exported.

=head1 ROOT

Relative paths in C<directory> and C<exclude_paths> resolve against the
repository root, never against the current working directory, so a test gives
the same result wherever C<prove> runs from. The root is the first of these
that applies:

=over 4

=item 1.

The C<root> argument.

=item 2.

The C<TEST_CODEAUDIT_ROOT> environment variable, which must be an absolute
path to a directory (anything else is a fatal error). Use it to set the root
for a whole test suite.

=item 3.

A root marker. For each marker in the order L</ROOT_MARKERS> returns them,
the nearest directory above the calling file that contains it; the first
marker found wins. So the nearest F<.git> (a directory, or a file as in
worktrees and submodules) wins over a nearer build file, and among build
files, as in an unpacked CPAN distribution, F<Makefile.PL> wins over a
nearer F<dist.ini>.

=item 4.

The parent of the outermost test directory on the calling file's path:
F<t/>, F<xt/> or F<qa/>, as L</TEST_DIRS> returns.

=back

The calling file is the file that called C<ok_code_audit>. A helper that wraps
C<ok_code_audit> and raises C<$Test::Builder::Level> by one makes it the
helper's caller instead, just as it does for the failure's file and line.

When no root can be found and a relative path needs one, the test fails with a
diagnostic. Calls that use only absolute paths never need a root.

=head1 OUTPUT

A passing call prints only C<ok N - name>. A failing call lists every
matching file, relative to the root, followed by your own C<or diag>:

    not ok 2 - Always use safe_fork() over fork()
    #   Failed test 'Always use safe_fork() over fork()'
    #   at t/code-audit.t line 17.
    #   2 of 143 files under lib, bin match (?^m:...):
    #     bin/nightly.pl
    #     lib/Worker/Pool.pm

With C<rules>, each file is followed by the names of the rules it broke:

    #   2 of 87 files under t match 1 or more of 2 rules:
    #     t/legacy.t: Path::Tiny->tempdir or ->tempfile; File::Temp
    #     t/lib/Helper.pm: File::Temp

Line numbers are deliberately not reported: open the file and search for the
pattern. An unreadable file, or a root that cannot be found when a relative
path needs one, also fails the test, with a diagnostic saying which.

An audit with no files to scan, because the directories are empty or the
filters leave nothing, passes: the rule still holds, and will catch a file
that is added later. Under C<TEST_VERBOSE> a passing or failing call notes
the root it used and how many files it scanned, so an empty audit shows as
C<0 files scanned>.

=head1 SEE ALSO

L<Perl::Critic>, L<Test::More>, L<Test::Builder>

=head1 AUTHOR

Miller Hall

=head1 COPYRIGHT AND LICENSE

This library is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
