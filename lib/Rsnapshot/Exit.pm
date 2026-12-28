package Rsnapshot::Exit;
use Agentic::Strict;
use Agentic::Contract;
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Types::Standard qw(InstanceOf Maybe Str Int);

our $VERSION = '0.01';

# How a run ends: the fatal error path (bail), the configtest exits and the
# translation of the exit status.
#
# bail() has to undo what a run may have set up (an LVM snapshot, the lockfile).
# Those pieces still live in rsnapshot-program.pl, so the program installs a
# cleanup callback here at startup.

our $CLEANUP;

sub set_cleanup {
    my ( $class, $code ) = @_;
    $CLEANUP = $code;
    return;
}

fun bail => (
    args    => [ InstanceOf ['Rsnapshot::State'], Maybe [Str] ],
    returns => Int,
    code    => sub ($state, $str) {
        if ($str) {
            Rsnapshot::Log::print_err( $state, $str, 1 );

            # write to syslog if we are running for real
            if ( ( 0 == $state->do_configtest ) && ( 0 == $state->test_mode ) ) {
                Rsnapshot::Log::syslog_err( $state, $str );
            }
        }

        $CLEANUP->($state) if $CLEANUP;

        exit(1);
    },
);

fun exit_with_status => (
    args    => [ InstanceOf ['Rsnapshot::State'] ],
    returns => Int,
    code    => sub ($state) {
        my $exit_code  = $state->exit_code;
        my $run_string = $state->run_string;

        if ( 0 == $exit_code ) {
            Rsnapshot::Log::syslog_msg( $state, "$run_string: completed successfully" );
            Rsnapshot::Log::log_msg( $state, "$run_string: completed successfully", 2 );
            exit($exit_code);
        }

        if ( 1 == $exit_code ) {
            Rsnapshot::Log::syslog_err( $state, "$run_string: completed, but with some errors" );
            Rsnapshot::Log::log_err( $state, "$run_string: completed, but with some errors", 2 );
            exit($exit_code);
        }

        if ( 2 == $exit_code ) {
            Rsnapshot::Log::syslog_warn( $state, "$run_string: completed, but with some warnings" );
            Rsnapshot::Log::log_warn( $state, "$run_string: completed, but with some warnings", 2 );
            exit($exit_code);
        }

        # this should never happen
        Rsnapshot::Log::syslog_err( $state, "$run_string: completed, but with no definite status" );
        Rsnapshot::Log::log_err( $state, "$run_string: completed, but with no definite status", 2 );
        exit(1);
    },
);

fun exit_configtest => (
    args    => [ InstanceOf ['Rsnapshot::State'] ],
    returns => Int,
    code    => sub ($state) {
        return unless 1 == $state->do_configtest;

        if ( 1 == $state->config_perfect ) {
            print "Syntax OK\n";
            exit(0);
        }

        # any error would have killed the program before now
        print "Syntax Error\n";
        exit(1);
    },
);

fun exit_no_config_file => (
    args    => [ InstanceOf ['Rsnapshot::State'] ],
    returns => Int,
    code    => sub ($state) {
        my $config_file = $state->config_file;

        if ( -d $config_file ) {
            print STDERR "Can't read the config file: \"$config_file\" is a directory.\n";
            if ( 0 == $state->do_configtest ) {
                Rsnapshot::Log::syslog_err( $state,
                    "Can't read the config file: \"$config_file\" is a directory.\n" );
            }
        }
        else {
            print STDERR "Config file \"$config_file\" does not exist or is not readable.\n";
            if ( 0 == $state->do_configtest ) {
                Rsnapshot::Log::syslog_err( $state,
                    "Config file \"$config_file\" does not exist or is not readable." );
            }
        }

        # if the default config from the install is there, remind the user
        if ( (-e "$config_file.default") && (!-e "$config_file") ) {
            print STDERR "Did you copy $config_file.default to $config_file yet?\n";
        }

        exit(1);
    },
);

1;
