package Rsnapshot::Backup::Copy;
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

our $VERSION = '0.01';

# The copying half of a backup: hard links, symlinks, rm -rf and the helpers around them.

sub sync_if_different {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $result = 0;

	# make sure we were passed two arguments
	if (!defined($src))  { return (0); }
	if (!defined($dest)) { return (0); }

	# make sure we have a source directory
	if (!-d "$src") {
		Rsnapshot::Log::print_err( $state, "sync_if_different() needs a valid source directory as its first argument", 2);
		return (0);
	}

	# strip trailing slashes off the directories,
	# since we'll add them back on later
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	# copy everything from src to dest
	# print and/or log this if necessary
	if (($state->verbose > 4) or ($state->loglevel > 4)) {
		my $cmd_string = "sync_cp_src_dest(\"$src\", \"$dest\")";

		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
		}
	}
	$result = sync_cp_src_dest( $state, "$src", "$dest");
	if (!$result) {
		Rsnapshot::Log::print_err( $state, "Warning! sync_cp_src_dest(\"$src\", \"$dest\")", 2);
		return (0);
	}

	# delete everything from dest that isn't in src
	# print and/or log this if necessary
	if (($state->verbose > 4) or ($state->loglevel > 4)) {
		my $cmd_string = "sync_rm_dest(\"$src\", \"$dest\")";

		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
		}
	}
	$result = sync_rm_dest( $state, "$src", "$dest");
	if (!$result) {
		Rsnapshot::Log::print_err( $state, "Warning! sync_rm_dest(\"$src\", \"$dest\")", 2);
		return (0);
	}

	return (1);
}

sub sync_cp_src_dest {
	my $state = shift(@_);
	my $src  = shift(@_);
	my $dest = shift(@_);

	# make sure we were passed two arguments
	if ( !defined($src) )  { return (0); }
	if ( !defined($dest) ) { return (0); }

	# make sure we have a source directory
	if ( !-d "$src" ) {
		Rsnapshot::Log::print_err( $state, "sync_if_different() needs a valid source directory as its first argument", 2);
		return (0);
	}

	# strip trailing slashes off the directories, since we'll add them back on later
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	my $st = lstat("$src");
	if ( !defined($st) ) {
		Rsnapshot::Log::print_err( $state, "Could not lstat(\"$src\")", 2);
		return (0);
	}

	return (0) unless _cp_prepare_dest( $state,  $src, $dest, $st );

	my $dh = new DirHandle("$src");
	unless ( defined($dh) ) {
		return (1);
	}

	for my $node ( $dh->read() ) {
		next if ( $node =~ m/^\.\.?$/o );
		return (0) unless _cp_one_node( $state,  $src, $dest, $node );
	}

	$dh->close();
	return (1);
}

sub _cp_prepare_dest {
	my $state = shift(@_);
	my ( $src, $dest, $st ) = @_;

	if ( !-d "$dest" ) {
		if ( -e "$dest" ) {
			if ( 0 == unlink("$dest") ) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not unlink(\"$dest\")", 2);
				return (0);
			}
		}

		if ( !mkdir( "$dest", $st->mode ) ) {
			Rsnapshot::Log::print_err( $state, "Warning! Could not mkdir(\"$dest\", $st->mode);", 2);
			return (0);
		}
	}

	# only root may chown; a symlink is never chowned (it was unlinked above)
	if ( 0 == $< && !-l "$dest" ) {
		if ( !safe_chown( $state,  $st->uid, $st->gid, "$dest" ) ) {
			Rsnapshot::Log::print_err( $state,  "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");", 2 );
			return (0);
		}
	}

	return (1);
}

sub _cp_one_node {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	# -l comes before -d and -f: a symlink also claims to be one of those
	return _cp_node_symlink( $state,  $src, $dest, $node ) if -l "$src/$node";
	return _cp_node_dir( $state,  $src, $dest, $node ) if -d "$src/$node";
	return _cp_node_file( $state,  $src, $dest, $node ) if -f "$src/$node";

	_cp_node_special( $state,  $src, $dest, $node );
	return 1;
}

