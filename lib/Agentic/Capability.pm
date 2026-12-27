package Agentic::Capability;
use strict;
use warnings;

use Carp qw(croak);
use Cwd ();
use File::Basename qw(basename);
use File::Path qw(make_path);
use File::Spec;

our $VERSION = '0.01';

# Process-global current capability. Agentic::Strict's process gates consult
# this, so code that runs under `$cap->with(sub { ... })` can execute processes
# only through the capability's allowlist.
our $CURRENT;

my %PROFILE = (
    readonly => {
        fs_read  => 1,
        fs_write => 0,
        exec     => [],
        net      => 0,
    },
    workspace => {
        fs_read  => 1,
        fs_write => 1,
        exec     => [qw(perl prove git ls cat)],
        net      => 0,
    },
    admin => {
        fs_read  => 1,
        fs_write => 1,
        exec     => [qw(*)],
        net      => 1,
    },
);

my $MAX_READ_BYTES = 16 * 1024 * 1024;

# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

sub new {
    my ( $class, %args ) = @_;

    my $profile = $args{profile} // 'workspace';
    my $preset  = $PROFILE{$profile}
        or croak "Agentic::Capability: unknown profile '$profile' (readonly, workspace, admin)";

    my $root = $args{root} // Cwd::getcwd();
    if ( !-d $root ) {
        croak 'Agentic::Capability: root must be an existing directory '
            . "(or pass create_root => 1 to create '$root')"
            unless $args{create_root};
        make_path($root);
        croak "Agentic::Capability: cannot create root '$root': $!"
            unless -d $root;
    }
    $root = Cwd::abs_path($root);

    my $self = bless {
        profile   => $profile,
        root      => $root,
        fs_read   => [],
        fs_write  => [],
        exec      => [],
        net       => $preset->{net},
        trace     => $args{trace} ? [] : undef,
        allow_all => 0,
    }, $class;

    $self->grant( fs_read => [$root] ) if $preset->{fs_read};
    $self->grant( fs_write => [$root] ) if $preset->{fs_write};
    $self->grant( exec => $preset->{exec} ) if @{ $preset->{exec} || [] };

    if ( $args{grants} && ref $args{grants} eq 'HASH' ) {
        for my $action ( sort keys %{ $args{grants} } ) {
            $self->grant( $action => $args{grants}{$action} );
        }
    }

    return $self;
}

sub root    { $_[0]{root} }
sub profile { $_[0]{profile} }
sub net     { $_[0]{net} }

sub current {
    my ( $class, $cap ) = @_;
    $CURRENT = $cap if @_ > 1;
    return $CURRENT;
}

# Run a block with this capability installed as the process-wide current one.
sub with {
    my ( $self, $code ) = @_;
    croak 'Agentic::Capability: with() needs a coderef' unless ref $code eq 'CODE';

    local $CURRENT = $self;
    my @result = $code->($self);
    return wantarray ? @result : $result[0];
}

sub trace {
    my $self = shift;
    return @{ $self->{trace} || [] };
}

# ---------------------------------------------------------------------------
# Grants
# ---------------------------------------------------------------------------

sub grant {
    my ( $self, $action, $what ) = @_;
    $what = [$what] unless ref $what eq 'ARRAY';

    if ( $action eq 'fs_read' || $action eq 'fs_write' ) {
        push @{ $self->{$action} }, map { $self->_resolve( $_, 0 ) } @$what;
        return $self;
    }

    if ( $action eq 'exec' ) {
        for my $entry (@$what) {
            push @{ $self->{exec} }, $self->_normalize_exec($entry);
        }
        return $self;
    }

    if ( $action eq 'net' ) {
        $self->{net} = $what->[0] ? 1 : 0;
        return $self;
    }

    if ( $action eq 'all' ) {
        $self->{allow_all} = 1;
        return $self;
    }

    croak "Agentic::Capability: unknown grant action '$action' "
        . '(fs_read, fs_write, exec, net, all)';
}

sub _normalize_exec {
    my ( $self, $entry ) = @_;

    if ( !ref $entry ) {
        return { cmd => $entry, any_args => 1 };
    }

    croak 'Agentic::Capability: exec grant must be a command name or a hashref'
        unless ref $entry eq 'HASH';

    my $cmd = $entry->{cmd}
        or croak 'Agentic::Capability: exec grant needs a cmd key';

    return {
        cmd       => $cmd,
        args      => $entry->{args},
        deny      => $entry->{deny} || [],
        any_args  => $entry->{any_args} ? 1 : ( $entry->{args} ? 0 : 1 ),
        allow_extra => $entry->{allow_extra_args} ? 1 : 0,
    };
}

# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

sub _deny {
    my ( $self, %args ) = @_;
    die Agentic::Capability::Denied->new( %args, profile => $self->{profile} );
}

