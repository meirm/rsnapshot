package Rsnapshot::Path;
use Agentic::Strict;
use Agentic::Contract;
use Types::Standard qw(Maybe Int Optional ScalarRef Str);

our $VERSION = '0.01';

# Pure helpers and predicates over paths: no I/O, no globals.

# accepts path
# returns 1 if it's a valid ssh path
# returns 0 otherwise
fun is_ssh_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }

		# make sure we don't have leading/trailing spaces
		if ($path =~ m/^\s/) { return (undef); }
		if ($path =~ m/\s$/) { return (undef); }

		# don't match paths that look like URIs (rsync://, etc.)
		if ($path =~ m,://,) { return (undef); }

		# must have [user@]host:[~.]/path syntax for ssh
		if ($path =~ m/^(.*?\@)?.*?:[~.]?\/.*$/) { return (1); }

		return (0);
    },
);

# accepts path
# returns 1 if it's a valid cwrsync server path (user@host::sharename)
# return 0 otherwise
fun is_cwrsync_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);
		if (!defined($path))       { return (undef); }
		if ($path =~ m/^[^\/]+::/) { return (1); }

		return (0);
    },
);

# accepts path
# returns 1 if it's a syntactically valid anonymous rsync path
# returns 0 otherwise
fun is_anon_rsync_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path))            { return (undef); }
		if ($path =~ m/^rsync:\/\/.*$/) { return (1); }

		return (0);
    },
);

# accepts path
# returns 1 if it's a syntactically valid LVM path
# returns 0 otherwise
fun is_linux_lvm_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path))        { return (undef); }
		if ($path =~ m|^lvm://.*$|) { return (1); }

		return (0);
    },
);

# accepts path
# returns 1 if it's a real absolute path that currently exists
# returns 0 otherwise
fun is_real_local_abs_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }
		if (1 == is_valid_local_abs_path($path)) {

			# check for symlinks first, since they might not link to a real file
			if ((-l "$path") or (-e "$path")) {
				return (1);
			}
		}

		return (0);
    },
);

# accepts path
# returns 1 if it's a syntactically valid absolute path
# returns 0 otherwise
fun is_valid_local_abs_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }
		if ($path =~ m/^\//) {
			if (0 == is_directory_traversal($path)) {
				return (1);
			}
		}

		return (0);
    },
);

# accepts path
# returns 1 if it's a syntactically valid non-absolute (relative) path
# returns 0 otherwise
# does not check for directory traversal, since we want to use
# a different error message if there is ".." in the path
fun is_valid_local_non_abs_path => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (0); }
		if ($path =~ m/^\//) {
			return (0);    # Absolute path => bad
		}

		if ($path =~ m/^\S/) {
			return (1);    # Starts with a non-whitespace => good
		}
		else {
			return (0);    # Empty or starts with whitespace => bad
		}
    },
);

# accepts path
# returns 1 if it's a directory traversal attempt
# returns 0 if it's safe
fun is_directory_traversal => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }

		# /..
		if ($path =~ m/\/\.\./) { return (1); }

		# ../
		if ($path =~ m/\.\.\//) { return (1); }
		return (0);
    },
);

# accepts path
# returns 1 if it's a file (doesn't have a trailing slash)
# returns 0 otherwise
fun is_file => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }

		if ($path !~ m/\/$/o) {
			return (1);
		}

		return (0);
    },
);

# accepts path
# returns 1 if it's a directory (has a trailing slash)
# returns 0 otherwise
fun is_directory => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $path = shift(@_);

		if (!defined($path)) { return (undef); }

		if ($path =~ m/\/$/o) {
			return (1);
		}

		return (0);
    },
);

# accepts a string with a script file and optional arguments
# returns 1 if it the script file exists, is executable and has absolute path.
# returns 0 otherwise
fun is_valid_script => (
    args    => [ Maybe [Str], Optional [ScalarRef] ],
    returns => Optional [Int],
    code    => sub {
		my $full_script = shift(@_);    # script to run (including args)
		my $script_ref  = shift(@_);    # reference to script file name
		my $script;                     # script file (no args)
		my @script_argv;                # all script arguments

		# get the base name of the script, not counting any arguments to it
		@script_argv = split(/\s+/, $full_script);
		$script      = $script_argv[0];
		$$script_ref = $script if defined $script_ref;    # Output $script in case caller wants it

		# make sure script exists and is executable
		if (-f "$script" && -x "$script" && is_real_local_abs_path($script)) {
			return 1;
		}
		return 0;
    },
);

# accepts string
# removes trailing slash, returns the string
fun remove_trailing_slash => (
    args    => [ Maybe [Str] ],
    returns => Optional [Str],
    code    => sub {
		my $str = shift(@_);

		# it's not a trailing slash if it's the root filesystem
		if ($str eq '/') { return ($str); }

		# it's not a trailing slash if it's a remote root filesystem
		if ($str =~ m%:/$%) { return ($str); }

		$str =~ s/\/+$//;

		return ($str);
    },
);

# accepts string
# partially normalizes file path intended to be prefixed with some other path (such as backup dest)
# does not handle symlinks or '..'
fun normalize_dest_file_path_part => (
    args    => [ Maybe [Str] ],
    returns => Optional [Str],
    code    => sub {
	  my $str = shift(@_);
	  # it's not a trailing slash if it's the root filesystem
	  if ($str eq '/') { return ($str); }
	  $str =~ s/^\.\/|\/\.\/|\.$/\//g;
	  $str =~ s/\/+/\//g;
	  return ($str);
    },
);

# accepts a file permission number from $st->mode (e.g., 33188)
# returns a "normal" file permission number (e.g., 644)
# do the appropriate bit shifting to get a "normal" UNIX file permission mode
fun get_perms => (
    args    => [ Maybe [Int] ],
    returns => Optional [Str],
    code    => sub {
		my $raw_mode = shift(@_);

		if (!defined($raw_mode)) { return (undef); }

		# a lot of voodoo for just one line
		# http://www.perlmonks.org/index.pl?node_id=159906
		my $mode = sprintf("%04o", ($raw_mode & 07777));

		return ($mode);
    },
);

1;
