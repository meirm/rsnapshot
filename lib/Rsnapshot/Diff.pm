package Rsnapshot::Diff;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();

our $VERSION = '0.01';

# The read-only commands: "rsnapshot diff" and "rsnapshot du".

sub show_rsnapshot_diff {
	my $state = shift(@_);
	my $config = $state->config;
	my $cmd_rsnapshot_diff = 'rsnapshot-diff';

	my $retval;

	# this will only hold two entries, no more no less
	# paths_in holds the incoming arguments
	# args will be assigned the arguments that rsnapshot-diff will use
	#
	my @paths_in = ();
	my @cmd_args = ();

	# first, make sure we have permission to see the snapshot root
	if (!-r "$config->{'snapshot_root'}") {
		print STDERR ("ERROR: Permission denied\n");
		exit(1);
	}

	# check for rsnapshot-diff program (falling back on $PATH)
	if (defined($config->{'cmd_rsnapshot_diff'})) {
		$cmd_rsnapshot_diff = $config->{'cmd_rsnapshot_diff'};
	}

	# see if we even got the right number of arguments (none is OK, but 1 isn't. 2 is also OK)
	if (defined($ARGV[1]) && !defined($ARGV[2])) {
		print STDERR "Usage: rsnapshot diff [backup level|dir] [backup level|dir]\n";
		exit(1);
	}

	if ( defined($ARGV[1]) || defined($ARGV[2]) ) {
		@cmd_args = _diff_resolve_args();
	}
	else {
		@cmd_args = _diff_default_args();
	}

	_diff_check_args( \@cmd_args );

	# remove trailing slashes from directories
	$cmd_args[0] = Rsnapshot::Path::remove_trailing_slash($cmd_args[0]);
	$cmd_args[1] = Rsnapshot::Path::remove_trailing_slash($cmd_args[1]);

	# increase verbosity (by possibly sticking a verbose flag in as the first argument)
	#
	# debug
	if ($state->verbose >= 5) {
		unshift(@cmd_args, '-V');

	}
	elsif ($state->verbose >= 4) {
		unshift(@cmd_args, '-v');

		# verbose
	}
	elsif ($state->verbose >= 3) {
		unshift(@cmd_args, '-vi');
	}

	# run rsnapshot-diff
	if (defined($state->verbose) && ($state->verbose >= 3)) {
		print Rsnapshot::Display::wrap_cmd(("$cmd_rsnapshot_diff " . join(' ', @cmd_args))), "\n\n";
	}
	if (0 == $state->test_mode) {
		$retval = Rsnapshot::Command::run( $cmd_rsnapshot_diff, [@cmd_args], {} );
		if (0 == $retval) {
			exit(0);
		}
		else {

			# exit showing error
			print STDERR "Error while calling $cmd_rsnapshot_diff\n";
			exit(1);
		}
	}
	else {

		# test was successful
		exit(0);
	}

	# shouldn't happen
	exit(1);
}

sub _diff_default_args {
	my $state = shift(@_);
	my $config = $state->config;
	my @cmd_args;
	my $root     = $config->{'snapshot_root'};
	my $interval = $state->intervals->[0]->{'interval'};

	if ( $config->{'sync_first'} && -d "$root/.sync/" ) {
		$cmd_args[0] = "$root/$interval.0" if -d "$root/$interval.0";
		$cmd_args[1] = "$root/.sync";
		return @cmd_args;
	}

	$cmd_args[0] = "$root/$interval.1" if -d "$root/$interval.1";
	$cmd_args[1] = "$root/$interval.0" if -d "$root/$interval.0";

	return @cmd_args;
}

sub _diff_resolve_args {
	my $state = shift(@_);
	my $config = $state->config;
	my @cmd_args;
	my @paths_in = ( $ARGV[1], $ARGV[2] );
	my $root     = $config->{'snapshot_root'};

	for my $i ( 0 .. 1 ) {
		my $path = $paths_in[$i];

		# no interval would start with ../
		if (   Rsnapshot::Path::is_directory_traversal("$path")
			|| -e "$path"
			|| Rsnapshot::Path::is_valid_local_abs_path("$path") )
		{
			$cmd_args[$i] = $path;
		}
		elsif ( -e "$root/$path" ) {
			$cmd_args[$i] = "$root/$path";
		}
	}

	return @cmd_args;
}

