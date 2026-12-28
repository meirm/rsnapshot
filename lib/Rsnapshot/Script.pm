package Rsnapshot::Script;
use Agentic::Strict;
use File::Path qw(mkpath);
use Cwd qw(cwd);
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();
use Rsnapshot::Backup::Rsync ();
use Rsnapshot::Backup::Copy ();
use Rsnapshot::Backup::Copy::Sync ();
use Rsnapshot::Rotate::Dirs ();

our $VERSION = '0.01';

# Executing the configured scripts: cmd_preexec/postexec and backup_script entries.

sub exec_backup_script {
	my $state = shift(@_);
	my $config = $state->config;
	my $interval = shift(@_);
	my $bp_ref   = shift(@_);

	# validate subroutine args
	if (!defined($interval)) { Rsnapshot::Exit::bail( $state, 'interval not defined in exec_backup_script()'); }
	if (!defined($bp_ref))   { Rsnapshot::Exit::bail( $state, 'bp_ref not defined in exec_backup_script()'); }

	# other misc variables
	my $script = undef;
	my $tmpdir = undef;
	my $result = undef;

	# remember what directory we started in
	my $cwd = cwd();

	# create $interval.0/$$bp_ref{'dest'} directory if it doesn't exist
	#
	Rsnapshot::Rotate::Dirs::create_backup_point_dir( $state, $interval, $bp_ref);

	# work in a temp dir, and make this the source for the rsync operation later
	# not having a trailing slash is a subtle distinction. it allows us to use
	# the same path if it's NOT a directory when we try to delete it.
	$tmpdir = "$config->{'snapshot_root'}/tmp";

	_script_prepare_tmpdir( $state, $tmpdir);

	# no more calls to mkpath here. the tmp dir needs a trailing slash
	$tmpdir .= '/';

	_script_run( $state,  $bp_ref, $tmpdir, $cwd );

	_script_link_dest_pullback( $state,  $interval, $bp_ref );

	_script_sync_and_cleanup( $state,  $interval, $bp_ref, $tmpdir );

	return;
}

sub _script_prepare_tmpdir {
	my $state = shift(@_);
	my ($tmpdir) = @_;

	my $result = undef;

		# remove the tmp directory if it's still there for some reason
		# (this shouldn't happen unless the program was killed prematurely, etc)
		if (-e "$tmpdir") {
			Rsnapshot::Backup::Copy::display_rm_rf( $state, "$tmpdir/");

			if (0 == $state->test_mode) {
				$result = Rsnapshot::Backup::Copy::rm_rf( $state, "$tmpdir/");
				if (0 == $result) {
					Rsnapshot::Exit::bail( $state, "Could not Rsnapshot::Backup::Copy::rm_rf( $state, \"$tmpdir/\");");
				}
			}
		}

		# create the tmp directory
		Rsnapshot::Display::print_cmd( $state, "mkdir -m 0755 -p $tmpdir/");

		if (0 == $state->test_mode) {
			eval {
				# don't ever pass a trailing slash to mkpath
				mkpath("$tmpdir", 0, 0755);
			};
			if ($@) {
				Rsnapshot::Exit::bail( $state, "Unable to create \"$tmpdir/\",\nPlease make sure you have the right permissions.");
			}
		}

	return;
}

sub _script_run {
	my $state = shift(@_);
	my ( $bp_ref, $tmpdir, $cwd ) = @_;

	my $result = undef;

		# change to the tmp directory
		Rsnapshot::Display::print_cmd( $state, "cd $tmpdir");

		if (0 == $state->test_mode) {
			$result = chdir("$tmpdir");
			if (0 == $result) {
				Rsnapshot::Exit::bail( $state, "Could not change directory to \"$tmpdir\"");
			}
		}

		# run the backup script
		#
		# the assumption here is that the backup script is written in such a way
		# that it creates files in its current working directory.
		#
		# the backup script should return 0 on success, anything else is
		# considered a failure.
		#
		Rsnapshot::Display::print_cmd( $state, $$bp_ref{'script'});

		if (0 == $state->test_mode) {
			$result = Rsnapshot::Command::shell( $$bp_ref{'script'} );
			if ($result != 0) {

				# bitmask return value
				my $retval = Rsnapshot::Backup::Copy::get_retval( $state, $result);

				Rsnapshot::Log::print_err( $state, "backup_script $$bp_ref{'script'} returned $retval", 2);
				Rsnapshot::Log::syslog_err( $state, "backup_script $$bp_ref{'script'} returned $retval");

				# if the backup script failed, roll back to the last good data
				push( @{ $state->rollback_points }, $$bp_ref{'dest'});
			}
		}

		# change back to the previous directory
		# (/ is a special case)
		if ('/' eq $cwd) {
			Rsnapshot::Display::print_cmd( $state, "cd $cwd");
		}
		else {
			Rsnapshot::Display::print_cmd( $state, "cd $cwd/");
		}

		if (0 == $state->test_mode) {
			chdir($cwd);
		}

	return;
}

