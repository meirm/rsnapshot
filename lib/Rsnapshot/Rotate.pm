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

our $VERSION = '0.01';

# Rotation and interval handling: what runs for one backup interval, how
# snapshots are shifted up, and how failed backups are rolled back.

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
				backup_lowest_interval( $state, $id_ref);
				Rsnapshot::Script::exec_cmd_postexec( $state, );

			}

			# if we're working on the lowest interval, either run the backup and rotate the snapshots, or just rotate them
			# (depending on whether sync_first is enabled
			else {
				if ($config->{'sync_first'}) {
					rotate_lowest_snapshots( $state, $$id_ref{'interval'});
				}
				else {
					Rsnapshot::Script::exec_cmd_preexec( $state, );
					rotate_lowest_snapshots( $state, $$id_ref{'interval'});
					backup_lowest_interval( $state, $id_ref);
					Rsnapshot::Script::exec_cmd_postexec( $state, );
				}
			}

		}

		# just rotate the higher intervals
		else {

			# this is not the most frequent unit, just rotate
			rotate_higher_interval( $state, $id_ref);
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

sub rotate_lowest_snapshots {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);

	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in rotate_lowest_snapshots()'); }

	my $id_ref            = get_interval_data( $state, $interval);
	my $interval_num      = $$id_ref{'interval_num'};
	my $interval_max      = $$id_ref{'interval_max'};
	my $prev_interval     = $$id_ref{'prev_interval'};
	my $prev_interval_max = $$id_ref{'prev_interval_max'};

	my $result;

	# cancel if sync_first is enabled but .sync directory not existent
	if (($config->{'sync_first'}) && (!-d "$config->{'snapshot_root'}/.sync/")) {
		Rsnapshot::Log::print_err( $state, "sync_first is enabled but there is no .sync directory. Refusing to rotate this level ($interval). Run rsnapshot with the ´sync´ command first.", 1);
		Rsnapshot::Log::syslog_err( $state, "sync_first is enabled but there is no .sync directory. Refusing to rotate this level ($interval). Run rsnapshot with the ´sync´ command first.");
		Rsnapshot::Exit::bail( $state, );
	}
 
	_rotate_lowest_oldest( $state,  $interval, $interval_max );

	_rotate_lowest_middle( $state,  $interval, $interval_max );

	_rotate_lowest_zero_one( $state,  $interval, $interval_max );

	return;
}

sub _rotate_lowest_oldest {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	my $root   = $config->{'snapshot_root'};
	my $oldest = "$root/$interval.$interval_max";

	return unless -d $oldest && $interval_max > 0;

	# lazy deletes move the oldest directory aside instead of deleting it now
	if ( 1 == $state->use_lazy_deletes ) {
		_rotate_move( $state,  $oldest, "$root/_delete.$$", "$oldest/", "$root/_delete.$$/" );
		return;
	}

	_rotate_remove( $state,  "$oldest/", "Error! Rsnapshot::Backup::Copy::rm_rf( $state, \"$oldest/\")\n" );

	return;
}

sub _rotate_lowest_middle {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	return unless $interval_max > 0;

	my $root        = $config->{'snapshot_root'};
	my $dir_rotated = 0;

	for ( my $i = $interval_max - 1; $i > 0; $i-- ) {
		my $dir = "$root/$interval.$i";

		if ( !-d $dir ) {
			# a hole after a rotation: report it, do not fail
			Rsnapshot::Log::print_msg( $state, "Note: $dir missing, cannot rotate it", 4) if $dir_rotated;
			next;
		}

		_rotate_move( $state,  $dir, "$root/$interval." . ( $i + 1 ), "$dir/", "$root/$interval." . ( $i + 1 ) . '/' );
		$dir_rotated = 1;
	}

	return;
}

sub _rotate_lowest_zero_one {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	if ($config->{'sync_first'}) {
		_rotate_lowest_sync_first( $state, $interval);
	}
	elsif ((-d "$config->{'snapshot_root'}/$interval.0") && ($interval_max > 0)) {
		_rotate_lowest_no_sync( $state,  $interval, $interval_max );
	}

	return;
}

sub _rotate_lowest_sync_first {
	my $state = shift(@_);
	my $config = $state->config;
	my ($interval) = @_;

	my $root = $config->{'snapshot_root'};

	# .0 becomes .1 (assuming it exists)
	_rotate_move( $state,  "$root/$interval.0", "$root/$interval.1", "$root/$interval.0/", "$root/$interval.1/" )
		if -d "$root/$interval.0/";

	if ( 1 == $state->link_dest ) {
		# link_dest: the staging area becomes the new .0
		_rotate_move( $state,  "$root/.sync", "$root/$interval.0", "$root/.sync/", "$root/$interval.0/" )
			if -d "$root/.sync";
		return;
	}

	# otherwise hard link the staging area into .0
	_rotate_cp_al( $state, 
		"$root/.sync",
		"$root/$interval.0",
		"Error! Rsnapshot::Backup::Copy::cp_al( $state, \"$root/.sync\", \"$root/$interval.0\")"
	) if -d "$root/.sync/";

	return;
}