sub _cp_node_symlink {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	# nuke whatever is in the destination: a real file or directory is in the way
	if ( -e "$dest/$node" ) {
		if ( (-l "$dest/$node") || (!-d "$dest/$node") ) {
			if ( 0 == unlink("$dest/$node") ) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not unlink(\"$dest/$node\")", 2);
				return 1;
			}
		}
		elsif ( 0 == rm_rf( $state, "$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Could not rm_rf(\"$dest/$node\")", 2);
			return 1;
		}
	}

	if ( 0 == copy_symlink( $state,  "$src/$node", "$dest/$node" ) ) {
		Rsnapshot::Log::print_err( $state, "Warning! copy_symlink(\"$src/$node\", \"$dest/$node\") failed", 2);
		return 0;
	}

	return 1;
}

sub _cp_node_dir {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	# a symlink might claim to be a directory, so check for that first
	if ( -e "$dest/$node" ) {
		if ( (-l "$dest/$node") || (!-d "$dest/$node") ) {
			if ( 0 == unlink("$dest/$node") ) {
				Rsnapshot::Log::print_err( $state, "Warning! unlink(\"$dest/$node\") failed", 2);
				return 1;
			}
		}
	}

	if ( !sync_cp_src_dest( $state,  "$src/$node", "$dest/$node" ) ) {
		Rsnapshot::Log::print_err( $state, "Warning! Recursion error in sync_cp_src_dest(\"$src/$node\", \"$dest/$node\")", 2);
	}

	return 1;
}

sub _cp_node_file {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	# a symlink or a directory in the destination is in the way: remove it
	if ( -l "$dest/$node" ) {
		if ( 0 == unlink("$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Warning! unlink(\"$dest/$node\") failed", 2);
			return 1;
		}
	}

	if ( -d "$dest/$node" ) {
		if ( 0 == rm_rf( $state, "$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Could not rm_rf(\"$dest/$node\")", 2);
			return 0;
		}
	}

	if ( -e "$dest/$node" ) {
		# identical files are left alone; different ones are replaced by a link
		return 1 if 1 != file_diff( $state,  "$src/$node", "$dest/$node" );

		if ( 0 == unlink("$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Warning! unlink(\"$dest/$node\") failed", 2);
			return 1;
		}
	}

	if ( 0 == link( "$src/$node", "$dest/$node" ) ) {
		Rsnapshot::Log::print_err( $state, "Warning! link(\"$src/$node\", \"$dest/$node\") failed", 2);
	}

	return 1;
}

sub _cp_node_special {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	Rsnapshot::Log::print_err( $state, "Warning! Ignoring FIFO $src/$node", 2)                  if -p "$src/$node";
	Rsnapshot::Log::print_err( $state, "Warning! Ignoring socket: $src/$node", 2)               if -S "$src/$node";
	Rsnapshot::Log::print_err( $state, "Warning! Ignoring special block file: $src/$node", 2)   if -b "$src/$node";
	Rsnapshot::Log::print_err( $state, "Warning! Ignoring special character file: $src/$node", 2) if -c "$src/$node";

	return;
}

sub sync_rm_dest {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $dh     = undef;
	my $result = 0;
	my $retval = 1;           # return code for this subroutine

	# make sure we were passed two arguments
	if ( !defined($src) )  { return (0); }
	if ( !defined($dest) ) { return (0); }

	if ( !-d "$src" ) {
		Rsnapshot::Log::print_err( $state, "sync_rm_dest() needs a valid source directory as its first argument", 2);
		return (0);
	}

	if ( !-d "$dest" ) {
		Rsnapshot::Log::print_err( $state, "sync_rm_dest() needs a valid destination directory as its second argument", 2);
		return (0);
	}

	# strip trailing slashes off the directories, since we'll add them back on later
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	$dh = new DirHandle("$dest");
	if ( defined($dh) ) {
		for my $node ( $dh->read() ) {
			next if ( $node =~ m/^\.\.?$/o );
			_sync_rm_node( $state,  $src, $dest, $node );
		}
		$dh->close();
	}

	return ($retval);
}

