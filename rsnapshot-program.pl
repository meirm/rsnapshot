#!@PERL@

########################################################################
#                                                                      #
# rsnapshot                                                            #
# by Nathan Rosenquist                                                 #
#                                                                      #
# The official rsnapshot website is located at                         #
# http://www.rsnapshot.org/                                            #
#                                                                      #
# Copyright (C) 2003-2005 Nathan Rosenquist                            #
#                                                                      #
# Portions Copyright (C) 2002-2006 Mike Rubel, Carl Wilhelm Soderstrom,#
# Ted Zlatanov, Carl Boe, Shane Liebling, Bharat Mediratta,            #
# Peter Palfrader, Nicolas Kaiser, David Cantrell, Chris Petersen,     #
# Robert Jackson, Justin Grote, David Keegel, Alan Batie               #
#                                                                      #
# rsnapshot comes with ABSOLUTELY NO WARRANTY.  This is free software, #
# and you may copy, distribute and/or modify it under the terms of     #
# the GNU GPL (version 2 or at your option any later version).         #
# See the GNU General Public License (in file: COPYING) for details.   #
#                                                                      #
# Based on code originally by Mike Rubel                               #
# http://www.mikerubel.org/computers/rsync_snapshots/                  #
#                                                                      #
########################################################################

# tabstops are set to 4 spaces
# in vi, do: set ts=4 sw=4

########################################
###         STANDARD MODULES         ###
########################################

require 5.012000; # first version where POSIX::lchown is documented
use strict;
use warnings;

use FindBin ();                          # locate lib/ next to this script
use lib "$FindBin::RealBin/lib";         # Rsnapshot::* modules, Agentic::* guard rails
use Rsnapshot::Command;                  # the only place that spawns processes
use Rsnapshot::Value;                    # pure config value predicates
use Rsnapshot::Path;                     # pure path helpers and predicates
use Rsnapshot::Config::Commands;         # the cmd_* directives as a table
use Rsnapshot::State;                    # shared run state
use Rsnapshot::Log;                      # output, logfile, syslog
use Rsnapshot::Config::Error;            # config_err
use Rsnapshot::Config::Parser;           # parse_config_file
use Rsnapshot::Config::Options;          # per-backup-point options
use Rsnapshot::Config::Upgrade;          # upgrade-config-file
use Rsnapshot::Lock;                     # the lockfile
use Rsnapshot::Diff;                     # diff and du
use Rsnapshot::Backup::Rsync;            # rsync argument list and run
use Rsnapshot::Backup::Copy;             # cp -al, hard links, rm -rf
use Rsnapshot::Rotate;                   # intervals and rotation
use Rsnapshot::Script;                   # preexec/postexec and backup_script
use Rsnapshot::Exit;                     # bail and the exit paths
use Rsnapshot::Display;                  # command lines and dates

use DirHandle;                 # DirHandle()
use Cwd;                       # cwd()
use Getopt::Std;               # getopts()
use File::Path;                # mkpath(), rmtree()
use File::stat;                # stat(), lstat()
use POSIX qw(locale_h lchown); # setlocale(), lchown()
use Fcntl;                     # sysopen()
use IO::File;                  # recursive open in parse_config_file
use IPC::Open3 qw(open3);      # open rsync with error output
use IO::Handle;                # handle autoflush for rsync-output

########################################
###     DECLARE GLOBAL VARIABLES     ###
########################################

# turn off buffering
$| = 1;

# version of rsnapshot
my $VERSION = '@VERSION@';

# command or interval to execute (first cmd line arg)
my $cmd;

# default configuration file
my $config_file;

# hash to hold variables from the configuration file
my %config_vars;

# array of hash_refs containing the destination backup point
# and either a source dir or a script to run
my @backup_points;

# array of backup points to rollback, in the event of failure
my @rollback_points;

# "intervals" are user defined time periods (e.g., alpha, beta)
# this array holds hash_refs containing the name of the interval,
# and the number of snapshots to keep of it
#
# NB, intervals and now called backup levels, and the config parameter
# is 'retain'

my @intervals;

# store interval data (mostly info about which one we're on, what was before, etc.)
# this is a convenient reference to some of the data from and metadata about @intervals
my $interval_data_ref;

# intervals can't have these values, because they're either taken by other commands
# or reserved for future use
my @reserved_words = qw(
  archive
  check-config-version
  configtest
  diff
  delete
  du
  get-latest-snapshot
  help
  history
  list
  print-config
  restore
  rollback
  sync
  upgrade-config-file
  version
  version-only
);

# global flags that change the outcome of the program,
# and are configurable by both cmd line and config flags
#
my $test                   = 0;    # turn verbose on, but don't execute
                                   # any filesystem commands
my $do_configtest          = 0;    # parse config file and exit
my $one_fs                 = 0;    # one file system (don't cross
                                   # partitions within a backup point)
my $link_dest              = 0;    # use the --link-dest option to rsync
my $stop_on_stale_lockfile = 0;    # stop if there is a stale lockfile

# how much noise should we make? the default is 2
#
#	0	Absolutely quiet (reserved, but not implemented)
#	1	Don't display warnings about FIFOs and special files
#	2	Default (errors only)
#	3	Verbose (show shell commands and equivalents)
#	4	Extra verbose messages (individual actions inside some subroutines, output from rsync)
#	5	Debug
#
# define verbose and loglevel
my $verbose  = undef;
my $loglevel = undef;

# set defaults for verbose and loglevel
my $default_verbose  = 2;
my $default_loglevel = 3;

# assume the config file is valid until we find an error
my $config_perfect = 1;

# exit code for rsnapshot
my $exit_code = 0;

# global defaults for external programs
my $default_rsync_short_args = '-a';
my $default_rsync_long_args  = '--delete --numeric-ids --relative --delete-excluded';
my $default_ssh_args         = undef;
my $default_du_args          = '-csh';

# set default for use_lazy_deletes
my $use_lazy_deletes = 0;    # do not delete the oldest archive until after backup

# set default for number of tries
my $rsync_numtries = 1;      # by default, try once

# set default wait time between tries
my $rsync_wait_between_tries = 0;      # by default, don't wait

# exactly how the program was called, with all arguments
# this is set before getopts() modifies @ARGV
my $run_string = "$0 " . join(' ', @ARGV);

# if we have any errors, we print the run string once, at the top of the list
my $have_printed_run_string = 0;

# run state shared with the library modules (Rsnapshot::State holds references
# to these variables, so there is still exactly one copy of each value)


