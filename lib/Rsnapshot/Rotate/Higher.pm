package Rsnapshot::Rotate::Higher;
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

# Higher intervals rotate snapshots instead of running a backup, plus the
# snapshot root/backup point plumbing and the rollback plan.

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
		Rsnapshot::Rotate::_rotate_move( $state,  $oldest, "$root/_delete.$$", "$oldest/", "$root/_delete.$$/" );
		return;
	}

	Rsnapshot::Rotate::_rotate_remove( $state,  "$oldest/", "Could not Rsnapshot::Backup::Copy::rm_rf( $state, \"$oldest/\");" );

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

		Rsnapshot::Rotate::_rotate_move( $state,  $dir, "$root/$interval." . ( $i + 1 ), "$dir/", "$root/$interval." . ( $i + 1 ) . '/' );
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

	Rsnapshot::Rotate::_rotate_move( $state,  $prevdir, "$root/$interval.0", "$prevdir/", "$root/$interval.0/" );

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
		Rsnapshot::Rotate::_rotate_remove( $state,  $dest, "Error! rm_rf(\"$dest\")\n" ) if -e $dest;

		# hard link the previous copy back in; it costs (almost) no space
		Rsnapshot::Rotate::_rotate_cp_al( $state,  $src, $dest, "Error! Rsnapshot::Backup::Copy::cp_al( $state, \"$src\", \"$dest\")" );
	}

	return;
}

1;