sub _sync_rm_node {
	my $state = shift(@_);
	my ( $src, $dest, $node ) = @_;

	# not in src at all: delete it
	if ( !-e "$src/$node" ) {
		_rm_dest_entry( $state,  $dest, $node );
		return;
	}

	# src is a file (or symlink) but dest is a directory: remove the directory
	if ( (-l "$src/$node") || (!-d "$src/$node") ) {
		if ( -d "$dest/$node" ) {
			if ( 0 == rm_rf( $state, "$dest/$node") ) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not delete \"$dest/$node\"", 2);
			}
		}
	}
	# src is a directory but dest is a file or symlink: remove the file
	elsif ( -d "$src/$node" ) {
		if ( (-l "$dest/$node") || (!-d "$dest/$node") ) {
			if ( 0 == unlink("$dest/$node") ) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not delete \"$dest/$node\"", 2);
				return;
			}
		}
	}

	# both are directories: recurse and compare what is inside
	if ( -d "$src/$node" ) {
		if ( !sync_rm_dest( $state,  "$src/$node", "$dest/$node" ) ) {
			Rsnapshot::Log::print_err( $state, "Warning! Recursion error in sync_rm_dest(\"$src/$node\", \"$dest/$node\")", 2);
		}
	}

	return;
}

sub _rm_dest_entry {
	my $state = shift(@_);
	my ( $dest, $node ) = @_;

	if ( (-l "$dest/$node") || (!-d "$dest/$node") ) {
		if ( 0 == unlink("$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Warning! Could not delete \"$dest/$node\"", 2);
		}
		return;
	}

	if ( 0 == rm_rf( $state, "$dest/$node") ) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not delete \"$dest/$node\"", 2);
	}

	return;
}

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
	# print and/or log this if necessary
	if (($state->verbose > 4) or ($state->loglevel > 4)) {
		my $cmd_string = "utime(" . $st->atime . ", " . $st->mtime . ", \"$dest\");";

		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
		}
	}
	$result = utime($st->atime, $st->mtime, "$dest");
	if (!$result) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not set utime(" . $st->atime . ", " . $st->mtime . ", \"$dest\") : $!",
			2);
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

			_trace_call( $state, "copy_symlink(\"$src/$node\", \"$dest/$node\")");

			$result = copy_symlink( $state, "$src/$node", "$dest/$node");
			if (0 == $result) {
				Rsnapshot::Log::print_err( $state, "Warning! copy_symlink(\"$src/$node\", \"$dest/$node\")", 2);
				return;
			}

			# FILE
		}
		elsif (-f "$src/$node") {

			_trace_call( $state, "link(\"$src/$node\", \"$dest/$node\");");

			# make a hard link
			$result = link("$src/$node", "$dest/$node");
			if (!$result) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not link(\"$src/$node\", \"$dest/$node\") : $!", 2);
				return;
			}

			# DIRECTORY
		}
		elsif (-d "$src/$node") {

			_trace_call( $state, "native_cp_al(\"$src/$node\", \"$dest/$node\")");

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

			_trace_call( $state, "mkdir(\"$dest\", " . Rsnapshot::Path::get_perms($st->mode) . ")");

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

				_trace_call( $state, "safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\")");

				$result = safe_chown( $state, $st->uid, $st->gid, "$dest");
				if (!$result) {
					Rsnapshot::Log::print_err( $state, "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");", 2);
					return (0);
				}
			}
		}

	return (1);
}

