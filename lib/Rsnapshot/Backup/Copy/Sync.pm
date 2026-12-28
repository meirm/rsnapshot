package Rsnapshot::Backup::Copy::Sync;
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
use Rsnapshot::Backup::Copy::Link ();

our $VERSION = '0.01';

# The recursive copy that keeps a destination tree in step with a source tree:
# sync_if_different() and the cp/rm primitives it recurses through.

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
		if ( !Rsnapshot::Backup::Copy::safe_chown( $state,  $st->uid, $st->gid, "$dest" ) ) {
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
		elsif ( 0 == Rsnapshot::Backup::Copy::rm_rf( $state, "$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Could not rm_rf(\"$dest/$node\")", 2);
			return 1;
		}
	}

	if ( 0 == Rsnapshot::Backup::Copy::Link::copy_symlink( $state,  "$src/$node", "$dest/$node" ) ) {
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
		if ( 0 == Rsnapshot::Backup::Copy::rm_rf( $state, "$dest/$node") ) {
			Rsnapshot::Log::print_err( $state, "Could not rm_rf(\"$dest/$node\")", 2);
			return 0;
		}
	}

	if ( -e "$dest/$node" ) {
		# identical files are left alone; different ones are replaced by a link
		return 1 if 1 != Rsnapshot::Backup::Copy::file_diff( $state,  "$src/$node", "$dest/$node" );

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
			if ( 0 == Rsnapshot::Backup::Copy::rm_rf( $state, "$dest/$node") ) {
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

	if ( 0 == Rsnapshot::Backup::Copy::rm_rf( $state, "$dest/$node") ) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not delete \"$dest/$node\"", 2);
	}

	return;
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

1;