sub _script_link_dest_pullback {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $bp_ref ) = @_;

	return unless 1 == $state->link_dest;

	my $root = $config->{'snapshot_root'};
	my $dest = $$bp_ref{'dest'};

	# for a sync the baseline is the lowest interval.0, for a normal run it is .1
	my ( $lastdir, $curdir );
	if ( $interval eq 'sync' ) {
		$lastdir = "$root/" . $state->intervals->[0]->{'interval'} . ".0/$dest";
		$curdir  = "$root/.sync/$dest";
	}
	else {
		$lastdir = "$root/$interval.1/$dest";
		$curdir  = "$root/$interval.0/$dest";
	}

	# a trailing slash is required for an existing tree
	$lastdir .= '/' unless $lastdir =~ m{/$};
	$curdir  .= '/' unless $curdir  =~ m{/$};

	return unless -e $lastdir;
	return if -e $curdir;    # already populated, never clobber

	Rsnapshot::Backup::Copy::display_cp_al( $state,  $lastdir, $curdir );
	return if 0 != $state->test_mode;

	if ( !Rsnapshot::Backup::Copy::cp_al( $state,  $lastdir, $curdir ) ) {
		Rsnapshot::Log::print_err( $state, "Warning! Rsnapshot::Backup::Copy::cp_al( $state, \"$lastdir\", \"$curdir/\")", 2);
	}

	return;
}

sub _script_sync_and_cleanup {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $bp_ref, $tmpdir ) = @_;

	my $result = undef;

		# sync the output of the backup script into this snapshot interval
		# this is using a native function since rsync doesn't quite do what we want
		#
		# rsync doesn't work here because it sees that the timestamps are different, and
		# insists on changing things even if the files are bit for bit identical on content.
		#
		# check to see where we're syncing to
		my $target_dir;
		if ($interval eq 'sync') {
			$target_dir = "$config->{'snapshot_root'}/.sync/$$bp_ref{'dest'}";
		}
		else {
			$target_dir = "$config->{'snapshot_root'}/$interval.0/$$bp_ref{'dest'}";
		}

		Rsnapshot::Display::print_cmd( $state, "Rsnapshot::Backup::Copy::Sync::sync_if_different( $state, \"$tmpdir\", \"$target_dir\")");

		if (0 == $state->test_mode) {
			$result = Rsnapshot::Backup::Copy::Sync::sync_if_different( $state, "$tmpdir", "$target_dir");
			if (!defined($result)) {
				Rsnapshot::Log::print_err( $state, "Warning! sync_if_different(\"$tmpdir\", \"$$bp_ref{'dest'}\") returned undef", 2);
			}
		}

		# remove the tmp directory
		if (-e "$tmpdir") {
			Rsnapshot::Backup::Copy::display_rm_rf( $state, "$tmpdir");

			if (0 == $state->test_mode) {
				$result = Rsnapshot::Backup::Copy::rm_rf( $state, "$tmpdir");
				if (0 == $result) {
					Rsnapshot::Exit::bail( $state, "Could not Rsnapshot::Backup::Copy::rm_rf( $state, \"$tmpdir\");");
				}
			}
		}

	return;
}

sub exec_cmd {
	my $state = shift(@_);
	my $cmd   = shift(@_);

	my $return = 0;
	my $retval = 0;

	if ( !defined($cmd) || ( '' eq $cmd ) ) {
		Rsnapshot::Log::print_err( $state, "Warning! Command \"$cmd\" not found", 2 );
		return (undef);
	}

	Rsnapshot::Display::print_cmd( $state, $cmd );
	if (0 == $state->test_mode) {
		my $pre_systemcall_cwd = cwd();

		# run $cmd from $HOME, allows unmounting of the snapshot root by
		# cmd_postexec config option (se Debian Bug #660372)
		chdir();
		$return = Rsnapshot::Command::shell($cmd);

		# return to the directory we were in before executing $cmd
		chdir($pre_systemcall_cwd);

		if (!defined($return)) {
			Rsnapshot::Log::print_err( $state, "Warning! exec_cmd(\"$cmd\") returned undef", 2);
		}

		# bitmask to get the real return value
		$retval = Rsnapshot::Backup::Copy::get_retval( $state, $return);
	}

	return ($retval);
}

sub exec_cmd_preexec {
	my $state = shift(@_);
	my $config = $state->config;
	my $retval = 0;

	# exec_cmd will only run if we're not in test mode
	if (defined($config->{'cmd_preexec'})) {
		$retval = exec_cmd( $state, "$config->{'cmd_preexec'}");
	}

	if (!defined($retval)) {
		Rsnapshot::Log::print_err( $state, "$config->{'cmd_preexec'} not found", 2);
	}

	if (0 != $retval) {
		Rsnapshot::Exit::bail( $state, "cmd_preexec \"$config->{'cmd_preexec'}\" returned $retval");
	}

	return ($retval);
}

sub exec_cmd_postexec {
	my $state = shift(@_);
	my $config = $state->config;
	my $retval = 0;

	# exec_cmd will only run if we're not in test mode
	if (defined($config->{'cmd_postexec'})) {
		$retval = exec_cmd( $state, "$config->{'cmd_postexec'}");
	}

	if (!defined($retval)) {
		Rsnapshot::Log::print_err( $state, "$config->{'cmd_postexec'} not found", 2);
	}

	if (0 != $retval) {
		Rsnapshot::Exit::bail( $state, "cmd_postexec \"$config->{'cmd_postexec'}\" returned $retval");
	}

	return ($retval);
}

1;