sub _trace_call {
	my $state = shift(@_);
	my $cmd_string = shift;

	if ( ($state->verbose > 4) or ($state->loglevel > 4) ) {
		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state,  $cmd_string, 4 );
		}
	}

	return;
}

sub rsync_cleanup_after_native_cp_al {
	my $state = shift(@_);
	my $config = $state->config;
	my $src  = shift(@_);
	my $dest = shift(@_);

	my $local_rsync_short_args = '-a';

	# if the user asked for -E, we should use it here too.
	# should we check for OS X?  Dunno, but for now that extra
	# check is in here as we know we need it there, and so
	# this is the smallest change for the smallest number of
	# people
	$local_rsync_short_args .= 'E'
	  if ( defined($config->{'rsync_short_args'})
		&& $config->{'rsync_short_args'} =~ /E/
		&& $^O eq 'darwin');

	my @cmd_stack = ();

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

	# check verbose settings and modify rsync's short args accordingly
	if ($state->verbose > 3) { $local_rsync_short_args .= 'v'; }

	# setup rsync command
	#
	# rsync
	push(@cmd_stack, $config->{'cmd_rsync'});
	#
	# short args
	push(@cmd_stack, $local_rsync_short_args);
	#
	# long args (not the defaults)
	push(@cmd_stack, '--delete');
	push(@cmd_stack, '--numeric-ids');
	#
	# src
	push(@cmd_stack, "$src");
	#
	# dest
	push(@cmd_stack, "$dest");

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);

	if (0 == $state->test_mode) {
		my $result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack );

		if ($result != 0) {

			# bitmask return value
			my $retval = get_retval( $state, $result);

			# a partial list of rsync exit values
			# 0		Success
			# 23	Partial transfer due to error
			# 24	Partial transfer due to vanished source files

			if (23 == $retval) {
				Rsnapshot::Log::print_warn( $state, 
					"Some files and/or directories in $src only transferred partially during rsync_cleanup_after_native_cp_al operation",
					2
				);
				Rsnapshot::Log::syslog_warn( $state, 
					"Some files and/or directories in $src only transferred partially during rsync_cleanup_after_native_cp_al operation"
				);
			}
			elsif (24 == $retval) {
				Rsnapshot::Log::print_warn( $state, 
					"Some files and/or directories in $src vanished during rsync_cleanup_after_native_cp_al operation",
					2
				);
				Rsnapshot::Log::syslog_warn( $state, 
					"Some files and/or directories in $src vanished during rsync_cleanup_after_native_cp_al operation");

			}
			else {

				# other error
				Rsnapshot::Exit::bail( $state, "rsync returned error $retval in rsync_cleanup_after_native_cp_al()");
			}
		}
	}

	return (1);
}

