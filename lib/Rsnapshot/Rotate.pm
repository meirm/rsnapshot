package Rsnapshot::Rotate;
use Agentic::Strict;
use Cwd qw(cwd);
use File::Path qw(mkpath);
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();
use Rsnapshot::Backup::Rsync ();
use Rsnapshot::Backup::Copy ();
use Rsnapshot::Rotate::Lowest ();
use Rsnapshot::Rotate::Higher ();
use Rsnapshot::Rotate::Dirs ();

our $VERSION = '0.01';

# Rotation and interval handling: what runs for one backup interval, lookups
# over the interval data, and the snapshot directory moves underneath it.

sub handle_interval {
	my $state = shift(@_);
	my $cmd   = shift(@_);
	$state->set_command($cmd);

	if (!defined($state->command)) { Rsnapshot::Exit::bail( $state, 'cmd not defined in handle_interval()'); }

	my $id_ref = get_interval_data( $state, $state->command);

	my $result = 0;

	# here we used to check for interval.delete directories.  This was
	# removed when we switched to using _delete.$$ directories.  This
	# was done so that you can run another (eg) rsnapshot alpha, while
	# the .delete directory from the previous alpha backup was still
	# going.  Potentially you may have several parallel deletes going on
	# with the new scheme, but I'm pretty sure that you'll catch up
	# eventually and not hopelessly wedge the machine -- DRC

	_interval_sync_staging_toggle( $state, $state->command);

	#
	# now that the preliminaries are out of the way, the main backups happen here
	#

	_interval_run( $state,  $state->command, $id_ref );

	_interval_finish_lazy_delete( $state, );


}

sub _interval_sync_staging_toggle {
	my $state = shift(@_);
	my ($cmd) = @_;
	my $config = $state->config;

	# link_dest with sync_first: nothing to prepare
	if ( $state->link_dest && $config->{'sync_first'} ) {
		return;
	}

	# sync_first is off: a left-over .sync directory is removed
	if ( !$config->{'sync_first'} ) {
		_interval_remove_sync_dir( $state, );
		return;
	}

	# sync_first on, link_dest off: seed .sync from the lowest interval.0
	_interval_seed_sync_dir( $state, );

	return;
}

sub _interval_remove_sync_dir {
	my $state = shift(@_);
	my $config = $state->config;

	my $sync_dir = "$config->{'snapshot_root'}/.sync";
	return unless -d $sync_dir;

	Rsnapshot::Backup::Copy::display_rm_rf( $state, "$sync_dir/");
	if ( 0 == $state->test_mode ) {
		my $result = Rsnapshot::Backup::Copy::rm_rf( $state, "$sync_dir/");
		Rsnapshot::Exit::bail( $state, "Error! Rsnapshot::Backup::Copy::rm_rf( $state, \"$sync_dir/\")") if 0 == $result;
	}

	return;
}

sub _interval_seed_sync_dir {
	my $state = shift(@_);
	my $config = $state->config;

	my $sync_dir   = "$config->{'snapshot_root'}/.sync";
	my $interval_0 = "$config->{'snapshot_root'}/" . $state->intervals->[0]->{'interval'} . ".0";

	return if -d $sync_dir;
	return unless -d $interval_0;

	Rsnapshot::Backup::Copy::display_cp_al( $state,  $interval_0, $sync_dir );
	if ( 0 == $state->test_mode ) {
		my $result = Rsnapshot::Backup::Copy::cp_al( $state,  $interval_0, $sync_dir );
		Rsnapshot::Exit::bail( $state, "Error! cp_al(\"$interval_0\", \"$sync_dir\")") if !$result;
	}

	return;
}

sub _interval_run {
	my $state = shift(@_);
	my ( $cmd, $id_ref ) = @_;
	$state->set_command($cmd);
	my $config = $state->config;

		# backup the lowest interval (or sync content to staging area)
		# we're not sure yet going in whether we'll be doing an actual backup, or just rotating snapshots for the lowest interval
		if ((defined($$id_ref{'interval_num'}) && (0 == $$id_ref{'interval_num'})) or ($state->command eq 'sync')) {

			# if we're doing a sync, run the pre/post exec scripts, and do the backup
			if ($state->command eq 'sync') {
				Rsnapshot::Script::exec_cmd_preexec( $state, );
				Rsnapshot::Rotate::Lowest::backup_lowest_interval( $state, $id_ref);
				Rsnapshot::Script::exec_cmd_postexec( $state, );

			}

			# if we're working on the lowest interval, either run the backup and rotate the snapshots, or just rotate them
			# (depending on whether sync_first is enabled
			else {
				if ($config->{'sync_first'}) {
					Rsnapshot::Rotate::Lowest::rotate_lowest_snapshots( $state, $$id_ref{'interval'});
				}
				else {
					Rsnapshot::Script::exec_cmd_preexec( $state, );
					Rsnapshot::Rotate::Lowest::rotate_lowest_snapshots( $state, $$id_ref{'interval'});
					Rsnapshot::Rotate::Lowest::backup_lowest_interval( $state, $id_ref);
					Rsnapshot::Script::exec_cmd_postexec( $state, );
				}
			}

		}

		# just rotate the higher intervals
		else {

			# this is not the most frequent unit, just rotate
			Rsnapshot::Rotate::Higher::rotate_higher_interval( $state, $id_ref);
		}

	return;
}