# pre-buffer the include/exclude parameter flags
# local to parse_config_file and validate_config_file
my $rsync_include_args      = undef;
my $rsync_include_file_args = undef;


# hash used to register traps and execute in bail
my %traps;

my $state = Rsnapshot::State->new(
	{
		config                  => \%config_vars,
		verbose                 => \$verbose,
		loglevel                => \$loglevel,
		run_string              => \$run_string,
		have_printed_run_string => \$have_printed_run_string,
		exit_code               => \$exit_code,
		test                    => \$test,
		config_perfect          => \$config_perfect,
		do_configtest           => \$do_configtest,
		config_file             => \$config_file,
		cmd                     => \$cmd,
		rsync_include_args      => \$rsync_include_args,
		rsync_include_file_args => \$rsync_include_file_args,
		rsync_numtries          => \$rsync_numtries,
		rsync_wait_between_tries => \$rsync_wait_between_tries,
		stop_on_stale_lockfile  => \$stop_on_stale_lockfile,
		use_lazy_deletes        => \$use_lazy_deletes,
		one_fs                  => \$one_fs,
		link_dest               => \$link_dest,
		default_ssh_args        => \$default_ssh_args,
		default_rsync_long_args => \$default_rsync_long_args,
		default_rsync_short_args => \$default_rsync_short_args,
		default_du_args         => \$default_du_args,
		intervals               => \@intervals,
		backup_points           => \@backup_points,
		reserved_words          => \@reserved_words,
		rollback_points         => \@rollback_points,
		traps                   => \%traps,
	}
);
$traps{"linux_lvm_snapshot"}   = 0;
$traps{"linux_lvm_mountpoint"} = 0;

########################################
###         SIGNAL HANDLERS          ###
########################################

# shut down gracefully if necessary
$SIG{'HUP'}  = 'IGNORE';
$SIG{'INT'}  = sub { Rsnapshot::Exit::bail( $state, 'rsnapshot was sent INT signal... cleaning up'); };
$SIG{'QUIT'} = sub { Rsnapshot::Exit::bail( $state, 'rsnapshot was sent QUIT signal... cleaning up'); };
$SIG{'ABRT'} = sub { Rsnapshot::Exit::bail( $state, 'rsnapshot was sent ABRT signal... cleaning up'); };
$SIG{'TERM'} = sub { Rsnapshot::Exit::bail( $state, 'rsnapshot was sent TERM signal... cleaning up'); };

# For a PIPE error, we dont want any more output so set $verbose less than 1.
$SIG{'PIPE'} = sub {
	$verbose = 0;
	Rsnapshot::Exit::bail( $state, 
		'rsnapshot was sent PIPE signal... Hint: if rsnapshot is running from cron, check that mail is installed on this system, or redirect stdout and stderr in cron job'
	);
};

my %CONFIG_DIRECTIVE = (
	backup => \&_cfg_directive_backup,
	backup_exec => \&_cfg_directive_backup_exec,
	backup_script => \&_cfg_directive_backup_script,
	config_version => \&_cfg_directive_config_version,
	du_args => \&_cfg_directive_du_args,
	exclude => \&_cfg_directive_exclude,
	exclude_file => \&_cfg_directive_exclude_file,
	include => \&_cfg_directive_include,
	include_conf => \&_cfg_directive_include_conf,
	include_file => \&_cfg_directive_include_file,
	interval => \&_cfg_directive_interval,
	link_dest => \&_cfg_directive_link_dest,
	lockfile => \&_cfg_directive_lockfile,
	logfile => \&_cfg_directive_logfile,
	loglevel => \&_cfg_directive_loglevel,
	no_create_root => \&_cfg_directive_no_create_root,
	one_fs => \&_cfg_directive_one_fs,
	rsync_long_args => \&_cfg_directive_rsync_long_args,
	rsync_numtries => \&_cfg_directive_rsync_numtries,
	rsync_short_args => \&_cfg_directive_rsync_short_args,
	rsync_wait_between_tries => \&_cfg_directive_rsync_wait_between_tries,
	snapshot_root => \&_cfg_directive_snapshot_root,
	ssh_args => \&_cfg_directive_ssh_args,
	stop_on_stale_lockfile => \&_cfg_directive_stop_on_stale_lockfile,
	sync_first => \&_cfg_directive_sync_first,
	use_lazy_deletes => \&_cfg_directive_use_lazy_deletes,
	verbose => \&_cfg_directive_verbose,
);

my @CMD_LINE_FLAG = (
	[ c => sub { $config_file = shift; } ],
	[ t => sub { $test = 1; $verbose = 3; } ],
	[ q => sub { $verbose = 1; } ],
	[ v => sub { $verbose = 3; } ],
	[ V => sub { $verbose = 4; } ],
	[ D => sub { $verbose = 5; } ],
	[ x => sub { $one_fs = 1; } ],
);

# what bail() must undo before exiting: an LVM snapshot that is mounted or was
# created, and the lockfile
Rsnapshot::Exit::set_cleanup(
	sub {
		my ($state) = @_;

		if ( 1 == $traps{'linux_lvm_mountpoint'} ) {
			$traps{'linux_lvm_mountpoint'} = 0;
			linux_lvm_unmount();
		}

		if ( 0 ne $traps{'linux_lvm_snapshot'} ) {
			my $tmp = $traps{'linux_lvm_snapshot'};
			$traps{'linux_lvm_snapshot'} = 0;
			linux_lvm_snapshot_del( linux_lvm_parseurl($tmp) );
		}

		Rsnapshot::Lock::remove_lockfile($state) if 0 == $stop_on_stale_lockfile;

		return;
	}
);

########################################
###      CORE PROGRAM STRUCTURE      ###
########################################

# what follows is a linear sequence of events.
# all of these subroutines will either succeed or terminate the program safely.

# figure out the path to the default config file (with autoconf we have to check)
# this sets $config_file to the full config file path
find_config_file();

# parse command line options
# (this can override $config_file, if the -c flag is used on the command line)
parse_cmd_line_opts();

# if we need to run a command that doesn't require fully parsing the config file, do it now (and exit)
if (!defined($cmd) or ((!$cmd) && ('0' ne $cmd))) {
	show_usage();
}
elsif ($cmd eq 'help') {
	show_help();
}
elsif ($cmd eq 'version') {
	show_version();
}
elsif ($cmd eq 'version-only') {
	show_version_only();
}
elsif ($cmd eq 'check-config-version') {
	Rsnapshot::Config::Upgrade::check_config_version( $state, );
}
elsif ($cmd eq 'upgrade-config-file') {
	Rsnapshot::Config::Upgrade::upgrade_config_file( $state, );
}