sub copy_symlink {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $st     = undef;
	my $result = undef;

	my $link_deref_path = undef;

	# make sure it's actually a symlink
	if (!-l "$src") {
		Rsnapshot::Log::print_err( $state, "Warning! \"$src\" not a symlink in copy_symlink()", 2);
		return (0);
	}

	# make sure we aren't clobbering the destination
	if (-e "$dest") {
		Rsnapshot::Log::print_err( $state, "Warning! \"$dest\" exists!", 2);
		return (0);
	}

	# LSTAT
	$st = lstat("$src");
	if (!defined($st)) {
		Rsnapshot::Log::print_err( $state, "Warning! lstat(\"$src\") failed", 2);
		return (0);
	}

	# CREATE THE SYMLINK
	# This is done in two steps:
	# Reading/dereferencing the link, and creating a new one
	#
	# Why not just hard link the symlink?
	# see http://www.rsnapshot.org/security/2005/001.html
	# and also msgid <5036B23B.3000606@scubaninja.com> on
	# rsnapshot-discuss, on 2012-08-23
	#
	# Step 1: READ THE LINK
	if (($state->verbose > 4) or ($state->loglevel > 4)) {
		my $cmd_string = "readlink(\"$src\")\n";

		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
		}
	}
	$link_deref_path = readlink("$src");
	if (!defined($link_deref_path)) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not readlink(\"$src\")", 2);
		return (0);
	}
	#
	# Step 2: RECREATE THE LINK
	if (($state->verbose > 4) or ($state->loglevel > 4)) {
		my $cmd_string = "symlink(\"$link_deref_path\", \"$dest\")\n";

		if ($state->verbose > 4) {
			Rsnapshot::Display::print_cmd( $state, $cmd_string);
		}
		elsif ($state->loglevel > 4) {
			Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
		}
	}
	$result = symlink("$link_deref_path", "$dest");
	if (0 == $result) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not symlink(\"$link_deref_path\"), \"$dest\")", 2);
		return (0);
	}

	# CHOWN DEST (if root)
	if (0 == $<) {

		# make sure the symlink even exists
		if (-e "$dest") {

			# print and/or log this if necessary
			if (($state->verbose > 4) or ($state->loglevel > 4)) {
				my $cmd_string = "safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");";

				if ($state->verbose > 4) {
					Rsnapshot::Display::print_cmd( $state, $cmd_string);
				}
				elsif ($state->loglevel > 4) {
					Rsnapshot::Log::log_msg( $state, $cmd_string, 4);
				}
			}

			$result = safe_chown( $state, $st->uid, $st->gid, "$dest");

			if (0 == $result) {
				Rsnapshot::Log::print_err( $state, "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\")", 2);
				return (0);
			}
		}
	}

	return (1);
}

sub _chown_dest_if_root {
	my $state = shift(@_);
	my ( $dest, $st ) = @_;

	# only root may chown, and only an existing path can be chowned
	return unless 0 == $<;
	return unless -e "$dest";

	_trace_call( $state,  "safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");" );

	if ( 0 == safe_chown( $state,  $st->uid, $st->gid, "$dest" ) ) {
		Rsnapshot::Log::print_err( $state,  "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\")", 2 );
		return (0);
	}

	return;
}

sub cp_al {
	my $state = shift(@_);
	my $config = $state->config;
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $result = 0;

	# use gnu cp if we have it
	if (defined($config->{'cmd_cp'})) {
		$result = gnu_cp_al( $state, "$src", "$dest");

	}

	# fall back to the built-in native perl replacement, followed by an rsync clean-up step
	else {

		# native cp -al
		$result = native_cp_al( $state, "$src", "$dest");
		if (1 != $result) {
			return ($result);
		}

		# rsync clean-up
		$result = rsync_cleanup_after_native_cp_al( $state, "$src", "$dest");
	}

	return ($result);
}

sub gnu_cp_al {
	my $state = shift(@_);
	my $config = $state->config;
	my $src    = shift(@_);
	my $dest   = shift(@_);
	my $result = 0;
	my $status;

	# make sure we were passed two arguments
	if (!defined($src))  { return (0); }
	if (!defined($dest)) { return (0); }

	# remove trailing slashes (for newer versions of GNU cp)
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	if (!-d "$src") {
		Rsnapshot::Log::print_err( $state, "gnu_cp_al() needs a valid directory as an argument", 2);
		return (0);
	}

	# make the system call to GNU cp
	$result = Rsnapshot::Command::run( $config->{'cmd_cp'}, [ '-al', $src, $dest ], {} );
	if ($result != 0) {
		$status = $result >> 8;
		Rsnapshot::Log::print_err( $state, "$config->{'cmd_cp'} -al $src $dest failed (result $result, exit status $status).", 2);
		if (test_cp_al( $state, ) > 0) {
			Rsnapshot::Log::print_err( $state, "Perhaps your cp does not support -al options?", 2);
		}
		return (0);
	}

	return (1);
}