sub _log {
    my ( $self, $action, $target, $allowed ) = @_;
    return unless $self->{trace};
    push @{ $self->{trace} }, {
        action  => $action,
        target  => $target,
        allowed => $allowed ? 1 : 0,
    };
    return;
}

sub _resolve {
    my ( $self, $path, $must_exist ) = @_;

    croak 'Agentic::Capability: path must be defined' unless defined $path;

    my $abs = File::Spec->rel2abs( $path, $self->{root} );
    $abs = File::Spec->canonpath($abs);

    # Resolve symlinks in the longest existing prefix so that a symlink inside
    # the workspace cannot be used to reach a file outside it.
    my @tail;
    my $probe = $abs;
    while ( !-e $probe ) {
        my $parent = File::Spec->catdir( ( File::Spec->splitpath($probe) )[ 0, 1 ] );
        my $base   = basename($probe);
        last if $parent eq $probe || $parent eq File::Spec->rootdir;
        unshift @tail, $base;
        $probe = $parent;
    }

    my $real = -e $probe ? Cwd::abs_path($probe) : $probe;
    $real = $probe unless defined $real;
    $abs = @tail ? File::Spec->catfile( $real, @tail ) : $real;
    $abs = File::Spec->canonpath($abs);

    if ($must_exist) {
        $self->_deny(
            kind   => 'not_found',
            target => $abs,
            reason => 'path does not exist',
        ) unless -e $abs;
    }

    return $abs;
}

sub _under {
    my ( $self, $path, $roots ) = @_;
    for my $root (@$roots) {
        my $prefix = $root;
        $prefix .= '/' unless $prefix =~ m{/$};
        return 1 if $path eq $root || index( $path, $prefix ) == 0;
    }
    return 0;
}

sub check_read {
    my ( $self, $path ) = @_;

    my $abs = $self->_resolve( $path, 0 );
    my $ok  = $self->{allow_all} || $self->_under( $abs, $self->{fs_read} );
    $self->_log( 'fs_read', $abs, $ok );

    $self->_deny(
        kind   => 'fs_read',
        target => $abs,
        reason => 'path is outside the readable roots',
        roots  => [ @{ $self->{fs_read} } ],
    ) unless $ok;

    return $abs;
}

sub check_write {
    my ( $self, $path ) = @_;

    my $abs = $self->_resolve( $path, 0 );
    my $ok  = $self->{allow_all} || $self->_under( $abs, $self->{fs_write} );
    $self->_log( 'fs_write', $abs, $ok );

    $self->_deny(
        kind   => 'fs_write',
        target => $abs,
        reason => 'path is outside the writable roots',
        roots  => [ @{ $self->{fs_write} } ],
    ) unless $ok;

    return $abs;
}