sub _rotate_lowest_no_sync {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	my $root = $config->{'snapshot_root'};

	return unless -d "$root/$interval.0" && $interval_max > 0;

	if ( 1 == $state->link_dest ) {
		_rotate_move( $state,  "$root/$interval.0", "$root/$interval.1", "$root/$interval.0/", "$root/$interval.1/" )
			if -d "$root/$interval.0/";
		return;
	}

	_rotate_cp_al( $state, 
		"$root/$interval.0",
		"$root/$interval.1",
		"Error! cp_al(\"$root/$interval.0/\", \"$root/$interval.1/\")"
	) if -d "$root/$interval.0/";

	return;
}

sub rotate_higher_interval {
	my $state = shift(@_);
	my $config = $state->config;
	my $id_ref = shift(@_);

	# this should never happen
	if (!defined($id_ref)) { Rsnapshot::Exit::bail( $state, 'rotate_higher_interval() expects an interval_data_ref'); }

	# this also should never happen
	if (!defined($$id_ref{'interval_num'}) or (0 == $$id_ref{'interval_num'})) {
		Rsnapshot::Exit::bail( $state, 'rotate_higher_interval() can only operate on the higher intervals');
	}

	# set up variables for convenience since we refer to them extensively
	my $interval          = $$id_ref{'interval'};
	my $interval_num      = $$id_ref{'interval_num'};
	my $interval_max      = $$id_ref{'interval_max'};
	my $prev_interval     = $$id_ref{'prev_interval'};
	my $prev_interval_max = $$id_ref{'prev_interval_max'};

	# here we check, if $prev_interval.$prev_interval_max exists and only do the rotation, if from that level can be pulled...
	# otherwise bail. Maybe there should be an option for such new behaviour, too?
	if (!-d "$config->{'snapshot_root'}/$prev_interval.$prev_interval_max") {
		Rsnapshot::Log::print_err( $state, "Did not find previous interval max ($config->{'snapshot_root'}/$prev_interval.$prev_interval_max), refusing to rotate this level ($interval)", 1);
		Rsnapshot::Log::syslog_err( $state, "Did not find previous interval max ($config->{'snapshot_root'}/$prev_interval.$prev_interval_max), refusing to rotate this level ($interval)");
		Rsnapshot::Exit::bail( $state, );
	}
 
	_rotate_higher_oldest( $state,  $interval, $interval_max );

	_rotate_higher_middle( $state,  $interval, $interval_max );

	_rotate_higher_pull_up( $state,  $interval, $interval_num, $prev_interval, $prev_interval_max );


}

sub _rotate_higher_oldest {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	my $root   = $config->{'snapshot_root'};
	my $oldest = "$root/$interval.$interval_max";

	if ( !-d $oldest ) {
		Rsnapshot::Log::print_msg( $state, "$oldest not present (yet), nothing to delete", 4);
		return;
	}

	if ( 1 == $state->use_lazy_deletes ) {
		_rotate_move( $state,  $oldest, "$root/_delete.$$", "$oldest/", "$root/_delete.$$/" );
		return;
	}

	_rotate_remove( $state,  "$oldest/", "Could not Rsnapshot::Backup::Copy::rm_rf( $state, \"$oldest/\");" );

	return;
}

sub _rotate_higher_middle {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_max ) = @_;

	my $root = $config->{'snapshot_root'};

	for ( my $i = $interval_max - 1; $i >= 0; $i-- ) {
		my $dir = "$root/$interval.$i";

		if ( !-d $dir ) {
			Rsnapshot::Log::print_msg( $state, "$dir not present (yet), nothing to rotate", 4);
			next;
		}

		_rotate_move( $state,  $dir, "$root/$interval." . ( $i + 1 ), "$dir/", "$root/$interval." . ( $i + 1 ) . '/' );
	}

	return;
}

sub _rotate_higher_pull_up {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $interval_num, $prev_interval, $prev_interval_max ) = @_;

	my $root    = $config->{'snapshot_root'};
	my $prevdir = "$root/$prev_interval.$prev_interval_max";

	if ( !-d $prevdir ) {
		Rsnapshot::Log::print_msg( $state, "$prevdir not present (yet), nothing to copy", 2);
		return;
	}

	# only pull up when the previous interval really has something to give
	if ( $prev_interval_max < 1 && $interval_num < 2 ) {
		Rsnapshot::Log::print_err( $state, "$prev_interval must be above 1 to keep snapshots at the $interval level", 1);
		exit(1);
	}

	_rotate_move( $state,  $prevdir, "$root/$interval.0", "$prevdir/", "$root/$interval.0/" );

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