sub test_cp_al {
	my $state = shift(@_);
	my $config = $state->config;
	my $s = "$config->{'snapshot_root'}/cp_al1";
	my $d = "$config->{'snapshot_root'}/cp_al2";
	my $result;

	-d $s || mkdir($s) || return (-1);
	open(TT1, ">>$s/tt1") || return (-1);
	close(TT1) || return (-1);
	$result = Rsnapshot::Command::run( $config->{'cmd_cp'}, [ '-al', $s, $d ], {} );
	if ($result != 0) {
		return (1);
	}
	unlink("$d/tt1");
	unlink("$s/tt1");
	rmdir($d);
	rmdir($s);
	return (0);
}

sub display_cp_al {
	my $state = shift(@_);
	my $config = $state->config;
	my $src  = shift(@_);
	my $dest = shift(@_);

	# remove trailing slashes (for newer versions of GNU cp)
	$src  = Rsnapshot::Path::remove_trailing_slash($src);
	$dest = Rsnapshot::Path::remove_trailing_slash($dest);

	if (!defined($src))  { Rsnapshot::Exit::bail( $state, 'src not defined in display_cp_al()'); }
	if (!defined($dest)) { Rsnapshot::Exit::bail( $state, 'dest not defined in display_cp_al()'); }

	if (defined($config->{'cmd_cp'})) {
		Rsnapshot::Display::print_cmd( $state, "$config->{'cmd_cp'} -al $src $dest");
	}
	else {
		Rsnapshot::Display::print_cmd( $state, "native_cp_al(\"$src\", \"$dest\")");
	}
}

sub rm_rf {
	my $state = shift(@_);
	my $config = $state->config;
	my $path   = shift(@_);
	my $result = 0;

	# make sure we were passed an argument
	if (!defined($path)) { return (0); }

	# extra bonus safety feature!
	# confirm that whatever we're deleting must be inside the snapshot_root
	if (index($path, $config->{'snapshot_root'}) != 0) {
		Rsnapshot::Exit::bail( $state, "rm_rf() tried to delete something outside of $config->{'snapshot_root'}! Quitting now!");
	}

	# use the rm command if we have it
	if (defined($config->{'cmd_rm'})) {
		$result = cmd_rm_rf( $state, "$path");

	}

	# fall back on rmtree()
	else {

		# remove trailing slash just in case
		$path =~ s/\/$//;
		$result = rmtree("$path", 0, 0);
	}

	return ($result);
}

sub cmd_rm_rf {
	my $state = shift(@_);
	my $config = $state->config;
	my $path   = shift(@_);
	my $result = 0;

	# make sure we were passed an argument
	if (!defined($path)) { return (0); }

	if (!-e "$path") {
		Rsnapshot::Log::print_err( $state, "cmd_rm_rf() needs a valid file path as an argument", 2);
		return (0);
	}

	# make the system call to /bin/rm
	$result = Rsnapshot::Command::run( $config->{'cmd_rm'}, [ '-rf', $path ], {} );
	if ($result != 0) {
		Rsnapshot::Log::print_err( $state, "Warning! $config->{'cmd_rm'} failed.", 2);
		return (0);
	}

	return (1);
}

sub display_rm_rf {
	my $state = shift(@_);
	my $config = $state->config;
	my $path = shift(@_);

	if (!defined($path)) { Rsnapshot::Exit::bail( $state, 'display_rm_rf() requires an argument'); }

	if (defined($config->{'cmd_rm'})) {
		Rsnapshot::Display::print_cmd( $state, "$config->{'cmd_rm'} -rf $path");
	}
	else {
		Rsnapshot::Display::print_cmd( $state, "rm -rf $path");
	}
}

