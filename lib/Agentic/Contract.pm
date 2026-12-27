package Agentic::Contract;
use strict;
use warnings;

use Carp qw(croak);
use Scalar::Util qw(blessed reftype);
use Sub::Util ();

our $VERSION = '0.01';

# Runtime enforcement switch. Set AGENTIC_PERL_CONTRACT=0 to disable checks for
# a hot production path (contracts then pass calls through unchanged).
our $ENABLED  = 1;
our $CALLSITE;    # [$file, $line] of the current contract call
$ENABLED = 0 if defined $ENV{AGENTIC_PERL_CONTRACT} && $ENV{AGENTIC_PERL_CONTRACT} eq '0';

require Exporter;
our @ISA    = ('Exporter');
our @EXPORT = qw(contract fun method validate assert_type);

my %NAMED_TYPE = map { $_ => 1 } qw(
    Any Str Int Num Bool ArrayRef HashRef CodeRef Object Undef Defined
);

# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

sub contract {
    my ( $name, %spec ) = @_;

    croak 'Agentic::Contract: contract() needs a name' unless defined $name && length $name;

    my $code = $spec{code};
    croak "Agentic::Contract: contract '$name' requires code => sub { ... }"
        unless ref $code eq 'CODE';

    my ( $arg_types, $named, $min_args );
    if ( $spec{args} ) {
        croak "Agentic::Contract: contract '$name' args must be an arrayref"
            unless ref $spec{args} eq 'ARRAY';
        $arg_types = [ map { _resolve_type( $_, $name ) } @{ $spec{args} } ];

        # Trailing Optional[T] arguments may be omitted at the call site.
        my $required = 0;
        for my $type (@$arg_types) {
            last if _is_optional($type);
            $required++;
        }
        $min_args = $required;
    }
    elsif ( $spec{named} ) {
        croak "Agentic::Contract: contract '$name' named must be a hashref"
            unless ref $spec{named} eq 'HASH';
        $named = { map { $_ => _resolve_type( $spec{named}{$_}, $name ) } keys %{ $spec{named} } };
    }

    my $return_type   = $spec{returns} ? _resolve_type( $spec{returns}, $name ) : undef;
    my $postcondition = $spec{postcondition};
    croak "Agentic::Contract: contract '$name' postcondition must be a coderef"
        if defined $postcondition && ref $postcondition ne 'CODE';

    my $wrapped = sub {
        my @args = @_;
        our $CALLSITE;
        local $CALLSITE = [ ( caller(0) )[ 1, 2 ] ];

        if ($ENABLED) {
            if ($named) {
                die Agentic::Contract::Error->new(
                    function => $name,
                    phase    => 'arity',
                    detail   => 'takes a single hashref of named arguments, got '
                        . scalar(@args) . ' arguments',
                    value => \@args,
                ) unless @args == 1 && ref $args[0] eq 'HASH';

                _check_named( $name, $named, $args[0] );
            }
            elsif ($arg_types) {
                my $n = scalar @$arg_types;
                unless ( @args >= $min_args && @args <= $n ) {
                    die Agentic::Contract::Error->new(
                        function => $name,
                        phase    => 'arity',
                        detail   => 'expected '
                            . ( $min_args == $n ? $n : "$min_args..$n" )
                            . ( $n == 1 ? ' argument' : ' arguments' )
                            . ', got ' . scalar(@args),
                        value => \@args,
                    );
                }

                push @args, (undef) x ( $n - @args );    # omitted Optional[T] tail

                for my $i ( 0 .. $#$arg_types ) {
                    _check_type( $name, $i + 1, $arg_types->[$i], $args[$i] );
                }
            }
        }

        my @result =
            $named
            ? wantarray ? $code->( $args[0] ) : scalar $code->( $args[0] )
            : wantarray ? $code->(@args)       : scalar $code->(@args);

        if ( $ENABLED && $return_type && !wantarray ) {
            _check_type( "$name return", 0, $return_type, $result[0] );
        }

        if ( $ENABLED && $postcondition ) {
            my $verdict = $postcondition->( $result[0], @args );
            if ( !$verdict ) {
                die Agentic::Contract::Error->new(
                    function => $name,
                    phase    => 'postcondition',
                    detail   => 'postcondition failed',
                    value    => $result[0],
                );
            }
            if ( !ref $verdict && defined $verdict && $verdict ne '1' ) {
                die Agentic::Contract::Error->new(
                    function => $name,
                    phase    => 'postcondition',
                    detail   => "postcondition failed: $verdict",
                    value    => $result[0],
                );
            }
        }

        return wantarray ? @result : $result[0];
    };

    Sub::Util::set_subname( $name, $wrapped );

    return $wrapped;
}