sub backup_lowest_interval {
	my $state = shift(@_);
	my $id_ref = shift(@_);

	# this should never happen
	if (!defined($id_ref)) { Rsnapshot::Exit::bail( $state, 'backup_lowest_interval() expects an argument'); }
	if (!defined($$id_ref{'interval'})) { Rsnapshot::Exit::bail( $state, 'backup_lowest_interval() expects an interval'); }

	# this also should never happen
	if ($$id_ref{'interval'} ne 'sync') {
		if (!defined($$id_ref{'interval_num'}) or (0 != $$id_ref{'interval_num'})) {
			Rsnapshot::Exit::bail( $state, 'backup_lowest_interval() can only operate on the lowest interval');
		}
	}

	my $sync_dest_matches = 0;
	my $sync_dest_dir     = undef;

	# if we're trying to sync only certain directories, remember the path to match
	if ($ARGV[1]) {
		$sync_dest_dir = $ARGV[1];
	}

	$sync_dest_matches = _handle_all_backup_points( $state,  $id_ref, \$sync_dest_dir );

	if ($$id_ref{'interval'} eq 'sync') {
		if (defined($sync_dest_dir) && (0 == $sync_dest_matches)) {
			Rsnapshot::Exit::bail( $state, "No matches found for \"$sync_dest_dir\"");
		}
	}

	# rollback failed backups
	rollback_failed_backups( $state, $$id_ref{'interval'});

	# update mtime on $interval.0/ to show when the snapshot completed
	touch_interval_dir( $state, $$id_ref{'interval'});
}

sub _handle_all_backup_points {
	my $state = shift(@_);
	my ( $id_ref, $sync_dest_dir_ref ) = @_;

	my $matches = 0;
	for my $bp_ref (@{ $state->backup_points }) {
		$matches += _run_one_backup_point( $state,  $id_ref, $bp_ref, $sync_dest_dir_ref );
	}

	return $matches;
}

sub _run_one_backup_point {
	my $state = shift(@_);
	my ( $id_ref, $bp_ref, $sync_dest_dir_ref ) = @_;

	if (   defined( $$bp_ref{'dest'} )
		&& ( defined( $$bp_ref{'src'} ) || defined( $$bp_ref{'script'} ) ) )
	{
		return _sync_point_matches( $state,  $$id_ref{'interval'}, $bp_ref, $sync_dest_dir_ref );
	}

	if ( defined( $$bp_ref{'cmd'} ) ) {
		_run_backup_exec( $state, $bp_ref);
		return 0;
	}

	Rsnapshot::Exit::bail( $state, 'invalid backup point data in backup_lowest_interval()');
}

sub _sync_point_matches {
	my $state = shift(@_);
	my ( $interval, $bp_ref, $sync_dest_dir_ref ) = @_;

	my $sync_dest_dir = $$sync_dest_dir_ref;

	if ( $interval eq 'sync' && defined($sync_dest_dir) ) {
		my $avail_path = Rsnapshot::Path::remove_trailing_slash( $$bp_ref{'dest'} );
		my $req_path   = Rsnapshot::Path::remove_trailing_slash($sync_dest_dir);

		return 0 unless $avail_path eq $req_path;

		_run_point_action( $state,  $interval, $bp_ref );
		return 1;
	}

	_run_point_action( $state,  $interval, $bp_ref );
	return 0;
}

sub _run_point_action {
	my $state = shift(@_);
	my ( $interval, $bp_ref ) = @_;

	if ( $$bp_ref{'src'} ) {
		Rsnapshot::Backup::Rsync::rsync_backup_point( $state,  $interval, $bp_ref );
	}
	elsif ( $$bp_ref{'script'} ) {
		Rsnapshot::Script::exec_backup_script( $state,  $interval, $bp_ref );
	}

	return;
}

sub _run_backup_exec {
	my $state = shift(@_);
	my ($bp_ref) = @_;

	my $rc = Rsnapshot::Script::exec_cmd( $state,  $$bp_ref{'cmd'} );

	if ( $rc != 0 ) {
		if ( $$bp_ref{'importance'} eq 'required' ) {
			Rsnapshot::Exit::bail( $state, "\"$$bp_ref{'cmd'}\" returned \"$rc\". Exiting.");
		}
		Rsnapshot::Log::print_warn( $state,  "\"$$bp_ref{'cmd'}\" returned \"$rc\"", 2 );
	}

	return;
}