sub safe_rename {
	my $state = shift(@_);
	my $src  = shift(@_);
	my $dest = shift(@_);

	my $st;
	my $retval;
	my $result;

	# validate src and dest paths
	if (!defined($src)) {
		Rsnapshot::Log::print_err( $state, "safe_rename() needs a valid source file path as an argument", 2);
		return (0);
	}
	if (!defined($dest)) {
		Rsnapshot::Log::print_err( $state, "safe_rename() needs a valid destination file path as an argument", 2);
		return (0);
	}

	# stat file before rename
	$st = stat($src);
	if (!defined($st)) {
		Rsnapshot::Log::print_err( $state, "Could not stat() \"$src\"", 2);
		return (0);
	}

	# rename the file
	$retval = rename("$src", "$dest");
	if (1 != $retval) {
		Rsnapshot::Log::print_err( $state, "Could not rename(\"$src\", \"$dest\")", 2);
		return (0);
	}

	# give it back the old mtime and atime values
	$result = utime($st->atime, $st->mtime, "$dest");
	if (!defined($result)) {
		Rsnapshot::Log::print_err( $state, "Could not utime( $st->atime, $st->mtime, \"$dest\")", 2);
		return (0);
	}

	# if we made it this far, it must have worked
	return (1);
}

sub file_diff {
	my $state = shift(@_);
	my $file1  = shift(@_);
	my $file2  = shift(@_);
	my $st1    = undef;
	my $st2    = undef;
	my $buf1   = undef;
	my $buf2   = undef;
	my $result = undef;

	# number of bytes to read at once
	my $BUFSIZE = 16384;

	# boolean file comparison flag. assume they're the same.
	my $is_different = 0;

	if (!-r "$file1") { return (undef); }
	if (!-r "$file2") { return (undef); }

	# CHECK FILE SIZES FIRST
	$st1 = lstat("$file1");
	$st2 = lstat("$file2");

	if (!defined($st1)) { return (undef); }
	if (!defined($st2)) { return (undef); }

	# if the files aren't even the same size, they can't possibly be the same.
	# don't waste time comparing them more intensively
	if ($st1->size != $st2->size) {
		return (1);
	}

	# ok, we're still here.
	# that means we have to compare files one chunk at a time

	# open both files
	$result = open(FILE1, "$file1");
	if (!defined($result)) {
		return (undef);
	}
	$result = open(FILE2, "$file2");
	if (!defined($result)) {
		close(FILE1);
		return (undef);
	}

	# compare files
	while (read(FILE1, $buf1, $BUFSIZE) && read(FILE2, $buf2, $BUFSIZE)) {

		# exit this loop as soon as possible
		if ($buf1 ne $buf2) {
			$is_different = 1;
			last;
		}
	}

	# close both files
	$result = close(FILE2);
	if (!defined($result)) {
		close(FILE1);
		return (undef);
	}
	$result = close(FILE1);
	if (!defined($result)) {
		return (undef);
	}

	# return our findings
	return ($is_different);
}

sub safe_chown {
	my $state = shift(@_);
	my $uid      = shift(@_);
	my $gid      = shift(@_);
	my $filepath = shift(@_);

	my $result = undef;

	if (!defined($uid) or !defined($gid) or !defined($filepath)) {
		Rsnapshot::Log::print_err( $state, "safe_chown() needs uid, gid, and filepath", 2);
		return (0);
	}
	if (!-e "$filepath") {
		Rsnapshot::Log::print_err( $state, "safe_chown() needs a valid filepath (not \"$filepath\")", 2);
		return (0);
	}

	$result = lchown($uid, $gid, "$filepath");
	if (!defined($result)) {
		return (0);
	}

	return (1);
}

sub get_retval {
	my $state = shift(@_);
	my $retval = shift(@_);

	if (!defined($retval)) {
		Rsnapshot::Exit::bail( $state, 'get_retval() was not passed a value');
	}
	if ($retval !~ m/^\d+$/) {
		Rsnapshot::Exit::bail( $state, "get_retval() was passed $retval, a number is required");
	}

	if ($retval & 0x7f) {
		return (128 + ($retval & 0x7f));
	}

	return ($retval >> 8);
}

1;
