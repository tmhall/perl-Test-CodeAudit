package Test::CodeAudit;

use 5.008001;
use strict;
use warnings;

our $VERSION = '0.019';

BEGIN {
    # Export assertion by default, like Test::More
    ## no critic (Modules::ProhibitAutomaticExportation)
    our @EXPORT = qw(
        code_audit_ok
    );
}

# -find_root from the first use line giving it, for the whole process, and
# where that line is
my ( $FIND_ROOT_FROM_USE, $FIND_ROOT_USE_LINE );

# Exporter's import, after taking out the options; first, with Exporter:
# modules loaded below may import from this one
use Exporter 5.57 ();

sub import {    ## no critic (Subroutines::RequireArgUnpacking) @_ is rebuilt for goto
    my ( $class, @args ) = @_;

    my ( @imports, %options );
    while (@args) {
        my $arg = shift @args;
        if ( $arg =~ /\A-/ ) {
            Carp::confess("No value for import option $arg") if !@args;
            $options{$arg} = shift @args;
        } else {
            push @imports, $arg;
        }
    }

    my $find_root = delete $options{-find_root};
    Carp::confess( 'Unrecognized import option: ' . join ', ', sort keys %options ) if %options;

    if ( defined $find_root ) {
        my ( undef, $file, $line ) = caller;

        if ( !defined $FIND_ROOT_FROM_USE ) {
            $FIND_ROOT_FROM_USE = $find_root;
            $FIND_ROOT_USE_LINE = "$file line $line";
        } elsif ( ( $find_root ? 1 : 0 ) != ( $FIND_ROOT_FROM_USE ? 1 : 0 ) ) {
            Carp::confess("-find_root => $find_root conflicts with -find_root => $FIND_ROOT_FROM_USE at $FIND_ROOT_USE_LINE");
        }
    }

    @_ = ( $class, @imports );
    goto &Exporter::import;
}

use Carp qw(confess);
use Encode qw(decode FB_CROAK LEAVE_SRC);
use English qw(-no_match_vars);
use File::Find ();
use Path::Tiny qw(path);
use Test::Builder;

# re's is_regexp and regexp_pattern, new in 5.10; on 5.8, stand-ins
BEGIN {
    if ( $] >= 5.010 ) {
        require re;
        re->import(qw(is_regexp regexp_pattern));
        *_with_m = \&_with_m_from_regexp_pattern;
    } else {
        *is_regexp = sub { ref $_[0] eq 'Regexp' };
        *_with_m   = \&_with_m_from_stringified;
    }
}

# Root markers, in priority order, and test dirs whose parent is root when
# no marker. Private; shared with tests so they need not copy the lists.
sub _ROOT_MARKERS {
    my @build_files = qw(Makefile.PL Build.PL dist.ini cpanfile MANIFEST);
    return ( _VCS_ROOT_MARKERS(), @build_files );
}
sub _TEST_DIRS { return qw(t xt qa) }

# Version-control dirs, never searched below a given dir. Kept apart by
# where they live: once at repo root, so they mark it; or in every dir (CVS,
# .svn before Subversion 1.7), so the nearest is never the root.
sub _VCS_ROOT_MARKERS      { return qw(.git .hg .bzr) }
sub _VCS_DIRS_IN_EVERY_DIR { return qw(.svn CVS) }