sub assert_exec {
    my ( $self, $cmd, $args ) = @_;
    $args ||= [];

    croak 'Agentic::Capability: command must be a plain string'
        unless defined $cmd && !ref $cmd && length $cmd;

    croak Agentic::Capability::Denied->new(
        kind     => 'exec',
        action   => 'exec',
        target   => $cmd,
        reason   => 'command must not contain shell metacharacters',
        profile  => $self->{profile},
    ) if $cmd =~ /[\s|&;<>`$()]/;

    my $base = basename($cmd);
    my $ok   = 0;
    my $why  = 'command is not in the capability allowlist';

    if ( $self->{allow_all} ) { $ok = 1 }
    else {
        for my $entry ( @{ $self->{exec} } ) {
            next unless $entry->{cmd} eq '*' || $entry->{cmd} eq $base || $entry->{cmd} eq $cmd;
            my $verdict = _match_args( $entry, $args );
            if ( $verdict eq 'ok' ) { $ok = 1; last }
            $why = $verdict;
        }
    }

    $self->_log( 'exec', join( ' ', $cmd, @$args ), $ok );

    $self->_deny(
        kind    => 'exec',
        target  => join( ' ', $cmd, @$args ),
        reason  => $why,
        allowed => [ map { $_->{cmd} } @{ $self->{exec} } ],
    ) unless $ok;

    return 1;
}

sub _match_args {
    my ( $entry, $args ) = @_;

    return 'ok' if $entry->{any_args};

    for my $pattern ( @{ $entry->{deny} || [] } ) {
        for my $arg (@$args) {
            return 'argument "' . $arg . '" is denied by policy' if $arg =~ $pattern;
        }
    }

    my $patterns = $entry->{args} || [];
    for my $i ( 0 .. $#$args ) {
        if ( $i < @$patterns ) {
            return 'argument ' . ( $i + 1 ) . " ('$args->[$i]') is not allowed"
                unless $args->[$i] =~ $patterns->[$i];
        }
        elsif ( !$entry->{allow_extra} ) {
            return 'extra arguments are not allowed for ' . $entry->{cmd};
        }
        else {
            return 'argument ' . ( $i + 1 ) . " ('$args->[$i]') is not allowed"
                unless $args->[$i] =~ $patterns->[-1];
        }
    }

    return 'ok';
}

sub check_net {
    my ( $self, $target ) = @_;
    my $ok = $self->{net} ? 1 : 0;
    $self->_log( 'net', $target // '?', $ok );

    $self->_deny(
        kind   => 'net',
        target => $target // '?',
        reason => 'network access is not granted',
    ) unless $ok;

    return 1;
}

# ---------------------------------------------------------------------------
# Filesystem operations
# ---------------------------------------------------------------------------

sub read_file {
    my ( $self, $path ) = @_;
    my $abs = $self->check_read($path);

    my $size = -s $abs;
    $self->_deny( kind => 'fs_read', target => $abs,
        reason => "file is $size bytes, limit is $MAX_READ_BYTES bytes" )
        if defined $size && $size > $MAX_READ_BYTES;

    open my $fh, '<', $abs or $self->_deny( kind => 'fs_read', target => $abs, reason => "cannot open: $!" );
    my $content = do { local $/; <$fh> };
    close $fh;

    return $content;
}

sub open_file {
    my ( $self, $path, $mode ) = @_;
    $mode //= '<';

    my $abs = $mode =~ /^[<>+]+$/ && $mode =~ />/
        ? $self->check_write($path)
        : $self->check_read($path);

    open my $fh, $mode, $abs
        or $self->_deny( kind => 'fs_open', target => $abs, reason => "cannot open with mode '$mode': $!" );

    return $fh;
}

sub list_dir {
    my ( $self, $path ) = @_;
    my $abs = $self->check_read( $path // '.' );

    opendir my $dh, $abs
        or $self->_deny( kind => 'fs_read', target => $abs, reason => "cannot read directory: $!" );

    my @entries = sort grep { $_ ne '.' && $_ ne '..' } readdir $dh;
    closedir $dh;

    return @entries;
}

sub path_exists {
    my ( $self, $path ) = @_;
    my $abs = $self->_resolve( $path, 0 );
    $self->check_read($abs);
    return -e $abs;
}

# Atomic write: temp file in the same directory, then rename over the target.
sub write_file {
    my ( $self, $path, $content ) = @_;
    my $abs = $self->check_write($path);

    my $dir = ( File::Spec->splitpath($abs) )[1];
    $dir = $self->{root} unless length $dir;
    make_path($dir) unless -d $dir;

    my $tmp = File::Spec->catfile( $dir, '.agentic-tmp-' . $$ . '-' . int( rand(1_000_000) ) );
    open my $fh, '>', $tmp
        or $self->_deny( kind => 'fs_write', target => $tmp, reason => "cannot write temp file: $!" );
    print {$fh} $content
        or $self->_deny( kind => 'fs_write', target => $tmp, reason => "write failed: $!" );
    close $fh or $self->_deny( kind => 'fs_write', target => $tmp, reason => "close failed: $!" );

    rename $tmp, $abs
        or $self->_deny( kind => 'fs_write', target => $abs, reason => "rename failed: $!" );

    return $abs;
}

sub append_file {
    my ( $self, $path, $content ) = @_;
    my $abs = $self->check_write($path);

    open my $fh, '>>', $abs
        or $self->_deny( kind => 'fs_write', target => $abs, reason => "cannot append: $!" );
    print {$fh} $content;
    close $fh;

    return $abs;
}

sub mkpath {
    my ( $self, $path ) = @_;
    my $abs = $self->check_write($path);
    make_path($abs);
    return $abs;
}

sub remove_file {
    my ( $self, $path ) = @_;
    my $abs = $self->check_write($path);
    unlink $abs or $self->_deny( kind => 'fs_write', target => $abs, reason => "unlink failed: $!" );
    return 1;
}

sub rename_file {
    my ( $self, $from, $to ) = @_;
    my $abs_from = $self->check_write($from);
    my $abs_to   = $self->check_write($to);
    rename $abs_from, $abs_to
        or $self->_deny( kind => 'fs_write', target => "$abs_from -> $abs_to", reason => "rename failed: $!" );
    return 1;
}

# ---------------------------------------------------------------------------
# Process execution (never through a shell)
# ---------------------------------------------------------------------------

sub run {
    my ( $self, $cmd, $args, %opts ) = @_;
    $args ||= [];

    $self->assert_exec( $cmd, $args );

    if ( $opts{capture} ) {
        return $self->run_capture( $cmd, $args, %opts );
    }

    my $cwd = $opts{cwd} // $self->{root};

    my $pid = fork();
    $self->_deny( kind => 'exec', target => $cmd, reason => "fork failed: $!" ) unless defined $pid;

    if ( !$pid ) {
        chdir $cwd or exit 126;
        CORE::exec { $cmd } $cmd, @$args or exit 127;
    }

    waitpid $pid, 0;
    return $? >> 8;
}

sub run_capture {
    my ( $self, $cmd, $args, %opts ) = @_;
    $args ||= [];

    $self->assert_exec( $cmd, $args );

    my $cwd = $opts{cwd} // $self->{root};

    my $pid = open my $fh, '-|';
    $self->_deny( kind => 'exec', target => $cmd, reason => "cannot fork: $!" ) unless defined $pid;

    if ( !$pid ) {
        chdir $cwd or exit 126;
        open STDERR, '>&', \*STDOUT;
        CORE::exec { $cmd } $cmd, @$args or exit 127;
    }

    my @lines = <$fh>;
    close $fh;
    my $status = $? >> 8;

    $self->{last_status} = $status;

    return wantarray ? @lines : join( '', @lines );
}

sub last_status { $_[0]{last_status} }

# ---------------------------------------------------------------------------
# Exception
# ---------------------------------------------------------------------------

package Agentic::Capability::Denied;

use strict;
use warnings;
use overload '""' => sub { $_[0]->message }, fallback => 1;

sub new {
    my ( $class, %args ) = @_;
    return bless \%args, $class;
}

sub kind    { $_[0]{kind} }
sub target  { $_[0]{target} }
sub reason  { $_[0]{reason} }
sub profile { $_[0]{profile} }

sub message {
    my $self = shift;

    my $msg = sprintf 'Agentic::Capability: DENIED %s of %s: %s',
        ( $self->{kind} // 'action' ),
        ( defined $self->{target} ? "'" . $self->{target} . "'" : '(unknown)' ),
        ( $self->{reason} // 'denied' );

    $msg .= ' [profile ' . $self->{profile} . ']' if defined $self->{profile};
    $msg .= ' (granted: ' . join( ', ', @{ $self->{allowed} } ) . ')' if $self->{allowed} && @{ $self->{allowed} };
    $msg .= ' (roots: ' . join( ', ', @{ $self->{roots} } ) . ')' if $self->{roots} && @{ $self->{roots} };

    return $msg;
}

package Agentic::Capability;

1;

__END__

=head1 NAME

Agentic::Capability - runtime capability layer for filesystem and process access

=head1 SYNOPSIS

    use Agentic::Capability;

    my $cap = Agentic::Capability->new(
        profile => 'workspace',          # readonly | workspace | admin
        root    => '/srv/app',
        # create_root => 1,              # create the root directory if missing
    );

    $cap->write_file( 'out/report.txt', "done\n" );   # atomically, inside root
    $cap->run_capture( 'git', [ 'status', '--short' ] );

    $cap->write_file( '/etc/passwd', 'x' );
    # dies: Agentic::Capability: DENIED fs_write of '/etc/passwd': ...

    $cap->read_file('../secrets.txt');                # dies: outside readable roots

=head1 DESCRIPTION

Every filesystem and process operation an agent is allowed to perform goes
through a capability object. The capability holds three allowlists (readable
roots, writable roots, executable commands) plus a network flag, and it denies
everything else with an explicit error.

Paths are canonicalised before checking: relative paths are resolved against
the capability root, C<..> is collapsed and symlinks in the existing prefix are
resolved, so a link inside the workspace cannot be used to escape it.

Writes are atomic (temporary file in the same directory, then C<rename>).

Processes are always started with C<exec { $cmd } $cmd, @args>: never through a
shell, so a command string cannot inject a pipeline. Commands must be in the
allowlist; per-command argument patterns and deny patterns are supported.

=head1 PROFILES

=over

=item readonly

Read the capability root. No writes, no processes, no network.

=item workspace (default)

Read and write the capability root, execute a small set of tools (perl, prove,
git, ls, cat), no network.

=item admin

Everything. Use only when the surrounding sandbox provides the isolation.

=back

=head1 GRANTING

    $cap->grant( fs_read  => ['/usr/share/doc'] );
    $cap->grant( fs_write => ['/tmp/work'] );
    $cap->grant( exec     => [ 'git', { cmd => 'rm', args => [qr/^-f$/, qr{^/tmp/}] } ] );
    $cap->grant( net      => 1 );

=head1 GATES

=over

=item with( sub { ... } )

Installs the capability as the process-wide current one for the duration of the
block, so that L<Agentic::Strict> process gates consult it.

=item current

Returns (or sets) the current capability.

=back

=head1 OPERATIONS

read_file, open_file, list_dir, path_exists, write_file, append_file, mkpath,
remove_file, rename_file, run, run_capture, last_status.

=head1 SEE ALSO

L<Agentic::Strict>, L<Agentic::Contract>, L<Agentic::Architecture>

=cut
