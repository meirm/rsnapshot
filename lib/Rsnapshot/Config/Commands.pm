package Rsnapshot::Config::Commands;
use Agentic::Strict;
use Agentic::Contract;
use Types::Standard qw(Str HashRef Optional);
use Rsnapshot::Path ();

our $VERSION = '0.01';

# The cmd_* directives in rsnapshot.conf used to be thirteen copies of the
# same twelve lines inside parse_config_file. They are three shapes:
#
#   executable     a path to a program that must exist, be executable and be
#                  absolute; trailing whitespace is trimmed
#                  (cmd_rsync, cmd_ssh, cmd_cp, cmd_rm, cmd_logger, cmd_du,
#                   cmd_rsnapshot_diff)
#
#   script         a script path, validated as a script
#                  (linux_lvm_cmd_lvcreate, linux_lvm_cmd_lvremove,
#                   linux_lvm_cmd_mount, linux_lvm_cmd_umount)
#
#   script_args    a script path that may carry arguments, validated as a
#                  script and reported with an absolute-path hint
#                  (cmd_preexec, cmd_postexec)
#
# parse() takes the directive name, the raw value and the config line, and
# returns either { ok => 1, value => ... } or { ok => 0, error => ... } with the
# exact message the old inline code produced.

my %KIND = (
    cmd_rsync               => 'executable',
    cmd_ssh                 => 'executable',
    cmd_cp                  => 'executable',
    cmd_rm                  => 'executable',
    cmd_logger              => 'executable',
    cmd_du                  => 'executable',
    cmd_rsnapshot_diff      => 'executable',
    linux_lvm_cmd_lvcreate  => 'script',
    linux_lvm_cmd_lvremove  => 'script',
    linux_lvm_cmd_mount     => 'script',
    linux_lvm_cmd_umount    => 'script',
    cmd_preexec             => 'script_args',
    cmd_postexec            => 'script_args',
);

fun directive_kind => (
    args    => [Str],
    returns => Optional [Str],
    code    => sub ($var) {
        return $KIND{$var};
    },
);

fun known_directives => (
    args    => [],
    returns => HashRef,
    code    => sub {
        return { %KIND };
    },
);

fun parse => (
    args    => [ Str, Str, Str ],
    returns => HashRef,
    code    => sub ( $var, $value, $line ) {
        my $kind = $KIND{$var};
        return { ok => 0, error => "$line - unknown command directive '$var'" }
            unless defined $kind;

        return _parse_executable( $value, $line ) if $kind eq 'executable';
        return _parse_script( $var, $value, $line ) if $kind eq 'script';
        return _parse_script_with_args( $value, $line );    # script_args
    },
);

sub _parse_executable {
    my ( $value, $line ) = @_;

    $value = $value;
    $value =~ s/\s+$//;

    my $is_program = ( -f $value )
        && ( -x $value )
        && ( 1 == Rsnapshot::Path::is_real_local_abs_path($value) );

    return { ok => 1, value => $value } if $is_program;
    return { ok => 0, error => "$line - $value is not executable" };
}

sub _parse_script {
    my ( $var, $value, $line ) = @_;

    return { ok => 1, value => $value } if Rsnapshot::Path::is_valid_script($value);
    return { ok => 0, error => "$line - $value is not a valid executable" };
}

sub _parse_script_with_args {
    my ( $value, $line ) = @_;

    my $script;
    unless ( Rsnapshot::Path::is_valid_script( $value, \$script ) ) {
        my $hint = $script !~ m{^/} ? ' Please use an absolute path.' : '';
        return {
            ok    => 0,
            error => qq{$line - "$script" is not executable or can't be found.$hint},
        };
    }

    return { ok => 1, value => $value };
}

1;

__END__

=head1 NAME

Rsnapshot::Config::Commands - the cmd_* command directives of rsnapshot.conf

=head1 SYNOPSIS

    my $parsed = Rsnapshot::Config::Commands::parse( $var, $value, $line );
    if ( $parsed->{ok} ) { $config_vars{$var} = $parsed->{value} }
    else { Rsnapshot::Config::Error::config_err( $state,  $file_line_num, $parsed->{error} ) }

=head1 WHY

Adding a command directive used to mean copying a twelve-line block inside the
thousand-line parse_config_file. Each copy had to get the validation, the trim
and the error text right on its own. Adding one now is a row in C<%KIND>.

=head1 SEE ALSO

L<Rsnapshot::Path> for the path predicates used here.

=cut
