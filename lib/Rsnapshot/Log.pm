package Rsnapshot::Log;
use Agentic::Strict;
use Agentic::Contract;
use Rsnapshot::State ();
use Rsnapshot::Command ();
use Rsnapshot::Display ();
use Types::Standard qw(InstanceOf Maybe Str Optional Int);

our $VERSION = '0.01';

# Everything rsnapshot says out loud: stdout, stderr, the logfile and syslog.
# Each function takes the run state first because verbosity, log level, test
# mode and the exit status live there.


sub print_msg {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	if (!defined($str)) { return (undef); }
	if (!defined($level)) { $level = 0; }

	chomp($str);

	# print to STDOUT
	if ((!defined($state->verbose)) or ($state->verbose >= $level)) {
		print $str, "\n";
	}

	# write to log
	log_msg( $state, $str, $level);
}

sub print_warn {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	if (!defined($str)) { return (undef); }
	if (!defined($level)) { $level = 0; }

	# we can no longer say the execution of the program has been error free
	raise_warning($state);

	chomp($str);

	# print to STDERR
	if ((!defined($state->verbose)) or ($level <= $state->verbose)) {
		print STDERR 'WARNING: ', $str, "\n";
	}

	# write to log
	log_warn( $state, $str, $level);
}

sub print_err {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	return (undef) unless defined $str;
	$level //= 0;

	# we can no longer say the execution of the program has been error free
	raise_error($state);

	chomp($str);
	_print_run_string_banner( $state, $level );
	print STDERR "ERROR: ", $str, "\n" if ( !defined( $state->verbose ) || $level <= $state->verbose );

	# write to log
	log_err( $state, $str, $level );
}

# the invocation banner is printed once, with the first error
sub _print_run_string_banner {
	my ( $state, $level ) = @_;

	return unless 0 == $state->have_printed_run_string;

	my $verbose = $state->verbose;
	if ( !defined($verbose) || $level <= $verbose ) {
		print STDERR "----------------------------------------------------------------------------\n";
		print STDERR "rsnapshot encountered an error! The program was invoked with these options:\n";
		print STDERR Rsnapshot::Display::wrap_cmd( $state->run_string ), "\n";
		print STDERR "----------------------------------------------------------------------------\n";
	}

	$state->set_have_printed_run_string(1);

	return;
}

sub log_msg {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	return (undef) unless defined $str && defined $level;

	chomp($str);

	# if this is just noise, don't log it
	my $loglevel = $state->loglevel;
	return (undef) if defined($loglevel) && ( $level > $loglevel );

	# nothing is written while testing or in a configtest
	return (undef) if 0 != $state->test_mode || 0 != $state->do_configtest;

	_append_to_logfile( $state, $str );

	return;
}

# appends one timestamped line to the configured logfile
sub _append_to_logfile {
	my ( $state, $str ) = @_;

	my $logfile = $state->config_value('logfile');
	return unless defined $logfile;

	my $result = open( LOG, '>>', $logfile );
	unless ( defined $result ) {
		print STDERR "Could not open logfile $logfile for writing\n";
		print STDERR "Do you have write permission for this file?\n";
		exit(1);
	}

	print LOG '[', Rsnapshot::Display::get_current_date(), '] ', $str, "\n";

	$result = close(LOG);
	print STDERR "Could not close logfile $logfile\n" unless defined $result;

	return;
}

sub log_warn {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	if (!defined($str))   { return (undef); }
	if (!defined($level)) { return (undef); }

	# this run is no longer perfect since we have an error
	raise_warning($state);

	chomp($str);

	$str = 'WARNING: ' . $str;
	log_msg( $state, $str, $level);
}

sub log_err {
	my $state = shift(@_);
	my $str   = shift(@_);
	my $level = shift(@_);

	if (!defined($str))   { return (undef); }
	if (!defined($level)) { return (undef); }

	# this run is no longer perfect since we have an error
	raise_error($state);

	chomp($str);

	$str = "$state->run_string: ERROR: " . $str;
	log_msg( $state, $str, $level);
}

sub syslog_msg {
	my $state    = shift(@_);
	my $msg      = shift(@_);
	my $facility = shift(@_);
	my $level    = shift(@_);

	return (undef) unless defined $msg;
	$facility //= 'user';
	$level    //= 'info';

	my $logger = $state->config_value('cmd_logger');
	return 1 unless defined $logger;

	_run_logger( $state, $logger, $facility, $level, $msg );

	return (1);
}

# calls the configured logger command for one syslog message
sub _run_logger {
	my ( $state, $logger, $facility, $level, $msg ) = @_;

	my $verbose = $state->verbose;
	if ( defined($verbose) && ( $verbose >= 4 ) ) {
		Rsnapshot::Display::print_cmd( $state, "$logger -p $facility.$level -t rsnapshot[$$] $msg" );
	}

	return if 0 != $state->test_mode;

	my $result = Rsnapshot::Command::run( $logger,
		[ '-p', "$facility.$level", '-t', "rsnapshot[$$]", $msg ], {} );

	return if 0 == $result;

	print_warn( $state, "Could not log to syslog:", 2 );
	print_warn( $state, "$logger -p $facility.$level -t rsnapshot[$$] $msg", 2 );

	return;
}

sub syslog_warn {
	my $state = shift(@_);
	my $msg = shift(@_);

	# this run is no longer perfect since we have an error
	raise_warning($state);

	return syslog_msg( $state, "WARNING: $msg", 'user', 'err');
}

sub syslog_err {
	my $state = shift(@_);
	my $msg = shift(@_);

	# this run is no longer perfect since we have an error
	raise_error($state);

	return syslog_msg( $state, "$state->run_string: ERROR: $msg", 'user', 'err');
}

sub raise_warning {
	my $state = shift(@_);

	$state->set_exit_code(2) if $state->exit_code != 1;

	return;
}

sub raise_error {
	my $state = shift(@_);

	$state->set_exit_code(1);

	return;
}

# wraps a command line so it fits in $colmax columns; continuation lines are
# indented by $indent spaces and end with a backslash


sub log_startup {
	my $state = shift(@_);
	log_msg( $state, "$state->run_string: started", 2);
}

1;
