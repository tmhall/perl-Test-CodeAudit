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
use File::Find ();
use Path::Tiny qw(path);
use Scalar::Util qw(blessed);
use Test::Builder;

# The directory the process started in. Caller file names are recorded at
# compile time relative to it, so they still resolve after a test changes
# directory.
my $START_DIR = Path::Tiny->cwd;

# What marks a repository root, in priority order, and the test directories
# whose parent is the root when there is no marker. Public so tests and tools
# can use the same lists, but not exported.
sub ROOT_MARKERS {
    my @vcs_markers = qw(.git);
    my @build_files = qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST);
    return ( @vcs_markers, @build_files );
}
sub TEST_DIRS { return qw(t xt qa) }

sub ok_code_audit {
    my %args = @_;

    my $given_root    = delete $args{root};
    my $directory     = delete $args{directory} // confess 'directory is required';
    my $exclude_paths = delete $args{exclude_paths};
    my $include_exts  = delete $args{include_exts};
    my $exclude_exts  = delete $args{exclude_exts};
    my $pattern       = delete $args{pattern};
    my $rules         = delete $args{rules};
    my $name          = delete $args{name};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my $root           = _process_root($given_root);
    my @directories    = _process_directories( $directory, $root );
    my %excluded_paths = _process_exclude_paths( $exclude_paths, $root );
    my $included_exts  = _process_include_exts($include_exts);
    my $excluded_exts  = _process_exclude_exts( $exclude_exts, $include_exts );
    my $pattern_rule   = _process_pattern($pattern);
    my @rules          = _process_rules( $rules, $pattern_rule );
    my $test_name      = _process_name( name => $name, pattern => $pattern, rules => \@rules );

    my @files = _files_to_audit(
        directories    => \@directories,
        excluded_paths => \%excluded_paths,
        included_exts  => $included_exts,
        excluded_exts  => $excluded_exts,
    );
    my ( $matches, $problems ) = _audit_files( files => \@files, rules => \@rules, root => $root );

    # Called directly by the test, like Test::More's ok(), so the default
    # $Test::Builder::Level reports the caller's file and line
    my $tb = Test::Builder->new;
    my $ok = $tb->ok( !@$problems && !@$matches, $test_name );
    if ( !$ok ) {
        $tb->diag(
            _diagnostics(
                problems       => $problems,
                matches        => $matches,
                files_scanned  => scalar @files,
                directory      => $directory,
                single_pattern => defined $pattern,
                rules          => \@rules,
            )
        );
    }
    return $ok;
}

