package Agentic::Strict;
use strict;
use warnings;

our $VERSION = '0.01';

# Runtime gate state. When true, process execution is only allowed through an
# active Agentic::Capability object.
our $GATE_PROCESS = 0;
our $STATIC_CHECK = 1;

# Rules that come with the built-in "strict" profile. This profile is always
# available, even when no policy file exists.
my %STRICT_PROFILE = (
    string_eval     => 1,
    symbolic_ref    => 1,
    backtick        => 1,
    shell_pipe_open => 1,
    two_arg_open    => 1,
    system_exec     => 1,
    goto            => 1,
    tie             => 1,
    dynamic_require => 1,
    format          => 1,
    no_strict       => 1,
    require_use     => [ 'strict', 'warnings' ],
    max_sub_lines   => 0,
    max_complexity  => 0,
    max_nesting     => 0,
    max_file_lines  => 0,
    forbid_modules  => [],
    layers          => [],
);

# ---------------------------------------------------------------------------
# import: acts as a pragma in the calling scope.
#
#   use Agentic::Strict;                 # strict + warnings + autodie + features
#   use Agentic::Strict qw(gate);        # also deny system/exec/backticks unless
#                                        # a capability is active
#   use Agentic::Strict qw(signatures);  # enable subroutine signatures
#   use Agentic::Strict -static => 0;    # skip the static pre-flight check
# ---------------------------------------------------------------------------

sub import {
    my $class  = shift;
    my @args   = @_;
    my $caller = caller;

    my @flags;
    my %opts;
    my $i = 0;
    while ( $i < @args ) {
        my $arg = $args[$i];
        if ( defined $arg && $arg =~ /^-/ ) {
            $opts{$arg} = $args[ $i + 1 ];
            $i += 2;
            next;
        }
        push @flags, $arg;
        $i++;
    }

    my $wants_gate    = grep { $_ eq 'gate' } @flags;
    my $static        = exists $opts{'-static'} ? $opts{'-static'} : 1;

    require strict;
    strict->import;
    require warnings;
    warnings->import;

    require autodie;
    autodie->import;

    my $perl = $];
    require feature;
    if ( $perl >= 5.020 ) {
        feature->import('signatures');
        warnings->unimport('experimental::signatures');
        warnings->unimport('experimental') if $perl < 5.036;
    }
    if ( $perl >= 5.010 ) {
        feature->import(qw(say state));
    }

    $GATE_PROCESS = 1 if $wants_gate;
    _install_process_gates() if $wants_gate;

    if ($static && $STATIC_CHECK && !$ENV{AGENTIC_PERL_NO_STATIC}) {
        $class->_static_preflight($caller);
    }

    return 1;
}

sub unimport {
    my ( $class, @args ) = @_;
    my $caller = caller;

    my %opts = @args;
    if ( grep { $_ eq 'gate' } @args ) {
        $GATE_PROCESS = 0;
    }

    return 1;
}

# ---------------------------------------------------------------------------
# Static pre-flight: refuse to compile a file that violates the strict profile.
# ---------------------------------------------------------------------------

sub _static_preflight {
    my ( $class, $caller ) = @_;

    my $file = ( caller(1) )[1];
    return 1 unless defined $file && -f $file;

    # Only check user code, never our own modules or policies' own tests.
    return 1 if $file =~ m{/lib/Agentic/(?:Strict|Architecture|Contract|Capability)\.pm$};
    return 1 if $file =~ m{/policies/};

    my @violations = Agentic::Strict::_static_check_file($file);
    return 1 unless @violations;

    # Violations encountered while the file itself is being compiled would hide
    # the real error. Report clearly and die.
    my $report = join "\n", map {
        sprintf "  %s:%d: [%s] %s", $file, $_->{line}, $_->{rule}, $_->{message}
    } @violations;

    die "Agentic::Strict denied compilation of $file:\n$report\n"
        . "  (set AGENTIC_PERL_NO_STATIC=1 or `use Agentic::Strict -static => 0;` to bypass)\n";
}

