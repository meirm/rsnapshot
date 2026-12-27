package Rsnapshot::Value;
use Agentic::Strict;
use Agentic::Contract;
use Types::Standard qw(Maybe Int Optional ScalarRef Str);

our $VERSION = '0.01';

# Pure predicates over configuration values: 1 yes, 0 no, undef for undef.

# accepts a loglevel
# returns 1 if it's valid, 0 otherwise
fun is_valid_loglevel => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $value = shift(@_);

		if (!defined($value)) { return (0); }

		if ($value =~ m/^\d$/) {
			if (($value >= 1) && ($value <= 5)) {
				return (1);
			}
		}

		return (0);
    },
);

# accepts a positive number formatted as string
# returns 1 if it's valid, 0 otherwise
fun is_valid_rsync_numtries => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $value = shift(@_);
		if (!defined($value)) { return (0); }

		if ($value =~ m/^\d+$/) {
			if (($value >= 1)) {
				return (1);
			}
		}
    },
);

# accepts one argument
# checks if argument is a integer
# returns 1 on success, 0 on failure
fun is_integer => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $var = shift(@_);

		if (!defined($var))   { return (0); }
		if ($var !~ m/^\d+$/) { return (0); }

		return (1);
    },
);

# accepts one argument
# checks to see if that argument is set to 1 or 0
# returns 1 on success, 0 on failure
fun is_boolean => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $var = shift(@_);

		if (!defined($var))   { return (0); }
		if ($var !~ m/^\d+$/) { return (0); }

		if (1 == $var) { return (1); }
		if (0 == $var) { return (1); }

		return (0);
    },
);

# accepts string
# returns 1 if it is a comment line (beginning with #)
# returns 0 otherwise
fun is_comment => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $str = shift(@_);

		if (!defined($str)) { return (undef); }
		if ($str =~ m/^#/)  { return (1); }
		return (0);
    },
);

# accepts string
# returns 1 if it is blank, or just pure white space
# returns 0 otherwise
fun is_blank => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $str = shift(@_);

		if (!defined($str)) { return (undef); }
		if ($str !~ m/\S/)  { return (1); }
		return (0);
    },
);

# accepts proposed list for rsync_short_args
# makes sure that rsync_short_args is in the format '-abcde'
# (not '-a -b' or '-ab c', etc)
# returns 1 if it's OK, or 0 otherwise
fun is_valid_rsync_short_args => (
    args    => [ Maybe [Str] ],
    returns => Optional [Int],
    code    => sub {
		my $rsync_short_args = shift(@_);

		if (!defined($rsync_short_args)) { return (0); }

		# no blank space allowed
		if ($rsync_short_args =~ m/\s/) { return (0); }

		# first character must be a dash, followed by alphanumeric characters
		if ($rsync_short_args !~ m/^\-{1,1}\w+$/) { return (0); }

		return (1);
    },
);

1;
