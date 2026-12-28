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
use Rsnapshot::Backup::Copy::Native ();

our $VERSION = '0.01';

# The copying half of a backup: the cp -al/gnu cp entry points, rm -rf, safe
# rename, file_diff and the helpers around them.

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
		$result = Rsnapshot::Backup::Copy::Native::native_cp_al( $state, "$src", "$dest");
		if (1 != $result) {
			return ($result);
		}

		# rsync clean-up
		$result = Rsnapshot::Backup::Copy::Native::rsync_cleanup_after_native_cp_al( $state, "$src", "$dest");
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