sub fun {
    my ( $name, %spec ) = @_;
    my $caller = caller;
    my $sub    = contract( $name, %spec );

    no strict 'refs';
    *{"$caller\::$name"} = $sub;

    return $sub;
}

sub method {
    my ( $name, %spec ) = @_;
    return fun( $name, %spec );
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

sub _resolve_type {
    my ( $type, $contract_name ) = @_;

    return $type if blessed($type) && $type->can('check');

    if ( !ref $type && defined $type && $NAMED_TYPE{$type} ) {
        require Types::Standard;
        no strict 'refs';
        my $factory = \&{"Types::Standard\::$type"};
        return $factory->();
    }

    croak sprintf "Agentic::Contract: contract '%s' has an invalid type constraint (%s); "
        . 'pass a Type::Tiny object (Str, Int, HashRef from Types::Standard) or one of: %s',
        $contract_name,
        ( defined $type ? ( ref $type ? ref $type : $type ) : 'undef' ),
        join( ', ', sort keys %NAMED_TYPE );
}

sub _is_optional {
    my $type = shift;
    return $type->check(undef) || $type->display_name =~ /\AOptional\[/;
}

sub _describe_value {
    my $value = shift;

    return 'undef' unless defined $value;

    if ( my $ref = ref $value ) {
        if ( blessed $value ) { return "object($ref)" }
        return $ref;
    }

    my $text = $value;
    $text =~ s/\s+/ /g;
    $text = length $text > 60 ? substr( $text, 0, 57 ) . '...' : $text;
    return "value '$text'";
}

sub _check_type {
    my ( $name, $position, $type, $value ) = @_;

    return 1 if $type->check($value);

    # Optional[T] explicitly allows an undef value in this Type::Tiny generation.
    return 1 if !defined $value && $type->display_name =~ /\AOptional\[/;

    my $what = $position ? "argument $position" : 'return value';
    die Agentic::Contract::Error->new(
        function => $name,
        phase    => $position ? 'argument' : 'return',
        position => $position,
        expected => $type->display_name,
        detail   => "$what must be " . $type->display_name . ', got ' . _describe_value($value),
        value    => $value,
    );
}

sub _check_named {
    my ( $name, $types, $hash ) = @_;

    for my $key ( sort keys %$types ) {
        my $type = $types->{$key};
        # A named argument is optional when its type is Optional[T] (key may be
        # absent) or when it accepts undef (Maybe[T]).
        my $optional = $type->check(undef) || $type->display_name =~ /\AOptional\[/;
        next if $optional && ( !exists $hash->{$key} || !defined $hash->{$key} );
        if ( !exists $hash->{$key} ) {
            die Agentic::Contract::Error->new(
                function => $name,
                phase    => 'argument',
                expected => $type->display_name,
                detail   => "missing named argument '$key' (" . $type->display_name . ')',
            );
        }
        next unless $ENABLED;
        if ( !$type->check( $hash->{$key} ) ) {
            die Agentic::Contract::Error->new(
                function => $name,
                phase    => 'argument',
                position => $key,
                expected => $type->display_name,
                detail   => "named argument '$key' must be " . $type->display_name . ', got '
                    . _describe_value( $hash->{$key} ),
                value => $hash->{$key},
            );
        }
    }

    for my $key ( sort keys %$hash ) {
        next if exists $types->{$key};
        die Agentic::Contract::Error->new(
            function => $name,
            phase    => 'argument',
            position => $key,
            detail   => "unknown named argument '$key' (allowed: " . join( ', ', sort keys %$types ) . ')',
            value    => $hash->{$key},
        );
    }

    return 1;
}

sub validate {
    my ( $type, $value ) = @_;
    $type = _resolve_type( $type, '<validate>' );
    return undef if $type->check($value);
    return 'must be ' . $type->display_name . ', got ' . _describe_value($value);
}

sub assert_type {
    my ( $type, $value ) = @_;
    my $type_obj = blessed($type) && $type->can('check') ? $type : _resolve_type( $type, '<assert_type>' );
    if ( !$type_obj->check($value) ) {
        die Agentic::Contract::Error->new(
            function => '<assert_type>',
            phase    => 'argument',
            expected => $type_obj->display_name,
            detail   => 'value must be ' . $type_obj->display_name . ', got ' . _describe_value($value),
            value    => $value,
        );
    }
    return $value;
}

# ---------------------------------------------------------------------------
# Exception
# ---------------------------------------------------------------------------

package Agentic::Contract::Error;

use strict;
use warnings;
use overload '""' => sub { $_[0]->message }, fallback => 1;

sub new {
    my ( $class, %args ) = @_;
    my $self = bless \%args, $class;
    $self->{detail} //= 'contract violation';
    return $self;
}

sub function  { $_[0]{function} }
sub phase     { $_[0]{phase} }
sub position  { $_[0]{position} }
sub expected  { $_[0]{expected} }
sub value     { $_[0]{value} }
sub detail    { $_[0]{detail} }

sub message {
    my $self = shift;

    my $where = '';
    if ( my $site = $Agentic::Contract::CALLSITE ) {
        $where = " at $site->[0] line $site->[1]";
    }
    else {
        my $i = 1;
        while ( my @c = caller($i++) ) {
            next if defined $c[1] && $c[1] eq __FILE__;
            $where = " at $c[1] line $c[2]";
            last;
        }
    }

    return sprintf 'Agentic::Contract: %s: %s%s', $self->{function}, $self->{detail}, $where;
}

1;

__END__

=head1 NAME

Agentic::Contract - runtime interface contracts for Perl subroutines

=head1 SYNOPSIS

    use Agentic::Strict;
    use Agentic::Contract;
    use Types::Standard qw(Str Int Optional);

    fun slugify => (
        args    => [ Str ],
        returns => Str,
        code    => sub ($text) {
            ( my $out = lc $text ) =~ s/[^a-z0-9]+/-/g;
            return $out;
        },
    );

    slugify('Hello World');   # "hello-world"
    slugify(undef);           # dies with Agentic::Contract::Error

    fun connect => (
        named   => { host => Str, port => Int, timeout => Optional[Int] },
        returns => Bool,
        code    => sub ($args) { ... },
    );

    connect({ host => 'localhost', port => 8080 });   # ok
    connect({ host => 'localhost' });                 # dies: missing port

=head1 DESCRIPTION

Interfaces are checked at runtime, at the boundary where the call happens, with
a message that names the subroutine, the argument position or name, the expected
type and the value that was actually received. The error object exposes
C<function>, C<phase>, C<position>, C<expected> and C<value> accessors so callers
and agents can inspect it programmatically.

Type constraints are any L<Type::Tiny> object; a small set of L<Types::Standard>
names (C<Str>, C<Int>, C<Num>, C<Bool>, C<ArrayRef>, C<HashRef>, C<CodeRef>,
C<Object>, C<Undef>, C<Defined>, C<Any>) can be used as plain strings.

=head1 FUNCTIONS

=over

=item contract( $name, %spec )

Build and return a checked coderef. Keys: C<args> (arrayref of types, positional),
or C<named> (hashref of name => type, called with a single hashref); C<returns>;
C<postcondition> (coderef receiving the return value and the original arguments);
C<code>.

=item fun( $name, %spec )

Same as C<contract>, and installs the sub in the caller's package.

=item method( $name, %spec )

Alias for C<fun>; the invocant is argument 1, so declare it in C<args>.

=item validate( $type, $value )

Returns undef when the value satisfies the type, otherwise an error string.

=item assert_type( $type, $value )

Throws C<Agentic::Contract::Error> when the value fails the type.

=back

=head1 SEE ALSO

L<Agentic::Strict>, L<Agentic::Capability>, L<Agentic::Architecture>

=cut