# if we're just doing a configtest, set that flag
if ($cmd eq 'configtest') {
	$do_configtest = 1;
}

# parse config file (if it exists), note: we can't parse a directory
if (defined($config_file) && (-r $config_file) && (!-d $config_file)) {

	# if there is a problem, this subroutine will exit the program and notify the user of the error
	Rsnapshot::Config::Parser::parse_config_file( $state, );
	validate_config_file();

}

# no config file found
else {

	# warn user and exit the program
	Rsnapshot::Exit::exit_no_config_file( $state, );
}

# if we're just doing a configtest, exit here with the results
if (1 == $do_configtest) {
	Rsnapshot::Exit::exit_configtest($state);
}

# if we're just using "du" or "rsnapshot-diff" to check the disk space, do it now (and exit)
# these commands are down here because they needs to know the contents of the config file
if ($cmd eq 'du') {
	Rsnapshot::Diff::show_disk_usage( $state, );
}
elsif ($cmd eq 'diff') {
	Rsnapshot::Diff::show_rsnapshot_diff( $state, );
}
elsif ($cmd eq 'get-latest-snapshot') {
	Rsnapshot::Rotate::show_latest_snapshot( $state, );
}

#
# IF WE GOT THIS FAR, PREPARE TO RUN A BACKUP
#

# log the beginning of this run
Rsnapshot::Log::log_startup( $state, );

# this is reported to fix some semi-obscure problems with rmtree()
set_posix_locale();

# if we're using a lockfile, try to add it
# (the program will bail if one exists and it's not stale)
Rsnapshot::Lock::add_lockfile( $state, );

# create snapshot_root if it doesn't exist (and no_create_root != 1)
Rsnapshot::Rotate::Dirs::create_snapshot_root( $state, );

# now chdir to the snapshot_root.
# note that this is needed because in the rare case that you do this ...
# sudo -u peon rsnapshot ... and are in a directory that 'peon' can't
# read, then some versions of GNU rm will later fail, as they try to
# lstat the cwd.  It's safe to chdir because all directories etc that
# we ever mention are absolute.
chdir($config_vars{'snapshot_root'});

# actually run the backup job
# $cmd should store the name of the interval we'll run against
Rsnapshot::Rotate::handle_interval( $state, $cmd);

# if we have a lockfile, remove it
# however, this will have already been done if use_lazy_deletes is turned
#   on, and there may be a lockfile from another process now in place,
#   so in that case don't just blindly delete!
Rsnapshot::Lock::remove_lockfile( $state, ) unless ($use_lazy_deletes);

# if we got this far, the program is done running
# write to the log and syslog with the status of the outcome
#
Rsnapshot::Exit::exit_with_status($state);

########################################
###           SUBROUTINES            ###
########################################

# concise usage information
# runs when rsnapshot is called with no arguments
# exits with an error condition
sub show_usage {
	print <<HERE;
rsnapshot $VERSION
Usage: rsnapshot [-vtxqVD] [-c cfgfile] [command] [args]
Type \"rsnapshot help\" or \"man rsnapshot\" for more information.
HERE

	exit(1);
}

# extended usage information
# runs when rsnapshot is called with "help" as an argument
# exits 0
sub show_help {
	print <<HERE;
rsnapshot $VERSION
Usage: rsnapshot [-vtxqVD] [-c cfgfile] [command] [args]
Type "man rsnapshot" for more information.

rsnapshot is a filesystem snapshot utility. It can take incremental
snapshots of local and remote filesystems for any number of machines.

rsnapshot comes with ABSOLUTELY NO WARRANTY.  This is free software,
and you are welcome to redistribute it under certain conditions.
See the GNU General Public License for details.

Options:
    -v verbose       - Show equivalent shell commands being executed.
    -t test          - Show verbose output, but don't touch anything.
                       This will be similar, but not always exactly the same
                       as the real output from a live run.
    -c [file]        - Specify alternate config file (-c /path/to/file)
    -q quiet         - Suppress non-fatal warnings.
    -V extra verbose - The same as -v, but with more detail.
    -D debug         - A firehose of diagnostic information.
    -x one_fs        - Don't cross filesystems (same as -x option to rsync).

Commands:
    [backuplevel]    - A backup level as defined in rsnapshot.conf.
    configtest       - Syntax check the config file.
    sync [dest]      - Sync files, without rotating. "sync_first" must be
                       enabled for this to work. If a full backup point
                       destination is given as an optional argument, only
                       those files will be synced.
    diff             - Front-end interface to the rsnapshot-diff program.
                       Accepts two optional arguments which can be either
                       filesystem paths or backup directories within the
                       snapshot_root (e.g., /etc/ beta.0/etc/). The default
                       is to compare the two most recent snapshots.
    du               - Show disk usage in the snapshot_root.
                       Accepts an optional destination path for comparison
                       across snapshots (e.g., localhost/home/user/foo).
    version          - Show the version number for rsnapshot.
    help             - Show this help message.
HERE

	exit(0);
}

# prints out the name and version
# exits 0
sub show_version {
	print "rsnapshot $VERSION\n";
	exit(0);
}

# prints only the version number
# this is "undocumented", just for use with some of the makefile targets
# exits 0
sub show_version_only {
	print "$VERSION\n";
	exit(0);
}

# For Getopt::Std
sub VERSION_MESSAGE {
	show_version;
}

# For Getopt::Std
sub HELP_MESSAGE {
	show_help;
}

# accepts no arguments
# sets the $config_file global variable
#
# this program works both "as-is" in the source tree, and when it has been parsed by autoconf for installation
# the variables with "@" symbols on both sides get replaced during ./configure
# this subroutine returns the correct path to the default config file
#
sub find_config_file {

	# autoconf variables (may have too many slashes)
	my $autoconf_sysconfdir = '@sysconfdir@';
	my $autoconf_prefix     = '@prefix@';
	my $default_config_file = '/etc/rsnapshot.conf';

	# consolidate multiple slashes
	$autoconf_sysconfdir =~ s/\/+/\//g;
	$autoconf_prefix =~ s/\/+/\//g;

	# remove trailing slashes
	$autoconf_sysconfdir =~ s/\/$//g;
	$autoconf_prefix =~ s/\/$//g;

	# if --sysconfdir was not set explicitly during ./configure, but we did use autoconf
	if ($autoconf_sysconfdir eq '${prefix}/etc') {
		$default_config_file = "$autoconf_prefix/etc/rsnapshot.conf";

		# if --sysconfdir was set explicitly at ./configure, overriding the --prefix setting
	}
	elsif ($autoconf_sysconfdir ne ('@' . 'sysconfdir' . '@')) {
		$default_config_file = "$autoconf_sysconfdir/rsnapshot.conf";
	}

	# set global variable
	$config_file = $default_config_file;
}