sub code_audit_ok {
    my %args = @_;

    my $given_root          = delete $args{root};
    my $given_find_root     = delete $args{find_root};
    my $paths               = delete $args{paths};
    my $exclude_paths       = delete $args{exclude_paths};
    my $skip_named          = delete $args{skip_named};
    my $include_exts        = delete $args{include_exts};
    my $exclude_exts        = delete $args{exclude_exts};
    my $pattern             = delete $args{pattern};
    my $unless_file_matches = delete $args{unless_file_matches};
    my $unless_line_matches = delete $args{unless_line_matches};
    my $rules               = delete $args{rules};
    my $name                = delete $args{name};

    confess 'paths is required'                               if !defined $paths;
    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my $calling_file = _file_calling_code_audit_ok();
    my $find_root    = _process_find_root($given_find_root);

    my ( $root, $root_found_from ) = _process_root(
        root         => $given_root,
        find_root    => $find_root,
        calling_file => $calling_file,
    );

    my @search_paths = _process_paths(
        paths           => $paths,
        root            => $root,
        root_found_from => $root_found_from,
    );

    my %excluded_identities = _process_exclude_paths(
        exclude_paths   => $exclude_paths,
        root            => $root,
        root_found_from => $root_found_from,
        calling_file    => $calling_file,
    );

    my @skipped_names = _process_skip_named($skip_named);
    my $included_exts = _process_exts($include_exts);
    my $excluded_exts = _process_exts($exclude_exts);

    my @rules = _process_rules(
        pattern             => $pattern,
        unless_file_matches => $unless_file_matches,
        unless_line_matches => $unless_line_matches,
        rules               => $rules,
    );

    my $test_name = _process_name( $name, \@rules );

    # Args all valid: a found root is worth a note
    if ( $find_root && !defined $given_root ) {
        _note_root_found_away_from_cwd( $root, $root_found_from );
    }

    my @files = _find_files(
        search_paths        => \@search_paths,
        excluded_identities => \%excluded_identities,
        skipped_names       => \@skipped_names,
        included_exts       => $included_exts,
        excluded_exts       => $excluded_exts,
    );

    # Files breaking a rule, with each rule broken and the line of its
    # first match. Unreadable file dies.
    my @matches = do {
        my @found;

        for my $file (@files) {
            my $text = _decoded_text($file);

            # Broken: pattern matches, and unless_file_matches, if any, doesn't
            my @broken_rules;

            for my $rule (@rules) {
                next if $rule->{unless_file_matches} && $text =~ $rule->{unless_file_matches};

                # Pattern matched last, so match start is its
                if ( $text =~ $rule->{pattern} ) {
                    my $text_before_match = substr $text, 0, $LAST_MATCH_START[0];

                    push @broken_rules, {    #
                        rule => $rule,
                        line => 1 + ( $text_before_match =~ tr/\n// ),
                    };
                }
            }

            next if !@broken_rules;

            push @found, {    #
                file         => $file,
                broken_rules => \@broken_rules,
            };
        }

        @found;
    };

    # Called directly by test, like ok(): default Level reports caller's
    # file and line
    my $tb = Test::Builder->new;
    my $ok = $tb->ok( !@matches, $test_name );

    # Failed: how many files matched what, then file:line of each first
    # match, file relative to root, with the rule broken when more than one
    if ( !$ok ) {
        my @listed;

        for my $match (@matches) {
            my $file      = $match->{file};
            my $file_name = $root->subsumes($file) ? $file->relative($root) : $file;

            for my $broken_rule ( @{ $match->{broken_rules} } ) {
                my $file_line = "$file_name:$broken_rule->{line}";

                if ( @rules == 1 ) {
                    push @listed, $file_line;
                } else {
                    push @listed, "$file_line: $broken_rule->{rule}{name}";
                }
            }
        }

        my $matching
            = @rules == 1
            ? $rules[0]{name}
            : '1 or more of ' . @rules . ' rules';

        my $files  = @files == 1 ? 'file' : 'files';
        my $in     = join ', ', ref $paths eq 'ARRAY' ? @$paths : $paths;
        my $header = sprintf '  %d of %d %s in %s match %s:', scalar @matches, scalar @files, $files, $in, $matching;

        $tb->diag( join "\n", $header, map {"    $_"} @listed );
    }

    return $ok;
}

{
    # Dir when module loaded. Caller file names recorded relative to it at
    # compile time, so still resolve after test chdirs.
    my $CALLER_FILES_RELATIVE_TO = Path::Tiny->cwd;

    # File that called code_audit_ok, per $Test::Builder::Level: wrapper raises
    # level, gets its caller. Capped at outermost caller. Undef if not a file,
    # as in string eval. Finds code_audit_ok's frame on the stack, so works
    # from any helper depth inside it.
    sub _file_calling_code_audit_ok {
        my $code_audit_ok_sub = __PACKAGE__ . '::code_audit_ok';

        my @caller;
        my $code_audit_ok_frame = 0;
        while (1) {
            @caller = caller($code_audit_ok_frame)
                or confess "_file_calling_code_audit_ok must be called from within $code_audit_ok_sub";

            last if $caller[3] eq $code_audit_ok_sub;
            $code_audit_ok_frame++;
        }

        # Level 1: code_audit_ok's own caller, already in @caller
        for my $builder_level ( reverse 1 .. $Test::Builder::Level ) {
            last if @caller = caller( $code_audit_ok_frame + $builder_level - 1 );
        }

        my $caller_path  = path( $caller[1] )->absolute($CALLER_FILES_RELATIVE_TO);
        my $calling_file = $caller_path->is_file ? $caller_path : undef;

        return $calling_file;
    }
}

# find_root: argument, else -find_root on a use line, else
# TEST_CODEAUDIT_FIND_ROOT
sub _process_find_root {
    my ($given_find_root) = @_;

    my $find_root
        = defined $given_find_root    ? $given_find_root
        : defined $FIND_ROOT_FROM_USE ? $FIND_ROOT_FROM_USE
        :                               $ENV{TEST_CODEAUDIT_FIND_ROOT};

    return $find_root ? 1 : 0;
}

# Root, as real path, and how it was chosen: root arg, against cwd if
# relative; else, with find_root, found above calling file; else cwd
sub _process_root {
    my %args = @_;

    my $given_root   = delete $args{root};
    my $find_root    = delete $args{find_root};
    my $calling_file = delete $args{calling_file};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my ( $root, $root_found_from );

    if ( defined $given_root ) {
        $root            = path($given_root)->absolute;
        $root_found_from = 'the root given';

    } elsif ($find_root) {
        if ( !$calling_file ) {
            confess 'cannot find the root: the calling file is unknown, as in a string eval; pass root => ...';
        }

        my $caller_dir = $calling_file->parent->realpath;

        # Find root in or above calling file's dir
        my @caller_dir_to_rootdir = ($caller_dir);

        while ( !$caller_dir_to_rootdir[-1]->is_rootdir ) {
            push @caller_dir_to_rootdir, $caller_dir_to_rootdir[-1]->parent;
        }

        # Candidates, best first: dirs with each marker, in marker order,
        # nearest first; then parent of outermost test dir
        my @candidates;

        for my $marker ( _ROOT_MARKERS() ) {
            for my $dir ( grep { $_->child($marker)->exists } @caller_dir_to_rootdir ) {
                push @candidates, {    #
                    dir        => $dir,
                    found_from => "the root found from $marker",
                };
            }
        }

        my %test_dirs = map { $_ => 1 } _TEST_DIRS();

        for my $test_dir ( grep { $test_dirs{ $_->basename } } reverse @caller_dir_to_rootdir ) {
            push @candidates, {    #
                dir        => $test_dir->parent,
                found_from => 'the root found as the parent of ' . $test_dir->basename,
            };
        }

        my $best_candidate = $candidates[0]
            or confess "cannot find the root above $caller_dir; pass root => ...";

        $root            = $best_candidate->{dir};
        $root_found_from = $best_candidate->{found_from};

    } else {
        $root            = Path::Tiny->cwd;
        $root_found_from = 'the current directory';
    }

    if ( !$root->is_dir ) {
        confess "root '$root' is not a directory";
    }

    return ( $root->realpath, $root_found_from );
}

# Root found elsewhere than cwd: say so, once per root, so a surprise root
# shows under prove -v
{
    my %noted_roots;

    sub _note_root_found_away_from_cwd {
        my ( $root, $root_found_from ) = @_;

        return if $root eq Path::Tiny->cwd->realpath;
        return if $noted_roots{$root}++;

        Test::Builder->new->note("code_audit_ok: relative paths resolve against $root, $root_found_from");

        return;
    }
}

# Files and dirs to search, as real paths, relative to root or absolute.
# Missing: bug in test file, so die, saying where it was looked for.
sub _process_paths {
    my %args = @_;

    my $paths           = delete $args{paths};
    my $root            = delete $args{root};
    my $root_found_from = delete $args{root_found_from};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my @given = ref $paths eq 'ARRAY' ? @$paths : ($paths)
        or confess 'paths must not be an empty list';

    my @search_paths;

    for my $given (@given) {
        my $path = path($given)->absolute($root);

        if ( !$path->exists ) {
            confess path($given)->is_absolute
                ? "path '$given' does not exist"
                : "path '$given' does not exist under $root, $root_found_from";
        }

        push @search_paths, $path->realpath;
    }

    return @search_paths;
}

# Paths to skip, as set of file identities, relative to root or absolute,
# plus calling file: holds the patterns, so would match itself. Missing path
# dies: stale exclusion would silently cover a new file added there later.
sub _process_exclude_paths {
    my %args = @_;

    my $exclude_paths   = delete $args{exclude_paths};
    my $root            = delete $args{root};
    my $root_found_from = delete $args{root_found_from};
    my $calling_file    = delete $args{calling_file};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my @paths;

    for my $given ( @{ $exclude_paths || [] } ) {
        my $path = path($given)->absolute($root);

        if ( !$path->exists ) {
            confess path($given)->is_absolute
                ? "exclude path '$given' does not exist"
                : "exclude path '$given' does not exist under $root, $root_found_from";
        }

        push @paths, $path;
    }

    push @paths, $calling_file || ();

    my %excluded_identities = map { _file_identity($_) => 1 } @paths;

    return %excluded_identities;
}

# Names of files and dirs to skip. Names, not paths: need not exist, so a
# path here would be an exclusion that never dies when stale.
sub _process_skip_named {
    my ($skip_named) = @_;

    my @skipped_names = @{ $skip_named || [] };

    for my $name (@skipped_names) {
        # Pattern would stringify to a name no file has, so skip nothing
        if ( ref $name ) {
            confess "skip_named entry $name is not a name; skip_named takes names, not patterns";
        }

        if ( $name =~ m{[/\\]} ) {
            confess "skip_named entry '$name' is a path, not a name; use exclude_paths for a path";
        }
    }

    return @skipped_names;
}

# Extension list as set, leading dots stripped; undef if not given
sub _process_exts {
    my ($exts) = @_;

    return if !defined $exts;

    my %is_ext = map { $_ => 1 } map {/\A\.?(.*)\z/s} @$exts;
    return \%is_ext;
}

# Rules: pattern (with its unless_ options) first, as a rule, then rules
# arg. At least one. Unnamed rule named for its pattern.
sub _process_rules {
    my %args = @_;

    my $given_pattern             = delete $args{pattern};
    my $given_unless_file_matches = delete $args{unless_file_matches};
    my $given_unless_line_matches = delete $args{unless_line_matches};
    my $given_rules               = delete $args{rules};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    # Top-level pattern as the first rule, with the unless_ options that need it
    my @pattern_as_rule = do {
        if ( defined $given_unless_file_matches && !defined $given_pattern ) {
            confess 'unless_file_matches requires pattern';
        }

        if ( defined $given_unless_line_matches && !defined $given_pattern ) {
            confess 'unless_line_matches requires pattern';
        }

        my %pattern_rule = (
            pattern             => $given_pattern,
            unless_file_matches => $given_unless_file_matches,
            unless_line_matches => $given_unless_line_matches,
        );

        defined $given_pattern ? \%pattern_rule : ();
    };

    my @given = ( @pattern_as_rule, @{ $given_rules || [] } )
        or confess 'pattern or rules is required';

    my @rules;

    for my $given_rule_ref (@given) {
        my %given_rule          = %$given_rule_ref;
        my $name                = delete $given_rule{name};
        my $pattern             = delete $given_rule{pattern};
        my $unless_file_matches = delete $given_rule{unless_file_matches};
        my $unless_line_matches = delete $given_rule{unless_line_matches};

        confess "rule has unrecognized keys: @{[ sort keys %given_rule ]}" if keys %given_rule;

        confess 'rule pattern must be a Regexp (qr//)' if !is_regexp($pattern);

        if ( defined $unless_file_matches && !is_regexp($unless_file_matches) ) {
            confess 'rule unless_file_matches must be a Regexp (qr//)';
        }

        if ( defined $unless_line_matches && !is_regexp($unless_line_matches) ) {
            confess 'rule unless_line_matches must be a Regexp (qr//)';
        }

        if ( !defined $name ) {
            $name = "$pattern";
        }

        my $pattern_with_m             = _with_m($pattern);
        my $unless_line_matches_with_m = defined $unless_line_matches ? _with_m($unless_line_matches) : undef;

        # unless_line_matches folded into pattern: at start of a line it
        # doesn't match, pattern matches from somewhere on it. Pattern may
        # run on past the line, as its own flags allow.
        my $breaking_pattern
            = defined $unless_line_matches
            ? qr/ ^ (?! [^\n]* $unless_line_matches_with_m ) (?= [^\n]* $pattern_with_m ) /xm
            : $pattern_with_m;

        my %rule = (
            name                => $name,
            pattern             => $breaking_pattern,
            unless_file_matches => ( defined $unless_file_matches ? _with_m($unless_file_matches) : undef ),
        );

        push @rules, \%rule;
    }

    return @rules;
}

# Add /m unless present; keep other modifiers
sub _with_m_from_regexp_pattern {
    my ($re) = @_;

    my ( $pattern, $modifiers ) = regexp_pattern($re);

    if ( $modifiers =~ /m/ ) {
        return $re;    # Nothing to do
    }

    if ( $modifiers !~ /\A[a-z]*\z/ ) {
        confess "unexpected modifiers '$modifiers' on $re";
    }

    # Recompiled from its source, so a code block in it, which its qr//
    # compiled, needs re 'eval' to compile again
    use re qw(eval);

    ## no critic (BuiltinFunctions::ProhibitStringyEval)
    # $pattern interpolated as variable, not code; only checked modifier
    # letters enter source
    my $re_with_m = eval "qr/\$pattern/${modifiers}m";
    ## use critic

    confess "could not add /m to $re: $@" if !$re_with_m;

    return $re_with_m;
}

# _with_m on 5.8, which has no regexp_pattern: move m from the off
# modifiers to the on ones in the stringified form, (?on-off:source)
sub _with_m_from_stringified {
    my ($re) = @_;

    my ( $on, $off, $source ) = "$re" =~ /\A \(\? ([a-z]*) - ([a-z]*) : (.*) \) \z/xs
        or confess "unexpected form of $re";

    if ( $on =~ /m/ ) {
        return $re;    # Nothing to do
    }

    $off =~ tr/m//d;

    # Compiled again from its source, as above
    use re qw(eval);

    my $re_with_m = qr/ (?${on}m-$off:$source) /x;    # x for the group only, which sets its own

    return $re_with_m;
}

# Test name: name arg, else rule names, so a pass shows what was checked
sub _process_name {
    my ( $name, $rules ) = @_;

    if ( !defined $name ) {
        $name = 'code_audit_ok: ' . join ', ', map { $_->{name} } @$rules;
    }

    return $name;
}

# Files to audit, sorted, no dups: given files, and files under given dirs,
# minus excluded paths, and version control and skipped names found below
# them. Files under dirs filtered by extension; given ones not: named, so
# wanted.
sub _find_files {
    my %args = @_;

    my $search_paths        = delete $args{search_paths};
    my $excluded_identities = delete $args{excluded_identities};
    my $skipped_names       = delete $args{skipped_names};
    my $included_exts       = delete $args{included_exts};
    my $excluded_exts       = delete $args{excluded_exts};

    confess "Unrecognized parameters: @{[ sort keys %args ]}" if keys %args;

    my %found;
    my %is_skipped_name = map { $_ => 1 } _VCS_ROOT_MARKERS(), _VCS_DIRS_IN_EVERY_DIR(), @$skipped_names;
    my %is_given        = map { _file_identity($_) => 1 } @$search_paths;

    my $wanted = sub {
        my $path = path($File::Find::name);

        # Dangling link: nothing to read, and no exclusion can name it
        return if !$path->exists;

        my $identity = _file_identity($path);

        # Version control and skipped names, as build output: not code,
        # unless given as a path to search. Files too, as a .git file in
        # worktrees.
        my $is_skipped = $is_skipped_name{ $path->basename } && !$is_given{$identity};

        if ( $excluded_identities->{$identity} || $is_skipped ) {
            if ( $path->is_dir ) {
                $File::Find::prune = 1;
            }
            return;
        }

        return if !$path->is_file;

        if ( !$is_given{$identity} ) {
            # No extension: matches no listed one
            my $ext = $path->basename =~ /.\.([^.]+)\z/s ? $1 : '';

            return if $included_exts && !$included_exts->{$ext};
            return if $excluded_exts && $excluded_exts->{$ext};
        }

        $found{$path} = $path;
    };

    for my $search_path (@$search_paths) {
        File::Find::find( { no_chdir => 1, wanted => $wanted }, "$search_path" );
    }

    my @files = map { $found{$_} } sort keys %found;

    return @files;
}

# Device and inode, so any spelling of a path that reaches the file matches,
# whatever its case or Unicode normalization. Links followed. Real path if no
# inode, as on Windows Perls that report 0: else all files would be one.
# Callers pass only paths that exist.
sub _file_identity {
    my ($path) = @_;

    my ( $device, $inode ) = stat $path
        or confess "cannot stat '$path': $!";

    my $file_identity
        = $inode
        ? "$device:$inode"
        : $path->realpath;

    return $file_identity;
}

# File's text as characters: in encoding its BOM names; else UTF-8 if valid;
# else Latin-1, a char per byte. BOM kept as \x{FEFF}, line endings as is.
sub _decoded_text {
    my ($file) = @_;

    my $bytes = $file->slurp_raw;

    # Explicit LE/BE names: 'UTF-16' and 'UTF-32' would strip BOM. UTF-32LE
    # before UTF-16LE: FF FE 00 00 starts with FF FE. BOMs are bytes, so
    # numeric escapes.
    my @bom_encodings = (    ## no critic (ValuesAndExpressions::ProhibitEscapedCharacters)
        { bom => "\xEF\xBB\xBF",     encoding => 'UTF-8' },
        { bom => "\xFF\xFE\x00\x00", encoding => 'UTF-32LE' },
        { bom => "\x00\x00\xFE\xFF", encoding => 'UTF-32BE' },
        { bom => "\xFF\xFE",         encoding => 'UTF-16LE' },
        { bom => "\xFE\xFF",         encoding => 'UTF-16BE' },
    );

    my ($bom_encoding) = map { $_->{encoding} } grep { index( $bytes, $_->{bom} ) == 0 } @bom_encodings;

    # A false UTF-8 decoding, '' or '0', decodes the same as Latin-1
    my $decoded_text
        = $bom_encoding
        ? decode( $bom_encoding, $bytes )
        : eval { decode( 'UTF-8', $bytes, FB_CROAK | LEAVE_SRC ) } || decode( 'ISO-8859-1', $bytes );

    return $decoded_text;
}

1;

__END__

=head1 NAME

Test::CodeAudit - Test that a pattern appears nowhere in your code

=head1 SYNOPSIS

    # t/code-audit.t
    use Test::More tests => 3;
    use Test::CodeAudit;

    code_audit_ok(
        name         => 'Load JSON through My::JSON, not JSON::XS',
        pattern      => qr{^\s*use\s+JSON::XS\b},
        paths        => 'lib',
        include_exts => [qw(pm pl)],
    ) or diag 'Use My::JSON, which sets our encoding defaults.';

    code_audit_ok(
        name                => 'Always use safe_fork() over fork()',
        pattern             => qr/^[^#]*\bfork\(\)/,
        unless_line_matches => qr/# safe_fork exception/,
        paths               => [ 'lib', 'bin' ],
        exclude_paths       => [ 'lib/Legacy', 'lib/Process/Fork.pm' ],
    ) or diag 'Use safe_fork(); add "# safe_fork exception" if you truly need fork().';

    code_audit_ok(
        name  => 'tests make their temp directories with temp_dir',
        paths => 't',
        rules => [
            {   name    => 'Path::Tiny->tempdir or ->tempfile',
                pattern => qr/\bPath::Tiny\s*->\s*temp(?:dir|file)\b/,
            },
            {   name    => 'File::Temp',
                pattern => qr/\bFile::Temp\b/,
            },
        ],
    ) or diag 'Use temp_dir() from our test library instead.';

=head1 DESCRIPTION

Test::CodeAudit runs grep-style audits of a codebase from an ordinary test
file. Each call to L</code_audit_ok> searches one or more files or directories,
matches a pattern against each file's whole text, and records one test result: a pass
when no file matches, or a failure listing every file that does, with the
line of its first match.

Test::CodeAudit is for the rules that belong to one codebase, where a
L<Perl::Critic> policy would take longer to write than the rule is worth. When
a cleanup removes every use of a deprecated module, or moves every caller to a
wrapper, an audit of a few lines keeps the old pattern from coming back. It
needs only core modules and L<Path::Tiny>, and runs on Perl 5.8.1 and later.

Because a pattern sees the whole file, one regex can express a ban. An
L</unless_line_matches> pattern excuses a match on a line marked as allowed,
such as one with an opt-out comment. An L</unless_file_matches> pattern adds
the "has this but lacks that" checks, such as a script without C<use strict>,
and opt-outs that cover the whole file.

The cost is that it doesn't parse Perl: a pattern matches in comments, POD and
strings as readily as in code. Nor does the search stop at an C<__END__> or
C<__DATA__> line, so a pattern also matches in a data section, and in POD after
the marker. Write the pattern to allow for that, or excuse the line with
L</unless_line_matches>. When a rule needs to understand the code, write a
L<Perl::Critic> policy instead.

Where an audit belongs depends on who runs the tests. In an application or a
company's codebase, put it in F<t/>, so a broken rule fails the build like any
other test. In a distribution you ship to CPAN, put it with the author tests in
F<xt/>, which C<make test> doesn't run, as you would L<Test::Perl::Critic> or
L<Test::Pod> tests. There, an audit that fails in F<t/> would stop someone
installing code that works, and under C<make test> the tree holds F<blib/>, so
an audit of C<'.'> would search the built copies of your files too.

=head1 FUNCTIONS

=head2 code_audit_ok

    code_audit_ok(%arguments) or diag $explanation;

Exported by default. Like L<Test::More>'s C<ok>, it records one test result
and returns true if no file matched, false otherwise. Put the explanation in
an C<or diag> after the call, so it prints only on failure.

Audits in one test file usually search the same files. Keep the arguments
they share in a hash and pass it to each call, so each audit shows only its
own rule and records its own result:

    my %perl_files = ( paths => [ 'lib', 'bin' ], include_exts => [ qw(pm pl), '' ] );

    code_audit_ok(
        %perl_files,
        name    => 'Load JSON through My::JSON, not JSON::XS',
        pattern => qr{^\s*use\s+JSON::XS\b},
    ) or diag 'Use My::JSON, which sets our encoding defaults.';

    code_audit_ok(
        %perl_files,
        name    => 'log through My::Log, not print STDERR',
        pattern => qr/\bprint\s+STDERR\b/,
    ) or diag 'Use My::Log, so the message reaches the log.';

Arguments:

=over 4

=item root

The directory that relative paths in C<paths> and C<exclude_paths> resolve
against: an absolute path, or one relative to the current directory. Without
it, the root is the current directory, or the one L</find_root> finds. See
L</ROOT>.

=item find_root

True to find the root above the calling file, as L</ROOT> describes, so a test
works wherever it is run from. False to resolve against the current directory
even when C<-find_root> or C<TEST_CODEAUDIT_FIND_ROOT> would turn finding on.
A C<root> argument wins over both.

=item paths

Required. A file or directory, or an array reference of them, to search:
strings, or objects that stringify, such as L<Path::Tiny>. Directories are
searched recursively. Relative paths resolve against the root. Several paths
still give one test result.

A file named in C<paths> is searched even when C<include_exts> or
C<exclude_exts> would leave it out, since you asked for it. The extension
filters apply to the files found under a directory:

    paths        => [ 'lib', 'bin', 'Makefile.PL' ],
    include_exts => [qw(pm pl)],

The calling file (see L</ROOT>) is never searched, even when it is named in
C<paths> or is under a directory there: it holds the audit's own patterns,
names and explanations, so it would match itself. An C<exclude_paths> entry
wins over C<paths> too.

Version-control directories (F<.git>, F<.hg>, F<.bzr>, F<.svn> and F<CVS>)
found below a directory in C<paths> are not searched, wherever they appear, so an audit of the whole repository doesn't
read F<.git>. A F<.git> file, as in worktrees and submodules, is skipped too. A
version-control directory or file named in C<paths> itself is searched, since
you asked for it. To skip other files and directories the same way, such as
build output, see L</skip_named>.

=item exclude_paths

An array reference of files or directories to skip, relative to the root or
absolute. An excluded directory is not searched.

An entry excludes the file or directory it reaches, not a spelling of its
path: files are compared by device and inode. So on a file system that ignores
case or Unicode normalization, as on macOS, C<lib/legacy> excludes
F<lib/Legacy>. A symbolic link reaches its target, so excluding a link
excludes the target too, and excluding a file excludes every link to it and
every hard link of it.

Each path must exist. When an excluded file is removed, remove its exclusion
too: otherwise a new file later added at the same path would be excluded
without anyone deciding it should be. If the exclusion is needed again, add it
back explicitly.

That makes C<exclude_paths> the wrong tool for build output, such as F<blib>
or F<Makefile>, which exist only after a build. Use L</skip_named> for that.

=item skip_named

An array reference of file and directory names, such as build output, to skip
wherever they appear below a directory in C<paths>, as version control is:

    paths      => '.',
    skip_named => [qw(blib _build .build local cover_db Makefile pm_to_blib MYMETA.json MYMETA.yml)],

A file or directory with one of these names is not searched, at any depth, so
in a repository holding several distributions each one's F<blib> is skipped.
Choose names that no source file or directory uses: C<local> skips
F<lib/My/local> and a script F<bin/local> too. A file or directory named in
C<paths> itself is searched, since you asked for it.

Each entry is a whole name, compared exactly as written: no wildcards, and a
C<qr//> is an argument mistake. It is a name, not a path, so an entry
containing C</> or C<\> is an argument mistake too.
A name need not exist anywhere: build output comes and goes with each build,
and a name can't silently cover a particular file the way a stale
C<exclude_paths> entry can.

=item include_exts

An array reference of extensions, with or without the leading dot. Only files
with these extensions are searched, apart from files named in C<paths>.

The empty string stands for no extension, so scripts such as F<bin/deploy>
can be searched along with modules:

    paths        => [ 'lib', 'bin' ],
    include_exts => [ qw(pm pl), '' ],

A file's extension is what follows the last dot in its name, unless that dot
is the first character: a dotfile such as F<.perltidyrc> has no extension.

=item exclude_exts

An array reference of extensions, as for C<include_exts>, the empty string
included. Files with these extensions are skipped. With neither
C<include_exts> nor C<exclude_exts>, every file is searched.

Binary files are searched too. Leave them out by extension, here or with
C<include_exts>:

    exclude_exts => [qw(zip tar gz png)],

A binary file that is searched is read as L</READING FILES> describes, usually
as Latin-1, and fails the audit only if a pattern matches it.

=item pattern

A compiled regular expression (C<qr//>), matched against each file's whole
text, decoded to characters as L</READING FILES> describes. C</m> is added if
missing, so C<^> and C<$> match at line boundaries; other modifiers are kept. A C<pattern> is a rule with only this pattern, and
C<unless_line_matches> and C<unless_file_matches> if given, put first in
C<rules>.

=item unless_line_matches

A C<qr//>, given C</m> like C<pattern>, that excuses a match on a marked line:
a match doesn't count when the line it starts on also matches
C<unless_line_matches>. A file breaks the rule only when C<pattern> matches
somewhere else. Use it for "ban this, except on lines marked as allowed":

    code_audit_ok(
        name                => 'log through My::Log, not print STDERR',
        pattern             => qr/\bprint\s+STDERR\b/,
        unless_line_matches => qr/# audit-ok/,
        paths               => 'lib',
    );

Here C<print STDERR $usage;    # audit-ok> passes, and every unmarked
C<print STDERR> in the same file still fails it. A match may run on past the
line it starts on, as C<pattern> allows, but only its first line is checked,
so a match that starts on a marked line can't hide one that starts on a later
line. It requires C<pattern>; for rules, give each its own
C<unless_line_matches>.

C<unless_line_matches> is combined with C<pattern> into one regular
expression, which has two consequences:

=over 4

=item *

C<unless_line_matches> is matched from the start of the line, and nothing
stops it there: C<\s>, C<\n> or C</s> can carry it onto the next line, so a
mark there would excuse this line. Keep it to the line, with C<[ \t]> in place
of C<\s>.

=item *

If C<unless_line_matches> has capturing groups, a numbered backreference in
C<pattern>, such as C<\1>, refers to the wrong group. Use a relative one,
such as C<\g{-1}>, or a named one.

=back

=item unless_file_matches

A C<qr//>, given C</m> like C<pattern>, that excuses a whole file: a file
breaks the rule only when C<pattern> matches it and C<unless_file_matches>
does not. It requires C<pattern>; for rules, give each its own
C<unless_file_matches>.

Use it for "has this but lacks that":

    code_audit_ok(
        name                => 'files that croak load Carp',
        pattern             => qr/\b(?:croak|confess)\b/,
        unless_file_matches => qr/^use Carp\b/,
        paths               => 'lib',
    );

and for an opt-out comment that covers the file, where
L</unless_line_matches> would mark each line:

    code_audit_ok(
        name                => 'store data with Sereal, not Storable',
        pattern             => qr/\bStorable\b/,
        unless_file_matches => qr/# audit-ok: Storable/,
        paths               => 'lib',
    );

=item rules

An array reference of rules, each a hash reference with a C<pattern> (a
C<qr//>, given C</m> as above), an optional C<unless_line_matches> and
C<unless_file_matches> (as above) and an optional C<name>. An unnamed rule is
shown as its pattern; see L</OUTPUT>. A file fails if it breaks any rule,
and the output names the rules each file broke, each with the line of its
first match. Use it when one policy can be
broken several ways. At least one rule, or a C<pattern>, is required.

=item name

The test name. Defaults to C<code_audit_ok: > followed by the name of each
rule, in rule order, separated by commas, so a passing run shows what was
checked:

    ok 3 - code_audit_ok: File::Temp, debugger

An unnamed rule is shown as its pattern, which can make a long name; give
C<name> to choose a shorter one.

=back

A mistake in the arguments is a bug in the test file, so the call dies
(C<confess>) instead of failing, before anything is searched. Mistakes include
an unrecognized argument, a root that is not a directory or that
C<find_root> cannot find, a
C<paths> that is missing or an empty list, a path that does not exist, an
C<exclude_paths> entry that does not exist, a C<skip_named> entry that is a
path or a pattern, no
C<pattern> or C<rules>, a pattern, C<unless_line_matches> or
C<unless_file_matches> that is not a C<qr//>, C<unless_line_matches> or
C<unless_file_matches> without C<pattern>, and a rule with an unrecognized
key.

=head1 ROOT

Relative paths in C<paths> and C<exclude_paths> resolve against the root, and
listed files are shown relative to it. By default the root is the current
directory, as for most tools, so run C<prove> from the top of your
distribution. The root is the first of these that applies:

=over 4

=item 1.

The C<root> argument, an absolute path or one relative to the current
directory.

=item 2.

With C<find_root>, the root found above the calling file, as below.

=item 3.

The current directory.

=back

Finding the root lets a test run from anywhere, such as from inside F<xt/>.
Run from the top of the distribution, it usually finds the current directory,
so it changes nothing there. It is on when the first of these that is set is
true:

=over 4

=item 1.

The C<find_root> argument.

=item 2.

C<-find_root> on a C<use> line, for every call in the process, whichever
package it is in:

    use Test::CodeAudit -find_root => 1;

So a suite's own test module can turn it on for every test that loads it:

    package My::Test;

    use Test::CodeAudit -find_root => 1;

Every C<use> line that gives C<-find_root> must agree, as true or false. One
that differs from an earlier one dies, naming where the earlier one is.

=item 3.

The C<TEST_CODEAUDIT_FIND_ROOT> environment variable, for a whole test run.

=back

The root found is the first of these:

=over 4

=item 1.

A root marker. The markers, in priority order, are F<.git>, F<.hg>, F<.bzr>,
F<Makefile.PL>, F<Build.PL>, F<dist.ini>, F<cpanfile> and F<MANIFEST>. For
each in turn, the nearest directory at or above the calling file that has it
is the root. The first marker found wins, so the nearest F<.git> (a directory,
or a file in worktrees and submodules) beats a nearer build file, and
F<Makefile.PL> beats a nearer F<dist.ini>. F<.svn> and F<CVS> are not markers,
because they can appear in every directory of a checkout.

=item 2.

The parent of the outermost F<t>, F<xt> or F<qa> directory on the calling
file's path.

=back

If none is found, the call dies. When the root found is not the current
directory, the first call that finds it says so in a note, which C<prove -v>
shows:

    # code_audit_ok: relative paths resolve against /home/me/My-Dist, the root found from .git

A path that does not exist makes the call die, naming the root and how it was
chosen:

    path 'lib' does not exist under /home/me/My-Dist/xt, the current directory

The calling file is the one that called C<code_audit_ok>. A wrapper that
raises C<$Test::Builder::Level> by one makes it the wrapper's caller, as it
does for the failure's file and line. The calling file is also the one file
an audit skips.

=head1 READING FILES

Each file is decoded to characters before it is matched, so a pattern sees
characters, not bytes. The encoding is the first of these that applies:

=over 4

=item 1.

A byte-order mark (BOM) at the start of the file: the encoding it names,
UTF-8, UTF-16 or UTF-32, big- or little-endian.

=item 2.

With no BOM, UTF-8, if the file is valid UTF-8. Plain ASCII files are, and
behave as they would if read as bytes.

=item 3.

Otherwise Latin-1, one character per byte. This never fails, and ASCII
patterns still match.

=back

Nothing else changes. A BOM stays in the text as the character
C<\x{FEFF}>, and line endings are kept as they are, so audits can ban a BOM
with C<qr/\A\x{FEFF}/> or CRLF line endings with C<qr/\r\n/>.

Some consequences:

=over 4

=item *

A pattern with non-ASCII characters in it belongs under C<use utf8>, so that a
curly quote typed in a C<qr//> is the one character it looks like. Without
C<use utf8>, the pattern holds the bytes of the quote's UTF-8 encoding, each
read as a character, and matches something else. Escapes such as
C<qr/\x{2019}/> work either way.

=item *

C<$> doesn't match before the C<\r> of a CRLF line ending. Use C<\r?$> to
match the end of a line with either ending.

=item *

A pattern anchored at the start of the file sees a BOM as C<\x{FEFF}>. Allow
one with C<\A\x{FEFF}?>.

=item *

UTF-16 and UTF-32 without a BOM are not recognized. Such a file is read by
step 2 or 3, one character per byte, so a NUL sits between the letters of
ASCII text, and a pattern won't match it.

=item *

On Windows, git's C<core.autocrlf> setting can give a checkout CRLF line
endings that the repository doesn't have, so an audit that bans CRLF can fail
there and pass elsewhere.

=back

=head1 OUTPUT

A passing call prints only C<ok N - name>. A failing call lists each matching
file relative to the root, with the line of its first match, as
C<file:line>, followed by your C<or diag>:

    not ok 2 - Always use safe_fork() over fork()
    #   Failed test 'Always use safe_fork() over fork()'
    #   at t/code-audit.t line 17.
    #   2 of 143 files in lib, bin match (?^:^[^#]*\bfork\(\)):
    #     bin/nightly.pl:12
    #     lib/Worker/Pool.pm:48

With more than one rule, a file has a line for each rule it broke, in rule
order, giving the line of that rule's first match and the rule:

    #   2 of 87 files in t match 1 or more of 2 rules:
    #     t/legacy.t:9: Path::Tiny->tempdir or ->tempfile
    #     t/legacy.t:3: File::Temp
    #     t/lib/Helper.pm:5: File::Temp

A match is reported on the line it starts on, so a pattern that matches the
whole file, such as C<qr/\A(?!.*use strict)/s>, is reported on line 1. A
match excused by C<unless_line_matches> is skipped, so the line given is the
first one that isn't excused.

A rule is shown by its C<name>, or as its pattern when it has none, as in the
first example. A pattern may hold something that should stay out of test
logs, such as a password interpolated into a ban on hardcoding it. Give such
a pattern a name by making it a rule:

    code_audit_ok(
        rules => [ { name => 'no hardcoded password', pattern => qr/\Q$password\E/ } ],
        paths => 'lib',
    );

With no test C<name>, the test is then named for the rule too.

A file that cannot be read makes the call die, naming the file.

The count of files searched leaves out the calling file. An audit with no
files to search passes: the rule still holds, and will catch a file added
later.

=head1 SEE ALSO

Modules that do part of the same job, and when to choose them instead:

=over 4

=item L<Perl::Critic::Policy::Modules::ProhibitEvilModules>

Bans modules by name or pattern, and does it well: it parses the code, so it
ignores comments, POD and strings. It bans only the loading of modules, though,
so it covers one kind of audit. Choose it for that rule when you run
L<Perl::Critic>, and write a L<Perl::Critic> policy for any other rule that
needs to understand the code.

=item L<Test::Fixme>

The closest in what it does, though it is made for finding C<FIXME> and
C<TODO> markers. It searches files line by line for a pattern and lists every
matching line. It records one test per file and sets the plan itself, so a test
file holds only one search. It has no way to excuse a match.

=item L<Test::File::Contents>

C<file_contents_unlike> tests one named file against a pattern, with no
search of a directory. Use it to check particular files, such as generated
ones.

=back

L<Test::More>, L<Test::Builder>

=head1 AUTHOR

Miller Hall

=head1 COPYRIGHT AND LICENSE

This library is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