sub rollback_failed_backups {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);

	if ( !defined($interval) ) { Rsnapshot::Exit::bail( $state, 'interval not defined in rollback_failed_backups()'); }

	my $root = $config->{'snapshot_root'};

	# handle 'sync' case: .sync is rebuilt from the lowest interval.0
	my ( $interval_src, $interval_dest );
	if ( $interval eq 'sync' ) {
		$interval_src  = $state->intervals->[0]->{'interval'} . '.0';
		$interval_dest = '.sync';
	}
	else {
		$interval_src  = "$interval.1";
		$interval_dest = "$interval.0";
	}

	for my $rollback_point (@{ $state->rollback_points }) {
		my $src  = "$root/$interval_src/$rollback_point";
		my $dest = "$root/$interval_dest/$rollback_point";

		next unless -e $src;    # nothing to roll back from

		Rsnapshot::Log::print_warn( $state, "Rolling back \"$rollback_point\"", 2);
		Rsnapshot::Log::syslog_warn( $state, "Rolling back \"$rollback_point\"");

		# whatever landed in the destination interval goes away first
		_rotate_remove( $state,  $dest, "Error! rm_rf(\"$dest\")\n" ) if -e $dest;

		# hard link the previous copy back in; it costs (almost) no space
		_rotate_cp_al( $state,  $src, $dest, "Error! Rsnapshot::Backup::Copy::cp_al( $state, \"$src\", \"$dest\")" );
	}

	return;
}

sub touch_interval_dir {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);

	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in touch_interval()'); }

	my $interval_dir;

	if ($interval eq 'sync') {
		$interval_dir = '.sync';
	}
	else {
		$interval_dir = $interval . '.0';
	}

	# update mtime of $interval.0 to reflect the time this snapshot was taken
	Rsnapshot::Display::print_cmd( $state, "touch $config->{'snapshot_root'}/$interval_dir/");

	if (0 == $state->test_mode && -e "$config->{'snapshot_root'}/$interval_dir/") {
		my $result = utime(time(), time(), "$config->{'snapshot_root'}/$interval_dir/");
		if (0 == $result) {
			Rsnapshot::Exit::bail( $state, "Could not utime(time(), time(), \"$config->{'snapshot_root'}/$interval_dir/\");");
		}
	}
}

sub create_backup_point_dir {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);
	my $bp_ref   = shift(@_);

	# validate subroutine args
	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in create_interval_0()'); }
	if (!defined($bp_ref))   { Rsnapshot::Exit::bail( $state, 'bp_ref not defined in create_interval_0()'); }

	# create missing parent directories inside the $interval.x directory
	my @dirs = split(/\//, $$bp_ref{'dest'});
	pop(@dirs);

	# don't mkdir for dest unless we have to
	my $destpath;
	if ($interval eq 'sync') {
		$destpath = "$config->{'snapshot_root'}/.sync/" . join('/', @dirs);
	}
	else {
		$destpath = "$config->{'snapshot_root'}/$interval.0/" . join('/', @dirs);
	}

	# make sure we DON'T have a trailing slash (for mkpath)
	if ($destpath =~ m/\/$/) {
		$destpath = Rsnapshot::Path::remove_trailing_slash($destpath);
	}

	# create the directory if it doesn't exist
	if (!-e "$destpath") {
		Rsnapshot::Display::print_cmd( $state, "mkdir -m 0755 -p $destpath/");

		if (0 == $state->test_mode) {
			eval { mkpath("$destpath", 0, 0755); };
			if ($@) {
				Rsnapshot::Exit::bail( $state, "Could not mkpath(\"$destpath/\", 0, 0755);");
			}
		}
	}
}

sub create_snapshot_root {
	my $state = shift(@_);
	my $config = $state->config;

	# attempt to create the directory if it doesn't exist
	if (!-d "$config->{'snapshot_root'}") {

		# make sure no_create_root == 0
		if (defined($config->{'no_create_root'})) {
			if (1 == $config->{'no_create_root'}) {
				Rsnapshot::Log::print_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled", 1);
				Rsnapshot::Log::syslog_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled");
				Rsnapshot::Exit::bail( $state, );
			}
		}

		# actually create the directory
		Rsnapshot::Display::print_cmd( $state, "mkdir -m 0700 -p $config->{'snapshot_root'}/");
		if (0 == $state->test_mode) {
			eval {
				# don't pass a trailing slash to mkpath
				mkpath("$config->{'snapshot_root'}", 0, 0700);
			};
			if ($@) {
				Rsnapshot::Exit::bail( $state, 
					"Unable to create $config->{'snapshot_root'}/,\nPlease make sure you have the right permissions."
				);
			}
		}
	}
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