# accepts no args
# returns no args
# sets some global flag variables
# exits the program with an error if we were passed invalid options
# what each command line switch does to the global state, in the order the
# switches are applied (later switches win, e.g. -q after -t keeps verbose = 3)

sub parse_cmd_line_opts {
	my %opts;
	my $result = getopts( 'vtxqVDc:', \%opts );

	# make sure the config file is a readable file
	if ( defined( $opts{'c'} ) && !-r "$opts{'c'}" ) {
		print STDERR "File not found: $opts{'c'}\n";
		$result = undef;
	}

	# die if we don't understand all the flags
	if ( !defined($result) || ( 1 != $result ) ) {
		# getopts() has already printed "Unknown option: -X"
		print STDERR "Type \"rsnapshot help\" or \"man rsnapshot\" for more information.\n";
		exit(1);
	}

	$cmd = $ARGV[0];

	_cmd_line_check_extra_args();

	for my $entry (@CMD_LINE_FLAG) {
		my ( $flag, $apply ) = @$entry;
		next unless defined $opts{$flag};
		$apply->( $opts{$flag} );
	}

	return;
}

# switches must come before the command: report and die when they do not
sub _cmd_line_check_extra_args {
	return unless defined($cmd);
	return if $cmd eq 'du' || $cmd eq 'diff' || $cmd eq 'sync';
	return unless scalar(@ARGV) > 1;

	for ( my $i = 1; $i < scalar(@ARGV); $i++ ) {
		print STDERR "Unknown option: $ARGV[$i]\n";
		print STDERR "Please make sure all switches come before commands\n";
		print STDERR "(e.g., 'rsnapshot -v alpha', not 'rsnapshot alpha -v')\n";
		exit(1);
	}

	return;
}

# accepts an optional argument - no arg means to parse the default file,
#   if an arg is present parse that file instead
# returns no value
# this subroutine parses the config file (rsnapshot.conf)
#
# is this source usable given what the config declares?


# builds the record kept for one backup point, including the exclude that
# stops rsnapshot from backing up its own snapshot_root




























# joins continuation lines into $line and advances $file_line_num over them

# splits a config line on tabs; returns () after reporting the error when the
# line cannot be used



sub validate_config_file {
	####################################################################
	# SET SOME SENSIBLE DEFAULTS FOR VALUES THAT MAY NOT HAVE BEEN SET #
	####################################################################

	# if we didn't manage to get a verbose level yet, either through the config file
	# or the command line, use the default
	if (!defined($verbose)) {
		$verbose = $default_verbose;
	}

	# same for loglevel
	if (!defined($loglevel)) {
		$loglevel = $default_loglevel;
	}

	_validate_include_args();

	# NOW THAT THE CONFIG FILE HAS BEEN READ IN,  #
	# DO A SANITY CHECK ON THE DATA WE PULLED OUT #
	###############################################

	# SINS OF COMMISSION
	# (incorrect entries in config file)
	if (0 == $config_perfect) {
		Rsnapshot::Log::print_err( $state, "---------------------------------------------------------------------", 1);
		Rsnapshot::Log::print_err( $state, "Errors were found in $config_file,",                                    1);
		Rsnapshot::Log::print_err( $state, "rsnapshot can not continue. If you think an entry looks right, make",   1);
		Rsnapshot::Log::print_err( $state, "sure you don't have spaces where only tabs should be.",                 1);

		# if this wasn't a test, report the error to syslog
		if (0 == $do_configtest) {
			Rsnapshot::Log::syslog_err( $state, "Errors were found in $config_file, rsnapshot can not continue.");
		}

		# exit showing an error
		exit(1);
	}

	# SINS OF OMISSION
	# (things that should be in the config file that aren't)
	#
	_validate_required_directives();

	# SINS OF CONFUSION
	# (various, specific, undesirable interactions)
	#
	# make sure that we don't have only one copy of the first interval,
	# yet expect rotations on the second interval
	if (scalar(@intervals) > 1) {
		if (defined($intervals[0]->{'number'})) {
			if (1 == $intervals[0]->{'number'}) {
				Rsnapshot::Log::print_err( $state, 
					"Can not have first backup level's retention count set to 1, and have a second backup level", 1);
				Rsnapshot::Log::syslog_err( $state, 
					"Can not have first backup level's retention count set to 1, and have a second backup level");
				exit(1);
			}
		}
	}

	_validate_no_create_root();

	# make sure that the user didn't call "sync" if sync_first isn't enabled
	if (($cmd eq 'sync') && (!$config_vars{'sync_first'})) {
		Rsnapshot::Log::print_err( $state, "\"sync_first\" must be enabled for \"sync\" to work", 1);
		Rsnapshot::Log::syslog_err( $state, "\"sync_first\" must be enabled for \"sync\" to work");
		exit(1);
	}

	_validate_destination_conflicts();

	return;
}


# folds include/exclude arguments into rsync_long_args
sub _validate_include_args {

		# assemble rsync include/exclude args
		if (defined($rsync_include_args)) {
			if (!defined($config_vars{'rsync_long_args'})) {
				$config_vars{'rsync_long_args'} = $default_rsync_long_args;
			}
			$config_vars{'rsync_long_args'} .= " $rsync_include_args";
		}

		# assemble rsync include/exclude file args
		if (defined($rsync_include_file_args)) {
			if (!defined($config_vars{'rsync_long_args'})) {
				$config_vars{'rsync_long_args'} = $default_rsync_long_args;
			}
			$config_vars{'rsync_long_args'} .= " $rsync_include_file_args";
		}

		###############################################

	return;
}

