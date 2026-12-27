package Rsnapshot::Display;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Log ();

our $VERSION = '0.01';

# Command lines and dates: how rsnapshot shows what it is about to do.

sub print_cmd {
	my $state = shift(@_);

	# take all arguments and make them into one string
	my $str = join(' ', @_);

	if (!defined($str)) { return (undef); }

	# remove newline and consolidate spaces
	chomp($str);
	$str =~ s/\s+/ /g;

	# write to log (level 3 is where we start showing commands)
	Rsnapshot::Log::log_msg( $state, $str, 3 );

	if (!defined($state->verbose) or ($state->verbose >= 3)) {
		print wrap_cmd($str), "\n";
	}
}

sub wrap_cmd {
	my ( $str, $colmax, $indent ) = @_;

	$colmax //= 76;
	$indent //= 4;

	my @tokens = split( /\s+/, $str );
	return '' unless @tokens;

	my $outstr = shift(@tokens);
	my $chars  = length($outstr) + 1;    # the space after it counts too
	$outstr .= ' ' if @tokens;

	for my $token (@tokens) {
		$chars += length($token) + 1;

		if ( $chars > $colmax ) {
			$outstr .= "\\\n" . ( ' ' x $indent );
			$chars = $indent + length($token);
		}

		$outstr .= $token . ' ';
	}

	return $outstr;
}

sub get_current_date {

	# localtime() gives us an array with these elements:
	# 0 = seconds
	# 1 = minutes
	# 2 = hours
	# 3 = day of month
	# 4 = month + 1
	# 5 = year + 1900

	# example date format (ISO 8601)
	# 2012-04-24T22:30:13 (used to be 28/Feb/2004:23:45:59, like Apache)
	my @fields = localtime(time());

	return sprintf(
		"%04i-%02i-%02iT%02i:%02i:%02i",
		$fields[5] + 1900,
		$fields[4] + 1,
		$fields[3], $fields[2], $fields[1], $fields[0]
	);
}

1;
