package Rsnapshot::Rotate::Lowest;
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
use Rsnapshot::Rotate::Dirs ();

our $VERSION = '0.01';

# The lowest interval: it is the one that runs the backup, and the one whose
# snapshots are seeded from the staging directory.

sub rotate_lowest_snapshots {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);

	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in rotate_lowest_snapshots()'); }

	my $id_ref            = Rsnapshot::Rotate::get_interval_data( $state, $interval);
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
		Rsnapshot::Rotate::_rotate_move( $state,  $oldest, "$root/_delete.$$", "$oldest/", "$root/_delete.$$/" );
		return;
	}

	Rsnapshot::Rotate::_rotate_remove( $state,  "$oldest/", "Error! Rsnapshot::Backup::Copy::rm_rf( $state, \"$oldest/\")\n" );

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

		Rsnapshot::Rotate::_rotate_move( $state,  $dir, "$root/$interval." . ( $i + 1 ), "$dir/", "$root/$interval." . ( $i + 1 ) . '/' );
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
	Rsnapshot::Rotate::_rotate_move( $state,  "$root/$interval.0", "$root/$interval.1", "$root/$interval.0/", "$root/$interval.1/" )
		if -d "$root/$interval.0/";

	if ( 1 == $state->link_dest ) {
		# link_dest: the staging area becomes the new .0
		Rsnapshot::Rotate::_rotate_move( $state,  "$root/.sync", "$root/$interval.0", "$root/.sync/", "$root/$interval.0/" )
			if -d "$root/.sync";
		return;
	}

	# otherwise hard link the staging area into .0
	Rsnapshot::Rotate::_rotate_cp_al( $state, 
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
		Rsnapshot::Rotate::_rotate_move( $state,  "$root/$interval.0", "$root/$interval.1", "$root/$interval.0/", "$root/$interval.1/" )
			if -d "$root/$interval.0/";
		return;
	}

	Rsnapshot::Rotate::_rotate_cp_al( $state, 
		"$root/$interval.0",
		"$root/$interval.1",
		"Error! cp_al(\"$root/$interval.0/\", \"$root/$interval.1/\")"
	) if -d "$root/$interval.0/";

	return;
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
	Rsnapshot::Rotate::Higher::rollback_failed_backups( $state, $$id_ref{'interval'});

	# update mtime on $interval.0/ to show when the snapshot completed
	Rsnapshot::Rotate::Dirs::touch_interval_dir( $state, $$id_ref{'interval'});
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

1;
