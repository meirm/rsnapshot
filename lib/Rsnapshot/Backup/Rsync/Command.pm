package Rsnapshot::Backup::Rsync::Command;
use Agentic::Strict;
use IPC::Open3 qw(open3);      # open rsync with error output
use IO::Handle ();             # handle autoflush for rsync-output
use Cwd qw(cwd);
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();

our $VERSION = '0.01';

# Building and running the rsync command itself: link-dest discovery, the
# argument list, the fork, the LVM teardown and the rsync exit codes.

sub _rsync_find_link_dest {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $bp_ref, $start_num ) = @_;

	my $root = $config->{'snapshot_root'};

	# the first match wins; snapshots are looked at most recent first
	for my $i_ref (@{ $state->intervals }) {
		next unless defined( $$i_ref{'number'} );

		for ( my $i = $start_num; $i < $$i_ref{'number'}; $i++ ) {
			# a real run has already rotated, this test run has not: check i-1
			my $i_check = ( $state->test_mode && $interval ne 'sync' ) ? $i - 1 : $i;

			my $candidate = "$root/$$i_ref{'interval'}.$i_check/$$bp_ref{'dest'}";
			return ( $$i_ref{'interval'}, $i ) if -e $candidate;
		}
	}

	return ( undef, undef );
}

sub _rsync_is_rolled_back {
	my $state = shift(@_);
	my ( $bp_ref, $src ) = @_;

		# check to see if this destination path has already failed
		# if it's set to be rolled back, skip out now
		foreach my $rollback_point (@{ $state->rollback_points }) {
			if (defined($rollback_point)) {
				my $tmp_dest           = $$bp_ref{'dest'};
				my $tmp_rollback_point = $rollback_point;

				# don't compare the slashes at the end
				$tmp_dest           = Rsnapshot::Path::remove_trailing_slash($tmp_dest);
				$tmp_rollback_point = Rsnapshot::Path::remove_trailing_slash($tmp_rollback_point);

				if ("$tmp_dest" eq "$tmp_rollback_point") {
					Rsnapshot::Log::print_warn( $state, "$src skipped due to rollback plan", 2);
					Rsnapshot::Log::syslog_warn( $state, "$src skipped due to rollback plan");
					return 1;
				}
			}
		}

	return 0;
}

sub _rsync_link_source_file {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $bp_ref, $interval, $interval_link_dest, $interval_num_link_dest, $src ) = @_;

	my $result = undef;

		# SPECIAL EXCEPTION:
		#   If we're using --link-dest AND the source is a file AND we have a copy from the last time,
		#   manually link interval.1/foo to interval.0/foo
		#
		#   This is necessary because --link-dest only works on directories
		#
		if (   (1 == $state->link_dest)
			&& (Rsnapshot::Path::is_file($src))
			&& defined($interval_link_dest)
			&& defined($interval_num_link_dest)
			&& (-f "$config->{'snapshot_root'}/$interval_link_dest.$interval_num_link_dest/$$bp_ref{'dest'}")
		  ) {

			# these are both "destination" paths, but we're moving from .1 to .0
			my $srcpath;
			my $destpath;

			$srcpath =
			  "$config->{'snapshot_root'}/$interval_link_dest.$interval_num_link_dest/$$bp_ref{'dest'}";

			if ($interval eq 'sync') {
				$destpath = "$config->{'snapshot_root'}/.sync/$$bp_ref{'dest'}";
			}
			else {
				$destpath = "$config->{'snapshot_root'}/$interval.0/$$bp_ref{'dest'}";
			}

			Rsnapshot::Display::print_cmd( $state, "ln $srcpath $destpath");

			if (0 == $state->test_mode) {
				$result = link("$srcpath", "$destpath");

				if (!defined($result) or (0 == $result)) {
					Rsnapshot::Log::print_err( $state, "link(\"$srcpath\", \"$destpath\") failed", 2);
					Rsnapshot::Log::syslog_err( $state, "link(\"$srcpath\", \"$destpath\") failed");
				}
			}
		}
	return;
}