# SINS OF OMISSION: the directives that must be present
sub _validate_required_directives {

		# make sure config_version was set
		if (!defined($config_vars{'config_version'})) {
			Rsnapshot::Log::print_err( $state, "config_version was not defined. rsnapshot can not continue.", 1);
			Rsnapshot::Log::syslog_err( $state, "config_version was not defined. rsnapshot can not continue.");
			exit(1);
		}

		# make sure rsync was defined
		if (!defined($config_vars{'cmd_rsync'})) {
			Rsnapshot::Log::print_err( $state, "cmd_rsync was not defined.", 1);
			Rsnapshot::Log::syslog_err( $state, "cmd_rsync was not defined.", 1);
			exit(1);
		}

		# make sure we got a snapshot_root
		if (!defined($config_vars{'snapshot_root'})) {
			Rsnapshot::Log::print_err( $state, "snapshot_root was not defined. rsnapshot can not continue.", 1);
			Rsnapshot::Log::syslog_err( $state, "snapshot_root was not defined. rsnapshot can not continue.");
			exit(1);
		}

		# make sure we have at least one interval
		if (0 == scalar(@intervals)) {
			Rsnapshot::Log::print_err( $state, "At least one backup level must be set. rsnapshot can not continue.", 1);
			Rsnapshot::Log::syslog_err( $state, "At least one backup level must be set. rsnapshot can not continue.");
			exit(1);
		}

		# make sure we have at least one backup point
		if (0 == scalar(@backup_points)) {
			Rsnapshot::Log::print_err( $state, "At least one backup point must be set. rsnapshot can not continue.", 1);
			Rsnapshot::Log::syslog_err( $state, "At least one backup point must be set. rsnapshot can not continue.");
			exit(1);
		}

	return;
}

# no_create_root means rsnapshot must not create the snapshot_root
# no_create_root means snapshot_root must already exist
sub _validate_no_create_root {

	return unless defined( $config_vars{'no_create_root'} );
	return unless 1 == $config_vars{'no_create_root'};

	my $root = $config_vars{'snapshot_root'};
	return if -d $root;

	if ( -e $root ) {
		Rsnapshot::Log::print_err( $state, "$root is not a directory.", 1);
	}
	else {
		_report_missing_parent($root);
	}

	Rsnapshot::Log::print_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled", 1);
	Rsnapshot::Log::syslog_err( $state, "rsnapshot refuses to create snapshot_root when no_create_root is enabled");
	exit(1);
}

# reports the first missing parent of $path, or the first parent that is not a directory
sub _report_missing_parent {
	my ($snapshot_root) = @_;

	# walk up until we find something that exists
	while ( !-e $snapshot_root ) {
		Rsnapshot::Log::print_err( $state, "$snapshot_root does not exist.", 1);
		my $parent = ( $snapshot_root =~ m%(.*)/[^/]*% )[0];
		last if !defined $parent || $parent eq $snapshot_root;
		$snapshot_root = $parent;
	}

	if ( -e $snapshot_root && !-d $snapshot_root ) {
		Rsnapshot::Log::print_err( $state, "$snapshot_root is not a directory.", 1);
		Rsnapshot::Log::syslog_err( $state, "$snapshot_root is not a directory.");
	}

	return;
}

# a backup and a backup_script must not write into the same destination
# a backup and a backup_script must not write into the same destination, and
# two backup_scripts must not write into each other's destination
sub _validate_destination_conflicts {
	my ( $backup_dest, $backup_script_dest ) = _collect_destinations();

	# backup against backup_script
	for my $b (@$backup_dest) {
		for my $bs (@$backup_script_dest) {
			unless ( defined $b && defined $bs ) {
				Rsnapshot::Log::print_err( $state, 
					"logic error in Rsnapshot::Config::Parser::parse_config_file( $state, ): unique destination check failed unexpectedly", 1);
				Rsnapshot::Log::syslog_err( $state, 
					"logic error in Rsnapshot::Config::Parser::parse_config_file( $state, ): unique destination check failed unexpectedly");
				exit(1);
			}

			_dest_conflict_bail( $b, $bs, 'backup / backup_script entries' )
				if _dest_conflict( $b, $bs );
		}
	}

	# backup_script against backup_script
	for my $i ( 0 .. $#$backup_script_dest ) {
		for my $j ( 0 .. $#$backup_script_dest ) {
			next if $i == $j;

			my $one   = $backup_script_dest->[$i];
			my $other = $backup_script_dest->[$j];

			_dest_conflict_bail( $one, $other, 'multiple backup_script entries' )
				if _dest_conflict( $one, $other ) || _dest_conflict( $other, $one );
		}
	}

	return;
}

# splits the configured destinations into 'backup' and 'backup_script' lists
sub _collect_destinations {
	my @backup_dest;
	my @backup_script_dest;

	for my $bp_ref (@backup_points) {

		# backup_exec has no destination
		next if defined( $$bp_ref{'cmd'} );

		if ( defined( $$bp_ref{'src'} ) ) {
			push( @backup_dest, $$bp_ref{'dest'} );
			next;
		}

		if ( defined( $$bp_ref{'script'} ) ) {
			push( @backup_script_dest, $$bp_ref{'dest'} );
			next;
		}

		Rsnapshot::Log::print_err( $state, "logic error in Rsnapshot::Config::Parser::parse_config_file( $state, ): a backup point has no src and no script", 1);
		Rsnapshot::Log::syslog_err( $state, "logic error in Rsnapshot::Config::Parser::parse_config_file( $state, ): a backup point has no src and no script");
		exit(1);
	}

	return ( \@backup_dest, \@backup_script_dest );
}

# true when $other/ is a prefix of $one/: the trailing slash keeps
# localhost/abc/ and localhost/ab/ apart
sub _dest_conflict {
	my ( $one, $other ) = @_;

	return 0 unless defined $one && defined $other;

	return "$one/" =~ m{^\Q$other/\E} ? 1 : 0;
}

sub _dest_conflict_bail {
	my ( $one, $other, $where ) = @_;

	Rsnapshot::Log::print_err( $state,  "destination conflict between \"$one/\" and \"$other/\" in $where", 1 );
	Rsnapshot::Log::syslog_err( $state,  "destination conflict between \"$one/\" and \"$other/\" in $where" );
	exit(1);
}

# accepts a string of options
# returns an array_ref of parsed options
# returns undef if there is an invalid option
#
# this is for individual backup points only
# per-backup-point options: which names are known, how their value is
# validated, and how include/exclude are folded into rsync_long_args



# appends one argument to an accumulating argument string
# common checks for include_file / exclude_file
# splits one "name=value" (optionally "+name=value") pair and normalises it
# folds the include/exclude arguments into rsync_long_args
# validates one option value; a name without a validator is accepted as is
# accepts line number, errstr
# prints a config file error
# also sets global $config_perfect var off

# accepts an error string
# prints to STDERR and maybe syslog. removes the lockfile if it exists.
# exits the program safely and consistently

# accepts a string (or an array)
# prints the string, but separates it across multiple lines with backslashes if necessary
# also logs the command, but on a single line

