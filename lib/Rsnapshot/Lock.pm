package Rsnapshot::Lock;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Fcntl qw(O_WRONLY O_EXCL O_CREAT);

our $VERSION = '0.01';

# The lockfile: created once per run, removed when the run ends. A stale
# lockfile is only removed when stop_on_stale_lockfile allows it.

sub add_lockfile {
	my $state = shift(@_);
	my $config = $state->config;

	# if we don't have a lockfile defined, just return undef
	if (!defined($config->{'lockfile'})) {
		return (undef);
	}

	my $lockfile = $config->{'lockfile'};

	# valid?
	if (0 == Rsnapshot::Path::is_valid_local_abs_path($lockfile)) {
		Rsnapshot::Log::print_err( $state, "Lockfile $lockfile is not a valid file name", 1);
		Rsnapshot::Log::syslog_err( $state, "Lockfile $lockfile is not a valid file name");
		exit(1);
	}

	# does a lockfile already exist?
	if (1 == Rsnapshot::Path::is_real_local_abs_path($lockfile)) {
		if (!open(LOCKFILE, $lockfile)) {
			Rsnapshot::Log::print_err( $state, "Lockfile $lockfile exists and can't be read, can not continue!", 1);
			Rsnapshot::Log::syslog_err( $state, "Lockfile $lockfile exists and can't be read, can not continue");
			exit(1);
		}
		my $pid = <LOCKFILE> || "";
		chomp($pid);
		close(LOCKFILE);
		if ($pid =~ m/^[0-9]+$/ && kill(0, $pid)) {
			Rsnapshot::Log::print_err( $state, "Lockfile $lockfile exists and so does its process, can not continue");
			Rsnapshot::Log::syslog_err( $state, "Lockfile $lockfile exists and so does its process, can not continue");
			exit(1);
		}
		else {
			if (1 == $state->stop_on_stale_lockfile) {
				Rsnapshot::Log::print_err( $state, "Stale lockfile $lockfile detected. You need to remove it manually to continue", 1);
				Rsnapshot::Log::syslog_err( $state, "Stale lockfile $lockfile detected. Exiting.");
				exit(1);
			}
			else {
				Rsnapshot::Log::print_warn( $state, "Removing stale lockfile $lockfile", 1);
				Rsnapshot::Log::syslog_warn( $state, "Removing stale lockfile $lockfile");
				remove_lockfile();
			}
		}
	}

	# create the lockfile
	Rsnapshot::Display::print_cmd( $state, "echo $$ > $lockfile");

	if (0 == $state->test_mode) {

		# sysopen() can do exclusive opens, whereas perl open() can not
		my $result = sysopen(LOCKFILE, $lockfile, O_WRONLY | O_EXCL | O_CREAT, 0644);
		if (!defined($result) || 0 == $result) {
			Rsnapshot::Log::print_err( $state, "Could not write lockfile $lockfile: $!", 1);
			Rsnapshot::Log::syslog_err( $state, "Could not write lockfile $lockfile");
			exit(1);
		}

		# print PID to lockfile
		print LOCKFILE $$;

		$result = close(LOCKFILE);
		if (!defined($result) || 0 == $result) {
			Rsnapshot::Log::print_warn( $state, "Could not close lockfile $lockfile: $!", 2);
		}
	}

	return (1);
}

sub remove_lockfile {
	my $state = shift(@_);
	my $config = $state->config;

	# if we don't have a lockfile defined, return undef
	if (!defined($config->{'lockfile'})) {
		return (undef);
	}

	my $lockfile = $config->{'lockfile'};
	my $result   = undef;

	if (-e "$lockfile") {
		if (open(LOCKFILE, $lockfile)) {
			my $locked_pid = <LOCKFILE> || "";
			chomp($locked_pid);
			close(LOCKFILE);
			if ($locked_pid && $locked_pid != $$) {
				Rsnapshot::Log::print_warn( $state, 
					"About to remove lockfile $lockfile which belongs to a different process: $locked_pid (this is OK if it's a stale lock)"
				);
			}
		}
		else {
			Rsnapshot::Log::print_err( $state, "Could not read lockfile $lockfile: $!", 0);
			Rsnapshot::Log::syslog_err( $state, "Error! Could not read lockfile $lockfile: $!");
			exit(1);
		}
		Rsnapshot::Display::print_cmd( $state, "rm -f $lockfile");
		if (0 == $state->test_mode) {
			$result = unlink($lockfile);
			if (0 == $result) {
				Rsnapshot::Log::print_err( $state, "Could not remove lockfile $lockfile", 1);
				Rsnapshot::Log::syslog_err( $state, "Error! Could not remove lockfile $lockfile");
				exit(1);
			}
		}
	}
	else {
		Rsnapshot::Log::print_msg( $state, "No need to remove non-existent lock $lockfile", 5);
	}

	return (1);
}

1;