sub _static_check_file {
    my $file = shift;

    require Agentic::Architecture;
    my $arch = Agentic::Architecture->new( policy => { name => 'strict-profile-internal', rules => { %STRICT_PROFILE } } );
    $arch->{rules}{require_use} = [];
    return $arch->check_file($file);
}

sub static_check_file {
    my ( $class, $file ) = @_;
    return Agentic::Strict::_static_check_file($file);
}

# ---------------------------------------------------------------------------
# Runtime gates for process execution
# ---------------------------------------------------------------------------

sub _install_process_gates {
    no warnings qw(redefine once);

    *CORE::GLOBAL::system = sub {
        my @args = @_;
        return Agentic::Strict::_gate_process( 'system', \@args );
    };

    *CORE::GLOBAL::exec = sub {
        my @args = @_;
        return Agentic::Strict::_gate_process( 'exec', \@args );
    };

    *CORE::GLOBAL::readpipe = sub {
        my @args = @_;
        return Agentic::Strict::_gate_process( 'readpipe', \@args );
    };

    return 1;
}

sub _gate_process {
    my ( $kind, $args ) = @_;

    return 0 unless $GATE_PROCESS;

    # Multi-argument form is the only accepted shape: no shell interpolation.
    if ( @$args == 1 ) {
        die Agentic::Strict::Violation->new(
            kind   => 'shell_string',
            detail => "$kind() called with a single string argument (implicit shell); pass a list instead",
        );
    }

    require Agentic::Capability;
    my $cap = Agentic::Capability->current;
    if ( !$cap ) {
        die Agentic::Strict::Violation->new(
            kind   => 'no_capability',
            detail => "$kind() called with no active capability; use Agentic::Capability->run",
        );
    }

    $cap->assert_exec( $args->[0], [ @$args[ 1 .. $#$args ] ] );

    if ( $kind eq 'readpipe' ) {
        return $cap->run_capture( $args->[0], [ @$args[ 1 .. $#$args ] ] );
    }

    return CORE::system(@$args);
}

# ---------------------------------------------------------------------------
# Exception type for gate violations
# ---------------------------------------------------------------------------

package Agentic::Strict::Violation;

use strict;
use warnings;

use overload '""' => sub { $_[0]->message }, fallback => 1;

sub new {
    my ( $class, %args ) = @_;
    return bless \%args, $class;
}

sub kind   { $_[0]{kind} }
sub detail { $_[0]{detail} }

sub message {
    my $self = shift;
    return sprintf 'Agentic::Strict: %s: %s', $self->{kind}, $self->{detail};
}

package Agentic::Strict;

1;

__END__

=head1 NAME

Agentic::Strict - a stricter pragma for Perl code written by (and for) AI agents

=head1 SYNOPSIS

    use Agentic::Strict;

    # or, with process execution gated behind a capability:
    use Agentic::Strict qw(gate);

=head1 DESCRIPTION

C<use Agentic::Strict> is a drop-in replacement for the usual pragma pile:

    use strict;
    use warnings;
    use autodie;
    use feature qw(say state signatures);

It adds two things that matter for agent-generated code:

=over

=item * B<Static pre-flight>: when the file is compiled, the file is parsed with
L<PPI> and rejected if it contains constructs the strict profile forbids
(string eval, backticks, C<qx>, pipe opens, two-argument open, C<system>/C<exec>,
C<goto>, C<tie>, C<format>, dynamic C<require>, C<no strict>, missing
C<use strict>/C<use warnings>). The compile error is explicit and tells the
agent exactly which line to fix.

=item * B<Process gates> (C<qw(gate)>): overrides C<CORE::GLOBAL::system>, C<exec>
and C<readpipe> so that any process execution must pass through an active
L<Agentic::Capability>. A single-string argument (implicit shell) is rejected
outright.

=back

=head1 ESCAPE HATCHES

    use Agentic::Strict -static => 0;      # skip pre-flight for this file
    AGENTIC_PERL_NO_STATIC=1 perl ...     # skip pre-flight process-wide
    no Agentic::Strict qw(gate);           # turn gates off in this scope

=head1 SEE ALSO

L<Agentic::Architecture>, L<Agentic::Capability>, L<Agentic::Contract>

=cut