# accepts a string
# wraps the text to fit in 80 columns with backslashes at the end of each wrapping line
# returns the wrapped string

# accepts string, and level
# prints string if level is as high as verbose
# logs string if level is as high as loglevel

# accepts string, and level
# prints string if level is as high as verbose
# logs string if level is as high as loglevel
# also raises a warning for the exit code

# accepts string, and level
# prints string if level is as high as verbose
# logs string if level is as high as loglevel
# also raises an error for the exit code

# accepts string, and level
# logs string if level is as high as loglevel

# accepts string, and level
# logs string if level is as high as loglevel
# also raises a warning for the exit code

# accepts string, and level
# logs string if level is as high as loglevel
# also raises an error for the exit code

# log messages to syslog
# accepts message, facility, level
# only message is required
# return 1 on success, undef on failure

# log warnings to syslog
# accepts warning message
# returns 1 on success, undef on failure
# also raises a warning for the exit code

# log errors to syslog
# accepts error message
# returns 1 on success, undef on failure
# also raises an error for the exit code

# sets exit code for at least a warning

# sets exit code for error

# accepts no arguments
# returns the current date (for the logfile)
#
# there's probably a wonderful module that can do this all for me,
# but unless it comes standard with perl 5.12.0 and later, i'd rather
# do it this way :)
#

# accepts no arguments
# returns nothing
# simply prints out a startup message to the logs and STDOUT

# accepts no arguments
# returns undef if lockfile isn't defined in the config file, and 1 upon success
# also, it can make the program exit with 1 as the return value if it can't create the lockfile
#
# we don't use bail() to exit on error, because that would remove the
# lockfile that may exist from another invocation
#
# if a lockfile exists, we try to read it (and stop if we can't) to get a PID,
# then see if that PID exists.  If it does, we stop, otherwise we assume it's
# a stale lock and remove it first.
# accepts no arguments
#
# returns undef if lockfile isn't defined in the config file
# return 1 upon success or if there's no lockfile to remove
# warn if the PID in the lockfile is not the same as the PID of this process
# exit with a value of 1 if it can't read the lockfile
# exit with a value of 1 if it can't remove the lockfile
#
# we don't use bail() to exit on error, because that would call
# this subroutine twice in the event of a failure
# accepts no arguments
# returns nothing
# sets the locale to POSIX (C) to mitigate some problems with the rmtree() command
#
sub set_posix_locale {

	# set POSIX locale
	# this may fix some potential problems with rmtree()
	# another solution is to enable "cmd_rm" in rsnapshot.conf
	Rsnapshot::Log::print_msg( $state, "Setting locale to POSIX \"C\"", 4);
	setlocale(POSIX::LC_ALL, 'C');
}

# accepts no arguments
# returns nothing
# creates the snapshot_root directory (chmod 0700), if it doesn't exist and no_create_root == 0

# accepts current interval
# returns a hash_ref containing information about the intervals
# exits the program if we don't have good data to work with

# accepts no arguments
# prints the most recent snapshot directory and exits
# this is for use with the get-latest-snapshot command line argument

# accepts no args
# prints out status to the logs, then exits the program with the current exit code

# accepts no arguments
# returns nothing
#
# exits the program with the status of the config file (e.g., Syntax OK).
# the exit code is 0 for success, 1 for failure (although failure should never happen)

# accepts no arguments
# prints out error messages since we can't find the config file
# exits with a return code of 1

# accepts the interval (cmd) to run against
# returns nothing
# calls the appropriate subroutine, depending on whether this is the lowest interval or a higher one
# also calls preexec/postexec scripts if we're working on the lowest interval
#


# keeps the .sync staging directory in step with the sync_first/link_dest settings

# removes the .sync staging directory if it exists

# copies lowest.0 to .sync so the first sync_first run has data to work from

# runs the lowest interval / sync, or just rotates a higher interval

# lazy deletes: remove the lockfile early and then the _delete.$$ directory
# accepts an interval_data_ref
# acts on the interval defined as $$id_ref{'interval'} (e.g., alpha)
# this should be the smallest interval (e.g., alpha, not beta)
#
# rotates older dirs within this interval, hard links .0 to .1,
# and rsync data over to .0
#
# does not return a value, it bails instantly if there's a problem

# accepts $interval
# returns nothing
#
# operates on directories in the given interval (it should be the lowest one)
# deletes the highest numbered directory in the interval, and rotates the ones below it
# if link_dest is enabled, .0 gets moved to .1
# otherwise, we do cp -al .0 .1
#
# if we encounter an error, this script will terminate the program with an error condition
#


# .0 and .1 rotate differently when sync_first and/or link_dest are enabled


# sync_first is enabled: .0 moves to .1, then .sync becomes the new .0

# sync_first is not enabled: .0 moves to .1 with cp_al when link_dest is off

# accepts interval, backup_point_ref, ssh_rsync_args_ref
# returns no args
# runs rsync on the given backup point
# this is only run on the lowest points, not for rotations


# config-file rsync/ssh arguments override the built-in defaults

# returns to the original directory and tears down any LVM snapshot that
# rsync_backup_point created
#

# finds the most recent snapshot that can serve as a --link-dest target

# true when this destination already failed and is waiting for a rollback
# split a LVM backup source into vgname volname and path
#
# 1. parameter: full LVM source
#
# returns: vgname, volname, path as array

# merges the per-backup-point options over the global rsync/ssh arguments
# per-backup-point options replace or extend the global rsync/ssh arguments;
# order matters: the plain *_args entries come before the extra_*_args entries


# applies the source-kind rules (local, ssh, anonymous rsync, cwrsync, LVM)
# and returns the (possibly rewritten) source path

# --link-dest only works on directories: when the source is a file and the
# previous snapshot has a copy, hard link it by hand

# builds the rsync argv for one backup point

# runs rsync for one backup point, retrying up to rsync_numtries times,
# and hands failures to handle_rsync_error