sub _diff_check_args {
	my $state = shift(@_);
	my ($args) = @_;

	my ( $first, $second ) = @$args;

	if ( !defined($first) || !defined($second) || !-d $first || !-d $second ) {
		print STDERR "ERROR: Arguments must be valid backup levels or directories\n";
		exit(1);
	}

	return;
}

sub show_disk_usage {
	my $state = shift(@_);
	my $config = $state->config;
	my $cmd_du    = 'du';
	my $du_args   = $state->default_du_args;
	my $dest_path = '';
	my $retval;

	# first, make sure we have permission to see the snapshot root
	if (!-r "$config->{'snapshot_root'}") {
		print STDERR ("ERROR: Permission denied\n");
		exit(1);
	}

	# check for 'du' program
	if (defined($config->{'cmd_du'})) {

		# it was specified in the config file, use that version
		$cmd_du = $config->{'cmd_du'};
	}

	# check for du args
	if (defined($config->{'du_args'})) {

		# it this was specified in the config file, use that version
		$du_args = $config->{'du_args'};
	}

	# are we looking in subdirectories or at files?
	if (defined($ARGV[1])) {
		$dest_path = $ARGV[1];

		# consolidate multiple slashes
		$dest_path =~ s/\/+/\//o;

		if (Rsnapshot::Path::is_directory_traversal($dest_path)) {
			print STDERR "ERROR: Directory traversal is not allowed\n";
			exit(1);
		}
		if (!Rsnapshot::Path::is_valid_local_non_abs_path($dest_path)) {
			print STDERR "ERROR: Full paths are not allowed\n";
			exit(1);
		}
	}

	my @du_dirs = _du_collect_dirs($dest_path);

	_du_run( $cmd_du, $du_args, \@du_dirs );

	# shouldn't happen
	exit(1);
}

sub _du_collect_dirs {
	my $state = shift(@_);
	my $config = $state->config;
	my ($dest_path) = @_;

	my $root = $config->{'snapshot_root'};
	return () unless -r "$root/";

	my @du_dirs;

	# a .sync directory holds the most recent files, so it comes first
	push( @du_dirs, "$root/.sync" ) if -d "$root/.sync" && -r "$root/.sync";

	# then the intervals, most recent first
	for my $interval_ref (@{ $state->intervals }) {
		push( @du_dirs, _du_interval_dirs( $interval_ref, $dest_path ) );
	}

	return @du_dirs;
}

sub _du_interval_dirs {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval_ref, $dest_path ) = @_;

	my $interval = $$interval_ref{'interval'};
	my $max      = $$interval_ref{'number'};
	my $root     = $config->{'snapshot_root'};

	my @dirs;
	for ( my $i = 0; $i < $max; $i++ ) {
		my $dir = "$root/$interval.$i/$dest_path";
		push( @dirs, $dir ) if -r $dir;
	}

	return @dirs;
}

sub _du_run {
	my $state = shift(@_);
	my ( $cmd_du, $du_args, $dirs_ref ) = @_;

	my @du_dirs = @$dirs_ref;
	my $retval;

		# if we can see any of the intervals, find out how much space they're taking up
		# most likely we can either see all of them or none at all
		if (scalar(@du_dirs) > 0) {
			my @cmd_stack = ($cmd_du, Rsnapshot::Command::split_long_args_with_quotes( $state, 'du_args', $du_args), @du_dirs);
			if (defined($state->verbose) && ($state->verbose >= 3)) {
				print Rsnapshot::Display::wrap_cmd(join(' ', @cmd_stack)), "\n\n";
			}

			if (0 == $state->test_mode) {
				$retval = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack );
				if (0 == $retval) {

					# exit showing success
					exit(0);
				}
				else {

					# exit showing error
					print STDERR "Error while calling $cmd_du.\n";
					print STDERR "Please make sure this version of du supports the \"$du_args\" flags.\n";
					print STDERR "GNU du is recommended.\n";
					exit(1);
				}
			}
			else {

				# test was successful
				exit(0);
			}
		}
		else {
			print STDERR ("No files or directories found\n");
			exit(1);
		}

	return;
}

1;
