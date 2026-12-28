package Rsnapshot::Backup::Copy::Link;
use Agentic::Strict;
use File::stat;
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();
use Rsnapshot::Backup::Copy ();
use Rsnapshot::Backup::Copy::Sync ();

our $VERSION = '0.01';

# Symlink creation for the copy path: read the link, recreate it, chown the result.

sub copy_symlink {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $dest   = shift(@_);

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
	my $st = lstat("$src");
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

	# Step 1: READ THE LINK
	Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "readlink(\"$src\")\n" );

	my $link_deref_path = readlink("$src");
	if (!defined($link_deref_path)) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not readlink(\"$src\")", 2);
		return (0);
	}

	# Step 2: RECREATE THE LINK
	Rsnapshot::Backup::Copy::Sync::_trace_call( $state, "symlink(\"$link_deref_path\", \"$dest\")\n" );

	if (0 == symlink("$link_deref_path", "$dest")) {
		Rsnapshot::Log::print_err( $state, "Warning! Could not symlink(\"$link_deref_path\"), \"$dest\")", 2);
		return (0);
	}

	# CHOWN DEST (if root)
	return (0) if defined( _chown_dest_if_root( $state, "$dest", $st ) );

	return (1);
}

sub _chown_dest_if_root {
	my $state = shift(@_);
	my ( $dest, $st ) = @_;

	# only root may chown, and only an existing path can be chowned
	return unless 0 == $<;
	return unless -e "$dest";

	Rsnapshot::Backup::Copy::Sync::_trace_call( $state,  "safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\");" );

	if ( 0 == Rsnapshot::Backup::Copy::safe_chown( $state,  $st->uid, $st->gid, "$dest" ) ) {
		Rsnapshot::Log::print_err( $state,  "Warning! Could not safe_chown(" . $st->uid . ", " . $st->gid . ", \"$dest\")", 2 );
		return (0);
	}

	return;
}

1;