sub linux_lvm_parseurl() {
	my $src = shift @_;

	# parse LVM src ('lvm://vgname/volname/path')
	my ($linux_lvmvgname, $linux_lvmvolname, $linux_lvmpath) =
	  ($src =~ m|^lvm://([^/]+)/([^/]+)/(.*)$|);

	# lvmvolname and/or path could be the string "0", so test for 'defined':
	unless (defined($linux_lvmvgname) and defined($linux_lvmvolname) and defined($linux_lvmpath)) {
		Rsnapshot::Exit::bail( $state, "Could not understand LVM source \"$src\" in linux_lvm_parseurl()");
	}
	return ($linux_lvmvgname, $linux_lvmvolname, $linux_lvmpath);
}

#
# assemble and execute LVM snapshot command
#
# parameters: the return of linux_lvm_parseurl()
#
# returns: -
sub linux_lvm_snapshot_create {

	my $result = undef;

	my ($linux_lvmvgname, $linux_lvmvolname, $linux_lvmpath) = @_;
	unless (defined($linux_lvmvgname) and defined($linux_lvmvolname) and defined($linux_lvmpath)) {
		Rsnapshot::Exit::bail( $state, "linux_lvm_snapshot_create needs 3 parameters!");
	}

	my @cmd_stack = ();
	push(@cmd_stack, split(' ', $config_vars{'linux_lvm_cmd_lvcreate'}));
	push(@cmd_stack, '--snapshot');

	push(@cmd_stack, '--size');
	push(@cmd_stack, $config_vars{'linux_lvm_snapshotsize'});
	push(@cmd_stack, '--name');
	push(@cmd_stack, $config_vars{'linux_lvm_snapshotname'});

	push(@cmd_stack, join('/', $config_vars{'linux_lvm_vgpath'}, $linux_lvmvgname, $linux_lvmvolname));

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);
	if (0 == $test) {

		# silence gratuitous lvcreate output
		$result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack, { stdout_null => 1 } );

		if ($result != 0) {
			Rsnapshot::Exit::bail( $state, "Create LVM snapshot failed: $result");
		}
	}
}

#
# delete LVM-snapshot
#
# parameters: the return of linux_lvm_parseurl()
#
# returns: -
sub linux_lvm_snapshot_del {

	my $result = undef;

	my ($linux_lvmvgname, $linux_lvmvolname, $linux_lvmpath) = @_;
	unless (defined($linux_lvmvgname) and defined($linux_lvmvolname) and defined($linux_lvmpath)) {
		Rsnapshot::Exit::bail( $state, "linux_lvm_snapshot_del needs 3 parameters!");
	}

	my @cmd_stack = ();
	push(@cmd_stack, $config_vars{'linux_lvm_cmd_lvremove'});

	push(@cmd_stack, '--force');
	push(
		@cmd_stack,
		join('/',
			$config_vars{'linux_lvm_vgpath'},
			$linux_lvmvgname, $config_vars{'linux_lvm_snapshotname'})
	);

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);
	if (0 == $test) {

		# silence gratuitous lvremove output
		$result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack, { stdout_null => 1 } );

		if ($result != 0) {
			Rsnapshot::Exit::bail( $state, "Removal of LVM snapshot failed: $result");
		}
	}
}

#
# mount a LVM-snapshot
#
# parameters: the return of linux_lvm_parseurl()
#
# returns: -
sub linux_lvm_mount {

	my $result = undef;

	my ($linux_lvmvgname, $linux_lvmvolname, $linux_lvmpath) = @_;
	unless (defined($linux_lvmvgname) and defined($linux_lvmvolname) and defined($linux_lvmpath)) {
		Rsnapshot::Exit::bail( $state, "linux_lvm_mount needs 3 parameters!");
	}

	# mount the snapshot
	my @cmd_stack = ();
	push(@cmd_stack, split(' ', $config_vars{'linux_lvm_cmd_mount'}));

	push(
		@cmd_stack,
		join('/',
			$config_vars{'linux_lvm_vgpath'},
			$linux_lvmvgname, $config_vars{'linux_lvm_snapshotname'})
	);
	push(@cmd_stack, $config_vars{'linux_lvm_mountpath'});

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);
	if (0 == $test) {
		$result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack );

		if ($result != 0) {
			Rsnapshot::Exit::bail( $state, "Mount LVM snapshot failed: $result");
		}
	}
}

#
# unmount a LVM-snapshot
#
# parameters: -
#
# returns: -
sub linux_lvm_unmount {

	my $result = undef;

	my @cmd_stack = ();
	push(@cmd_stack, split(' ', $config_vars{'linux_lvm_cmd_umount'}));

	push(@cmd_stack, $config_vars{'linux_lvm_mountpath'});

	Rsnapshot::Display::print_cmd( $state, @cmd_stack);
	if (0 == $test) {
		$result = Rsnapshot::Command::_run_cmd_stack( $state,  \@cmd_stack );

		if ($result != 0) {
			Rsnapshot::Exit::bail( $state, "Unmount LVM snapshot failed: $result");
		}
	}
}

# accepts the name of the argument to split, and its value
# the name is used for spitting out error messages
#
# returns a list
# accepts rsync exit code, backup_point_ref
# prints out an appropriate error message (and logs it)
# also adds destination path to the rollback queue if link_dest is enabled

# accepts interval, backup_point_ref, ssh_rsync_args_ref
# returns no args
# runs rsync on the given backup point


# creates the temporary working directory a backup_script runs in

# changes into the temp directory, runs the backup script and changes back

# link_dest: pull the previous files up as links so the new snapshot has a baseline

# syncs the script output into the snapshot interval and removes the tmp dir

# accepts no arguments
# returns the exit code of the defined preexec script, or undef if the command is not found
# runs every backup point: rsync, backup_script or backup_exec, honouring a
# 'sync <dest>' filter when one was given on the command line. Returns how
# many points matched that filter.

# one backup point; returns 1 when it matched a 'sync <dest>' filter

# 1 when this point matches the optional 'sync <dest>' filter and ran

# rsync or backup_script for one point

# a backup_exec command; a required command that fails aborts the run


# accepts no arguments
# returns the exit code of the defined preexec script, or undef if the command is not found

# accepts interval, backup_point_ref
# returns nothing
# exits the program if it encounters a fatal error

# accepts interval we're operating on
# returns nothing important
# rolls back failed backups, as defined in the @rollback_points array
# this is necessary if we're using link_dest, since it moves the .0 to .1 directory,
# instead of recursively copying links to the files. it also helps with failed
# backup scripts.
#
# undoes failed backups: removes whatever landed in the destination interval
# and hard links the previous copy of that path back in

# accepts interval
# returns nothing
# updates mtime on $interval.0

# accepts an interval_data_ref
# looks at $$id_ref{'interval'} as the interval to act on,
# and the previous interval $$id_ref{'prev_interval'} to pull up the directory from (e.g., beta, alpha)
# the interval being acted upon should not be the lowest one.
#
# rotates older dirs within this interval, and hard links
# the previous interval's highest numbered dir to this interval's .0,
#
# does not return a value, it bails instantly if there's a problem