# The root that relative paths resolve against, as a real path: from the root
# argument, else from TEST_CODEAUDIT_ROOT, else found above the calling file
sub _process_root {
    my ($given_root) = @_;

    my $root
        = defined $given_root                       ? _root_from_argument($given_root)
        : length( $ENV{TEST_CODEAUDIT_ROOT} // '' ) ? _root_from_environment()
        :                                             _root_above_calling_file();

    confess "root '$root' is not a directory" unless $root->is_dir;
    return $root->realpath;
}

# The root argument: one path, absolute or relative to the calling file's
# directory
sub _root_from_argument {
    my ($given_root) = @_;
    confess 'root must be a single path: a string, or an object that stringifies'
        if ref $given_root && !blessed $given_root;
    confess 'root must not be empty' if "$given_root" eq '';

    my $root = path($given_root);
    return $root if $root->is_absolute;

    my $caller_dir = _caller_dir()
        // confess "cannot resolve root '$root': the calling file is unknown, so give an absolute root";
    return $caller_dir->child($root);
}

# TEST_CODEAUDIT_ROOT, which must be absolute
sub _root_from_environment {
    my $root = path( $ENV{TEST_CODEAUDIT_ROOT} );
    confess "TEST_CODEAUDIT_ROOT must be an absolute path, not '$root'" unless $root->is_absolute;
    return $root;
}

# The repository root found above the calling file's directory
sub _root_above_calling_file {
    my $caller_dir = _caller_dir()
        // confess
        'cannot find the repository root: the calling file is unknown; pass an absolute root or set TEST_CODEAUDIT_ROOT';
    return _detect_root($caller_dir)
        // confess "cannot find the repository root above $caller_dir; pass root => ... or set TEST_CODEAUDIT_ROOT";
}

# The directory of the file that called ok_code_audit, as a real path, or
# undef when that file is unknown, as in a string eval. It honours
# $Test::Builder::Level as Test::Builder does: 1 names ok_code_audit's caller,
# and a wrapper that raises it by one names its own caller instead.
sub _caller_dir {
    my $depth = 1;
    while ( ( caller $depth )[3] ne __PACKAGE__ . '::ok_code_audit' ) {
        $depth++;
    }

    # A level beyond the outermost caller names the outermost caller
    my $level = $Test::Builder::Level || 1;
    while ( $level > 1 && !caller( $depth + $level - 1 ) ) {
        $level--;
    }

    my $file = path( ( caller( $depth + $level - 1 ) )[1] )->absolute($START_DIR);
    return unless $file->is_file;
    return $file->parent->realpath;
}

# The repository root above a directory: for each root marker in priority
# order, the nearest directory that has it; else the parent of the outermost
# test directory; else undef
sub _detect_root {
    my ($dir) = @_;

    my @ancestors = ($dir);
    while ( !$ancestors[-1]->is_rootdir ) {
        push @ancestors, $ancestors[-1]->parent;
    }

    for my $marker ( ROOT_MARKERS() ) {
        # A file or a directory: .git is a file in worktrees
        my ($nearest) = grep { $_->child($marker)->exists } @ancestors;
        return $nearest if defined $nearest;
    }

    my %test_dirs = map { $_ => 1 } TEST_DIRS();
    my ($outermost) = reverse grep { $test_dirs{ $_->basename } } @ancestors;
    return defined $outermost ? $outermost->parent : undef;
}

# The directories to search, as real paths: each path in the directory
# argument, relative to the root or absolute. A path that does not exist, or
# is not a directory, is a bug in the test file.
sub _process_directories {
    my ( $directory, $root ) = @_;

    my @given = _paths( 'directory', $directory );
    confess 'directory must not be an empty list' unless @given;

    my @directories;
    for my $given (@given) {
        my $path = path($given)->absolute($root);
        confess "directory '$given' does not exist ($path)"     if !$path->exists;
        confess "directory '$given' is not a directory ($path)" if !$path->is_dir;
        push @directories, $path->realpath;
    }
    return @directories;
}

# The paths to skip, as a set of real paths: each path in the exclude_paths
# argument, relative to the root or absolute. None when it is not given. A
# path that does not exist is kept as it is; it never matches a file.
sub _process_exclude_paths {
    my ( $exclude_paths, $root ) = @_;
    return unless defined $exclude_paths;

    my @paths = map { path($_)->absolute($root) } _paths( 'exclude_paths', $exclude_paths );
    return map { ( $_->exists ? $_->realpath : $_ ) => 1 } @paths;
}

# The extensions to search, as a set, or undef to search every extension
sub _process_include_exts {
    my ($include_exts) = @_;
    return unless defined $include_exts;
    return _extension_set( 'include_exts', $include_exts );
}

# The extensions to skip, as a set, or undef to skip none. They are an
# alternative to include_exts, so not both.
sub _process_exclude_exts {
    my ( $exclude_exts, $include_exts ) = @_;
    return unless defined $exclude_exts;
    confess 'give include_exts or exclude_exts, not both' if defined $include_exts;
    return _extension_set( 'exclude_exts', $exclude_exts );
}

# The pattern argument as a rule, or undef when it is not given
sub _process_pattern {
    my ($pattern) = @_;
    return                                    unless defined $pattern;
    confess 'pattern must be a Regexp (qr//)' unless is_regexp($pattern);
    return { name => "$pattern", pattern => _with_m($pattern) };
}

# The rules to audit with: the pattern's rule, or each rule in the rules
# argument. They are alternatives, so one or the other.
sub _process_rules {
    my ( $rules, $pattern_rule ) = @_;
    confess 'give pattern or rules, not both' if defined $pattern_rule && defined $rules;
    return $pattern_rule                      if defined $pattern_rule;

    confess 'pattern or rules is required'              unless defined $rules;
    confess 'rules must be a non-empty array reference' unless ref $rules eq 'ARRAY' && @$rules;
    return map { _rule( $rules->[$_], "rules->[$_]" ) } 0 .. $#$rules;
}

# The test name: the name argument, or one made from the pattern or the
# number of rules
sub _process_name {
    my %args = @_;

    my $name    = delete $args{name};
    my $pattern = delete $args{pattern};
    my $rules   = delete $args{rules} // confess 'rules is required';

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    if ( defined $name ) {
        confess 'name must be a string' unless _is_string($name);
        return $name;
    }
    return defined $pattern ? "code audit: $pattern" : 'code audit: ' . @$rules . ' rules';
}

# One rule from the rules argument, labelled for error messages, as
# { name, pattern (with /m) }
sub _rule {
    my ( $given, $label ) = @_;
    confess "$label must be a hash reference" unless ref $given eq 'HASH';
    my %rule = %$given;

    my $pattern = delete $rule{pattern};
    my $name    = delete $rule{name};

    confess "$label has unrecognized keys: @{[ sort keys %rule ]}" if keys %rule;
    confess "$label needs a pattern that is a Regexp (qr//)" unless is_regexp($pattern);
    confess "$label name must be a string" if defined $name && !_is_string($name);

    return { name => $name // "$pattern", pattern => _with_m($pattern) };
}

# Adds /m to a pattern unless it already has it, keeping its other modifiers
sub _with_m {
    my ($re) = @_;
    my ( $pattern, $modifiers ) = regexp_pattern($re);
    return $re if $modifiers =~ /m/;
    confess "unexpected modifiers '$modifiers' on $re"
        unless $modifiers =~ /\A[a-z]*\z/;

    ## no critic (BuiltinFunctions::ProhibitStringyEval)
    # $pattern is interpolated as a variable, not as code; only the checked
    # modifier letters become part of the source
    my $with_m = eval "qr/\$pattern/${modifiers}m";
    ## use critic
    confess "could not add /m to $re: $@" unless defined $with_m;
    return $with_m;
}

# A path or a list of paths, labelled for error messages, as strings. Each
# may be a string or an object that stringifies, such as Path::Tiny.
sub _paths {
    my ( $label, $value ) = @_;
    my @paths = ref $value eq 'ARRAY' ? @$value : ($value);
    for my $path (@paths) {
        confess "$label must be paths: strings, or objects that stringify"
            if !defined $path || ( ref $path && !blessed $path );
        confess "$label must not contain an empty path" if "$path" eq '';
    }
    return map {"$_"} @paths;
}

# A list of extensions, labelled for error messages, as a set without the
# leading dots
sub _extension_set {
    my ( $label, $exts ) = @_;
    confess "$label must be a non-empty array reference of extensions"
        unless ref $exts eq 'ARRAY' && @$exts;

    my %extensions;
    for my $ext (@$exts) {
        confess "$label must contain extension strings such as 'pm'"
            unless _is_string($ext) && $ext =~ /\A\.?[^.\/\\]+\z/;
        ( my $bare = $ext ) =~ s/\A\.//;
        $extensions{$bare} = 1;
    }
    return \%extensions;
}

# Every file to audit, sorted, without duplicates: each file under the
# directories, less the excluded paths, with an included extension and
# without an excluded one
sub _files_to_audit {
    my %args = @_;

    my $directories    = delete $args{directories}    // confess 'directories is required';
    my $excluded_paths = delete $args{excluded_paths} // confess 'excluded_paths is required';
    my $included_exts  = delete $args{included_exts};
    my $excluded_exts  = delete $args{excluded_exts};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my %files;
    my $wanted = sub {
        my $path = path($File::Find::name);
        if ( $excluded_paths->{$path} ) {
            $File::Find::prune = 1 if $path->is_dir;
            return;
        }
        return unless $path->is_file;

        # A file without an extension has none of the listed ones
        my ($ext) = $path->basename =~ /.\.([^.]+)\z/s;
        $ext //= '';
        return if $included_exts && !$included_exts->{$ext};
        return if $excluded_exts && $excluded_exts->{$ext};

        $files{$path} = $path;
    };
    File::Find::find( { no_chdir => 1, wanted => $wanted }, "$_" ) for @$directories;

    return map { $files{$_} } sort keys %files;
}

# The files that match a rule, each with the names of the rules it matches,
# and a problem for each file that cannot be read
sub _audit_files {
    my %args = @_;

    my $files = delete $args{files} // confess 'files is required';
    my $rules = delete $args{rules} // confess 'rules is required';
    my $root  = delete $args{root}  // confess 'root is required';

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my ( @matches, @problems );
    for my $file (@$files) {
        my $display = $root->subsumes($file) ? $file->relative($root) : $file;

        my $text = eval { $file->slurp_raw };
        if ( !defined $text ) {
            push @problems, "cannot read $display: $@->{err}";
            next;
        }

        my @broken = map { $_->{name} } grep { $text =~ $_->{pattern} } @$rules;
        push @matches, { display => $display, rules => \@broken } if @broken;
    }
    return ( \@matches, \@problems );
}

sub _diagnostics {
    my %args = @_;

    my $problems       = delete $args{problems}       // confess 'problems is required';
    my $matches        = delete $args{matches}        // confess 'matches is required';
    my $files_scanned  = delete $args{files_scanned}  // confess 'files_scanned is required';
    my $directory      = delete $args{directory}      // confess 'directory is required';
    my $single_pattern = delete $args{single_pattern} // confess 'single_pattern is required';
    my $rules          = delete $args{rules}          // confess 'rules is required';

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my @lines = map {"  $_"} @$problems;

    if (@$matches) {
        my $files = $files_scanned == 1 ? 'file' : 'files';
        my $under = join ', ', ref $directory eq 'ARRAY' ? @$directory : $directory;
        if ($single_pattern) {
            push @lines, sprintf '  %d of %d %s under %s match %s:',
                scalar @$matches, $files_scanned, $files, $under, $rules->[0]{pattern};
            push @lines, map {"    $_->{display}"} @$matches;
        } else {
            my $count = @$rules;
            push @lines, sprintf '  %d of %d %s under %s match 1 or more of %d %s:',
                scalar @$matches, $files_scanned, $files, $under, $count,
                $count == 1 ? 'rule' : 'rules';
            push @lines, map { "    $_->{display}: " . join '; ', @{ $_->{rules} } } @$matches;
        }
    }
    return join "\n", @lines;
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
Perl, depends only on core modules and L<Path::Tiny>, and runs on Perl 5.10
and later.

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

=item root

The repository root for this call only: an absolute path, or a path relative
to the directory of the calling file (so C<root =E<gt> '..'> in
F<t/code-audit.t> means the directory above F<t/>). Without it, the root is
found as L</ROOT> describes.

=item directory

Required. A path, or an array reference of paths, to search recursively.
Paths may be strings or objects that stringify, such as L<Path::Tiny>.
Relative paths resolve against the repository root (see L</ROOT>). Several
directories still give one test result.

=item exclude_paths

An array reference of files or directories to skip, relative to the root or
absolute. An excluded directory is not searched at all.

=item include_exts

An array reference of extensions, with or without the leading dot. Only files
with these extensions are scanned.

=item exclude_exts

An array reference of extensions. Every file except those with these
extensions is scanned. With neither C<include_exts> nor C<exclude_exts>, every
file is scanned; giving both is a fatal error. There is no binary-file
detection, so exclude binaries explicitly.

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

=item name

The test name. Defaults to C<code audit: E<lt>patternE<gt>>, or
C<code audit: E<lt>nE<gt> rules>.

=back

Argument mistakes are fatal (C<confess>) rather than failing tests, because
they are bugs in the test file: an unrecognized argument, a root that cannot be
found, a C<root> (or C<TEST_CODEAUDIT_ROOT>) that is not a directory, a
missing C<directory> argument, a path in C<directory> that does not exist or
is not a directory, both C<include_exts> and C<exclude_exts>, both or neither
of C<pattern> and C<rules>, a pattern that is not a C<qr//>, or an empty or
malformed C<rules> list. A bad path stops the call before anything is searched.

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

Every call needs a root, even one that uses only absolute paths, because the
files it lists are shown relative to the root. When no root can be found, the
call dies before anything is searched.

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
pattern. An unreadable file also fails the test, with a diagnostic saying
which.

An audit with no files to scan, because the directories are empty or the
filters leave nothing, passes: the rule still holds, and will catch a file
that is added later.

=head1 SEE ALSO

L<Perl::Critic>, L<Test::More>, L<Test::Builder>

=head1 AUTHOR

Miller Hall

=head1 COPYRIGHT AND LICENSE

This library is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