sub _interval_finish_lazy_delete {
	my $state = shift(@_);
	my $config = $state->config;

	return unless $state->use_lazy_deletes;

	# remove the lockfile early: deleting the old tree can take a while and
	# should not block other rsnapshot jobs
	Rsnapshot::Lock::remove_lockfile( $state, );

	my $delete_dir = "$config->{'snapshot_root'}/_delete.$$";

	if ( !-d $delete_dir ) {
		# no _delete directory: normal for the first runs and for 'sync'
		Rsnapshot::Log::print_msg( $state, "No directory to delete: $delete_dir", 5);
		return;
	}

	Rsnapshot::Backup::Copy::display_rm_rf( $state, $delete_dir);
	if ( 0 == $state->test_mode ) {
		my $result = Rsnapshot::Backup::Copy::rm_rf( $state, $delete_dir);
		Rsnapshot::Exit::bail( $state, "Error! Rsnapshot::Backup::Copy::rm_rf( $state, \"$delete_dir\")\n") if 0 == $result;
	}

	return;
}


sub get_interval_data {
	my $state = shift(@_);
	my $cur_interval = shift(@_);

	# make sure we were passed an interval
	if (!defined($cur_interval)) { Rsnapshot::Exit::bail( $state, "cur_interval not specified in get_interval_data()\n"); }

	# the hash to return
	my %hash;

	# which of the intervals are we operating on?
	# if we defined alpha, beta, gamma ... alpha = 0, beta = 1, gamma = 2
	my $interval_num;

	# the highest possible number for the current interval context
	# if we are working on alpha, and alpha is set to 6, this would be
	# equal to 5 (since we start at 0)
	my $interval_max;

	# this is the name of the previous interval, in relation to the one we're
	# working on. e.g., if we're operating on gamma, this should be "beta"
	my $prev_interval;

	# same as $interval_max, except for the previous interval.
	# this is used to determine which of the previous snapshots to pull from
	# e.g., cp -al alpha.$prev_interval_max/ beta.0/
	my $prev_interval_max;

	# FIGURE OUT WHICH INTERVAL WE'RE RUNNING, AND HOW IT RELATES TO THE OTHERS
	# THEN RUN THE ACTION FOR THE CHOSEN INTERVAL
	# remember, in each hashref in this loop:
	#   "interval" is something like "beta", "gamma", etc.
	#   "number" is the number of these intervals to keep on the filesystem

	my $i = 0;
	foreach my $i_ref (@{ $state->intervals }) {

		# this is the interval we're set to run
		if ($$i_ref{'interval'} eq $cur_interval) {
			$interval_num = $i;

			# how many of these intervals should we keep?
			# we start counting from 0, so subtract one
			# e.g., 6 intervals == interval.0 .. interval.5
			$interval_max = $$i_ref{'number'} - 1;

			# we found our interval, exit the foreach loop
			last;
		}

		# since the "last" command above breaks from this entire block,
		# and since we loop through the intervals in order, if we got this
		# far in the first place it means that we're looking at an interval
		# which isn't selected to run, and that there will be more intervals in the loop.
		# therefore, this WILL be the previous interval's information, the next time through.
		#
		$prev_interval = $$i_ref{'interval'};

		# which of the previous interval's numbered directories should we pull from
		# for the interval we're currently set to run?
		# e.g., beta.0/ might get pulled from alpha.6/
		#
		$prev_interval_max = $$i_ref{'number'} - 1;

		$i++;
	}

	# make sure we got something that makes sense
	if ($cur_interval ne 'sync') {
		if (!defined($interval_num)) { Rsnapshot::Exit::bail( $state,  "Interval \"$cur_interval\" unknown, check " . $state->config_file ); }
	}

	# populate our hash
	$hash{'interval'}          = $cur_interval;
	$hash{'interval_num'}      = $interval_num;
	$hash{'interval_max'}      = $interval_max;
	$hash{'prev_interval'}     = $prev_interval;
	$hash{'prev_interval_max'} = $prev_interval_max;

	# and return the values
	return (\%hash);
}


sub _rotate_move {
	my $state = shift(@_);
	my ( $from, $to, $err_from, $err_to ) = @_;

	Rsnapshot::Display::print_cmd( $state,  "mv", "$from/ $to/" );
	return if $state->test_mode;

	my $result = Rsnapshot::Backup::Copy::safe_rename( $state,  $from, $to );
	return if 0 != $result;

	my $errstr = '';
	$errstr .= "Error! Rsnapshot::Backup::Copy::safe_rename( $state, \"$err_from\", \"";
	$errstr .= "$err_to\")";
	bail($errstr);
}

sub _rotate_remove {
	my $state = shift(@_);
	my ( $dir, $err ) = @_;

	Rsnapshot::Backup::Copy::display_rm_rf( $state, $dir);
	return if $state->test_mode;

	my $result = Rsnapshot::Backup::Copy::rm_rf( $state, $dir);
	Rsnapshot::Exit::bail( $state, $err) if 0 == $result;

	return;
}

sub _rotate_cp_al {
	my $state = shift(@_);
	my ( $from, $to, $err ) = @_;

	Rsnapshot::Backup::Copy::display_cp_al( $state,  $from, $to );
	return if $state->test_mode;

	my $result = Rsnapshot::Backup::Copy::cp_al( $state,  $from, $to );
	Rsnapshot::Exit::bail( $state, $err) if !$result;

	return;
}

sub show_latest_snapshot {
	my $state = shift(@_);
	my $config = $state->config;

	# this should only be called after Rsnapshot::Config::Parser::parse_config_file( $state, ), but just in case...
	if (!@{ $state->intervals })   { Rsnapshot::Exit::bail( $state, "Error! intervals not defined in show_latest_snapshot()"); }
	if ( !%{$config} ) { Rsnapshot::Exit::bail( $state, "Error! config_vars not defined in show_latest_snapshot()"); }

	# regardless of .sync, this is the latest "real" snapshot
	print $config->{'snapshot_root'} . '/' . $state->intervals->[0]->{'interval'} . '.0/' . "\n";

	exit(0);
}

1;
