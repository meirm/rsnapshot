package Rsnapshot::State;
use Agentic::Strict;
use Agentic::Contract;
use Types::Standard qw(HashRef Ref Maybe Int Str InstanceOf);

our $VERSION = '0.01';

# The run state that the library modules need: the parsed configuration plus
# the handful of flags that decide how much is printed, where output goes and
# what exit status the run will have.
#
# rsnapshot-program.pl keeps its file-scope variables as it always did; the
# state object holds *references* to them, so there is exactly one copy of each
# value and no code had to be rewritten to keep them in sync. As modules take
# more of the program over, the references move into the object.

fun new => (
    args    => [ Str, HashRef ],
    returns => InstanceOf ['Rsnapshot::State'],
    code    => sub ($class, $args) {
        return bless { %$args }, $class;
    },
);

# accessors for everything the moved modules read or write; each one is either a
# reference to a variable the program still declares, or a reference to one of
# its arrays, so both sides always see the same value

# the parsed configuration hash (read it, or assign into it)
sub config {
    my $self = shift;
    return $self->{config};
}

sub config_value {
    my ( $self, $key ) = @_;
    return $self->{config}{$key};
}

sub set_config_value {
    my ( $self, $key, $value ) = @_;
    $self->{config}{$key} = $value;
    return $value;
}

# scalar accessors: they dereference the reference the program still owns
sub _scalar {
    my ( $self, $name ) = @_;
    my $ref = $self->{$name};
    return defined $ref ? $$ref : undef;
}

sub _set_scalar {
    my ( $self, $name, $value ) = @_;
    my $ref = $self->{$name};
    $$ref = $value if defined $ref;
    return $value;
}

sub config_file             { $_[0]->_scalar('config_file') }
sub set_config_file         { $_[0]->_set_scalar( 'config_file', $_[1] ) }
sub command                 { $_[0]->_scalar('cmd') }
sub set_command             { $_[0]->_set_scalar( 'cmd', $_[1] ) }
sub rsync_include_args      { $_[0]->_scalar('rsync_include_args') }
sub set_rsync_include_args  { $_[0]->_set_scalar( 'rsync_include_args', $_[1] ) }
sub rsync_include_file_args { $_[0]->_scalar('rsync_include_file_args') }
sub set_rsync_include_file_args { $_[0]->_set_scalar( 'rsync_include_file_args', $_[1] ) }
sub rsync_numtries          { $_[0]->_scalar('rsync_numtries') }
sub set_rsync_numtries      { $_[0]->_set_scalar( 'rsync_numtries', $_[1] ) }
sub rsync_wait_between_tries { $_[0]->_scalar('rsync_wait_between_tries') }
sub set_rsync_wait_between_tries { $_[0]->_set_scalar( 'rsync_wait_between_tries', $_[1] ) }
sub stop_on_stale_lockfile  { $_[0]->_scalar('stop_on_stale_lockfile') }
sub set_stop_on_stale_lockfile { $_[0]->_set_scalar( 'stop_on_stale_lockfile', $_[1] ) }
sub use_lazy_deletes        { $_[0]->_scalar('use_lazy_deletes') }
sub set_use_lazy_deletes    { $_[0]->_set_scalar( 'use_lazy_deletes', $_[1] ) }
sub one_fs                  { $_[0]->_scalar('one_fs') }
sub set_one_fs              { $_[0]->_set_scalar( 'one_fs', $_[1] ) }
sub link_dest               { $_[0]->_scalar('link_dest') }
sub set_link_dest           { $_[0]->_set_scalar( 'link_dest', $_[1] ) }
sub default_ssh_args        { $_[0]->_scalar('default_ssh_args') }
sub default_rsync_long_args { $_[0]->_scalar('default_rsync_long_args') }
sub default_rsync_short_args { $_[0]->_scalar('default_rsync_short_args') }
sub default_du_args         { $_[0]->_scalar('default_du_args') }
sub default_priority        { 2 }
sub intervals               { $_[0]{intervals} }
sub set_intervals           { $_[0]{intervals} = $_[1]; return }
sub backup_points           { $_[0]{backup_points} }
sub reserved_words          { $_[0]{reserved_words} }
sub rollback_points        { $_[0]{rollback_points} }
sub traps                  { $_[0]{traps} }

sub verbose                 { $_[0]->_scalar('verbose') }
sub set_verbose             { $_[0]->_set_scalar( 'verbose', $_[1] ) }
sub loglevel                { $_[0]->_scalar('loglevel') }
sub set_loglevel            { $_[0]->_set_scalar( 'loglevel', $_[1] ) }
sub run_string              { $_[0]->_scalar('run_string') }
sub have_printed_run_string { $_[0]->_scalar('have_printed_run_string') }
sub set_have_printed_run_string { $_[0]->_set_scalar( 'have_printed_run_string', $_[1] ) }
sub exit_code               { $_[0]->_scalar('exit_code') }
sub set_exit_code           { $_[0]->_set_scalar( 'exit_code', $_[1] ) }
sub test_mode               { $_[0]->_scalar('test') }
sub config_perfect          { $_[0]->_scalar('config_perfect') }
sub do_configtest           { $_[0]->_scalar('do_configtest') }
sub set_config_perfect      { $_[0]->_set_scalar( 'config_perfect', $_[1] ) }

1;

__END__

=head1 NAME

Rsnapshot::State - the run state shared by rsnapshot's library modules

=head1 SYNOPSIS

    my $state = Rsnapshot::State->new( {
        config   => \%config_vars,
        verbose  => \$verbose,
        loglevel => \$loglevel,
    } );

    Rsnapshot::Log::print_msg( $state, "doing the thing", 3 );

=head1 DESCRIPTION

The flags a module needs (verbosity, log level, test mode, the exit status and
the parsed configuration) live here. The scalar accessors hold references to
the variables rsnapshot-program.pl still declares, so both sides always see the
same value while the program is being moved into modules piece by piece.

=cut
