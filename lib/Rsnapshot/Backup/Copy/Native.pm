package Rsnapshot::Backup::Copy::Native;
use Agentic::Strict;
use File::stat;
use File::Path qw(rmtree);
use DirHandle;
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();
use Rsnapshot::Backup::Copy ();
use Rsnapshot::Backup::Copy::Sync ();
use Rsnapshot::Backup::Copy::Link ();

our $VERSION = '0.01';

# native_cp_al(): the rsync-less copy that hard links what it can and leaves the
# rest for rsync_cleanup_after_native_cp_al().

sub native_cp_al {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $dh     = undef;
	my $result = 0;

	# make sure we were passed two arguments
	if (!defined($src))  { return (0); }
	if (!defined($dest)) { return (0); }

	# make sure we have a source directory
	if (!-d "$src") {
		Rsnapshot::Log::print_err( $state, "native_cp_al() needs a valid source directory as an argument", 2);
		return (0);
	}

	# strip trailing slashes off the directories,
	# since we'll add them back on later
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	# LSTAT SRC
	my $st = lstat("$src");
	if (!defined($st)) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not lstat source dir (\"$src\") : $!", 2);
		return (0);
	}

	return (0) unless _cp_native_prepare_dest( $state,  $src, $dest, $st );

	# READ DIR CONTENTS
	$dh = new DirHandle("$src");
	if (defined($dh)) {
		my @nodes = $dh->read();

		# loop through all nodes in this dir
		foreach my $node (@nodes) {

			# skip '.' and '..'
			next if ($node =~ m/^\.\.?$/o);

			# make sure the node we just got is valid (this is highly unlikely to fail)
			my $st = lstat("$src/$node");
			if (!defined($st)) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not lstat source node (\"$src/$node\") : $!", 2);
				next;
			}

			_cp_native_node( $state,  $src, $dest, $node );

			## rsync_cleanup_after_native_cp_al() will take care of the files we can't handle here
			#
			## FIFO
			#} elsif ( -p "$src/$node" ) {
			#	# Rsnapshot::Log::print_err( $state, "Warning! Ignoring FIFO $src/$node", 2);
			#
			## SOCKET
			#} elsif ( -S "$src/$node" ) {
			#	# Rsnapshot::Log::print_err( $state, "Warning! Ignoring socket: $src/$node", 2);
			#
			## BLOCK DEVICE
			#} elsif ( -b "$src/$node" ) {
			#	# Rsnapshot::Log::print_err( $state, "Warning! Ignoring special block file: $src/$node", 2);
			#
			## CHAR DEVICE
			#} elsif ( -c "$src/$node" ) {
			#	# Rsnapshot::Log::print_err( $state, "Warning! Ignoring special character file: $src/$node", 2);
			#}
		}

	}
	else {
		Rsnapshot::Log::print_err( $state, "Could not open \"$src\". Do you have adequate permissions?", 2);
		return (0);
	}

	# close open dir handle
	if (defined($dh)) { $dh->close(); }
	undef($dh);

	# UTIME DEST
	return (0) unless _utime_dest( $state, $st, $dest );

	return (1);
}

# give a copied directory the timestamps of its source
sub _utime_dest {
	my $state = shift(@_);
	my ( $st, $dest ) = @_;

	Rsnapshot::Backup::Copy::Sync::_trace_call( $state,
		"utime(" . $st->atime . ", " . $st->mtime . ", \"$dest\");" );

	if ( !utime($st->atime, $st->mtime, "$dest") ) {
		Rsnapshot::Log::print_err( $state,
			"Warning! Could not set utime(" . $st->atime . ", " . $st->mtime . ", \"$dest\") : $!", 2);
		return (0);
	}

	return (1);
}

sub _cp_native_node {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	my $result = undef;

		# SYMLINK (must be tested for first, because it will also pass the file and dir tests)
		if (-l "$src/$node") {

			Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "copy_symlink(\"$src/$node\", \"$dest/$node\")");

			$result = Rsnapshot::Backup::Copy::Link::copy_symlink( $state, "$src/$node", "$dest/$node");
			if (0 == $result) {
				Rsnapshot::Log::print_err( $state, "Warning! copy_symlink(\"$src/$node\", \"$dest/$node\")", 2);
				return;
			}

			# FILE
		}
		elsif (-f "$src/$node") {

			Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "link(\"$src/$node\", \"$dest/$node\");");

			# make a hard link
			$result = link("$src/$node", "$dest/$node");
			if (!$result) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not link(\"$src/$node\", \"$dest/$node\") : $!", 2);
				return;
			}

			# DIRECTORY
		}
		elsif (-d "$src/$node") {

			Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "native_cp_al(\"$src/$node\", \"$dest/$node\")");

			# call this subroutine recursively, to create the directory
			$result = native_cp_al( $state, "$src/$node", "$dest/$node");
			if (!$result) {
				Rsnapshot::Log::print_err( $state, "Warning! Recursion error in native_cp_al(\"$src/$node\", \"$dest/$node\")", 2);
				return;
			}
		}

	return;
}

