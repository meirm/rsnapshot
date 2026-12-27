package Rsnapshot::Command;
use Agentic::Strict '-static' => 0;    # the single audited module that spawns processes
use Agentic::Contract;
use Types::Standard qw(Str Int ArrayRef HashRef Optional);
use Rsnapshot::State ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();

our $VERSION = '0.01';

# This module is the only place in rsnapshot that starts a process.
# Everything else calls run() or shell(), so the rules are checkable in one
# place instead of at each of the 13 call sites that used to call system():
#
#   * run()   takes a program and an argument list. No shell, no word
#             splitting, no quoting to get wrong. This is what every command
#             assembled from config values (rsync, cp, rm, du, lvcreate,
#             mount, logger, rsnapshot-diff) must use.
#   * shell() takes a command line and runs it through /bin/sh -c. It exists
#             for the two config directives that are documented as shell
#             command lines (cmd_preexec, cmd_postexec) and for backup_script
#             entries, which may carry arguments. Each call is explicit.
#
# Both return the raw wait status, exactly like system(), so existing
# comparisons against 0 and existing get_retval() shifts keep working.

# run( $program, \@args, \%opts ) -> wait status
#   opts: stdout_null => 1   redirect the child's stdout to /dev/null
#         stderr_null => 1   redirect the child's stderr to /dev/null
fun run => (
    args    => [ Str, ArrayRef [Str], Optional [HashRef] ],
    returns => Int,
    code    => sub ($program, $args, $opts) {
        my $pid = fork();
        return -1 unless defined $pid;

        if ( !$pid ) {
            _redirect( $opts || {} );
            exec { $program } $program, @$args or _exit_child(127);
        }

        waitpid $pid, 0;
        return $?;
    },
);

# shell( $command_line, \%opts ) -> wait status
fun shell => (
    args    => [ Str, Optional [HashRef] ],
    returns => Int,
    code    => sub ($command, $opts) {
        my $pid = fork();
        return -1 unless defined $pid;

        if ( !$pid ) {
            _redirect( $opts || {} );
            exec { '/bin/sh' } '/bin/sh', '-c', $command or _exit_child(127);
        }

        waitpid $pid, 0;
        return $?;
    },
);

sub _redirect {
    my $opts = shift;

    if ( $opts->{stdout_null} ) {
        open STDOUT, '>', '/dev/null' or _exit_child(126);
    }

    if ( $opts->{stderr_null} ) {
        open STDERR, '>&', \*STDOUT or _exit_child(126);
    }

    return;
}

sub _exit_child {
    my $code = shift;
    require POSIX;
    POSIX::_exit($code);
}

sub split_long_args_with_quotes {
	my $state = shift(@_);
	my ($argname, $argvalue) = @_;
	my $inquotes = '';
	my @stack    = ('');
	for (my $i = 0; $i < length($argvalue); $i++) {
		my $thischar = substr($argvalue, $i, 1);

		# got whitespace and not in quotes? end this argument, start next
		if ($thischar =~ /\s/ && !$inquotes) {
			$#stack++;
			next;

			# not in quotes and got a quote? remember that we're in quotes
			# NB the unnecessary \ are to appease emacs
		}
		elsif ($thischar =~ /[\'\"]/ && !$inquotes) {
			$inquotes = $thischar;

			# in quotes and got a different quote? no nesting allowed
			#   more emacs appeasement
		}
		elsif ($thischar =~ /[\'\"]/ && $inquotes ne $thischar) {
			Rsnapshot::Log::print_err( $state, "Nested quotes not allowed in $argname", 1);
			Rsnapshot::Log::syslog_err( $state, "Nested quotes not allowed in $argname");
			exit(1);

			# in quotes and got a close quote
		}
		elsif ($thischar eq $inquotes) {
			$inquotes = '';
		}
		else {
			$stack[-1] .= $thischar;
		}
	}
	if ($inquotes) {
		Rsnapshot::Log::print_err( $state, "Unbalanced quotes in $argname", 1);
		Rsnapshot::Log::syslog_err( $state, "Unbalanced quotes in $argname");
		exit(1);
	}
	return @stack;
}

sub _run_cmd_stack {
	my $state = shift(@_);
	my ($stack, $opts) = @_;

	my @argv = @$stack;
	my $program = shift(@argv);

	return Rsnapshot::Command::run( $program, \@argv, $opts || {} );
}

1;

__END__

=head1 NAME

Rsnapshot::Command - the only place rsnapshot starts a process

=head1 SYNOPSIS

    use Rsnapshot::Command;

    my $status = Rsnapshot::Command::run( $config_vars{'cmd_rsync'},
        [ @rsync_args ], { stdout_null => 1 } );

    my $status = Rsnapshot::Command::shell( $config_vars{'cmd_preexec'} );

=head1 WHY

Every process call used to be written inline as C<system(...)> or
C<system(join " ", @cmd_stack, ">/dev/null")>. The string form sends the
command through a shell, so any argument containing a space, a quote or a
newline is reinterpreted; that is the root cause of several open rsnapshot
issues (rsync_long_args quoting, backup paths with spaces, filenames with
newlines).

C<run()> never uses a shell. C<shell()> does, and is limited to the two config
directives that are documented as shell command lines.

=head1 CONTRACTS

Both entry points check their arguments with L<Agentic::Contract>: a program
name and an argument list of strings, or a command line string. A configuration
value that is not a string fails at the boundary instead of being interpolated.

=cut