sub _rsync_assemble_command {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $interval, $bp_ref, $src, $rsync_short_args, $long_ref ) = @_;

	my @rsync_long_args_stack = @$long_ref;
	my @cmd_stack             = ();

		# BEGIN RSYNC COMMAND ASSEMBLY
		#   take care not to introduce blank elements into the array,
		#   since it can confuse rsync, which in turn causes strange errors
		#
		@cmd_stack = ();
		#
		# rsync command
		push(@cmd_stack, $config->{'cmd_rsync'});
		#
		# rsync short args
		if (defined($rsync_short_args) && ($rsync_short_args ne '')) {
			push(@cmd_stack, $rsync_short_args);
		}
		#
		# rsync long args
		if (@rsync_long_args_stack && (scalar(@rsync_long_args_stack) > 0)) {
			foreach my $tmp_long_arg (@rsync_long_args_stack) {
				if (defined($tmp_long_arg) && ($tmp_long_arg ne '')) {
					push(@cmd_stack, $tmp_long_arg);
				}
			}
		}
		#
		# src
		push(@cmd_stack, "$src");
		#
		# dest
		if ($interval eq 'sync') {
			push(@cmd_stack, "$config->{'snapshot_root'}/.sync/$$bp_ref{'dest'}");
		}
		else {
			push(@cmd_stack, "$config->{'snapshot_root'}/$interval.0/$$bp_ref{'dest'}");
		}
		#

	return @cmd_stack;
}

sub _rsync_run_command {
	my $state = shift(@_);
	my ( $bp_ref, $cmd_ref ) = @_;

	my @cmd_stack = @$cmd_ref;
	my $result    = 1;

		# RUN THE RSYNC COMMAND FOR THIS BACKUP POINT BASED ON THE @cmd_stack VARS
		Rsnapshot::Display::print_cmd( $state, @cmd_stack);

		my $tryCount = 0;
		$result = 1;
		if (0 == $state->test_mode) {
			while ($tryCount < $state->rsync_numtries && $result != 0) {

				my $wait = $state->rsync_wait_between_tries;
				if ( $tryCount > 0 && $wait > 0 ) {
					Rsnapshot::Log::print_msg( $state, "retrying rsync in $wait seconds", 5 );
					sleep($wait);
				}

				# open rsync and capture STDOUT and STDERR
				# the 3rd argument is undefined, that STDERR gets mashed into STDOUT and we
				# don't have to care about getting both STREAMS together without mixing up time
				my ($rsync_in, $rsync_out);
				my $pid = open3($rsync_in, $rsync_out, undef, @cmd_stack)
				  or die "Couldn't fork rsync: $!\n";

				# add autoflush to get output by time and not at the end when rsync is finished
				$rsync_out->autoflush();

				while (<$rsync_out>) {
					Rsnapshot::Log::print_msg( $state, $_, 3);
				}

				waitpid($pid, 0);
				$result = Rsnapshot::Backup::Copy::get_retval( $state, $?);
				$tryCount += 1;
			}

			# now we see if rsync ran successfully, and what to do about it
			if ($result != 0) {
				# print warnings, and set this backup point to rollback if we're using --link-dest
				handle_rsync_error( $state, $result, $bp_ref);
			}
			else {
				Rsnapshot::Log::print_msg( $state, "rsync succeeded", 5);
			}
		}

	return $result;
}

sub _rsync_config_args {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $rsync_short_args, $rsync_long_args, $ssh_args ) = @_;

		# if the config file specified rsync or ssh args, use those instead of the hard-coded defaults in the program
		if (defined($config->{'rsync_short_args'})) {
			$rsync_short_args = $config->{'rsync_short_args'};
		}
		if (defined($config->{'rsync_long_args'})) {
			$rsync_long_args = $config->{'rsync_long_args'};
		}
		if (defined($config->{'ssh_args'})) {
			$ssh_args = $config->{'ssh_args'};
		}

	return ( $rsync_short_args, $rsync_long_args, $ssh_args );
}