sub _cp_native_prepare_dest {
	my $state = shift(@_);
	my ( $src, $dest, $st ) = @_;

	my $result = 0;

		# MKDIR DEST (AND SET MODE)
		if (!-d "$dest") {

			Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "mkdir(\"$dest\", " . Rsnapshot::Path::get_perms($st->mode) . ")");

			$result = mkdir("$dest", $st->mode);
			if (!$result) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not mkdir(\"$dest\", $st->mode) : $!", 2);
				return (0);
			}
		}

		# CHOWN DEST (if root)
		if (0 == $<) {

			# make sure destination is not a symlink
			if (!-l "$dest") {

				Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\")");

				$result = Rsnapshot::Backup::Copy::safe_chown( $state, $st->uid, $st->gid, "$dest");
				if (!$result) {
					Rsnapshot::Log::print_err( $state, "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");", 2);
					return (0);
				}
			}
		}

	return (1);
}


sub rsync_cleanup_after_native_cp_al {
	my $state = shift(@_);
	my $src  = shift(@_);
	my $dest = shift(@_);

	# make sure we were passed two arguments
	if (!defined($src))  { return (0); }
	if (!defined($dest)) { return (0); }

	# make sure we have a source directory
	if (!-d "$src") {
		Rsnapshot::Log::print_err( $state, "rsync_cleanup_after_native_cp_al() needs a valid source directory as an argument", 2);
		return (0);
	}

	# make sure we have a destination directory
	if (!-d "$dest") {
		Rsnapshot::Log::print_err( $state, "rsync_cleanup_after_native_cp_al() needs a valid destination directory as an argument",
			2);
		return (0);
	}

	# make sure src and dest both have a trailing slash for rsync
	$src =~ s/\/?$/\//;
	$dest =~ s/\/?$/\//;

	my @cmd_stack = _cleanup_cmd_stack( $state, "$src", "$dest");

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);

	return (1) if 0 != $state->test_mode;

	my $result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack );
	_cleanup_report_rsync( $state, "$src", $result ) if $result != 0;

	return (1);
}

# the rsync command that transfers what native_cp_al() could not link
sub _cleanup_cmd_stack {
	my $state = shift(@_);
	my ( $src, $dest ) = @_;
	my $config = $state->config;

	my $short_args = '-a';

	# if the user asked for -E, we should use it here too.
	# should we check for OS X?  Dunno, but for now that extra
	# check is in here as we know we need it there, and so
	# this is the smallest change for the smallest number of
	# people
	$short_args .= 'E'
	  if ( defined($config->{'rsync_short_args'})
		&& $config->{'rsync_short_args'} =~ /E/
		&& $^O eq 'darwin');

	# check verbose settings and modify rsync's short args accordingly
	$short_args .= 'v' if $state->verbose > 3;

	# rsync, short args, long args (not the defaults), src, dest
	return ( $config->{'cmd_rsync'}, $short_args, '--delete', '--numeric-ids', "$src", "$dest" );
}

# a partial rsync exit is a warning, anything else is fatal
sub _cleanup_report_rsync {
	my $state = shift(@_);
	my ( $src, $result ) = @_;

	# bitmask return value
	my $retval = Rsnapshot::Backup::Copy::get_retval( $state, $result);

	# a partial list of rsync exit values
	# 0		Success
	# 23	Partial transfer due to error
	# 24	Partial transfer due to vanished source files

	if (23 == $retval) {
		_cleanup_warn( $state,
			"Some files and/or directories in $src only transferred partially during rsync_cleanup_after_native_cp_al operation"
		);
	}
	elsif (24 == $retval) {
		_cleanup_warn( $state,
			"Some files and/or directories in $src vanished during rsync_cleanup_after_native_cp_al operation" );
	}
	else {

		# other error
		Rsnapshot::Exit::bail( $state, "rsync returned error $retval in rsync_cleanup_after_native_cp_al()");
	}

	return (1);
}

sub _cleanup_warn {
	my $state = shift(@_);
	my $msg   = shift(@_);

	Rsnapshot::Log::print_warn( $state, $msg, 2 );
	Rsnapshot::Log::syslog_warn( $state, $msg );

	return;
}

1;