# moves the oldest snapshot to _delete.$$ (lazy deletes) or removes it
# renames one snapshot directory, printing the command and bailing on failure

# removes a snapshot directory, printing the command and bailing on failure

# hard links one snapshot tree to another, printing the command and bailing on failure


# shifts $interval.N to $interval.(N+1) for the middle of the range


# moves or deletes the oldest snapshot of a higher interval

# shifts .N to .N+1 inside a higher interval

# moves prev_interval.max up into interval.0
# accepts src, dest
# prints out the cp -al command that would be run, based on config file data

# stub subroutine
# calls either Rsnapshot::Backup::Copy::gnu_cp_al( $state, ) or Rsnapshot::Backup::Copy::native_cp_al( $state, )
# returns the value directly from whichever subroutine it calls
# also prints out what's happening to the screen, if appropriate

# This is to test whether cp -al seems to work in a simple case
# return 0  if cp -al succeeds
# return 1  if cp -al fails
# return -1 if something else failed - test inconclusive

# this is a wrapper to call the GNU version of "cp"
# it might fail in mysterious ways if you have a different version of "cp"
#

# This is a purpose built, native perl replacement for GNU "cp -al".
# However, it is not quite as good. it does not copy "special" files:
# block, char, fifo, or sockets.
# Never the less, it does do regular files, directories, and symlinks
# which should be enough for 95% of the normal cases.
# If you absolutely have to have snapshots of FIFOs, etc, just get GNU
# cp on your system, and specify it in the config file.
#
# Please note that more recently, this subroutine is followed up by
# an rsync clean-up step. This combination effectively removes most of
# the limitations of this technique.
#
# In the great perl tradition, this returns 1 on success, 0 on failure.
#

# If we're using native_cp_al(), it can't transfer special files.
# So, to make sure no one misses out, this subroutine gets called every time directly
# after Rsnapshot::Backup::Copy::native_cp_al( $state, ), with the same source and destinations paths.
#
# Essentially it is running between two almost identical hard linked directory trees.
# However, it will transfer over the few (if any) special files that were otherwise
# missed.
#
# This subroutine specifies its own parameters for rsync's arguments. This is to make
# sure that nothing goes wrong, since there is not much here that should be left to
# interpretation.
#


# creates $dest with the mode of $st and chowns it when running as root
# prints and/or logs a cp-al step when the verbosity is high enough

# one directory entry of native_cp_al: symlink, hard link or recursion

# accepts a path
# displays the rm command according to the config file

# stub subroutine
# calls either Rsnapshot::Backup::Copy::cmd_rm_rf( $state, ) or the native perl rmtree()
# returns 1 on success, 0 on failure

# this is a wrapper to the "rm" program, called with the "-rf" flags.

# accepts no arguments
# calls the 'du' command to show rsnapshot's disk usage
# exits the program with 0 for success, 1 for failure
#
# this subroutine isn't like a lot of the "real" ones that write to logfiles, etc.
# that's why the print_* subroutines aren't used here.
#

# intervals (and .sync) that contain $dest_path, newest first
# every readable snapshot directory of one interval for $dest_path
# runs du over the collected directories and reports
# accept two args from $ARGV[1] and [2], like "beta.0" "beta.1" etc.
# stick the full snapshot_root path on the beginning, and call rsnapshot-diff with these args
# NOTE: since this is a read-only operation, we're not concerned with directory traversals and relative paths
# This subroutine works the way I hoped rsync would under certain conditions.
# This is no fault of rsync, I just had something slightly different in mind :)
#
# This subroutine accepts two arguments, a source path and a destination path.
# It traverses both recursively.
#   If a file is in the source, but not the destination, it is hard linked into dest
#   If a file is in the destination, but not the source, it is deleted
#   If a file is in both locations and is different, dest is unlinked and src is linked to dest
#   If a file is in both locations and is the same, nothing happens
#
# What makes this different than rsync is that it looks only at the file contents to
# see if the files are different, not at the metadata such as timestamps.
# I was unable to make rsync work recursively on identical files without unlinking
# at the destination and using another inode for a new file with the exact same content.
#
# If anyone knows of a better way (that doesn't add dependencies) i'd love to hear it!
#

# default comparison: the two most recent levels (or .sync when sync_first is on)
# resolves the two paths given on the command line: a path that exists locally
# is used as is, otherwise it is looked up under snapshot_root
# both arguments must exist and be directories

# accepts src, dest
# "copies" everything from src to dest, mainly using hard links
# called only from sync_if_different()
# returns 1 on success, 0 if any failures occur
# copies anything different from $src into $dest, recursively, hard linking
# files and recreating symlinks

# makes sure $dest exists as a directory with the mode, owner and group of $st

# dispatches one directory entry to the handler for its type; returns 0 to
# abort the whole copy, 1 to continue with the next entry





# deletes entries from $dest that are not in $src (and replaces mismatched
# types), then recurses into directories that exist in both

# one entry of sync_rm_dest: delete it, fix its type, or recurse

# deletes one entry from $dest: unlink a file or symlink, rm_rf a directory

# accepts return value from the system() command
# bitmasks it, and returns the same thing "echo $?" would from the shell

# accepts two file paths
# returns 0 if they're the same, 1 if they're different
# returns undef if one or both of the files can't be found, opened, or closed

# accepts src, dest (file paths)
# calls rename(), forcing the mtime to be correct (to work around a bug in rare versions of the Linux 2.4 kernel)
# returns 1 on success, 0 on failure, just like the real rename() command

# accepts no args
# checks the config file for version number
# prints the config version to stdout
# exits the program, 0 on success, 1 on failure
# this feature is "undocumented", for use with scripts, etc
# accepts no args
# scans the config file for the config_version parameter
# returns the config version, or undef
# accepts no args
# exits the program, 0 on success, 1 on failure
# attempts to upgrade the rsnapshot.conf file for compatibility with this version
# accepts array_ref of config file lines
# exits 1 on errors
# attempts to backup rsnapshot.conf to rsnapshot.conf.backup.(#)
# accepts no args
# exits 1 on errors
# attempts to write an upgraded config file to rsnapshot.conf
# accepts uid, gid, filepath
# uses lchown() to change ownership of the file
# without following symlinks
# returns 1 upon success (or if lchown() not present)
# returns 0 on failure


########################################
###          PERLDOC / POD           ###
########################################

=pod

=head1 NAME

rsnapshot - remote filesystem snapshot utility