sub _rsync_lvm_cleanup {
	my $state = shift(@_);
	my ( $lvm_src, $linux_lvm_oldpwd, $result_ref ) = @_;

	my $result = ${$result_ref};

		if (1 == $state->traps->{"linux_lvm_mountpoint"} || 0 ne $state->traps->{"linux_lvm_snapshot"}) {
			Rsnapshot::Display::print_cmd( $state, "chdir($linux_lvm_oldpwd)");
			if (0 == $state->test_mode) {
				$result = chdir($linux_lvm_oldpwd);
				if (0 == $result) {
					Rsnapshot::Exit::bail( $state, "Could not change directory to \"$linux_lvm_oldpwd\"");
				}
			}
		}

		# delete the traps manually
		# umount LVM Snapshot if it is mounted
		if (1 == $state->traps->{"linux_lvm_mountpoint"}) {
			$state->traps->{"linux_lvm_mountpoint"} = 0;
			linux_lvm_unmount();
		}

		# destroy snapshot created by rsnapshot
		if (0 ne $state->traps->{"linux_lvm_snapshot"}) {
			$state->traps->{"linux_lvm_snapshot"} = 0;
			linux_lvm_snapshot_del(linux_lvm_parseurl($lvm_src));
		}

	$$result_ref = $result;

	return;
}

sub handle_rsync_error {
	my $state = shift(@_);
	my $config = $state->config;
	my $retval = shift(@_);
	my $bp_ref = shift(@_);

	# shouldn't ever happen
	if (!defined($retval)) { Rsnapshot::Exit::bail( $state, 'retval undefined in handle_rsync_error()'); }
	if (0 == $retval)      { Rsnapshot::Exit::bail( $state, 'retval == 0 in handle_rsync_error()'); }
	if (!defined($bp_ref)) { Rsnapshot::Exit::bail( $state, 'bp_ref undefined in handle_rsync_error()'); }

	# a partial list of rsync exit values (from the rsync 2.6.0 man page)
	#
	# 0		Success
	# 1		Syntax or usage error
	# 23	Partial transfer due to error
	# 24	Partial transfer due to vanished source files
	#
	# if we got error 1 and we were attempting --link-dest, there's
	# a very good chance that this version of rsync is too old.
	#
	if ((1 == $state->link_dest) && (1 == $retval)) {
		Rsnapshot::Log::print_err( $state, 
			"$config->{'cmd_rsync'} syntax or usage error. Does this version of rsync support --link-dest?",
			2
		);
		Rsnapshot::Log::syslog_err( $state, 
			"$config->{'cmd_rsync'} syntax or usage error. Does this version of rsync support --link-dest?");

		# 23 and 24 are treated as warnings because users might be using the filesystem during the backup
		# if you want perfect backups, don't allow the source to be modified while the backups are running :)
	}
	elsif (23 == $retval) {
		Rsnapshot::Log::print_warn( $state, 
			"Some files and/or directories in $$bp_ref{'src'} only transferred partially during rsync operation",
			2
		);
		Rsnapshot::Log::syslog_warn( $state, 
			"Some files and/or directories in $$bp_ref{'src'} only transferred partially during rsync operation"
		);

	}
	elsif (24 == $retval) {
		Rsnapshot::Log::print_warn( $state, "Some files and/or directories in $$bp_ref{'src'} vanished during rsync operation", 4);
		Rsnapshot::Log::syslog_warn( $state, "Some files and/or directories in $$bp_ref{'src'} vanished during rsync operation");

	}

	# other error
	else {
		Rsnapshot::Log::print_err( $state, "$config->{'cmd_rsync'} returned $retval while processing $$bp_ref{'src'}", 2);
		Rsnapshot::Log::syslog_err( $state, "$config->{'cmd_rsync'} returned $retval while processing $$bp_ref{'src'}");

		# set this directory to rollback if we're using link_dest
		# (since $interval.0/ will have been moved to $interval.1/ by now)
		if (1 == $state->link_dest) {
			push( @{ $state->rollback_points }, $$bp_ref{'dest'});
		}
	}
}

1;
